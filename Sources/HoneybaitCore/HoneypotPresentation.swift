import Foundation

public enum HoneypotPresentation {
    /// Falls back to the path: a recreated default has a new ID.
    public static func honeypot(for event: Activity, in pots: [Pot]) -> Pot? {
        pots.first { $0.id == event.fileID } ?? pots.first { $0.path == event.path }
    }

    public struct Status: Equatable, Sendable {
        public let title: String
        public let symbol: String
        public let help: String?
        public static let active = Status(title: "Active", symbol: "checkmark.circle", help: nil)
    }

    /// Shows Starting… until the monitor confirms that it serves this file.
    public static func status(turnedOff: Bool, confirmed: Bool, monitoringPaused: Bool = false) -> Status {
        if turnedOff {
            return Status(title: "Inactive", symbol: "pause.circle",
                          help: "Turned off. Choose Turn Honeypot On to monitor it.")
        }
        if monitoringPaused {
            return Status(title: "Inactive", symbol: "pause.circle",
                          help: "Monitoring is paused. Resume to monitor this honeypot.")
        }
        return confirmed ? .active : Status(title: "Starting…", symbol: "circle.dotted", help: nil)
    }
}
