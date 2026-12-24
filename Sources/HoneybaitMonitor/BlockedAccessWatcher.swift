import Foundation
import HoneybaitCore

/// Reads the system log for processes that macOS stopped: their request never reaches the honeypot folder.
final class BlockedAccessWatcher: @unchecked Sendable {
    private let lock = NSLock()
    private var child: Child?, stopped = false
    private let arguments: [String]
    private let line: @Sendable (Data) -> Void, gap: @Sendable () -> Void
    init(folder: String, line: @escaping @Sendable (Data) -> Void, gap: @escaping @Sendable () -> Void) {
        arguments = ["/usr/bin/log", "stream", "--style", "ndjson", "--predicate", BlockedAccess.predicate(folder: folder)]
        self.line = line; self.gap = gap
        Thread.detachNewThread { [self] in follow() }
    }
    func stop() {
        lock.withLock { stopped = true; return child }?.stop()
    }
    private func start() throws -> Child? {
        try lock.withLock {
            guard !stopped else { return nil }
            let next = try Child(arguments)
            child = next
            return next
        }
    }
    private func follow() {
        while !lock.withLock({ stopped }) {
            do {
                guard let child = try start() else { return }
                var lines = Lines()
                let status = child.follow { lines.feed($0, consume: line) }
                if lock.withLock({ stopped }) { return }
                monitorLog.error("log stream exited with status \(status); starting it again.")
            } catch {
                monitorLog.error("Could not read the system log: \(error.localizedDescription, privacy: .public)")
            }
            gap()
            Thread.sleep(forTimeInterval: 5)
        }
    }
}
