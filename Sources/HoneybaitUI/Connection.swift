import Foundation
import OSLog
import HoneybaitCore
import HoneybaitIPC

private final class Pending: @unchecked Sendable {
    private let lock = NSLock()
    private var waiter: CheckedContinuation<Data, any Error>?
    init(_ waiter: CheckedContinuation<Data, any Error>) { self.waiter = waiter }
    func finish(_ result: Result<Data, any Error>) {
        let current = lock.withLock { let c = waiter; waiter = nil; return c }
        current?.resume(with: result)
    }
}
struct ServiceUpdate: Sendable {
    var status: ServiceStatus
    var response: Reply?
    var phase: Phase
    var note: String
}
// Caches signature checks per run. The XPC connection still enforces the helper's exact signature.
actor RegistrationReader {
    private var expected: String?
    func status(mach: String) -> ServiceStatus {
        let config = Configuration()
        guard config.valid, mach == config.mach else { return .unverified }
        if expected == nil { expected = try? Configuration.hash() }
        guard let expected else { return .unverified }
        guard Configuration.trustedPath(config.launchPlist, directory: false),
              Configuration.trustedPath(config.installedApp, directory: true),
              (try? config.installedClientHash()) == expected else { return .notRegistered }
        return .granted
    }
}
actor Connection {
    let config = Configuration()
    private let log = Logger(subsystem: "com.qbutton.honeybait", category: "Connection")
    private var link: NSXPCConnection?
    private let registration = RegistrationReader()
    func disconnect() { link?.invalidate(); link = nil }
    private func send(_ request: Request) async throws -> Reply {
        let c: NSXPCConnection
        if let link { c = link }
        else {
            c = NSXPCConnection(machServiceName: config.mach, options: .privileged)
            c.setCodeSigningRequirement(try config.requirement(forServer: true))
            c.remoteObjectInterface = NSXPCInterface(with: MonitorChannel.self)
            c.resume(); link = c
        }
        let data = try JSONEncoder().encode(request)
        let bytes: Data = try await withCheckedThrowingContinuation { continuation in
            let pending = Pending(continuation)
            let proxy = c.remoteObjectProxyWithErrorHandler { pending.finish(.failure($0)) }
            guard let monitor = proxy as? MonitorChannel else { pending.finish(.failure(Issue("honeybait couldn't reach the background service."))); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { pending.finish(.failure(Issue("The background service didn't reply. Try again."))) }
            monitor.exchange(data) { pending.finish(.success($0)) }
        }
        guard bytes.count <= 1048576 else { throw Issue("The background service sent a reply that was too large. Try again.") }
        return try JSONDecoder().decode(Reply.self, from: bytes)
    }
    /// Returns true once the background service pins the request's successor.
    func handOff(_ request: Request) async -> Bool {
        guard let successor = request.successor, await registration.status(mach: config.mach) == .granted,
              let reply = try? await send(request) else { return false }
        return reply.version == Request.protocolVersion && reply.successor == successor
    }
    func poll(_ request: Request, retry: Bool, reconnect: Bool = false) async -> ServiceUpdate {
        if retry || reconnect { disconnect() }
        let status = await registration.status(mach: config.mach)
        var update = ServiceUpdate(status: status, phase: .connecting, note: "Checking monitoring access…")
        guard status == .granted else {
            disconnect()
            update.phase = request.paused ? .paused : .unavailable
            update.note = "Enable the background service."
            return update
        }
        // On a failed connection keep the registration: reconnect and report the result.
        do {
            let reply = try await send(request)
            guard reply.version == Request.protocolVersion else {
                throw Issue("The background service is from another build. Enable it again on the Setup tab.")
            }
            guard reply.revision == request.revision else { throw Issue("The background service is out of step with honeybait. Try again.") }
            return ServiceUpdate(status: .granted, response: reply, phase: reply.phase, note: reply.note)
        } catch {
            disconnect()
            let e = error as NSError
            log.error("Monitor connection failed: \(e.domain, privacy: .public) \(e.code): \(e.localizedDescription, privacy: .private)")
            // A timeout says nothing about the registration or Full Disk Access.
            update.status = await registration.status(mach: config.mach)
            update.phase = request.paused ? .paused : .unavailable
            if update.status == .granted { update.note = e.localizedDescription }
            return update
        }
    }
}
