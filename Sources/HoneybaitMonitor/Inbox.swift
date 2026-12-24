import Foundation
import OSLog
import HoneybaitCore
import HoneybaitIPC

let monitorLog = Logger(subsystem: "com.qbutton.honeybait", category: "Monitor")

/// Collects events from all threads until the app fetches them.
final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var queue = [AccessRecord]()
    private var outstanding: (id: UUID, records: [AccessRecord])?
    private var lost: UInt64 = 0
    private var folder: String?
    private var phase = Phase.connecting, note = "Waiting for the honeypots."
    func state(_ value: Phase, _ message: String) {
        lock.withLock {
            if phase != value || note != message {
                monitorLog.notice("Monitor phase: \(value.rawValue, privacy: .public); reason: \(message, privacy: .public)")
            }
            phase = value; note = message
        }
    }
    func mounted(_ name: String) {
        monitorLog.notice("The honeypots are in ~/\(name, privacy: .public).")
        lock.withLock { folder = name }
    }
    func loss() { lock.withLock { lost &+= 1 } }
    func push(_ record: AccessRecord) {
        lock.withLock {
            guard queue.count < 256 else { lost &+= 1; return }
            queue.append(record)
        }
    }
    func drain(revision: UUID, served: UUID?, ack: UUID?) -> Reply {
        lock.withLock {
            if let ack, outstanding?.id == ack { outstanding = nil }
            if outstanding == nil && !queue.isEmpty {
                let n = min(queue.count, 24)
                outstanding = (UUID(), Array(queue.prefix(n)))
                queue.removeFirst(n)
            }
            return Reply(revision: revision, served: served, folder: folder, phase: phase, note: note,
                         lost: lost, events: outstanding?.records ?? [], batch: outstanding?.id)
        }
    }
}
