/// Shows one callout at a time. Later ones wait in arrival order, so a burst never replaces the callout the user is reading.
public struct WarningQueue: Equatable, Sendable {
    public private(set) var ids: [String] = []
    /// Keeps the current callout and the newest waiting ones. Activity still lists the dropped ones.
    public static let limit = 50

    public init() {}

    public mutating func enqueue(_ new: [String]) {
        for id in new where !ids.contains(id) { ids.append(id) }
        if ids.count > Self.limit { ids.removeSubrange(1...(ids.count - Self.limit)) }
    }
    public func current(in shown: Set<String>) -> String? { ids.first(where: shown.contains) }
    public func waiting(in shown: Set<String>) -> Int { max(0, ids.filter(shown.contains).count - 1) }
    public mutating func dismiss(_ id: String) { ids.removeAll { $0 == id } }
    public mutating func prune(keeping shown: Set<String>) {
        if ids.contains(where: { !shown.contains($0) }) { ids.removeAll { !shown.contains($0) } }
    }
    public mutating func clear() { ids = [] }
}
