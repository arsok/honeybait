import Foundation

/// Exits after the last session closes and keeps the launchd job: launchd starts it again on the next connection.
final class IdleDaemon: @unchecked Sendable {
    private let lock = NSLock()
    private var leases = Set<UUID>(), generation: UInt64 = 0
    private let delay: TimeInterval
    private let onIdle: @Sendable () -> Void
    init(delay: TimeInterval = 3, onIdle: @escaping @Sendable () -> Void) {
        self.delay = delay; self.onIdle = onIdle
    }
    func acquire() -> UUID {
        lock.withLock {
            generation &+= 1
            let id = UUID(); leases.insert(id); return id
        }
    }
    func release(_ id: UUID) {
        let token: UInt64? = lock.withLock {
            guard leases.remove(id) != nil, leases.isEmpty else { return nil }
            generation &+= 1
            return generation
        }
        guard let token else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [self] in
            lock.withLock {
                guard leases.isEmpty, generation == token else { return }
                onIdle()
            }
        }
    }
}
