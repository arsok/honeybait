import Foundation
import Security
import Darwin
import HoneybaitCore

public enum Phase: String, Codable, Sendable {
    case connecting = "Connecting", monitoring = "Monitoring", paused = "Paused"
    case unavailable = "Monitor Unavailable"
}
public struct Configuration: Sendable {
    public let mach: String, appID: String, build: String
    public init() {
        let bundle = Bundle.main
        func field(_ key: String) -> String { bundle.object(forInfoDictionaryKey: key) as? String ?? "" }
        mach = field("HoneybaitMachService"); appID = field("HoneybaitAppID")
        build = field("HoneybaitBuild")
    }
    public var valid: Bool {
        !build.isEmpty &&
        appID.range(of: "^[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)+$", options: .regularExpression) != nil &&
        mach == appID + ".daemon"
    }
    public var installedRoot: URL {
        URL(fileURLWithPath: "/Library/PrivilegedHelperTools", isDirectory: true).appendingPathComponent(mach, isDirectory: true)
    }
    public var installedApp: URL { installedRoot.appendingPathComponent("honeybait.app", isDirectory: true) }
    public var launchPlist: URL { URL(fileURLWithPath: "/Library/LaunchDaemons/" + mach + ".plist") }

    public static func hash(of url: URL? = nil) throws -> String {
        var image: SecStaticCode?, code: SecCode?, info: CFDictionary?
        if let url {
            guard SecStaticCodeCreateWithPath(url as CFURL, [], &image) == errSecSuccess else { throw Issue("Cannot read the background service's signature.") }
        } else {
            guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
                  SecCodeCopyStaticCode(code, [], &image) == errSecSuccess else { throw Issue("Cannot read app signature.") }
        }
        guard let image, SecStaticCodeCheckValidity(image, [], nil) == errSecSuccess,
              SecCodeCopySigningInformation(image, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any], let hash = info[kSecCodeInfoUnique as String] as? Data,
              hash.count == 20 else { throw Issue("Invalid code signature.") }
        let hex = hash.hex
        if let code {
            var req: SecRequirement?
            guard SecRequirementCreateWithString(expression(hex) as CFString, [], &req) == errSecSuccess,
                  let req, SecCodeCheckValidity(code, [], req) == errSecSuccess else { throw Issue("Quit and reopen honeybait.") }
        }
        return hex
    }
    private static func expression(_ hex: String) -> String { "cdhash H\"\(hex)\"" }
    public static func trustedPath(_ url: URL, directory: Bool) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return st.st_uid == 0 && st.st_mode & 0o022 == 0 &&
            (st.st_mode & mode_t(S_IFMT)) == mode_t(directory ? S_IFDIR : S_IFREG)
    }
    private var clientPin: URL { installedRoot.appendingPathComponent("client.cdhash") }
    public func installedClientHash() throws -> String {
        let pin = clientPin
        guard valid, Self.trustedPath(installedRoot.deletingLastPathComponent(), directory: true),
              Self.trustedPath(installedRoot, directory: true), Self.trustedPath(pin, directory: false),
              let value = try? String(contentsOf: pin, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              value.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil else { throw Issue("honeybait isn't allowed to use the background service yet. Enable it again on the Setup tab.") }
        return value
    }
    /// Lets the pinned app name the one that replaces it, so an update keeps the service and needs no password.
    public func pinClient(_ hex: String) throws {
        guard valid, hex.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil,
              Self.trustedPath(installedRoot, directory: true) else { throw Issue("Invalid client hash.") }
        let staged = installedRoot.appendingPathComponent(".client.cdhash." + UUID().uuidString)
        guard FileManager.default.createFile(atPath: staged.path, contents: Data((hex + "\n").utf8),
                                             attributes: [.posixPermissions: 0o644]) else { throw Issue("Cannot write the client hash.") }
        guard rename(staged.path, clientPin.path) == 0 else {
            try? FileManager.default.removeItem(at: staged)
            throw Issue("Cannot write the client hash.")
        }
    }
    public func requirement(forServer: Bool) throws -> String {
        guard valid else { throw Issue("Open the packaged honeybait.app.") }
        // The app accepts only the installed service, and the service accepts only the pinned app.
        if forServer {
            guard Self.trustedPath(installedApp, directory: true) else { throw Issue("Enable the background service.") }
            return Self.expression(try Self.hash(of: installedApp))
        }
        return Self.expression(try installedClientHash())
    }
}
public struct Request: Codable, Sendable {
    /// Bump on every change to the background service: a different number makes honeybait install the service again.
    public static let protocolVersion = 8
    public static let sizeLimit = 8 << 20
    public var version = Request.protocolVersion
    public let revision: UUID
    /// Nil when the service already serves this revision.
    public let decoys: [Decoy]?
    public let paused: Bool
    public let acknowledgement: UUID?
    public let successor: String?
    public init(revision: UUID, decoys: [Decoy]?, paused: Bool, acknowledgement: UUID?, successor: String? = nil) {
        self.revision = revision; self.decoys = decoys; self.paused = paused
        self.acknowledgement = acknowledgement; self.successor = successor
    }
}
public struct Reply: Codable, Sendable {
    public var version = Request.protocolVersion
    public var revision: UUID
    /// The revision in the honeypot folder. Nil until the service gets its honeypots.
    public var served: UUID?
    /// The name of the honeypot folder in the user's home. Nil until the service mounts it.
    public var folder: String?
    public var phase: Phase, note: String, lost: UInt64
    public var events: [AccessRecord]
    public var batch: UUID?
    public init(revision: UUID, served: UUID?, folder: String?, phase: Phase, note: String,
                lost: UInt64, events: [AccessRecord], batch: UUID?) {
        self.revision = revision; self.served = served; self.folder = folder; self.phase = phase
        self.note = note; self.lost = lost; self.events = events; self.batch = batch
    }
}
@objc(HoneybaitMonitorChannel) public protocol MonitorChannel {
    func exchange(_ data: Data, withReply reply: @escaping (Data) -> Void)
}
