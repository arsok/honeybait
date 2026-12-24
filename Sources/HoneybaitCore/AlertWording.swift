public enum AlertWording {
    public static func title(_ category: Category) -> String {
        switch category {
        case .unexpected, .trusted, .background: return "Unexpected honeypot access"
        case .blocked, .listing: return "macOS blocked honeypot access"
        case .change: return "Attempt to change a honeypot"
        case .rename: return "Attempt to rename a honeypot"
        case .delete: return "Attempt to delete a honeypot"
        }
    }
    /// Names neither the file nor the process.
    public static func notification(_ category: Category) -> String {
        let event: String
        switch category {
        case .unexpected, .trusted, .background: event = "A monitored file was opened for reading."
        case .blocked, .listing: event = "macOS stopped a process from accessing a monitored file."
        case .change: event = "A process tried to change a monitored file."
        case .rename: event = "A process tried to rename a monitored file."
        case .delete: event = "A process tried to delete a monitored file."
        }
        return event + " Open Activity for details."
    }
    public static func callout(_ event: Activity) -> String {
        let file = event.name
        let known = event.origin == .unknown ? nil : event.origin.name
        let process = known ?? "A process"
        switch event.category {
        case .unexpected, .trusted, .background: return "\(process) opened \(file)."
        case .blocked, .listing: return "macOS stopped \(known ?? "a process") from accessing \(file)."
        case .change: return "\(process) tried to change \(file)."
        case .rename: return "\(process) tried to rename \(file)."
        case .delete: return "\(process) tried to delete \(file)."
        }
    }
}
