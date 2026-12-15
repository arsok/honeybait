import Foundation

public enum HoneypotPresentation {
    /// Lists only present, unchanged files; the store repairs or releases the rest.
    public static func isListed(_ state: FileState) -> Bool { state == .watching || state == .paused }

    /// Falls back to the path: a safe save places the honeypot again under a new ID.
    public static func honeypot(for event: Activity, in pots: [Pot]) -> Pot? {
        let listed = pots.filter { isListed($0.state) }
        return listed.first { $0.id == event.fileID } ?? listed.first { $0.path == event.path }
    }

    public static func folderLine(_ path: String, defaultFolder: URL, home: URL) -> String? {
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.path
        guard folder != defaultFolder.standardizedFileURL.path else { return nil }
        let homePath = home.standardizedFileURL.path
        if folder == homePath { return "~" }
        if folder.hasPrefix(homePath + "/") { return "~" + String(folder.dropFirst(homePath.count)) }
        return folder
    }

    public struct Status: Equatable, Sendable {
        public let title: String
        public let symbol: String
        public let help: String?
    }

    /// Shows Starting… until the monitor confirms a watch set with this file.
    public static func status(_ state: FileState, confirmed: Bool, monitoringPaused: Bool = false) -> Status {
        switch state {
        case .watching where monitoringPaused:
            Status(title: "Inactive", symbol: "pause.circle",
                   help: "Monitoring is paused. Resume to monitor this honeypot.")
        case .watching:
            confirmed ? Status(title: "Active", symbol: "checkmark.circle", help: nil)
                      : Status(title: "Starting…", symbol: "circle.dotted", help: nil)
        case .paused, .missing, .replaced, .unavailable:
            Status(title: "Inactive", symbol: "pause.circle",
                   help: "Turned off. Choose Turn Honeypot On to monitor it.")
        }
    }
}
