import Foundation
import Darwin
import HoneybaitCore
import CMonitor

/// Finds the process behind a delete or rename: the request itself has no PID, and macOS reports one only after the answer.
final class RemovalTracer: @unchecked Sendable {
    private struct Search {
        let path: String, processes: [Int32: Origin], deadline: ContinuousClock.Instant
        let found: @Sendable (Origin) -> Void
    }
    private let lock = NSLock()
    private var searches = [Search](), listening = false

    /// Runs before the answer, while the process still waits: a command like `rm` exits right after it.
    func find(_ path: String, found: @escaping @Sendable (Origin) -> Void) {
        let search = Search(path: path, processes: Origin.allRunning(), deadline: .now + .seconds(2), found: found)
        let started = lock.withLock {
            guard listening || listen() else { return false }
            searches.append(search)
            return true
        }
        if !started { found(.unknown) }
    }
    private func listen() -> Bool {
        let stream = honeybait_file_events()
        guard stream >= 0 else {
            monitorLog.error("Could not open the file events: \(String(cString: strerror(errno)), privacy: .public)")
            return false
        }
        listening = true
        Thread.detachNewThread { [self] in follow(stream) }
        return true
    }
    /// Closes the stream after the last search, because it carries the deletes and renames of the whole Mac.
    private func follow(_ stream: Int32) {
        defer { close(stream) }
        while let wait = giveUpLate() {
            var ready = pollfd(fd: stream, events: Int16(POLLIN), revents: 0)
            guard poll(&ready, 1, wait) > 0 else { continue }
            guard let data = try? Chunks.read(stream) else { Thread.sleep(forTimeInterval: 0.05); continue }
            for event in FileEvent.parse(data) { match(event) }
        }
    }
    /// Returns the milliseconds until the next deadline, or nil after the last search.
    private func giveUpLate() -> Int32? {
        let now = ContinuousClock.now
        let (late, next): ([Search], ContinuousClock.Instant?) = lock.withLock {
            let late = searches.filter { $0.deadline <= now }
            searches.removeAll { $0.deadline <= now }
            listening = !searches.isEmpty
            return (late, searches.map(\.deadline).min())
        }
        for search in late { search.found(.unknown) }
        return next.map { Int32(now.duration(to: $0) / .milliseconds(1)) + 1 }
    }
    private func match(_ event: FileEvent) {
        for path in event.paths {
            let search: Search? = lock.withLock {
                searches.firstIndex { $0.path == path }.map { searches.remove(at: $0) }
            }
            if let search { search.found(search.processes[event.pid] ?? .unknown) }
        }
    }
}
