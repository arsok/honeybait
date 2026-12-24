import Foundation
import CFileSafety
import Darwin

public actor Store {
    /// The folder that the background service last used for the honeypots.
    private var folder: URL
    private let db: Database
    private let lock: Int32
    private var systemIdentities = Set<SystemIdentity>()
    private let refreshSystemIdentities: (@Sendable () -> Set<SystemIdentity>)?
    private var lastSystemRefresh: Date?
    /// Confirms that Apple signed the build that ran, for its team and signing ID.
    private let verifySigner: (@Sendable (Origin) -> Bool)?
    private var confirmedSigners = Set<String>()

    public init(root: URL, folder: URL,
                refreshSystemIdentities: (@Sendable () -> Set<SystemIdentity>)? = nil,
                verifySigner: (@Sendable (Origin) -> Bool)? = nil) throws {
        self.refreshSystemIdentities = refreshSystemIdentities
        self.verifySigner = verifySigner
        let fm = FileManager.default
        try fm.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        let status = honeybait_private_directory(root.path)
        guard status == 0 else { throw Issue("Cannot secure \(root.path): \(String(cString: strerror(status))).") }
        let fd = honeybait_lock(root.appendingPathComponent("store.lock").path)
        guard fd >= 0 else { throw Issue("honeybait couldn't open its data. Another copy may be running: \(String(cString: strerror(errno))).") }
        do {
            db = try Database(root.appendingPathComponent("honeypots.sqlite").path)
            try db.exec(SQL.schema)
            try db.checkVersion()
            let name = try db.rows("SELECT value FROM settings WHERE key='folder'").first?.optionalText("value")
            self.folder = name.map { Self.sibling(of: folder, named: $0) } ?? folder
            lock = fd
        } catch { close(fd); throw error }
    }
    deinit { close(lock) }

    private static func sibling(of folder: URL, named name: String) -> URL {
        folder.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
    }
    /// Returns true when the background service moved the honeypots to another folder.
    public func use(folder name: String) throws -> Bool {
        guard name != folder.lastPathComponent else { return false }
        try setting("folder", name)
        folder = Self.sibling(of: folder, named: name)
        return true
    }
    public func use(systemIdentities identities: Set<SystemIdentity>) {
        systemIdentities = identities
    }
    /// Adds every default that is neither present nor deleted from the app.
    public func seedDefaults() throws {
        for name in Catalog.names {
            if try isTracked(name) || deletedFromApp(name) { continue }
            if try atCapacity() { return }
            _ = try insert(template: name, name: name, seed: name)
        }
    }
    private func isTracked(_ name: String) throws -> Bool {
        !(try db.rows("SELECT 1 FROM files WHERE seed=? OR name=?", [.text(name), .text(name)])).isEmpty
    }
    /// Delete Honeypot sets this mark and Recreate Default Honeypots clears it.
    private func deletedFromApp(_ name: String) throws -> Bool {
        !(try db.rows("SELECT 1 FROM settings WHERE key=?", [.text("deleted-default-" + name)])).isEmpty
    }
    private func deletedDefaults() throws -> [String] {
        try Catalog.names.filter { try deletedFromApp($0) && !isTracked($0) }
    }
    public func recreatableCount() throws -> Int {
        try deletedDefaults().count
    }
    public func recreateDefaults() throws {
        for name in try deletedDefaults() {
            _ = try insert(template: name, name: name, seed: name)
            try db.rows("DELETE FROM settings WHERE key=?", [.text("deleted-default-" + name)])
        }
    }
    public func add(template: String, name: String) throws -> Pot {
        guard Catalog.names.contains(template) else { throw Issue("Unknown file template.") }
        try checkName(name)
        return try insert(template: template, name: name, seed: nil)
    }
    private func checkName(_ name: String, except id: String = "") throws {
        guard Decoy.allows(name: name) else { throw Issue("Choose a valid filename.") }
        guard try db.rows("SELECT 1 FROM files WHERE name=? AND id<>?", [.text(name), .text(id)]).isEmpty else {
            throw Issue("That name is taken. Choose a different name.")
        }
    }
    private func insert(template: String, name: String, seed: String?) throws -> Pot {
        try checkCapacity()
        let id = UUID().uuidString
        try db.rows("INSERT INTO files(id,name,contents,modified,seed) VALUES(?,?,?,?,?)",
                    [.text(id), .text(name), .data(try Catalog.content(template, token: id)),
                     .number(Date.now.timeIntervalSince1970), seed.map(Value.text) ?? .null])
        return try pot(fileRow(id))
    }
    public static let activeLimit = 50
    private func atCapacity() throws -> Bool {
        try db.rows("SELECT 1 FROM files WHERE paused=0").count >= Self.activeLimit
    }
    private func checkCapacity() throws {
        if try atCapacity() {
            throw Issue("You can monitor up to \(Self.activeLimit) honeypots at once. Turn one off to add another.")
        }
    }
    private func fileRow(_ id: String) throws -> Row {
        guard let r = try db.rows("SELECT \(SQL.fileColumns) FROM files WHERE id=?", [.text(id)]).first else { throw Issue("This honeypot no longer exists.") }
        return r
    }
    private func pot(_ r: Row) throws -> Pot {
        Pot(id: try r.text("id"), path: folder.path + "/" + (try r.text("name")),
            paused: try r.integer("paused") == 1)
    }
    public func files() throws -> [Pot] { try db.rows("SELECT \(SQL.fileColumns) FROM files ORDER BY rowid").map(pot) }
    /// Lists the honeypots to serve: a file is in the folder only while honeybait monitors it.
    public func decoys() throws -> [Decoy] {
        try db.rows("SELECT id,name,contents,modified FROM files WHERE paused=0 ORDER BY rowid").map {
            Decoy(id: try $0.text("id"), name: try $0.text("name"), contents: try $0.data("contents"),
                  modified: Date(timeIntervalSince1970: try $0.real("modified")))
        }
    }
    public func snapshot() throws -> Snapshot {
        var result = Snapshot()
        result.pots = try files(); result.paused = try globalPause()
        result.recreatable = try recreatableCount(); result.folder = folder.path
        result.events = try db.rows("SELECT \(SQL.eventColumns) FROM events ORDER BY last DESC,id DESC").map(activity).filter { !excluded($0.origin) }
        result.rules = try db.rows("SELECT key,origin FROM trust ORDER BY key").map { Rule(id: try $0.text("key"), origin: try decoded(Origin.self, $0.optionalText("origin"))) }
        return result
    }
    public func globalPause() throws -> Bool { try db.rows("SELECT value FROM settings WHERE key='paused'").first?.optionalText("value") == "1" }
    private func setting(_ key: String, _ value: String) throws { try db.rows("INSERT OR REPLACE INTO settings VALUES(?,?)", [.text(key), .text(value)]) }
    public func setPaused(_ paused: Bool, now: Date = .now) throws {
        try db.transaction {
            try setting("paused", paused ? "1" : "0")
            try setting("since", String(now.timeIntervalSince1970))
        }
    }
    public func setActive(_ id: String, _ active: Bool, now: Date = .now) throws {
        let file = try pot(fileRow(id))
        if active && file.paused { try checkCapacity() }
        try db.transaction {
            try db.rows("UPDATE files SET paused=? WHERE id=?", [.int(active ? 0 : 1), .text(id)])
            try setting("since-" + id, String(now.timeIntervalSince1970))
        }
    }
    public func rename(_ id: String, to name: String) throws {
        guard name != (try pot(fileRow(id))).name else { return }
        try checkName(name, except: id)
        try db.rows("UPDATE files SET name=? WHERE id=?", [.text(name), .text(id)])
    }
    public func deleteHoneypot(_ id: String) throws {
        let row = try fileRow(id), name = try row.text("name")
        let deletedDefault = row.optionalText("seed") ?? (Catalog.names.contains(name) ? name : nil)
        try db.transaction {
            try db.rows("DELETE FROM files WHERE id=?", [.text(id)])
            try db.rows("DELETE FROM settings WHERE key=?", [.text("since-" + id)])
            if let deletedDefault { try setting("deleted-default-" + deletedDefault, "1") }
        }
    }
    private func activity(_ row: Row) throws -> Activity {
        guard let category = Category(rawValue: try row.text("category")) else { throw Database.damaged }
        return Activity(id: try row.text("id"), fileID: try row.text("file"), path: try row.text("path"),
                        origin: try decoded(Origin.self, row.optionalText("origin")),
                        first: Date(timeIntervalSince1970: try row.real("first")),
                        time: Date(timeIntervalSince1970: try row.real("last")),
                        count: Int(try row.integer("count")), category: category)
    }
    public func trust(event id: String) throws {
        guard let row = try db.rows("SELECT \(SQL.eventColumns) FROM events WHERE id=?", [.text(id)]).first else { throw Issue("This event is no longer in Activity.") }
        let source = try activity(row).origin
        guard let key = source.ruleKey else { throw Issue("macOS didn't report this process's path, so honeybait can't trust it.") }
        try db.rows("INSERT OR REPLACE INTO trust VALUES(?,?)", [.text(key), .text(try packed(source))])
    }
    public func revoke(_ key: String) throws { try db.rows("DELETE FROM trust WHERE key=?", [.text(key)]) }
    /// Covers another build of a trusted signer only after `verifySigner` confirms it.
    private func trusted(_ origin: Origin) throws -> Bool {
        guard let key = origin.ruleKey, let stored = try rule(key) else { return false }
        guard let exact = origin.trustKey else { return true }
        if stored.origin.trustKey == exact || confirmedSigners.contains(exact) { return true }
        guard let verifySigner, verifySigner(origin) else { return false }
        confirmedSigners.insert(exact)
        return true
    }
    private func rule(_ key: String) throws -> Rule? {
        try db.rows("SELECT key,origin FROM trust WHERE key=?", [.text(key)]).first.map {
            Rule(id: try $0.text("key"), origin: try decoded(Origin.self, $0.optionalText("origin")))
        }
    }
    /// Stores a cutoff, so opens already in flight never bring cleared rows back.
    public func clearActivity(now: Date = .now) throws {
        try db.transaction {
            let previous = try db.rows("SELECT value FROM settings WHERE key='activity-cleared-at'").first?.optionalText("value").flatMap(Double.init) ?? 0
            try setting("activity-cleared-at", String(max(previous, now.timeIntervalSince1970)))
            try db.exec("DELETE FROM events")
        }
    }
    public func shouldNotify(_ event: Activity) throws -> Bool {
        guard !(try db.rows("SELECT 1 FROM events WHERE id=?", [.text(event.id)])).isEmpty,
              event.category.alerts, !(try globalPause()) else { return false }
        guard !(try trusted(event.origin)), try active(event.fileID) != nil else { return false }
        return try eligibleTime(event.time, file: event.fileID)
    }
    /// Re-reads unknown system readers at most once a minute, so an OS update never turns their reads into alerts.
    private func systemReader(_ origin: Origin) -> Bool {
        if origin.isBackground(matching: systemIdentities) { return true }
        guard origin.platform, origin.trustKey != nil, let refresh = refreshSystemIdentities,
              lastSystemRefresh.map({ Date.now.timeIntervalSince($0) >= 60 }) ?? true else { return false }
        lastSystemRefresh = .now
        systemIdentities = refresh()
        return origin.isBackground(matching: systemIdentities)
    }
    /// Quick Look opens these files only to draw their icons.
    static let hiddenReaders: Set<String> = ["com.apple.quicklook.ThumbnailsAgent", "TextThumbnailExtension"]
    private func excluded(_ origin: Origin) -> Bool {
        Store.hiddenReaders.contains(origin.name) && systemReader(origin)
    }
    private func active(_ id: String) throws -> Pot? {
        try db.rows("SELECT \(SQL.fileColumns) FROM files WHERE id=? AND paused=0", [.text(id)]).first.map(pot)
    }
    private func eligibleTime(_ time: Date, file: String) throws -> Bool {
        try boundary(file: file) <= time.timeIntervalSince1970
    }
    /// Drops opens before the latest start, resume or clear, and keeps later opens out of earlier rows.
    private func boundary(file: String) throws -> Double {
        let rows = try db.rows("SELECT value FROM settings WHERE key IN ('since','activity-cleared-at',?)", [.text("since-" + file)])
        return rows.map { Double($0.optionalText("value") ?? "") ?? 0 }.max() ?? 0
    }
    /// Joins repeat opens by one process into one row: an editor reads a file again seconds after opening it.
    static let repeatWindow: Double = 10
    public func record(_ record: AccessRecord) throws -> Recorded? {
        let source = record.origin
        guard !excluded(source), !(try globalPause()) else { return nil }
        let file = try record.honeypot.flatMap(active)
        guard record.honeypot == nil || file != nil else { return nil }
        let fileID = file?.id ?? "", path = file?.path ?? folder.path
        guard try eligibleTime(record.time, file: fileID) else { return nil }
        let expected: Category? = try trusted(source) ? .trusted : record.action == .open && systemReader(source) ? .background : nil
        // An expected process that macOS refused needs no event.
        if record.blocked && expected != nil { return nil }
        let category = expected ?? (file == nil ? .listing : record.blocked ? .blocked : Category(unexpected: record.action))
        let now = record.time.timeIntervalSince1970
        // A scanner that keeps listing the folder stays one row, so it can't push alerts out of Activity.
        let instance = file == nil ? source.name : try source.pidVersion.map { _ in try packed(source) } ?? UUID().uuidString
        let window = file == nil ? Double.infinity : Self.repeatWindow
        let joinsFrom = try max(now - window, boundary(file: fileID))
        return try db.transaction {
            let delivery = record.delivery.uuidString
            if !(try db.rows("SELECT 1 FROM deliveries WHERE id=?", [.text(delivery)])).isEmpty { return nil }
            try db.rows("INSERT INTO deliveries(id) VALUES(?)", [.text(delivery)])
            try db.exec("DELETE FROM deliveries WHERE serial <= (SELECT max(serial)-8192 FROM deliveries)")
            let previous = try db.rows(SQL.recentRepeat, [.text(fileID), .text(instance), .text(category.rawValue),
                .text(path), .number(joinsFrom), .number(now)]).first?.optionalText("id")
            let id = previous ?? UUID().uuidString
            if previous != nil { try db.rows("UPDATE events SET count=count+1,last=? WHERE id=?", [.number(now), .text(id)]) }
            else {
                try db.rows("INSERT INTO events(id,file,path,origin,instance,category,first,last) VALUES(?,?,?,?,?,?,?,?)",
                    [.text(id), .text(fileID), .text(path), .text(try packed(source)),
                     .text(instance), .text(category.rawValue), .number(now), .number(now)])
                try db.exec(SQL.prune)
            }
            let saved = try db.rows("SELECT \(SQL.eventColumns) FROM events WHERE id=?", [.text(id)])
            // A late event can be older than the 2,000 that pruning keeps.
            guard let row = saved.first else { return nil }
            return Recorded(activity: try activity(row), notify: previous == nil && category.alerts)
        }
    }
}
