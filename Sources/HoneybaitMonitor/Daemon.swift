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
private let daemonLog = Logger(subsystem: "com.qbutton.honeybait", category: "Daemon")
/// XPC methods, the lease watchdog and invalidation share this private queue.
private final class Session: NSObject, MonitorChannel, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.qbutton.honeybait.session")
    let configuration: Configuration, uid: uid_t
    weak var connection: NSXPCConnection?
    private var source: DecoySource?
    private var inbox = Inbox(), served: UUID?, lastPoll = DispatchTime.now()
    private var timer: DispatchSourceTimer?, closed = false
    private let idle: IdleDaemon, lease: UUID
    init(_ connection: NSXPCConnection, configuration: Configuration, idle: IdleDaemon) {
        self.connection = connection; self.configuration = configuration; uid = connection.effectiveUserIdentifier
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
        closed = true; timer?.cancel(); timer = nil; stopSource()
        idle.release(lease)
    }
    private func stopSource() {
        source?.stop(); source = nil; inbox = Inbox(); served = nil
    }
    private static func accepts(_ decoys: [Decoy]) -> Bool {
        decoys.count <= Store.activeLimit && decoys.allSatisfy { Decoy.allows(name: $0.name) } &&
            Set(decoys.map(\.name)).count == decoys.count && Set(decoys.map(\.id)).count == decoys.count
    }
    func exchange(_ data: Data, withReply reply: @escaping (Data) -> Void) {
        let result = ReplyBlock(reply)
        queue.async {
            guard !self.closed, data.count <= Request.sizeLimit, self.uid == consoleUID(),
                  let q = try? JSONDecoder().decode(Request.self, from: data),
                  q.decoys.map(Self.accepts) ?? true else {
                result.call(Data()); self.connection?.invalidate(); return
            }
            self.lastPoll = .now()
            let cfg = self.configuration
            guard q.version == Request.protocolVersion else { self.stopSource(); result.call(Data()); return }
            if q.paused {
                if self.source != nil { self.stopSource() }
                self.inbox.state(.paused, "Monitoring is paused.")
            } else if let decoys = q.decoys, self.served != q.revision {
                if let source = self.source { source.serve(decoys) }
                else {
                    self.inbox = Inbox()
                    let source = DecoySource(uid: self.uid, mach: cfg.mach, inbox: self.inbox)
                    source.serve(decoys)
                    source.start()
                    self.source = source
                }
                self.served = q.revision
            }
            if let successor = q.successor { try? cfg.pinClient(successor) }
            let response = self.inbox.drain(revision: q.revision, served: self.served, ack: q.acknowledgement)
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
        daemonLog.notice("No monitor sessions remain; exiting idle daemon.")
        DecoySource.stopAll()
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
        daemonLog.notice("Monitor daemon started, identity \(gate.config.appID, privacy: .public), build \(gate.config.build, privacy: .public), client CDHash \(pin, privacy: .public), PID \(getpid()).")
        signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        termination.setEventHandler { DecoySource.stopAll(); exit(EXIT_SUCCESS) }
        termination.resume()
        let listener = NSXPCListener(machServiceName: gate.config.mach)
        listener.delegate = gate; listener.resume()
        return withExtendedLifetime((gate, listener, termination)) { dispatchMain() }
    }
}
