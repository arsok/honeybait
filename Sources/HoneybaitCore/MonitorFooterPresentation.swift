public struct MonitorFooterPresentation: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case checking, setup, monitoring, paused
    }
    public enum Action: Equatable, Sendable {
        case setup, pause, resume
    }
    public let status: Status
    public let action: Action
    public let enabled: Bool
    public let busy: Bool

    public var statusTitle: String {
        switch status {
        case .checking: "Checking…"
        case .setup: "Setup required"
        case .monitoring: "Monitoring active"
        case .paused: "Monitoring paused"
        }
    }
    public var statusSymbol: String {
        switch status {
        case .checking: "clock"
        case .setup: "info.circle"
        case .monitoring: "checkmark.circle.fill"
        case .paused: "pause.circle"
        }
    }

    /// Keeps the last state during a quiet re-check, since access is almost always still granted.
    public init(initialCheck: Bool, configured: Bool, transitioning: Bool,
                retrying: Bool, displayedPaused: Bool, verified: Bool,
                pausedVerified: Bool, canPause: Bool, canResume: Bool,
                quietRecheck: Bool = false) {
        busy = transitioning || retrying
        if initialCheck {
            status = .checking; action = .setup; enabled = false
        } else if !configured {
            status = .setup; action = .setup; enabled = false
        } else {
            action = displayedPaused ? .resume : .pause
            if transitioning {
                // Keep the last status and the enabled look; the action handler drops duplicate taps.
                status = displayedPaused ? .paused : .monitoring
                enabled = true
            } else if quietRecheck && !verified && !pausedVerified {
                status = displayedPaused ? .paused : .monitoring
                enabled = true
            } else {
                status = pausedVerified ? .paused : (verified ? .monitoring : .checking)
                enabled = !retrying && (displayedPaused ? canResume : canPause)
            }
        }
    }

    /// Shows Resuming… only: a pause confirms in well under a second, a resume needs a new subscription and grant.
    public static func pendingTitle(pauseTarget: Bool?, resumeChecking: Bool) -> String? {
        pauseTarget == false || resumeChecking ? "Resuming…" : nil
    }
}
