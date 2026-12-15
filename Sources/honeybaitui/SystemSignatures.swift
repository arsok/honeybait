import Foundation
import Security
import honeybaitcore
import os

/// Runs as the logged-in user, since the root helper has no call that reads paths.
enum SystemSignatures {
    private static let log = Logger(subsystem: "honeybait", category: "system-readers")
    private static let metadata = "/System/Library/Frameworks/CoreServices.framework/Frameworks/Metadata.framework/Versions/A/Support/"
    /// Apple binaries that open files as a side effect of browsing, indexing or previewing.
    static let readers = [
        "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder",
        "/System/Library/CoreServices/CoreServicesUIAgent.app/Contents/MacOS/CoreServicesUIAgent",
        "/System/Library/Frameworks/QuickLookThumbnailing.framework/Support/com.apple.quicklook.ThumbnailsAgent",
        "/System/Library/PrivateFrameworks/QuickLookThumbnailing.framework/Support/com.apple.quicklook.ThumbnailsAgent",
        "/System/Library/ExtensionKit/Extensions/TextThumbnailExtension.appex/Contents/MacOS/TextThumbnailExtension",
        "/usr/sbin/filecoordinationd",
        metadata + "mds", metadata + "mdworker_shared", metadata + "mdworker", metadata + "mdwrite",
    ]
    /// Collects the hashes of every slice: the kernel reports the code directory it used, which is not always the first.
    static func read() -> Set<SystemIdentity> {
        var apple: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple" as CFString, [], &apple) == errSecSuccess, let apple else { return [] }
        var identities = Set<SystemIdentity>()
        var missing = [String]()
        for path in readers {
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            var found = false
            for architecture in [nil, "arm64e", "arm64", "x86_64"] as [String?] {
                var attributes: [String: Any] = [:]
                if let architecture { attributes[kSecCodeAttributeArchitecture as String] = architecture }
                var code: SecStaticCode?, info: CFDictionary?
                guard SecStaticCodeCreateWithPathAndAttributes(url as CFURL, [], attributes as CFDictionary, &code) == errSecSuccess,
                      let code, SecStaticCodeCheckValidity(code, [], apple) == errSecSuccess,
                      SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
                      let values = info as? [String: Any], let signer = values[kSecCodeInfoIdentifier as String] as? String
                else { continue }
                var hashes = [Data]()
                if let unique = values[kSecCodeInfoUnique as String] as? Data { hashes.append(unique) }
                if let all = values[kSecCodeInfoCdHashes as String] as? [Data] { hashes += all }
                for hash in hashes where hash.count >= 20 {
                    let hex = hash.prefix(20).map { String(format: "%02x", $0) }.joined()
                    for spelling in Set([path, url.path]) {
                        identities.insert(SystemIdentity(executable: spelling, signingID: signer, cdhash: hex))
                        found = true
                    }
                }
            }
            if !found { missing.append(path) }
        }
        if !missing.isEmpty {
            log.notice("Could not verify installed system readers: \(missing.joined(separator: ", "), privacy: .public)")
        }
        return identities
    }

    /// Checks that the on-disk slice with the reported hash chains to Apple and carries the reported signing ID and team.
    /// The kernel already checked the pages against that hash, so this skips hashing them again.
    static func signedThroughApple(_ origin: Origin) -> Bool {
        let requirementText: String
        if origin.platform {
            requirementText = "anchor apple"
        } else {
            // Check the format before the Team ID goes into the requirement text.
            guard origin.teamID.utf8.count == 10,
                  origin.teamID.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else { return false }
            requirementText = "anchor apple generic and (certificate leaf[field.1.2.840.113635.100.6.1.9] exists" +
                " or certificate leaf[subject.OU] = \"\(origin.teamID)\")"
        }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        let url = URL(fileURLWithPath: origin.executable)
        let flags = SecCSFlags(rawValue: kSecCSDoNotValidateExecutable | kSecCSDoNotValidateResources)
        for architecture in [nil, "arm64e", "arm64", "x86_64"] as [String?] {
            var attributes: [String: Any] = [:]
            if let architecture { attributes[kSecCodeAttributeArchitecture as String] = architecture }
            var code: SecStaticCode?, info: CFDictionary?
            guard SecStaticCodeCreateWithPathAndAttributes(url as CFURL, [], attributes as CFDictionary, &code) == errSecSuccess,
                  let code, SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess,
                  SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
                  let values = info as? [String: Any],
                  values[kSecCodeInfoIdentifier as String] as? String == origin.signingID
            else { continue }
            let team = values[kSecCodeInfoTeamIdentifier as String] as? String ?? ""
            guard team == origin.teamID else { continue }
            var hashes = [Data]()
            if let unique = values[kSecCodeInfoUnique as String] as? Data { hashes.append(unique) }
            if let all = values[kSecCodeInfoCdHashes as String] as? [Data] { hashes += all }
            for hash in hashes where hash.count >= 20 {
                if hash.prefix(20).map({ String(format: "%02x", $0) }).joined() == origin.cdhash { return true }
            }
        }
        log.notice("Signature of a trusted app's new build was not confirmed: \(origin.executable, privacy: .public)")
        return false
    }
}
