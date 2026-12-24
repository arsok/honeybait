import Foundation

public struct ActivityPresentation: Equatable, Sendable {
    public private(set) var selected: String?
    public private(set) var inspector = false

    public init() {}

    public mutating func select(_ id: String?, currentExists: Bool) {
        if let id {
            // A repeated selection keeps a closed inspector closed.
            guard id != selected else { return }
            selected = id
            inspector = true
        } else if !currentExists {
            clear()
        } else if !inspector {
            // A table layout pass sends a transient nil as the inspector opens, so an open inspector keeps its row.
            selected = nil
        }
    }

    public mutating func reveal(_ id: String) {
        selected = id
        inspector = true
    }

    public mutating func setInspector(_ visible: Bool, currentExists: Bool) {
        inspector = visible && currentExists
    }

    public mutating func reconcile(currentExists: Bool) {
        if !currentExists { clear() }
    }

    public mutating func clear() {
        selected = nil
        inspector = false
    }
}

public enum EmptyActivityWording {
    public static let title = "No unexpected honeypot access"
    public static func steps(monitored: Int) -> [String] {
        let files = monitored == 1 ? "1 fake secret file" : "\(monitored) fake secret files"
        let them = monitored == 1 ? "it" : "them"
        return ["honeybait placed \(files) on this Mac;",
                "Nothing you use should ever open \(them);",
                "If a process does, you get an alert and see it here."]
    }
    public static let test = "Test Alert"
    public static let testing = "Testing…"
}

/// Gathers the alerts of the event's file, matched by ID or path, for the inspector.
public struct OpenHistory: Equatable, Sendable {
    public let first: Date
    public let last: Date
    public let count: Int

    public init(of event: Activity, in events: [Activity]) {
        let shown: Category = event.category == .listing ? .blocked : event.category.stopped ? event.category : .unexpected
        var rows = events.filter { $0.category == shown && ($0.fileID == event.fileID || $0.path == event.path) }
        if event.category == shown && !rows.contains(where: { $0.id == event.id }) { rows.append(event) }
        if rows.isEmpty { rows = [event] }
        var first = rows[0].first, last = rows[0].time, count = 0
        for row in rows {
            first = min(first, row.first)
            last = max(last, row.time)
            count += row.count
        }
        self.first = first
        self.last = last
        self.count = count
    }
}
