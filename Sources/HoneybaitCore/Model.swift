import Foundation
import CFileSafety

public struct Issue: LocalizedError, Sendable {
    public let note: String
    public init(_ note: String) { self.note = note }
    public var errorDescription: String? { note }
}
public struct SystemIdentity: Sendable, Hashable {
    public let executable: String, signingID: String, cdhash: String
    public init(executable: String, signingID: String, cdhash: String) {
        self.executable = executable; self.signingID = signingID; self.cdhash = cdhash.lowercased()
    }
}
public struct Origin: Codable, Sendable, Hashable {
    public let executable: String
    public let pid: Int32
    public let pidVersion: UInt32?
    public let signingID: String
    public let teamID: String
    public let cdhash: String
    public let platform: Bool
    public let flags: UInt32
    public init(executable: String, pid: Int32, pidVersion: UInt32?, signingID: String,
                teamID: String, cdhash: String, platform: Bool, flags: UInt32) {
        self.executable = executable; self.pid = pid; self.pidVersion = pidVersion
        self.signingID = signingID; self.teamID = teamID; self.cdhash = cdhash.lowercased()
        self.platform = platform; self.flags = flags
    }
    public var name: String { URL(fileURLWithPath: executable).lastPathComponent }
    public var trustKey: String? {
        guard executable.hasPrefix("/"), !signingID.isEmpty,
              honeybait_trustable(flags, platform ? 1 : 0, teamID.isEmpty ? 0 : 1, cdhash) != 0 else { return nil }
        return [platform ? "platform" : "team", teamID, signingID, cdhash, executable]
            .map { "\($0.utf8.count)#\($0)" }.joined()
    }
    /// Leaves out the build, so an update stays trusted once Store's `verifySigner` confirms it.
    public var signerKey: String? {
        guard trustKey != nil else { return nil }
        return ["signer", platform ? "platform" : "team", teamID, signingID, name]
            .map { "\($0.utf8.count)#\($0)" }.joined()
    }
    /// Falls back to a "path" key that pins what the monitor observed, so another build at that path still alerts.
    /// The prefixes keep signer and path rules apart: a signer rule never matches an unverified process.
    public var ruleKey: String? {
        if let signerKey { return signerKey }
        guard executable.hasPrefix("/") else { return nil }
        return ["path", teamID, signingID, hasCodeHash ? cdhash : "", executable]
            .map { "\($0.utf8.count)#\($0)" }.joined()
    }
    public var hasCodeHash: Bool {
        cdhash.utf8.count == 40 && cdhash.allSatisfy(\.isHexDigit) && cdhash.contains { $0 != "0" }
    }
    /// Stands in for a process that macOS didn't name.
    public static let unknown = Origin(name: "(process unavailable)", pid: 0)
    /// A process that macOS gives no path or signature for, so a trust rule can't cover it.
    public init(name: String, pid: Int32) {
        self.init(executable: name, pid: pid, pidVersion: nil, signingID: "", teamID: "", cdhash: "", platform: false, flags: 0)
    }
    public func isBackground(matching verified: Set<SystemIdentity>) -> Bool {
        platform && trustKey != nil &&
            verified.contains(SystemIdentity(executable: executable, signingID: signingID, cdhash: cdhash))
    }
}
/// A honeypot file as the background service serves it.
public struct Decoy: Codable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let contents: Data
    public let modified: Date
    public init(id: String, name: String, contents: Data, modified: Date) {
        self.id = id; self.name = name; self.contents = contents; self.modified = modified
    }
    public static func allows(name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255 && ![".", ".."].contains(name) && !name.contains { "/\0".contains($0) }
    }
}
public struct AccessRecord: Codable, Sendable {
    public enum Action: String, Codable, Sendable {
        case open, change, rename, delete
        /// Finder read the contents, as it does for a copy.
        case copy
    }
    public let delivery: UUID
    /// Nil for the folder itself.
    public let honeypot: String?
    public let origin: Origin
    public let action: Action
    /// macOS refused the access before it reached honeybait.
    public let blocked: Bool
    public let time: Date
    public init(honeypot: String?, origin: Origin, action: Action = .open, blocked: Bool = false, time: Date) {
        self.delivery = UUID(); self.honeypot = honeypot; self.origin = origin; self.action = action
        self.blocked = blocked; self.time = time
    }
}
public enum Category: String, Codable, Hashable, Sendable {
    case unexpected = "Unexpected open", trusted = "Trusted process", background = "System process"
    case blocked = "Blocked open", listing = "Blocked listing"
    case change = "Change attempt", rename = "Rename attempt", delete = "Delete attempt"
    init(unexpected action: AccessRecord.Action) {
        switch action {
        case .open, .copy: self = .unexpected
        case .change: self = .change
        case .rename: self = .rename
        case .delete: self = .delete
        }
    }
    /// Activity shows these names; the database stores the raw values.
    public var displayName: String {
        switch self {
        case .unexpected: return "Unexpected access"
        case .background: return "System event"
        case .blocked: return "Blocked access"
        case .trusted, .listing, .change, .rename, .delete: return rawValue
        }
    }
    public var alerts: Bool {
        switch self {
        case .unexpected, .blocked, .change, .rename, .delete: return true
        case .trusted, .background, .listing: return false
        }
    }
    /// The process neither read nor changed the honeypot.
    public var stopped: Bool {
        switch self {
        case .blocked, .listing, .change, .rename, .delete: return true
        case .unexpected, .trusted, .background: return false
        }
    }
}
extension String {
    /// Works on the text alone. A file URL would look at the disk, and the honeypot folder can be slow to answer.
    var lastPathName: String { lastIndex(of: "/").map { String(self[index(after: $0)...]) } ?? self }
}
extension Sequence where Element == UInt8 {
    public var hex: String { map { String(format: "%02x", $0) }.joined() }
}
public struct Pot: Identifiable, Sendable, Hashable {
    public let id: String
    public let path: String
    public let paused: Bool
    public var name: String { path.lastPathName }
}
public struct Activity: Identifiable, Sendable, Hashable {
    public let id: String
    public let fileID: String
    public let path: String
    public let origin: Origin
    public let first: Date
    public let time: Date
    public let count: Int
    public let category: Category
    public var name: String { path.lastPathName }
}
public struct Rule: Identifiable, Sendable, Hashable { public let id: String; public let origin: Origin }
public struct Snapshot: Sendable {
    public var pots: [Pot] = []
    public var events: [Activity] = []
    public var rules: [Rule] = []
    public var paused = false
    public var recreatable = 0
    public var folder = Catalog.defaultDirectory().path
    public init() {}
}
public struct Recorded: Sendable {
    public let activity: Activity
    public let notify: Bool
}
