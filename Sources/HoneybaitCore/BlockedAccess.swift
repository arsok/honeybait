import Foundation

/// Splits command output into lines and drops an oversized one whole.
public struct Lines: Sendable {
    private let limit: Int
    private var line = Data(), over = false
    public init(limit: Int = 65_536) { self.limit = limit }
    public mutating func feed(_ chunk: Data, consume: (Data) -> Void) {
        for byte in chunk {
            if byte == 10 {
                if !over { consume(line) }
                line.removeAll(keepingCapacity: true); over = false
            } else if line.count < limit { line.append(byte) }
            else { over = true }
        }
    }
}

/// An access to the honeypot folder that macOS refused, as the kernel wrote it to the system log.
public struct BlockedAccess: Equatable, Sendable {
    /// Nil when the line fits more than one process: a denied path elsewhere can contain a copy of this text.
    public let process: Process?
    /// Empty for the folder itself.
    public let file: String
    public struct Process: Equatable, Sendable {
        public let name: String, pid: Int32
    }

    private struct Entry: Decodable {
        let processID: Int32
        let processImagePath: String
        let senderImagePath: String
        let eventMessage: String
    }
    private static let kernel = "/kernel"
    private static let sender = "/System/Library/Extensions/Sandbox.kext/Contents/MacOS/Sandbox"
    private static let start = "System Policy: ", refusal = " deny(1) "
    private static let read = "file-read-data", operations = [read, "file-write-data", "file-write-unlink"]

    /// Any process can write this text to the log, so the predicate and parse both check that the kernel wrote it.
    public static func predicate(folder: String) -> String {
        let path = folder.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let refused = operations.map { "eventMessage CONTAINS \"\(refusal)\($0) \(path)\"" }.joined(separator: " OR ")
        return "processID == 0 AND senderImagePath == \"\(sender)\" AND eventMessage BEGINSWITH \"\(start)\" AND (\(refused))"
    }
    /// Reads one line of `log stream --style ndjson`.
    public static func parse(_ line: Data, folder: String, files: [String]) -> BlockedAccess? {
        guard let entry = try? JSONDecoder().decode(Entry.self, from: line),
              entry.processID == 0, entry.processImagePath == kernel, entry.senderImagePath == sender,
              entry.eventMessage.hasPrefix(start) else { return nil }
        let targets = [("", folder, [read])] + files.map { ($0, folder + "/" + $0, operations) }
        for (file, path, operations) in targets {
            for operation in operations {
                let end = refusal + operation + " " + path
                guard entry.eventMessage.hasSuffix(end) else { continue }
                let subject = entry.eventMessage.dropFirst(start.count).dropLast(end.count)
                return BlockedAccess(process: process(subject), file: file)
            }
        }
        return nil
    }
    private static func process(_ subject: Substring) -> Process? {
        guard !subject.contains(refusal), subject.last == ")", let open = subject.lastIndex(of: "("),
              let pid = Int32(subject[subject.index(after: open)...].dropLast()), pid > 0 else { return nil }
        return Process(name: String(subject[..<open]), pid: pid)
    }
}
