import Foundation

public enum HoneypotPresentation {
    /// Falls back to the path: a recreated default has a new ID.
    public static func honeypot(for event: Activity, in pots: [Pot]) -> Pot? {
        pots.first { $0.id == event.fileID } ?? pots.first { $0.path == event.path }
    }

    /// Lists SSH keys first, then the catalog's types, then other names.
    public static func ordered(_ pots: [Pot]) -> [Pot] {
        pots.map { (rank: rank(of: $0.name), pot: $0) }.sorted { left, right in
            if left.rank != right.rank { return left.rank < right.rank }
            return left.pot.name.localizedStandardCompare(right.pot.name) == .orderedAscending
        }.map(\.pot)
    }
    private static func rank(of name: String) -> Int {
        if name.hasPrefix("id_") { return -1 }
        return Catalog.names.firstIndex { name.hasPrefix($0) } ?? Catalog.names.count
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
