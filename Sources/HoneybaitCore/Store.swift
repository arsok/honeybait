import Foundation
import CFileSafety
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public actor Store {
    private let root: URL
    public nonisolated let seedDirectory: URL
    private let db: Database
    private let lock: Int32
    private var systemIdentities: Set<SystemIdentity>
    private let refreshSystemIdentities: (@Sendable () -> Set<SystemIdentity>)?
    private var lastSystemRefresh: Date?
    /// Confirms that Apple signed the build that ran, for its team and signing ID.
    private let verifySigner: (@Sendable (Origin) -> Bool)?
    private var confirmedSigners = Set<String>()
    private var tampered: [Activity] = []

    public init(root: URL, systemIdentities: Set<SystemIdentity> = [], seedDirectory: URL,
                refreshSystemIdentities: (@Sendable () -> Set<SystemIdentity>)? = nil,
                verifySigner: (@Sendable (Origin) -> Bool)? = nil) throws {
        self.systemIdentities = systemIdentities
        self.refreshSystemIdentities = refreshSystemIdentities
        self.verifySigner = verifySigner
        let fm = FileManager.default
        try fm.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        self.root = root
        self.seedDirectory = seedDirectory
        for folder in [root] {
            let status = honeybait_private_directory(folder.path)
            guard status == 0 else { throw Issue("Cannot secure \(folder.path): \(String(cString: strerror(status))).") }
        }
        let fd = honeybait_lock(root.appendingPathComponent("store.lock").path)
        guard fd >= 0 else { throw Issue("honeybait couldn’t open its data. Another copy may be running: \(String(cString: strerror(errno))).") }
        do {
            db = try Database(root.appendingPathComponent("honeybait.sqlite").path)
            try db.exec(SQL.schema)
            try db.checkVersion()
            lock = fd
        } catch { close(fd); throw error }
    }
    deinit { close(lock) }

    public func bootstrap(seed: Bool = true) throws -> [String] {
        var issues: [String] = []
        for row in try db.rows("SELECT \(SQL.fileColumns) FROM files") {
            do {
                let id = try row.text("id")
                if let destination = try renameDestination(id) {
                    _ = try finishRename(row, destination: destination)
                    continue
                }
                switch row.optionalText("phase") {
                case "creating": _ = try finishCreation(row)
                case "deleting": try finishDeletion(row)
                default:
                    let key = try decoded(FileKey.self, row.optionalText("identity"))
                    let url = URL(fileURLWithPath: try row.text("path"))
                    let stage = url.deletingLastPathComponent().appendingPathComponent(".honeybait-" + id)
                    if FileManager.default.fileExists(atPath: stage.path) {
                        let code = honeybait_finish(url.deletingLastPathComponent().path, id, key.raw)
                        if code != 0 { throw fileError(code, stage.path) }
                    }
                }
            } catch { issues.append("\(row.optionalText("path") ?? "File"): \(error.localizedDescription)") }
        }
        if seed { issues += try seedDefaults() }
        return issues
    }
    /// Probes with the app's own lock file, so the test open touches no decoy or user file.
    public func monitorProbe() throws -> (url: URL, key: FileKey) {
        let url = root.appendingPathComponent("store.lock")
        var identity = honeybait_identity()
        let code = honeybait_identity_at(root.path, url.lastPathComponent, &identity)
        guard code == 0, identity.owner == geteuid() else { throw Issue("Cannot identify the monitoring probe.") }
        return (url, FileKey(identity))
    }
    public func prepareSeedDirectory() throws {
        let status = honeybait_seed_directory(seedDirectory.path)
        guard status == 0 else { throw fileError(status, seedDirectory.path) }
    }
    /// Places every default that is neither tracked nor deleted from the app.
    public func seedDefaults(recordTamper: Bool = false) throws -> [String] {
        var issues = try repairHoneypots(recordTamper: recordTamper)
        var folderReady = false
        for name in Catalog.names {
            if try !isTracked(name) && !deletedFromApp(name) {
                do {
                    if !folderReady {
                        do { try prepareSeedDirectory() }
                        catch { issues.append(error.localizedDescription); return issues }
                        folderReady = true
                    }
                    try place(name)
                } catch { issues.append("\(name): \(error.localizedDescription)") }
            }
        }
        return issues
    }
    /// Leaves anything else at the default name untouched and uses the first free alternative name.
    private func place(_ name: String) throws {
        let canonical = seedDirectory.appendingPathComponent(name)
        var probe = honeybait_identity()
        let status = honeybait_identity_at(seedDirectory.path, name, &probe)
        switch status {
        case ENOENT:
            guard try db.rows("SELECT 1 FROM files WHERE path=?", [.text(canonical.path)]).isEmpty else { return }
            _ = try reserve(template: name, url: canonical, seed: name)
        case 0:
            if try takeOver(name) { return }
            try placeAlternative(name)
        case ELOOP, EINVAL:
            try placeAlternative(name)
        default:
            throw fileError(status, canonical.path)
        }
    }
    /// The largest decoy honeybait writes is well below this.
    private static let decoyReadLimit = 256 * 1024
    /// Adopts a stray decoy only when it is provably honeybait's, and never changes its contents.
    private func takeOver(_ name: String) throws -> Bool {
        let limit = Store.decoyReadLimit
        var buffer = [UInt8](repeating: 0, count: limit)
        var length = 0, mode: UInt32 = 0, links: UInt32 = 0, raw = honeybait_identity()
        let status = buffer.withUnsafeMutableBytes {
            honeybait_read_regular(seedDirectory.path, name, $0.baseAddress, limit, &length, &mode, &links, &raw)
        }
        guard status == 0, raw.owner == geteuid(), links == 1, mode == 0o600,
              let provenance = Catalog.provenance(of: Data(buffer[..<length]), for: name) else { return false }
        if provenance == .generic, try !createdBefore(name) { return false }
        // A file honeybait already tracks elsewhere (moved by hand) is not a stray decoy.
        for row in try db.rows("SELECT identity FROM files WHERE identity IS NOT NULL") {
            if honeybait_same(try decoded(FileKey.self, row.optionalText("identity")).raw, raw) != 0 { return false }
        }
        var current = honeybait_identity()
        guard honeybait_identity_at(seedDirectory.path, name, &current) == 0, honeybait_same(current, raw) != 0 else { return false }
        try checkCapacity()
        let id = UUID().uuidString
        let path = seedDirectory.appendingPathComponent(name).path
        try db.transaction {
            try db.rows("INSERT INTO files(id,path,template,phase,identity,seed) VALUES(?,?,?,'ready',?,?)",
                        [.text(id), .text(path), .text(name), .text(try packed(FileKey(raw))), .text(name)])
            try db.rows("INSERT OR IGNORE INTO seeds VALUES(?)", [.text(name)])
            try setting("since-" + id, String(Date.now.timeIntervalSince1970))
        }
        return true
    }
    /// Checks the seeds history. It keeps every entry, so takeOver recognises a decoy after its record is gone.
    private func createdBefore(_ name: String) throws -> Bool {
        !(try db.rows("SELECT 1 FROM seeds WHERE name=?", [.text(name)])).isEmpty
    }
    private func freeAlternative(_ name: String) throws -> String? {
        for candidate in Catalog.alternatives(for: name) {
            var probe = honeybait_identity()
            guard honeybait_identity_at(seedDirectory.path, candidate, &probe) == ENOENT else { continue }
            let path = seedDirectory.appendingPathComponent(candidate).path
            if try db.rows("SELECT 1 FROM files WHERE path=?", [.text(path)]).isEmpty { return candidate }
        }
        return nil
    }
    private func placeAlternative(_ name: String) throws {
        guard let candidate = try freeAlternative(name) else {
            throw Issue("Other files already use this name and every alternative, so honeybait left them alone.")
        }
        _ = try reserve(template: name, url: seedDirectory.appendingPathComponent(candidate), seed: name)
    }
    /// Repairs tracked decoys only, so a default deleted from the app stays deleted.
    public func repairHoneypots(recordTamper: Bool = false) throws -> [String] {
        var issues: [String] = []
        let watching = try recordTamper && !globalPause()
        for row in try db.rows("SELECT \(SQL.fileColumns) FROM files WHERE phase IN ('ready','creating') ORDER BY rowid") {
            let id = try row.text("id")
            do {
                if try renameDestination(id) != nil { continue }
                if row.optionalText("phase") == "creating" {
                    _ = try finishCreation(row)
                    continue
                }
                let file = try pot(row)
                let url = URL(fileURLWithPath: file.path)
                let folder = url.deletingLastPathComponent()
                guard file.state == .missing else { continue }
                if watching && !file.paused { try noteTamper(file, .removed) }
                if folder.standardizedFileURL.path == seedDirectory.standardizedFileURL.path { try prepareSeedDirectory() }
                var probe = honeybait_identity()
                guard honeybait_identity_at(folder.path, url.lastPathComponent, &probe) == ENOENT else { continue }
                // Same ID and history, new file: go through the creation journal, which survives a crash, and never overwrite.
                try db.transaction {
                    try db.rows("UPDATE files SET path=?,phase='creating' WHERE id=?", [.text(url.path), .text(id)])
                    try setting("since-" + id, String(Date.now.timeIntervalSince1970))
                }
                _ = try finishCreation(fileRow(id))
                try db.rows("DELETE FROM settings WHERE key=?", [.text("tamper-" + id)])
            } catch { issues.append("\(row.optionalText("path") ?? "File"): \(error.localizedDescription)") }
        }
        return issues
    }
    /// Releases the record of a honeypot whose path holds another object, and never touches that object.
    /// seedDefaults places a released default again once its name is free.
    @discardableResult
    public func releaseReplaced(recordTamper: Bool = false) throws -> Int {
        var released = 0
        let watching = try recordTamper && !globalPause()
        for row in try db.rows("SELECT \(SQL.fileColumns) FROM files WHERE phase='ready' ORDER BY rowid") {
            let id = try row.text("id")
            guard try renameDestination(id) == nil else { continue }
            let file = try pot(row)
            guard file.state == .replaced else { continue }
            let stage = URL(fileURLWithPath: file.path).deletingLastPathComponent().appendingPathComponent(".honeybait-" + id)
            var held = honeybait_identity()
            guard honeybait_identity_at(stage.deletingLastPathComponent().path, stage.lastPathComponent, &held) == ENOENT else { continue }
            if watching && !file.paused { try noteTamper(file, .replaced) }
            try forget(id)
            released += 1
        }
        return released
    }
    /// Records one row per absence: the marker stays until the honeypot is back or its record goes.
    private func noteTamper(_ file: Pot, _ category: Category, now: Date = .now) throws {
        let marker = "tamper-" + file.id
        guard (try db.rows("SELECT 1 FROM settings WHERE key=?", [.text(marker)])).isEmpty else { return }
        let id = UUID().uuidString, time = now.timeIntervalSince1970
        try db.transaction {
            try db.rows("INSERT INTO events(id,file,path,actual,origin,instance,category,first,last) VALUES(?,?,?,?,?,?,?,?,?)",
                [.text(id), .text(file.id), .text(file.path), .text(file.path), .text(try packed(Origin.unknown)),
                 .text(id), .text(category.rawValue), .number(time), .number(time)])
            try setting(marker, String(time))
            try db.exec(SQL.prune)
        }
        if let row = try db.rows("SELECT \(SQL.eventColumns) FROM events WHERE id=?", [.text(id)]).first {
            tampered.append(try activity(row))
        }
    }
    public func takeTamper() -> [Activity] {
        defer { tampered = [] }
        return tampered
    }
    private func isTracked(_ name: String) throws -> Bool {
        let path = seedDirectory.appendingPathComponent(name).path
        return !(try db.rows("SELECT 1 FROM files WHERE seed=? OR path=?", [.text(name), .text(path)])).isEmpty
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
    public func recreateDefaults() throws -> [String] {
        var issues = try repairHoneypots()
        let deleted = try deletedDefaults()
        if deleted.isEmpty { return issues }
        try prepareSeedDirectory()
        for name in deleted {
            do {
                try place(name)
                try db.rows("DELETE FROM settings WHERE key=?", [.text("deleted-default-" + name)])
            } catch { issues.append("\(name): \(error.localizedDescription)") }
        }
        return issues
    }
    public func add(template: String, url: URL) throws -> Pot {
        guard Catalog.names.contains(template), url.isFileURL, !url.lastPathComponent.isEmpty,
              !url.path.contains("\0"), ![".", ".."].contains(url.lastPathComponent) else { throw Issue("Select a template and a valid file location.") }
        if url.deletingLastPathComponent().standardizedFileURL.path == seedDirectory.standardizedFileURL.path {
            try prepareSeedDirectory()
        }
        return try reserve(template: template, url: url, seed: nil)
    }
    private func reserve(template: String, url: URL, seed: String?) throws -> Pot {
        // Resolve the selected parent once. Never resolve the final path component.
        let dir = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let path = dir.appendingPathComponent(url.lastPathComponent).path
        var probe = honeybait_identity()
        let status = honeybait_identity_at(dir.path, url.lastPathComponent, &probe)
        guard status == ENOENT else {
            throw fileError([0, ELOOP, EINVAL].contains(status) ? EEXIST : status, path)
        }
        try checkCapacity()
        let id = UUID().uuidString
        try db.rows("INSERT INTO files(id,path,template,phase,seed) VALUES(?,?,?,'creating',?)",
                    [.text(id), .text(path), .text(template), seed.map(Value.text) ?? .null])
        return try finishCreation(try fileRow(id))
    }
    private func finishCreation(_ row: Row) throws -> Pot {
        let id = try row.text("id"), url = URL(fileURLWithPath: try row.text("path")), dir = url.deletingLastPathComponent().path
        let bytes = try Catalog.content(try row.text("template"), token: id)
        var raw = honeybait_identity()
        let status = bytes.withUnsafeBytes { honeybait_publish(dir, url.lastPathComponent, id, $0.baseAddress, $0.count, &raw) }
        if status != 0 {
            if status == EEXIST && raw.inode != 0 {
                let cleanup = honeybait_finish(dir, id, raw)
                guard cleanup == 0 else { throw fileError(cleanup, dir + "/.honeybait-" + id) }
                try abandonCreation(row)
            } else if [ENOENT, EACCES, EPERM, EROFS, ENOTDIR].contains(status), raw.inode == 0,
                      !FileManager.default.fileExists(atPath: dir + "/.honeybait-" + id) {
                try abandonCreation(row)
            }
            throw fileError(status, url.path)
        }
        try db.transaction {
            try db.rows("UPDATE files SET phase='ready',identity=? WHERE id=?", [.text(try packed(FileKey(raw))), .text(id)])
            if let seed = row.optionalText("seed") { try db.rows("INSERT OR IGNORE INTO seeds VALUES(?)", [.text(seed)]) }
        }
        let cleanup = honeybait_finish(dir, id, raw)
        guard cleanup == 0 else { throw fileError(cleanup, dir + "/.honeybait-" + id) }
        return try pot(fileRow(id))
    }
    private func abandonCreation(_ row: Row) throws {
        let id = try row.text("id")
        if row.optionalText("identity") != nil {
            try db.rows("UPDATE files SET phase='ready' WHERE id=?", [.text(id)])
        } else {
            try db.rows("DELETE FROM files WHERE id=? AND phase='creating'", [.text(id)])
        }
    }
    public static let activeLimit = 50
    private func checkCapacity() throws {
        let on = try db.rows("SELECT \(SQL.fileColumns) FROM files WHERE phase='ready' AND paused=0").map(pot)
        if on.filter({ $0.state == .watching }).count >= Self.activeLimit {
            throw Issue("You can monitor up to \(Self.activeLimit) honeypots at once. Turn one off to add another.")
        }
    }
    private func fileRow(_ id: String) throws -> Row {
        guard let r = try db.rows("SELECT \(SQL.fileColumns) FROM files WHERE id=?", [.text(id)]).first else { throw Issue("This honeypot no longer exists.") }
        return r
    }
    private func pot(_ r: Row) throws -> Pot {
        let url = URL(fileURLWithPath: try r.text("path")), key = try decoded(FileKey.self, r.optionalText("identity"))
        var raw = honeybait_identity()
        let code = honeybait_identity_at(url.deletingLastPathComponent().path, url.lastPathComponent, &raw)
        let paused = try r.integer("paused") == 1
        let state: FileState
        switch code {
        case 0: state = honeybait_same(raw, key.raw) == 0 ? .replaced : (paused ? .paused : .watching)
        case ENOENT, ENOTDIR: state = .missing
        case ELOOP, EINVAL: state = .replaced
        default: state = .unavailable
        }
        return Pot(id: try r.text("id"), path: url.path, key: key, paused: paused, state: state)
    }
    public func files() throws -> [Pot] { try db.rows("SELECT \(SQL.fileColumns) FROM files WHERE phase='ready' ORDER BY rowid").map(pot) }
    public func snapshot() throws -> Snapshot {
        var result = Snapshot()
        result.pots = try files(); result.paused = try globalPause()
        result.recreatable = try recreatableCount()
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
    public func setWatching(_ id: String, active: Bool, now: Date = .now) throws {
        let file = try pot(fileRow(id))
        if active && file.paused { try checkCapacity() }
        if active && ![.watching, .paused].contains(file.state) { throw Issue("Put the original file back before you turn this honeypot on.") }
        try db.transaction {
            try db.rows("UPDATE files SET paused=? WHERE id=?", [.int(active ? 0 : 1), .text(id)])
            try setting("since-" + id, String(now.timeIntervalSince1970))
        }
    }
    private func renameDestination(_ id: String) throws -> String? {
        try db.rows("SELECT value FROM settings WHERE key=?", [.text("rename-" + id)]).first?.optionalText("value")
    }
    public func rename(_ id: String, to name: String) throws {
        guard !name.isEmpty, !name.contains("/"), !name.contains("\0"),
              ![".", ".."].contains(name), !name.hasPrefix(".honeybait-") else {
            throw Issue("Choose a valid filename.")
        }
        let row = try fileRow(id), file = try pot(row)
        guard row.optionalText("phase") == "ready", try renameDestination(id) == nil,
              [.watching, .paused].contains(file.state) else {
            throw Issue("honeybait can rename a honeypot only while its file is in place.")
        }
        if name == file.name { return }
        let folder = URL(fileURLWithPath: file.path).deletingLastPathComponent()
        let destination = folder.appendingPathComponent(name).path
        var probe = honeybait_identity()
        guard honeybait_identity_at(folder.path, name, &probe) == ENOENT,
              try db.rows("SELECT 1 FROM files WHERE path=?", [.text(destination)]).isEmpty else {
            throw Issue("That name is taken or not allowed. Choose a different name.")
        }
        try setting("rename-" + id, name)
        _ = try finishRename(row, destination: name)
    }
    private func finishRename(_ row: Row, destination: String) throws -> Pot {
        let id = try row.text("id"), url = URL(fileURLWithPath: try row.text("path")), folder = url.deletingLastPathComponent()
        let expected = try decoded(FileKey.self, row.optionalText("identity"))
        let target = folder.appendingPathComponent(destination)
        let status = honeybait_move(folder.path, url.lastPathComponent, target.deletingLastPathComponent().path,
                                    target.lastPathComponent, id, expected.raw)
        if status != 0 {
            var original = honeybait_identity()
            let stage = folder.appendingPathComponent(".honeybait-" + id)
            // Clear the journal only if the original is intact and the stage holds nothing.
            if honeybait_identity_at(folder.path, url.lastPathComponent, &original) == 0,
               honeybait_same(original, expected.raw) != 0,
               !FileManager.default.fileExists(atPath: stage.path) {
                try db.rows("DELETE FROM settings WHERE key=?", [.text("rename-" + id)])
            }
            throw fileError(status, target.path)
        }
        try db.transaction {
            try db.rows("UPDATE files SET path=? WHERE id=?", [.text(target.path), .text(id)])
            try db.rows("DELETE FROM settings WHERE key=?", [.text("rename-" + id)])
        }
        return try pot(fileRow(id))
    }
    public func deleteHoneypot(_ id: String) throws {
        let file = try pot(fileRow(id))
        guard try renameDestination(id) == nil else {
            throw Issue("honeybait didn’t finish renaming this honeypot. Quit and reopen honeybait, then try again.")
        }
        if [.missing, .replaced].contains(file.state) {
            try discard(id, entryOnly: true)
            return
        }
        guard [.watching, .paused].contains(file.state) else {
            throw Issue("The honeypot’s file isn’t where honeybait put it, so honeybait left it alone.")
        }
        if !file.paused { try setWatching(id, active: false) }
        try discard(id, entryOnly: false)
    }
    private func defaultName(_ row: Row, _ file: Pot) -> String? {
        if let seed = row.optionalText("seed"), Catalog.names.contains(seed) { return seed }
        let folder = URL(fileURLWithPath: file.path).deletingLastPathComponent().standardizedFileURL.path
        return folder == seedDirectory.standardizedFileURL.path && Catalog.names.contains(file.name) ? file.name : nil
    }
    /// Relies on deleteHoneypot's checks: no pending rename and a fitting file state.
    private func discard(_ id: String, entryOnly: Bool) throws {
        let row = try fileRow(id), file = try pot(row)
        let deletedDefault = defaultName(row, file)
        if entryOnly {
            try forget(id)
            if let deletedDefault { try setting("deleted-default-" + deletedDefault, "1") }
        } else {
            // The mark goes in with the deletion journal, so crash recovery keeps the default deleted.
            try db.transaction {
                try db.rows("UPDATE files SET phase='deleting' WHERE id=?", [.text(id)])
                if let deletedDefault { try setting("deleted-default-" + deletedDefault, "1") }
            }
            try finishDeletion(row)
        }
    }
    /// Keeps the seeds history for takeOver.
    private func forget(_ id: String) throws {
        try db.transaction {
            try db.rows("DELETE FROM files WHERE id=?", [.text(id)])
            try db.rows("DELETE FROM settings WHERE key=?", [.text("since-" + id)])
            try db.rows("DELETE FROM settings WHERE key=?", [.text("tamper-" + id)])
        }
    }
    private func finishDeletion(_ row: Row) throws {
        let id = try row.text("id"), url = URL(fileURLWithPath: try row.text("path")), dir = url.deletingLastPathComponent().path
        let expected = try decoded(FileKey.self, row.optionalText("identity"))
        let status = honeybait_remove(dir, url.lastPathComponent, id, expected.raw)
        if [ESTALE, ELOOP, EINVAL].contains(status) {
            try db.rows("UPDATE files SET phase='ready',paused=1 WHERE id=?", [.text(id)])
            throw Issue("The file changed, so honeybait didn’t delete it. If honeybait couldn’t put it back, look in \(dir)/.honeybait-\(id)/held.")
        }
        guard status == 0 || status == ENOENT else { throw fileError(status, url.path) }
        try forget(id)
    }
    private func fileError(_ code: Int32, _ path: String) -> Issue {
        Issue("\(path): \(String(cString: strerror(code))). Choose another name, or put the honeypot in the secrets folder.")
    }

    private func activity(_ row: Row) throws -> Activity {
        guard let category = Category(rawValue: try row.text("category")) else { throw Database.damaged }
        return Activity(id: try row.text("id"), fileID: try row.text("file"), path: try row.text("path"), openedPath: try row.text("actual"),
                        origin: try decoded(Origin.self, row.optionalText("origin")),
                        first: Date(timeIntervalSince1970: try row.real("first")),
                        time: Date(timeIntervalSince1970: try row.real("last")),
                        count: Int(try row.integer("count")), category: category)
    }
    public func trust(event id: String) throws {
        guard let row = try db.rows("SELECT \(SQL.eventColumns) FROM events WHERE id=?", [.text(id)]).first else { throw Issue("This event is no longer in Activity.") }
        let source = try activity(row).origin
        guard let key = source.ruleKey else { throw Issue("macOS didn’t report this process’s path, so honeybait can’t trust it.") }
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
        // A tamper event comes from a monitored honeypot whose record may be gone.
        if event.category.isTamper { return true }
        guard !(try trusted(event.origin)), !systemReader(event.origin),
              let row = try db.rows("SELECT \(SQL.fileColumns) FROM files WHERE id=? AND phase='ready'", [.text(event.fileID)]).first else { return false }
        return try pot(row).state == .watching && eligibleTime(event.time, file: event.fileID)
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
        Store.hiddenReaders.contains(URL(fileURLWithPath: origin.executable).lastPathComponent) && systemReader(origin)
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
    public func record(_ record: OpenRecord) throws -> Recorded? {
        guard !excluded(record.origin), honeybait_reads(record.flags) != 0, !(try globalPause()) else { return nil }
        // Compare identities by value: saved JSON text can differ for the same file.
        let monitored = try db.rows("SELECT \(SQL.fileColumns) FROM files WHERE identity IS NOT NULL AND phase='ready' AND paused=0")
        guard let row = try monitored.first(where: { try decoded(FileKey.self, $0.optionalText("identity")) == record.key })
        else { return nil }
        let file = try pot(row)
        guard file.state == .watching, try eligibleTime(record.time, file: file.id) else { return nil }
        let source = record.origin, now = record.time.timeIntervalSince1970
        let category: Category = try trusted(source) ? .trusted : (systemReader(source) ? .background : .unexpected)
        let instance = try source.pidVersion.map { _ in try packed(source) } ?? UUID().uuidString
        let joinsFrom = try max(now - Self.repeatWindow, boundary(file: file.id))
        return try db.transaction {
            let delivery = record.delivery.uuidString
            if !(try db.rows("SELECT 1 FROM deliveries WHERE id=?", [.text(delivery)])).isEmpty { return nil }
            try db.rows("INSERT INTO deliveries(id) VALUES(?)", [.text(delivery)])
            try db.exec("DELETE FROM deliveries WHERE serial <= (SELECT max(serial)-8192 FROM deliveries)")
            let previous = try db.rows(SQL.recentRepeat, [.text(file.id), .text(instance), .text(category.rawValue),
                .text(record.openedPath), .number(joinsFrom), .number(now)]).first?.optionalText("id")
            let id = previous ?? UUID().uuidString
            if previous != nil { try db.rows("UPDATE events SET count=count+1,last=? WHERE id=?", [.number(now), .text(id)]) }
            else {
                try db.rows("INSERT INTO events(id,file,path,actual,origin,instance,category,first,last) VALUES(?,?,?,?,?,?,?,?,?)",
                    [.text(id), .text(file.id), .text(file.path), .text(record.openedPath), .text(try packed(source)),
                     .text(instance), .text(category.rawValue), .number(now), .number(now)])
                try db.exec(SQL.prune)
            }
            let saved = try db.rows("SELECT \(SQL.eventColumns) FROM events WHERE id=?", [.text(id)])
            guard let row = saved.first else { return nil } // very old delivery beyond retention
            return Recorded(activity: try activity(row), notify: previous == nil && category.alerts)
        }
    }
}
