import Foundation
import CSQLite

enum SQL {
    static let version: Int64 = 1
    static let schema = """
    PRAGMA journal_mode=WAL;
    PRAGMA synchronous=FULL;
    CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS files (
      id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE, contents BLOB NOT NULL,
      modified REAL NOT NULL, paused INTEGER NOT NULL DEFAULT 0, seed TEXT UNIQUE);
    CREATE TABLE IF NOT EXISTS deliveries (serial INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE);
    CREATE TABLE IF NOT EXISTS trust (key TEXT PRIMARY KEY, origin TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS events (
      id TEXT PRIMARY KEY, file TEXT NOT NULL, path TEXT NOT NULL,
      origin TEXT NOT NULL, instance TEXT NOT NULL, category TEXT NOT NULL,
      first REAL NOT NULL, last REAL NOT NULL, count INTEGER NOT NULL DEFAULT 1);
    CREATE INDEX IF NOT EXISTS events_recent ON events(last DESC);
    CREATE INDEX IF NOT EXISTS events_repeat ON events(file,instance,category,last DESC);
    """
    static let fileColumns = "id,name,paused,seed"
    static let eventColumns = "id,file,path,origin,instance,category,first,last,count"
    static let recentRepeat = """
    SELECT id FROM events WHERE file=? AND instance=? AND category=? AND path=?
      AND last BETWEEN ? AND ? ORDER BY last DESC LIMIT 1
    """
    static let prune = """
    DELETE FROM events WHERE id IN (SELECT id FROM events ORDER BY last DESC,id DESC LIMIT -1 OFFSET 2000)
    """
}
enum Value { case text(String), int(Int64), number(Double), data(Data), null }
struct Row {
    fileprivate var values: [String: Value] = [:]
    func text(_ column: String) throws -> String {
        guard case .text(let value)? = values[column] else { throw Database.damaged }
        return value
    }
    func optionalText(_ column: String) -> String? {
        guard case .text(let value)? = values[column] else { return nil }
        return value
    }
    func data(_ column: String) throws -> Data {
        guard case .data(let value)? = values[column] else { throw Database.damaged }
        return value
    }
    func integer(_ column: String) throws -> Int64 {
        guard case .int(let value)? = values[column] else { throw Database.damaged }
        return value
    }
    func real(_ column: String) throws -> Double {
        switch values[column] {
        case .number(let value)?: return value
        case .int(let value)?: return Double(value)
        default: throw Database.damaged
        }
    }
}
final class Database {
    static let damaged = Issue("honeybait's data is damaged.")
    let handle: OpaquePointer
    /// One prepared statement per SQL text, reset after each use.
    private var statements: [String: OpaquePointer] = [:]
    init(_ path: String) throws {
        // SQLITE_OPEN_NOFOLLOW refuses a link anywhere in the path, and macOS reaches /var
        // through one. Resolve the folder path first; the database file itself must not be a link.
        let url = URL(fileURLWithPath: path)
        guard let resolvedFolderPath = realpath(url.deletingLastPathComponent().path, nil) else {
            throw Issue("honeybait couldn't open its data: \(String(cString: strerror(errno))).")
        }
        defer { free(resolvedFolderPath) }
        let file = String(cString: resolvedFolderPath) + "/" + url.lastPathComponent
        var db: OpaquePointer?
        let result = sqlite3_open_v2(file, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW, nil)
        guard result == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite unavailable"
            if let db { sqlite3_close(db) }
            throw Issue(message)
        }
        handle = db
        sqlite3_busy_timeout(db, 3000)
    }
    deinit {
        for statement in statements.values { sqlite3_finalize(statement) }
        sqlite3_close(handle)
    }
    var error: Issue { Issue(String(cString: sqlite3_errmsg(handle))) }
    func exec(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw error }
    }
    /// Stamps a new database with this schema version and refuses one from a newer honeybait.
    func checkVersion() throws {
        let current = try rows("PRAGMA user_version").first?.integer("user_version") ?? 0
        if current > SQL.version { throw Issue("This honeybait is older than its data. Install the latest honeybait.") }
        if current < SQL.version { try exec("PRAGMA user_version=\(SQL.version)") }
    }
    private func statement(_ sql: String) throws -> OpaquePointer {
        if let cached = statements[sql] { return cached }
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else { throw error }
        statements[sql] = prepared
        return prepared
    }
    @discardableResult func rows(_ sql: String, _ values: [Value] = []) throws -> [Row] {
        let statement = try statement(sql)
        defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
        for (i, value) in values.enumerated() {
            let n = Int32(i + 1)
            let result: Int32
            switch value {
            case .text(let s): result = sqlite3_bind_text(statement, n, s, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case .int(let i): result = sqlite3_bind_int64(statement, n, i)
            case .number(let x): result = sqlite3_bind_double(statement, n, x)
            case .data(let data):
                result = data.withUnsafeBytes {
                    sqlite3_bind_blob(statement, n, $0.baseAddress, Int32($0.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                }
            case .null: result = sqlite3_bind_null(statement, n)
            }
            guard result == SQLITE_OK else { throw error }
        }
        var result = [Row]()
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return result }
            guard status == SQLITE_ROW else { throw error }
            var row = Row()
            for column in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, column))
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: row.values[name] = .int(sqlite3_column_int64(statement, column))
                case SQLITE_FLOAT: row.values[name] = .number(sqlite3_column_double(statement, column))
                case SQLITE3_TEXT:
                    if let data = sqlite3_column_text(statement, column) { row.values[name] = .text(String(cString: data)) }
                case SQLITE_BLOB:
                    if let bytes = sqlite3_column_blob(statement, column) {
                        row.values[name] = .data(Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column))))
                    }
                default: break
                }
            }
            result.append(row)
        }
    }
    func transaction<T>(_ work: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do { let value = try work(); try exec("COMMIT"); return value }
        catch { try? exec("ROLLBACK"); throw error }
    }
}
func packed<T: Encodable>(_ value: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}
func decoded<T: Decodable>(_ type: T.Type, _ string: String?) throws -> T {
    guard let string else { throw Database.damaged }
    return try JSONDecoder().decode(type, from: Data(string.utf8))
}
