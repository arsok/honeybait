import Foundation
import Darwin
import HoneybaitCore
import HoneybaitIPC
import CMonitor

/// Owns the C server. Every connection thread holds it, so the server outlives the last answer.
private final class Server: @unchecked Sendable {
    private var raw: OpaquePointer?
    private let observe: @Sendable (honeybait_access) -> Void
    init(owner: uid_t, group: gid_t, observe: @escaping @Sendable (honeybait_access) -> Void) {
        self.observe = observe
        raw = honeybait_server_create(owner, group, Unmanaged.passUnretained(self).toOpaque()) { context, access in
            guard let context, let access else { return }
            Unmanaged<Server>.fromOpaque(context).takeUnretainedValue().observe(access.pointee)
        }
    }
    deinit { honeybait_server_destroy(raw) }
    func show(_ decoys: [(number: UInt64, decoy: Decoy)]) -> Bool {
        let names = decoys.map { strdup($0.decoy.name) }, contents = decoys.map { $0.decoy.contents as NSData }
        defer { for name in names { free(name) } }
        let list = decoys.indices.map {
            honeybait_decoy(id: decoys[$0].number, name: names[$0], bytes: contents[$0].bytes, length: contents[$0].length,
                            modified: Int64(decoys[$0].decoy.modified.timeIntervalSince1970))
        }
        return withExtendedLifetime(contents) { honeybait_server_decoys(raw, list, list.count) == 0 }
    }
    func answer(_ connection: Int32) { honeybait_server_answer(raw, connection) }
}

/// Mounts the honeypots over the user's folder and learns from macOS which process uses each one.
final class DecoySource: @unchecked Sendable {
    /// All sessions share one folder and one socket, so they take turns.
    private static let turn = DispatchQueue(label: "com.qbutton.honeybait.folder")
    nonisolated(unsafe) private static var current: DecoySource?

    private let uid: uid_t, inbox: Inbox
    private let socketFolder: String, socketPath: String
    private let arrivals = DispatchQueue(label: "com.qbutton.honeybait.arrivals")
    private var listener: (any DispatchSourceRead)?
    private var watcher: BlockedAccessWatcher?
    /// The path of the claimed folder, which goes away with the mount.
    private var claimed: String?
    private let tracer = RemovalTracer()

    private let lock = NSLock()
    private var server: Server?
    private var decoys = [Decoy](), connections = Set<Int32>()
    /// The server takes numbers above 2 and macOS caches files by number, so a number is never used twice.
    private var numbers = [String: UInt64](), nextNumber: UInt64 = 3
    /// Finder's last open of each honeypot. It counts as a copy once Finder reads the contents.
    private var finderOpens = [UInt64: (open: UInt32, finder: Origin)]()

    init(uid: uid_t, mach: String, inbox: Inbox) {
        self.uid = uid; self.inbox = inbox
        socketFolder = "/private/var/run/" + mach
        socketPath = socketFolder + "/nfs"
    }

    /// Replaces the set of honeypots, also while the folder is mounted.
    func serve(_ next: [Decoy]) {
        let shown = lock.withLock {
            for decoy in next where numbers[decoy.id] == nil { numbers[decoy.id] = nextNumber; nextNumber += 1 }
            decoys = next
            return show()
        }
        if !shown { inbox.state(.unavailable, "honeybait couldn't update the honeypots.") }
    }
    private func show() -> Bool {
        guard let server else { return true }
        return server.show(decoys.compactMap { decoy in numbers[decoy.id].map { (number: $0, decoy: decoy) } })
    }
    func start() {
        Self.turn.async { [self] in
            Self.current?.detach()
            Self.current = self
            do {
                try attach()
                inbox.state(.monitoring, "The honeypots are in place.")
            } catch { fail(error.localizedDescription) }
        }
    }
    func stop() {
        Self.turn.async { [self] in
            guard Self.current === self else { return }
            detach()
            Self.current = nil
        }
    }
    /// Runs before the service exits: a folder without its server makes every process that opens it wait.
    static func stopAll() {
        turn.sync { current?.detach(); current = nil }
    }
    private func fail(_ reason: String) {
        detach()
        Self.current = nil
        inbox.state(.unavailable, reason)
    }

    private func attach() throws {
        guard let account = getpwuid(uid)?.pointee, let home = account.pw_dir else { throw Issue("macOS has no home folder for this user.") }
        // A service that crashed leaves its folder behind.
        let left = honeybait_folder_unmount(socketPath)
        guard left == 0 else { throw Issue("honeybait couldn't unmount its folder: \(String(cString: strerror(left))).") }
        let name = try Self.freeFolder(in: home, owner: uid, group: account.pw_gid)
        let path = String(cString: home) + "/" + name
        claimed = path
        // The system log has the path with its real case, without links.
        guard let resolved = realpath(path, nil) else {
            throw Issue("honeybait can't use ~/\(name): \(String(cString: strerror(errno))).")
        }
        defer { free(resolved) }
        let folder = String(cString: resolved)

        let server = Server(owner: uid, group: account.pw_gid) { [weak self] in self?.received($0, folder: folder) }
        guard lock.withLock({ self.server = server; return show() }) else { throw Issue("honeybait couldn't prepare the honeypots.") }
        try listen(server)
        watcher = BlockedAccessWatcher(folder: folder, line: { [weak self] in self?.refused($0, folder: folder) },
                                       gap: { [inbox] in inbox.loss() })
        do { try mount(on: folder) }
        catch { throw Issue("macOS couldn't mount ~/\(name): \(error.localizedDescription)") }
        guard honeybait_folder_mounted(socketPath) != 0 else { throw Issue("macOS didn't show the honeypots in ~/\(name).") }
        inbox.mounted(name)
    }
    private static func freeFolder(in home: UnsafePointer<CChar>, owner: uid_t, group: gid_t) throws -> String {
        var reason: Int32 = 0
        for name in Catalog.folderNames {
            reason = honeybait_folder_claim(home, name, owner, group)
            if reason == 0 { return name }
        }
        throw Issue("honeybait found no free folder for the honeypots: \(String(cString: strerror(reason))).")
    }
    private func listen(_ server: Server) throws {
        var descriptor: Int32 = -1
        let result = honeybait_folder_listen(socketFolder, socketPath, &descriptor)
        guard result == 0 else { throw Issue("honeybait couldn't open its socket: \(String(cString: strerror(result))).") }
        let listening = descriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: listening, queue: arrivals)
        source.setEventHandler { [weak self] in self?.accept(listening, server) }
        source.setCancelHandler { close(listening) }
        listener = source
        source.resume()
    }
    private func accept(_ listening: Int32, _ server: Server) {
        let connection = Darwin.accept(listening, nil, nil)
        guard connection >= 0 else { return }
        _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
        lock.withLock { _ = connections.insert(connection) }
        Thread.detachNewThread { [self] in
            server.answer(connection)
            lock.withLock { connections.remove(connection); _ = close(connection) }
            // Another root process can unmount the folder, and only the closed connection shows it.
            Self.turn.asyncAfter(deadline: .now() + 1) { [self] in
                guard Self.current === self, honeybait_folder_mounted(socketPath) == 0 else { return }
                fail("Something unmounted the honeypot folder.")
            }
        }
    }
    private func mount(on folder: String) throws {
        var previous: Int32 = 0
        var result = honeybait_folder_send_pid(1, &previous)
        if result == ENOENT {
            // macOS adds the setting together with its NFS client.
            try Child.run(["/usr/bin/kmutil", "load", "-b", "com.apple.filesystems.nfs"])
            result = honeybait_folder_send_pid(1, &previous)
        }
        guard result == 0 else { throw Issue("This version of macOS doesn't report which process opens a honeypot.") }
        defer { _ = honeybait_folder_send_pid(previous, nil) }
        let options = ["vers=4.0", "proto=ticotsord", "port=" + socketPath, "sec=sys", "nocallback", "nolocallocks",
                       "nonegnamecache", "actimeo=1", "soft", "intr", "timeo=50", "retrans=2", "deadtimeout=10", "retrycnt=0",
                       "nosuid", "nodev", "noexec", "nobrowse", "nofollow"]
        try Child.run(["/sbin/mount_nfs", "-o", options.joined(separator: ","), "<\(socketPath)>:/", folder])
    }
    private func detach() {
        var result = honeybait_folder_unmount(socketPath)
        if result == 0, let claimed { result = honeybait_folder_remove(claimed) }
        if result != 0 { monitorLog.error("Could not remove the honeypot folder: \(String(cString: strerror(result)), privacy: .public)") }
        claimed = nil
        watcher?.stop(); watcher = nil
        // On its own queue, so no connection arrives after this.
        arrivals.sync { listener?.cancel() }
        listener = nil
        lock.withLock {
            server = nil
            for connection in connections { shutdown(connection, SHUT_RDWR) }
        }
    }

    private func received(_ access: honeybait_access, folder: String) {
        let time = Date.now
        guard let decoy = lock.withLock({ decoys.first { numbers[$0.id] == access.decoy } }) else { return }
        let push: @Sendable (AccessRecord.Action, Origin) -> Void = { [inbox] action, origin in
            inbox.push(AccessRecord(honeypot: decoy.id, origin: origin, action: action, time: time))
        }
        switch access.action {
        case HONEYBAIT_OPEN:
            let origin = Origin(running: access.pid)
            if origin.isFinder { lock.withLock { finderOpens[access.decoy] = (open: access.open, finder: origin) } }
            push(.open, origin)
        case HONEYBAIT_READ:
            let finder: Origin? = lock.withLock {
                guard finderOpens[access.decoy]?.open == access.open else { return nil }
                return finderOpens.removeValue(forKey: access.decoy)?.finder
            }
            if let finder { push(.copy, finder) }
        case HONEYBAIT_CHANGE: push(.change, Origin(running: access.pid))
        case HONEYBAIT_RENAME: tracer.find(folder + "/" + decoy.name) { push(.rename, $0) }
        case HONEYBAIT_DELETE: tracer.find(folder + "/" + decoy.name) { push(.delete, $0) }
        default: break
        }
    }
    private func refused(_ line: Data, folder: String) {
        let decoys = lock.withLock { self.decoys }
        guard let access = BlockedAccess.parse(line, folder: folder, files: decoys.map(\.name)) else { return }
        let id = decoys.first { $0.name == access.file }?.id
        let origin = access.process.map { Origin(logged: $0) } ?? .unknown
        inbox.push(AccessRecord(honeypot: id, origin: origin, blocked: true, time: .now))
    }
}
