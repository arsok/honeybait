import Foundation
import HoneybaitCore
import CMonitor

extension Origin {
    init(running pid: Int32) {
        self = Self.identify(pid) ?? .unknown
    }
    /// The process can be gone already and its PID taken, so the name has to match. macOS shortens long names in the log.
    init(logged process: BlockedAccess.Process) {
        self = Self.identify(process.pid, named: process.name) ?? Origin(name: process.name, pid: process.pid)
    }
    static func allRunning() -> [Int32: Origin] {
        // Room for processes that start between the two calls.
        var pids = [Int32](repeating: 0, count: Int(max(honeybait_process_list(nil, 0), 0)) + 64)
        let count = Int(max(honeybait_process_list(&pids, Int32(pids.count)), 0))
        return pids.prefix(count).reduce(into: [:]) { $0[$1] = identify($1) }
    }
    var isFinder: Bool {
        platform && executable == "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"
    }

    private static func identify(_ pid: Int32, named name: String = "") -> Origin? {
        var process = honeybait_process()
        guard honeybait_process_identify(pid, &process) == 0, text(process.name).hasPrefix(name) else { return nil }
        let path = text(process.path)
        return Origin(executable: path.isEmpty ? text(process.name) : path, pid: pid,
                      pidVersion: process.pidversion == 0 ? nil : process.pidversion,
                      signingID: text(process.signing), teamID: text(process.team),
                      cdhash: withUnsafeBytes(of: process.hash) { $0.hex },
                      platform: process.platform != 0, flags: process.flags)
    }
    private static func text<Characters>(_ characters: Characters) -> String {
        withUnsafeBytes(of: characters) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
