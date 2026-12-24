import Foundation

/// A delete or rename as `/dev/fsevents` reports it.
public struct FileEvent: Equatable, Sendable {
    public let pid: Int32
    /// A rename has the old path, then the new one.
    public let paths: [String]
    public init(pid: Int32, paths: [String]) { self.pid = pid; self.paths = paths }

    private static let path: UInt16 = 2, end: UInt16 = 0xb33f
    private static let dataVolume = "/System/Volumes/Data"

    /// Reads whole events: macOS never splits one between two reads.
    public static func parse(_ data: Data) -> [FileEvent] {
        var rest = data[...], events = [FileEvent]()
        while number(Int32.self, from: &rest) != nil, let pid = number(Int32.self, from: &rest) {
            var paths = [String]()
            while let tag = number(UInt16.self, from: &rest), tag != end {
                guard let length = number(UInt16.self, from: &rest), rest.count >= Int(length) else { return events }
                if tag == path { paths.append(text(rest.prefix(Int(length)))) }
                rest = rest.dropFirst(Int(length))
            }
            if !paths.isEmpty { events.append(FileEvent(pid: pid, paths: paths)) }
        }
        return events
    }
    private static func number<Number: FixedWidthInteger>(_: Number.Type, from rest: inout Data) -> Number? {
        let size = MemoryLayout<Number>.size
        guard rest.count >= size else { return nil }
        defer { rest = rest.dropFirst(size) }
        return rest.prefix(size).withUnsafeBytes { $0.loadUnaligned(as: Number.self) }
    }
    private static func text(_ bytes: Data) -> String {
        let path = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        return path.hasPrefix(dataVolume + "/") ? String(path.dropFirst(dataVolume.count)) : path
    }
}
