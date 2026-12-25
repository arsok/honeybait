import Foundation
import Darwin

/// Links in ~/.ssh that lead to honeypots, because a thief looks for keys there.
public enum KeyLinks {
    static let keys = ["id_ed25519", "id_rsa"]
    /// ssh opens the bare names by itself, and each open would alert.
    static let endings = ["_new", "_work", "_github", "_backup"]

    /// Keeps one link to each monitored key in `folder`, removes the others and returns the links by honeypot path.
    public static func update(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                              folder: String, monitored: Set<String>) -> [String: String] {
        let ssh = home.path + "/.ssh"
        guard kind(of: ssh) == .typeDirectory else { return [:] }
        var links = [String: String]()
        for key in keys {
            let honeypot = folder + "/" + key
            let candidates = endings.map { ssh + "/" + key + $0 }
            let link = candidates.first { destination(of: $0) == honeypot }
            if monitored.contains(honeypot) { links[honeypot] = link ?? create(to: honeypot, at: candidates) }
            else if let link { unlink(link) }
        }
        return links
    }
    /// Takes the first name that no key uses.
    private static func create(to honeypot: String, at candidates: [String]) -> String? {
        candidates.first {
            kind(of: $0) == nil && kind(of: $0 + ".pub") == nil &&
                (try? FileManager.default.createSymbolicLink(atPath: $0, withDestinationPath: honeypot)) != nil
        }
    }
    /// Reads the item itself. Following a link would open the honeypot folder.
    private static func kind(of path: String) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
    }
    private static func destination(of path: String) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: path)
    }
}
