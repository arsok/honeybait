import Foundation
import Darwin
import HoneybaitCore

/// The process that caused an event.
enum EventProcess {
    /// True while it runs under this user. macOS reuses PIDs, so a process that started after the event is another one.
    static func runs(_ event: Activity) -> Bool {
        let pid = event.origin.pid
        // kill() takes 0 and negative numbers as groups of processes.
        guard pid > 1, pid != getpid() else { return false }
        var query: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&query, UInt32(query.count), &info, &size, nil, 0) == 0, size > 0,
              Int32(info.kp_proc.p_stat) != SZOMB, info.kp_eproc.e_ucred.cr_uid == getuid() else { return false }
        let start: timeval = info.kp_proc.p_un.__p_starttime
        return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000 <= event.first.timeIntervalSince1970
    }
    static func quit(_ event: Activity) throws {
        guard runs(event) else { return }
        // A process can ignore SIGTERM.
        if kill(event.origin.pid, SIGKILL) != 0 && errno != ESRCH {
            throw Issue("honeybait couldn't quit \(event.origin.name): \(String(cString: strerror(errno))).")
        }
    }
}
