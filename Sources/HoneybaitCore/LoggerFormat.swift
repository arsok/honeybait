import Foundation

/// Splits eslogger output into JSON objects and drops an oversized one up to its closing brace, unlogged.
public struct JSONFrames: Sendable {
    public let limit: Int
    private var bytes = Data()
    private var depth = 0, quoted = false, escaped = false, over = false
    public private(set) var lost = 0
    public init(limit: Int = 262_144) { self.limit = limit }
    public mutating func feed(_ chunk: Data, consume: (Data) -> Void) {
        for b in chunk {
            if depth == 0 {
                guard b == 123 else { continue }
                depth = 1; quoted = false; escaped = false; over = false; bytes = Data([b]); continue
            }
            if !over {
                if bytes.count < limit { bytes.append(b) }
                else { bytes.removeAll(keepingCapacity: false); over = true; lost += 1 }
            }
            if quoted {
                if escaped { escaped = false }
                else if b == 92 { escaped = true }
                else if b == 34 { quoted = false }
            } else {
                if b == 34 { quoted = true }
                else if b == 123 { depth += 1 }
                else if b == 125 { depth -= 1 }
            }
            if depth == 0 && !over { consume(bytes); bytes = Data() }
        }
    }
}
public enum LoggerFormat {
    public struct Frame: Sendable {
        public let record: OpenRecord?
        public let sequence: UInt64?
    }
    private struct Envelope: Decodable {
        let event: Event
        let process: ProcessFields
        let time: String
        let seq_num: UInt64?
        struct Event: Decodable { let open: Open }
        struct Open: Decodable { let file: File; let fflag: Int32 }
        struct File: Decodable { let path: String; let path_truncated: Bool?; let stat: Stat }
        struct Stat: Decodable { let st_ino: UInt64; let st_uid: UInt32; let st_mode: UInt32; let st_birthtimespec: String }
        struct ProcessFields: Decodable {
            struct Executable: Decodable { let path: String; let path_truncated: Bool? }
            struct Audit: Decodable { let pid: Int32; let pidversion: UInt32? }
            let executable: Executable
            let audit_token: Audit
            let cdhash: String?
            let signing_id: String?
            let team_id: String?
            let is_platform_binary: Bool?
            let codesigning_flags: UInt32?
        }
    }
    /// Parses the fractional digits as integers: a Double round-trip loses birth-time nanoseconds.
    static func timestamp(_ string: String) throws -> (Int64, Int64) {
        guard string.hasSuffix("Z"), string.utf8.count <= 31 else { throw Issue("Unsupported eslogger timestamp.") }
        let parts = string.dropLast().split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts[0].utf8.count == 19,
              let date = try? Date(String(parts[0]) + "Z", strategy: .iso8601) else { throw Issue("Unsupported eslogger timestamp.") }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.utf8.count <= 9, fraction.utf8.allSatisfy({ (48...57).contains($0) }),
              let nanos = Int64(fraction + String(repeating: "0", count: 9 - fraction.utf8.count)) else { throw Issue("Unsupported fractional timestamp.") }
        return (Int64(date.timeIntervalSince1970.rounded()), nanos)
    }
    public static func parse(_ data: Data, uid: UInt32, targets: Set<FileKey>) throws -> Frame {
        let m = try JSONDecoder().decode(Envelope.self, from: data)
        let f = m.event.open.file, st = f.stat
        guard st.st_mode & 0o170000 == 0o100000, st.st_uid == uid, m.event.open.fflag & 1 != 0 else {
            return Frame(record: nil, sequence: m.seq_num)
        }
        let birth = try timestamp(st.st_birthtimespec)
        let key = FileKey(inode: st.st_ino, seconds: birth.0, nanos: birth.1, owner: st.st_uid)
        guard targets.contains(key) else { return Frame(record: nil, sequence: m.seq_num) }
        let p = m.process, time = try timestamp(m.time)
        let origin = Origin(executable: p.executable.path_truncated == true ? "(executable unavailable)" : p.executable.path,
                            pid: p.audit_token.pid, pidVersion: p.audit_token.pidversion, signingID: p.signing_id ?? "",
                            teamID: p.team_id ?? "", cdhash: p.cdhash ?? "", platform: p.is_platform_binary ?? false,
                            flags: p.executable.path_truncated == false ? (p.codesigning_flags ?? 0) : 0)
        return Frame(record: OpenRecord(key: key, openedPath: f.path_truncated == true ? "(path unavailable)" : f.path,
                         origin: origin, flags: m.event.open.fflag, time: Date(timeIntervalSince1970: Double(time.0) + Double(time.1) / 1e9)),
                     sequence: m.seq_num)
    }
}
