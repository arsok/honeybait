import Foundation
import Darwin
import SystemConfiguration
import OSLog
import HoneybaitCore
import HoneybaitIPC

private func consoleUID() -> uid_t? {
    var uid: uid_t = 0
    guard SCDynamicStoreCopyConsoleUser(nil, &uid, nil) != nil, uid != 0 else { return nil }
    return uid
}
// XPC methods, the lease watchdog and invalidation share this private queue.
private final class Session: NSObject, MonitorChannel, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.qbutton.honeybait.session")
    let configuration: Configuration, uid: uid_t, clientPID: Int32
    weak var connection: NSXPCConnection?
    private var native: NativeSource?, logger: LoggerSource?
    private var inbox = Inbox(), revision: UUID?, lastPoll = DispatchTime.now(), started = DispatchTime.now()
    private var timer: DispatchSourceTimer?, closed = false
    private let idle: IdleDaemon, lease: UUID
    init(_ connection: NSXPCConnection, configuration: Configuration, idle: IdleDaemon) {
        self.connection = connection; self.configuration = configuration; uid = connection.effectiveUserIdentifier; clientPID = connection.processIdentifier
        self.idle = idle; lease = idle.acquire()
        super.init()
    }
    deinit { idle.release(lease) }
    func arm() {
        queue.async { [self] in
            guard !self.closed else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + 2, repeating: 2)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                if self.lastPoll + .seconds(12) < .now() || consoleUID() != self.uid { self.close(); self.connection?.invalidate() }
            }
            self.timer = timer; timer.resume()
        }
    }
    func ended() { queue.async { self.close() } }
    private func close() {
        guard !closed else { return }
        closed = true; timer?.cancel(); timer = nil; stopSources()
        idle.release(lease)
    }
    private func stopSources() {
        logger?.stop(); logger = nil; native = nil; inbox = Inbox(); revision = nil
    }
    func exchange(_ data: Data, withReply reply: @escaping (Data) -> Void) {
        let result = ReplyBlock(reply)
        queue.async {
            guard !self.closed, data.count <= 131072, self.uid == consoleUID(),
                  let q = try? JSONDecoder().decode(Request.self, from: data),
                  q.keys.count <= 512, q.keys.allSatisfy({ $0.owner == self.uid && $0.inode > 0 }),
                  q.probe.map({ $0.owner == self.uid && $0.inode > 0 && !q.keys.contains($0) }) ?? true,
                  (q.paused || !self.configuration.experimental || q.probe != nil) else {
                result.call(Data()); self.connection?.invalidate(); return
            }
            self.lastPoll = .now()
            let cfg = self.configuration
            if q.version != Request.protocolVersion {
                self.stopSources()
                let r = Reply(build: cfg.build, revision: q.revision, phase: .unavailable, fda: .unknown,
                              note: "A different helper build is registered.", lost: 0, events: [])
                result.call((try? JSONEncoder().encode(r)) ?? Data()); return
            }
            if q.paused {
                self.stopSources(); self.inbox.state(.paused, .unknown, "Subscription stopped.")
            } else if self.revision != q.revision {
                let keys = Set(q.keys)
                self.started = .now()
                let probe = cfg.experimental ? q.probe.map { ReadProbe(key: $0, pid: self.clientPID) } : nil
                self.inbox.watch(keys, probe: probe)
                if let native = self.native { native.update(keys) }
                else if self.logger == nil {
                    self.started = .now()
                    if cfg.experimental { self.logger = LoggerSource(uid: self.uid, inbox: self.inbox) }
                    else { self.native = NativeSource(uid: self.uid, keys: keys, inbox: self.inbox) }
                }
                self.revision = q.revision
            }
            var pinned: String?
            if let successor = q.successor, (try? cfg.pinClient(successor)) != nil { pinned = successor }
            var response = self.inbox.drain(build: cfg.build, revision: q.revision, externalLost: self.native?.losses ?? 0, ack: q.acknowledgement)
            if response.phase == .connecting && self.started + .seconds(10) < .now() {
                self.logger?.stop()
                self.inbox.state(.unavailable, .unknown, "No supported open event arrived within 10 seconds. Monitoring is unverified.")
                response = self.inbox.drain(build: cfg.build, revision: q.revision, externalLost: 0, ack: q.acknowledgement)
            }
            response.successor = pinned
            result.call((try? JSONEncoder().encode(response)) ?? Data())
        }
    }
}
private final class ReplyBlock: @unchecked Sendable {
    private let block: (Data) -> Void
    init(_ block: @escaping (Data) -> Void) { self.block = block }
    func call(_ value: Data) { block(value) }
}
private final class Gate: NSObject, NSXPCListenerDelegate {
    let config = Configuration()
    private let idle = IdleDaemon {
        Logger(subsystem: "com.qbutton.honeybait", category: "Daemon").notice("No monitor sessions remain; exiting idle daemon.")
        exit(EXIT_SUCCESS)
    }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier != 0, connection.effectiveUserIdentifier == consoleUID(),
              let req = try? config.requirement(forServer: false) else { return false }
        connection.setCodeSigningRequirement(req)
        let session = Session(connection, configuration: config, idle: idle)
        connection.exportedInterface = NSXPCInterface(with: MonitorChannel.self)
        connection.exportedObject = session
        connection.invalidationHandler = { [weak session] in session?.ended() }
        connection.interruptionHandler = { [weak session] in session?.ended() }
        session.arm(); connection.resume()
        return true
    }
}
public enum MonitorDaemon {
    public static func run() -> Never {
        let gate = Gate()
        guard geteuid() == 0, gate.config.valid, Bundle.main.bundleIdentifier == gate.config.appID,
              Bundle.main.bundleURL.standardizedFileURL.path == gate.config.installedApp.standardizedFileURL.path,
              Configuration.trustedPath(gate.config.installedApp, directory: true),
              let pin = try? gate.config.installedClientHash() else { exit(78) }
        Logger(subsystem: "com.qbutton.honeybait", category: "Daemon").notice("Monitor daemon started, identity \(gate.config.appID, privacy: .public), build \(gate.config.build, privacy: .public), client CDHash \(pin, privacy: .public), PID \(getpid()).")
        let listener = NSXPCListener(machServiceName: gate.config.mach)
        listener.delegate = gate; listener.resume()
        return withExtendedLifetime((gate, listener)) { dispatchMain() }
    }
}
