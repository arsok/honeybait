import Foundation
import Darwin
import OSLog
import HoneybaitCore
import HoneybaitIPC
import CNativeES

// Producer callbacks touch only this bounded mailbox.
final class Inbox: @unchecked Sendable {
    let lock = NSLock()
    private let log = Logger(subsystem: "com.qbutton.honeybait", category: "Provider")
    private var keys = Set<FileKey>(), queue = [OpenRecord]()
    private var outstanding: (id: UUID, records: [OpenRecord])?
    private var probe: ReadProbe?
    private var lost: UInt64 = 0
    private var phase = Phase.connecting, grant = Grant.unknown, note = "Waiting for the first open event."
    func watch(_ new: Set<FileKey>, probe next: ReadProbe?) {
        lock.withLock {
            keys = new; queue.removeAll { !new.contains($0.key) }
            probe = next
            if next != nil && (phase.live || phase == .connecting) {
                phase = .connecting; note = "Verifying the active watch set."
            }
        }
    }
    func targets() -> Set<FileKey> {
        lock.withLock { if let probe { return keys.union([probe.key]) }; return keys }
    }
    func state(_ value: Phase, _ fda: Grant, _ message: String) {
        lock.withLock {
            if phase != value || grant != fda || note != message {
                log.notice("Provider phase: \(value.rawValue, privacy: .public); access: \(fda.rawValue, privacy: .public); reason: \(message, privacy: .public)")
            }
            phase = value; grant = fda; note = message
        }
    }
    func loss(_ count: UInt64) { lock.withLock { lost &+= count } }
    func push(_ record: OpenRecord) {
        lock.withLock {
            if let probe, record.key == probe.key {
                if phase == .connecting && probe.matches(record) {
                    phase = .monitoring; grant = .granted; note = "Watch set verified by a read-open probe."
                    log.notice("Client read-open probe confirmed; watch set ready.")
                }
                return // A probe never becomes activity or a notification.
            }
            guard keys.contains(record.key) else { return }
            guard queue.count < 256 else { lost &+= 1; return }
            queue.append(record)
        }
    }
    func drain(build: String, revision: UUID, externalLost: UInt64, ack: UUID?) -> Reply {
        lock.withLock {
            if let ack, outstanding?.id == ack { outstanding = nil }
            if outstanding == nil && !queue.isEmpty {
                let n = min(queue.count, 24)
                outstanding = (UUID(), Array(queue.prefix(n)))
                queue.removeFirst(n)
            }
            let missing = lost &+ externalLost
            let reduced = phase == .monitoring && missing > 0
            return Reply(build: build, revision: revision, phase: reduced ? .reduced : phase, fda: grant,
                         note: reduced ? "The event stream reported gaps. Some opens may be missing." : note,
                         lost: missing, events: outstanding?.records ?? [], batch: outstanding?.id)
        }
    }
}
final class NativeSource {
    private let inbox: Inbox
    private var handle: OpaquePointer?
    private func targets(_ input: Set<FileKey>) -> [honeybait_target] {
        input.map { honeybait_target(ino: $0.inode, seconds: $0.seconds, nanos: $0.nanos) }
    }
    init(uid: UInt32, keys: Set<FileKey>, inbox: Inbox) {
        self.inbox = inbox
        let ids = targets(keys)
        let result = honeybait_es_start(uid, ids, ids.count, Unmanaged.passUnretained(inbox).toOpaque(), { raw, opened in
            guard let raw, let r = opened?.pointee else { return }
            let sink = Unmanaged<Inbox>.fromOpaque(raw).takeUnretainedValue()
            let key = FileKey(inode: r.target.ino, seconds: r.target.seconds, nanos: r.target.nanos, owner: r.owner)
            let hash = UnsafeBufferPointer(start: r.hash, count: 20).map { String(format: "%02x", $0) }.joined()
            let o = Origin(executable: String(cString: r.exe), pid: r.pid, pidVersion: r.pidversion,
                           signingID: String(cString: r.signing), teamID: String(cString: r.team), cdhash: hash, platform: r.platform != 0, flags: r.csflags)
            sink.push(OpenRecord(key: key, openedPath: String(cString: r.path), origin: o, flags: r.fflag, time: Date(timeIntervalSince1970: r.time)))
        }, &handle)
        switch result {
        case 0: inbox.state(.monitoring, .granted, "Endpoint Security confirmed the read-open subscription.")
        case 1: inbox.state(.unavailable, .unknown, "Apple's Endpoint Security client entitlement is missing from the helper signature.")
        case 2: inbox.state(.fda, .denied, "Endpoint Security denied access. Grant Full Disk Access to the responsible monitor.")
        case 3: inbox.state(.unavailable, .unknown, "The registered daemon did not run as root.")
        default: inbox.state(.unavailable, .unknown, "Endpoint Security setup failed (code \(result)).")
        }
    }
    func update(_ keys: Set<FileKey>) { if let handle { let ids = targets(keys); _ = honeybait_es_targets(handle, ids, ids.count) } }
    var losses: UInt64 { handle.map { honeybait_es_losses($0) } ?? 0 }
    deinit { if let handle { honeybait_es_stop(handle) } }
}
private final class LoggerChild: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: pid_t
    init(pid: pid_t) { self.pid = pid }
    func waitForExit() -> Int32 {
        while true {
            let code: Int32? = lock.withLock {
                var status: Int32 = 0
                let result = waitpid(pid, &status, WNOHANG)
                if result == pid { pid = -1; return honeybait_exit_status(status) }
                if result < 0 && errno != EINTR { let e = errno; pid = -1; return -e }
                return nil
            }
            if let code { return code }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }
    private func signal(_ number: Int32) {
        // The reaper takes this lock too, so kill never reaches a reaped PID.
        lock.withLock { if pid > 0 { _ = kill(pid, number) } }
    }
    func terminate() {
        signal(SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { self.signal(SIGKILL) }
    }
}
final class LoggerSource: @unchecked Sendable {
    private var child: LoggerChild?
    private let output = Pipe(), errors = Pipe()
    private let flag = NSLock()
    private var stopping = false, denied = false
    private let inbox: Inbox
    init(uid: UInt32, inbox: Inbox) {
        self.inbox = inbox
        guard geteuid() == 0 else { inbox.state(.unavailable, .unknown, "eslogger requires the approved root daemon."); return }
        var pid: Int32 = -1
        let result = honeybait_logger_spawn(output.fileHandleForWriting.fileDescriptor, errors.fileHandleForWriting.fileDescriptor, &pid)
        try? output.fileHandleForWriting.close(); try? errors.fileHandleForWriting.close()
        guard result == 0 else {
            inbox.state(.unavailable, .unknown, "Could not start /usr/bin/eslogger: \(String(cString: strerror(result))) (\(result)).")
            return
        }
        Logger(subsystem: "com.qbutton.honeybait", category: "Provider").notice("Started eslogger PID \(pid).")
        let child = LoggerChild(pid: pid)
        self.child = child
        let readers = DispatchGroup()
        // One reader per pipe, in fixed-size chunks, so each pipe applies backpressure.
        let stdout = output.fileHandleForReading, stderr = errors.fileHandleForReading
        DispatchQueue.global(qos: .utility).async(group: readers) { [weak self] in
            var tail = Data()
            while let data = try? PipeChunks.read(stderr.fileDescriptor, limit: 4096), !data.isEmpty {
                tail.append(data)
                let message = String(decoding: tail.suffix(8192), as: UTF8.self).lowercased()
                if LoggerStartupDiagnostics.isAccessDenial(message) {
                    self?.markDenied()
                }
                tail = Data(tail.suffix(256))
            }
        }
        DispatchQueue.global(qos: .userInitiated).async(group: readers) { [weak self] in
            var framer = JSONFrames(), next: UInt64?, valid = false, malformed = 0
            do {
                while let data = try PipeChunks.read(stdout.fileDescriptor), !data.isEmpty {
                    let previous = framer.lost
                    framer.feed(data) { frame in
                        do {
                            let event = try LoggerFormat.parse(frame, uid: uid, targets: inbox.targets())
                            valid = true
                            if let sequence = event.sequence {
                                if let next, sequence > next { inbox.loss(sequence - next) }
                                next = sequence &+ 1
                            }
                            if let r = event.record { inbox.push(r) }
                        } catch {
                            malformed += 1; inbox.loss(1)
                            if malformed == 1 {
                                let reason = LoggerStartupDiagnostics.schemaFailure(error)
                                Logger(subsystem: "com.qbutton.honeybait", category: "Provider").error("eslogger record decoding failed: \(reason, privacy: .public)")
                            }
                        }
                    }
                    if framer.lost > previous { inbox.loss(UInt64(framer.lost - previous)) }
                    if !valid && malformed >= 4 {
                        inbox.state(.unavailable, .unknown, "This eslogger JSON schema is unsupported.")
                        self?.stop(); return
                    }
                }
            } catch {
                inbox.loss(1)
                let e = error as NSError
                Logger(subsystem: "com.qbutton.honeybait", category: "Provider").error("eslogger stdout read failed: \(e.domain, privacy: .public) \(e.code)")
            }
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let status = child.waitForExit()
            readers.notify(queue: .global(qos: .utility)) { [weak self] in self?.finished(status) }
        }
    }
    private func markDenied() {
        let first = flag.withLock { () -> Bool in
            guard !stopping, !denied else { return false }
            denied = true; return true
        }
        guard first else { return }
        inbox.state(.fda, .denied, "eslogger reported a Full Disk Access denial for its responsible process.")
    }
    private func finished(_ status: Int32) {
        Logger(subsystem: "com.qbutton.honeybait", category: "Provider").notice("eslogger exited with status \(status).")
        if flag.withLock({ !stopping && !denied }) {
            inbox.state(.unavailable, .unknown, "eslogger exited (status \(status)). Monitoring is unavailable.")
        }
    }
    func stop() {
        flag.withLock { stopping = true }
        child?.terminate()
    }
    deinit { stop() }
}
