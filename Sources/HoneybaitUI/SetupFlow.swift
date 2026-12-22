enum ServiceStatus: Equatable, Sendable {
    case unverified, notRegistered, granted, checking, unavailable
}

enum NotificationStatus: Equatable, Sendable {
    case unverified, notRequested, granted, denied, provisional
    var delivers: Bool { self == .granted || self == .provisional }
}

/// Runs one poll at a time and merges the options of polls asked for meanwhile.
@MainActor final class PollQueue {
    struct Options: Equatable {
        var retry = false
        var foregroundRefresh = false
        var accessRefresh = false

        func merged(with other: Options) -> Options {
            Options(retry: retry || other.retry,
                    foregroundRefresh: foregroundRefresh || other.foregroundRefresh,
                    accessRefresh: accessRefresh || other.accessRefresh)
        }
    }

    private(set) var inFlight = false
    private var queued: Options?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func start(_ options: Options) -> Bool {
        guard !inFlight else { queue(options); return false }
        inFlight = true
        return true
    }

    func queue(_ options: Options = Options()) {
        queued = (queued ?? Options()).merged(with: options)
    }

    func finish() -> Options? {
        inFlight = false
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume() }
        let next = queued
        queued = nil
        return next
    }

    func waitForIdle() async {
        while inFlight { await withCheckedContinuation { waiters.append($0) } }
    }
}

/// Lists the failures that send the window to setup. An alert reports each one once.
enum SetupProblem: Equatable {
    case startup, unverified, silent, monitor
}

/// Notifications come after setup: the app asks for them once monitoring works.
enum SetupAction: Equatable {
    case enableService, resumeSetup, allowAccess, retryMonitoring

    var title: String {
        switch self {
        case .enableService: "Enable Background Service"
        case .resumeSetup: "Resume Setup"
        case .allowAccess: "Open System Settings"
        case .retryMonitoring: "Try Again"
        }
    }

    static func next(background: ServiceStatus, complete: Bool, busy: Bool, paused: Bool) -> Self? {
        guard !busy, background != .checking else { return nil }
        if background != .granted { return .enableService }
        if complete { return nil }
        return paused ? .resumeSetup : .allowAccess
    }
}

enum AccessRefreshPolicy {
    static func reconnect(retry: Bool, paused: Bool, registered: Bool, verified: Bool,
                          accessGranted: Bool, accessRefresh: Bool, awaitingProbe: Bool,
                          failed: Bool, foregroundRefresh: Bool, cooldownElapsed: Bool) -> Bool {
        guard !retry, !paused, registered, !verified else { return false }
        if accessRefresh && !accessGranted { return true }
        return !awaitingProbe && failed && (foregroundRefresh || cooldownElapsed)
    }
}

/// After a verified setup, one lost reply is a reconnect: the provider's session can end while the app is in the background.
/// For startWindow seconds after a launch or an install, a missing reply keeps Checking…: launchd's first start can outlast one 5 s request.
enum ConnectionMissPolicy {
    static let startWindow: Double = 60
    static func tolerate(previouslyVerified: Bool, starting: Bool, registered: Bool, paused: Bool,
                         replied: Bool, misses: Int) -> Bool {
        registered && !replied && (starting || (!paused && previouslyVerified && misses == 0))
    }
}

enum AccessPresentation {
    static func granted(serviceGranted: Bool, denied: Bool, verified: Bool,
                        pausedVerified: Bool, transitioning: Bool, verifiedBeforePause: Bool) -> Bool {
        serviceGranted && !denied && (verified || pausedVerified || (transitioning && verifiedBeforePause))
    }
}

/// A fresh launch retries the provider once before it shows an access failure.
enum StartupAccessCheck {
    static func shouldRetry(initial: Bool, retried: Bool, installed: Bool,
                            replied: Bool, failed: Bool, paused: Bool) -> Bool {
        initial && !retried && installed && replied && failed && !paused
    }
}

enum MonitoringSetupState: Equatable, Sendable {
    case checking, needsSetup, unavailable, active, paused

    var title: String {
        switch self {
        case .checking: "Checking monitoring status…"
        case .needsSetup: "Monitoring needs setup"
        case .unavailable: "Monitoring status unavailable"
        case .active: "Monitoring active"
        case .paused: "Monitoring paused"
        }
    }

    static func resolve(initial: Bool, verified: Bool, pausedVerified: Bool,
                        background: ServiceStatus, failed: Bool, connecting: Bool) -> Self {
        if initial { return .checking }
        if verified { return .active }
        if pausedVerified { return .paused }
        if failed || background == .unavailable || background == .unverified { return .unavailable }
        if background == .notRegistered { return .needsSetup }
        if connecting || background == .checking { return .checking }
        return .needsSetup
    }
}

/// After a System Settings visit, a grant counts once a reply to a new revision verifies it.
enum AccessReturnPolicy {
    static func revalidate(awaitingReturn: Bool, visitedSettings: Bool, previouslyVerified: Bool) -> Bool {
        awaitingReturn || (visitedSettings && previouslyVerified)
    }
    /// Keeps a quick return on the visible hand-off: a grant finishes setup in the background only after this many seconds away.
    static let backgroundFinishDelay: Double = 10
}

/// Opens a new build on setup, unless the build before it handed the background service over.
enum LaunchWorkspace {
    static func opens(remembered: String?, build: String, valid: Bool) -> Bool {
        valid && remembered == build
    }
}
