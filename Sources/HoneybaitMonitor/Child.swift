import Foundation
import Darwin
import HoneybaitCore
import CMonitor

/// A system command that the service runs.
final class Child: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: pid_t = -1
    private let output = Pipe()
    init(_ arguments: [String]) throws {
        var list: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        defer { for argument in list { free(argument) } }
        list.append(nil)
        let writing = output.fileHandleForWriting
        let result = honeybait_spawn(list, writing.fileDescriptor, &pid)
        try? writing.close()
        guard result == 0 else { throw Issue("Could not start \(arguments[0]): \(String(cString: strerror(result))).") }
    }
    /// Passes on everything the command writes, then returns its exit status.
    func follow(_ consume: (Data) -> Void) -> Int32 {
        while let data = try? Chunks.read(output.fileHandleForReading.fileDescriptor) { consume(data) }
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
    func stop() {
        signal(SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { self.signal(SIGKILL) }
    }
    private func signal(_ number: Int32) {
        // The reaper takes this lock too, so kill never reaches a reaped PID.
        lock.withLock { if pid > 0 { _ = kill(pid, number) } }
    }

    static func run(_ arguments: [String], timeout: TimeInterval = 20) throws {
        let child = try Child(arguments)
        let late = DispatchWorkItem { child.stop() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: late)
        var text = Data()
        let status = child.follow { text.append($0.prefix(4096 - min(text.count, 4096))) }
        late.cancel()
        guard status != 0 else { return }
        let reason = String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        throw Issue(reason.isEmpty ? "\(arguments[0]) exited with status \(status)." : reason)
    }
}
