#if DEBUG
import Foundation

extension Snapshot {
    public static var designPreview: Snapshot {
        var result = Snapshot()
        let names = ["wallet-private-key.export.txt", "id_ed25519.backup", "logins.backup.json", "long-server-credential-backup.pem"]
        result.pots = names.enumerated().map { index, name in
            Pot(id: "preview-file-\(index)", path: "/Users/preview/secrets/\(name)",
                key: FileKey(inode: UInt64(index + 1), seconds: 0, nanos: 0, owner: 501),
                paused: index == 2, state: index == 2 ? .paused : .watching)
        }
        let editor = Origin(executable: "/System/Applications/TextEdit.app/Contents/MacOS/TextEdit",
                            pid: 92800, pidVersion: 1, signingID: "com.apple.TextEdit", teamID: "", cdhash: String(repeating: "a", count: 40), platform: true, flags: 1)
        let background = Origin(executable: "/System/Library/CoreServices/CoreServicesUIAgent.app/Contents/MacOS/CoreServicesUIAgent",
                                pid: 123, pidVersion: 1, signingID: "com.apple.CoreServicesUIAgent", teamID: "", cdhash: "", platform: true, flags: 0)
        let time = Date(timeIntervalSince1970: 1795698000)
        result.events = result.pots.enumerated().map { index, pot in
            Activity(id: "preview-event-\(index)", fileID: pot.id, path: pot.path, openedPath: pot.path,
                     origin: index == 1 ? background : editor, first: time.addingTimeInterval(-30),
                     time: time.addingTimeInterval(Double(-index)), count: index + 1,
                     category: index == 1 ? .background : .unexpected)
        }
        return result
    }
}
#endif
