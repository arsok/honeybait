import Foundation
import CFileSafety

public struct Issue: LocalizedError, Sendable {
    public let note: String
    public init(_ note: String) { self.note = note }
    public var errorDescription: String? { note }
}
public struct FileKey: Codable, Sendable, Hashable {
    public var inode: UInt64
    public var seconds: Int64
    public var nanos: Int64
    public var owner: UInt32

    public init(inode: UInt64, seconds: Int64, nanos: Int64, owner: UInt32) {
        self.inode = inode; self.seconds = seconds
        self.nanos = nanos; self.owner = owner
    }
    init(_ id: honeybait_identity) {
        self.init(inode: id.inode, seconds: id.seconds, nanos: id.nanos, owner: id.owner)
    }
    var raw: honeybait_identity {
        honeybait_identity(inode: inode, seconds: seconds, nanos: nanos, owner: owner)
    }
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
    /// Stands in for the process of a removal or replacement, which macOS doesn't report.
    public static let unknown = Origin(executable: "", pid: 0, pidVersion: nil, signingID: "",
                                       teamID: "", cdhash: "", platform: false, flags: 0)
    public func isBackground(matching verified: Set<SystemIdentity>) -> Bool {
        platform && trustKey != nil &&
            verified.contains(SystemIdentity(executable: executable, signingID: signingID, cdhash: cdhash))
    }
}
public struct OpenRecord: Codable, Sendable {
    public let delivery: UUID
    public let key: FileKey
    public let openedPath: String
    public let origin: Origin
    public let flags: Int32
    public let time: Date
    public init(key: FileKey, openedPath: String, origin: Origin, flags: Int32, time: Date) {
        self.delivery = UUID(); self.key = key; self.openedPath = openedPath; self.origin = origin; self.flags = flags; self.time = time
    }
}
public enum Category: String, Codable, Hashable, Sendable {
    case unexpected = "Unexpected open", trusted = "Trusted process", background = "System process"
    case removed = "Honeypot removed", replaced = "Honeypot replaced"
    /// The database stores the raw values, so keep them as they are. Activity shows these names.
    public var displayName: String {
        switch self {
        case .unexpected: return "Unexpected access"
        case .background: return "System event"
        case .trusted, .removed, .replaced: return rawValue
        }
    }
    public var alerts: Bool { self == .unexpected || isTamper }
    public var isTamper: Bool { self == .removed || self == .replaced }
}
public enum FileState: String, Hashable, Sendable { case watching = "Watching", paused = "Paused", missing = "Missing", replaced = "Replaced", unavailable = "Unavailable" }
public struct Pot: Identifiable, Sendable, Hashable {
    public let id: String
    public let path: String
    public let key: FileKey
    public let paused: Bool
    public let state: FileState
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }
}
public struct Activity: Identifiable, Sendable, Hashable {
    public let id: String
    public let fileID: String
    public let path: String
    public let openedPath: String
    public let origin: Origin
    public let first: Date
    public let time: Date
    public let count: Int
    public let category: Category
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }
}
public struct Rule: Identifiable, Sendable, Hashable { public let id: String; public let origin: Origin }
public struct Snapshot: Sendable {
    public var pots: [Pot] = []
    public var events: [Activity] = []
    public var rules: [Rule] = []
    public var paused = false
    public var recreatable = 0
    public init() {}
}
public struct Recorded: Sendable {
    public let activity: Activity
    public let notify: Bool
}
