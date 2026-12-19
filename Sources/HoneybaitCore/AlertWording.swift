public enum AlertWording {
    public static func title(_ category: Category) -> String {
        switch category {
        case .removed: return "Honeypot removed"
        case .replaced: return "Honeypot replaced"
        case .unexpected, .trusted, .background: return "Unexpected honeypot access"
        }
    }
    /// Names neither the file nor the process.
    public static func notification(_ category: Category) -> String {
        switch category {
        case .removed: return "A process deleted or moved a honeypot. Open Activity for details."
        case .replaced: return "A process replaced a honeypot with another file. Open Activity for details."
        case .unexpected, .trusted, .background: return "A monitored file was opened for reading. Open Activity for details."
        }
    }
    public static func callout(_ event: Activity) -> String {
        switch event.category {
        case .removed: return "A process deleted or moved \(event.name)."
        case .replaced: return "A process replaced \(event.name)."
        case .unexpected, .trusted, .background: return "\(event.origin.name) opened \(event.name)."
        }
    }
    /// Returns Unknown for a removal or replacement: the file check that finds them sees no process.
    public static func process(_ event: Activity) -> String {
        event.category.isTamper ? "Unknown" : event.origin.name
    }
    public static func tamperNote(_ category: Category, placedAgain: Bool) -> String? {
        let unknown = "honeybait can't tell which process did this."
        switch category {
        case .removed: return placedAgain ? unknown + " It placed the honeypot again." : unknown
        case .replaced: return unknown + " It left the new file alone."
        case .unexpected, .trusted, .background: return nil
        }
    }
}
