enum ServiceStatus: Equatable, Sendable {
    case unverified, notRegistered, granted, checking, unavailable
}

enum NotificationStatus: Equatable, Sendable {
    case unverified, notRequested, granted, denied
}

/// Runs one poll at a time and merges the options of polls asked for meanwhile.
@MainActor final class PollQueue {
    struct Options: Equatable {
        var retry = false
        var foregroundRefresh = false

        func merged(with other: Options) -> Options {
            Options(retry: retry || other.retry,
                    foregroundRefresh: foregroundRefresh || other.foregroundRefresh)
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
    case startup, unverified, outdated, silent, monitor, access
}

/// Notifications come after setup: the app asks for them once monitoring works.
enum SetupAction: Equatable {
    case enableService, resumeSetup, retryMonitoring, askForFolder

    var title: String {
        switch self {
        case .enableService: "Enable Background Service"
        case .resumeSetup: "Resume Setup"
        case .retryMonitoring, .askForFolder: "Try Again"
        }
    }

    static func next(background: ServiceStatus, folder: FolderAccess, paused: Bool) -> Self? {
        guard background != .checking else { return nil }
        if background != .granted { return .enableService }
        if paused { return .resumeSetup }
        return folder == .denied ? .askForFolder : nil
    }
}

/// Reconnects a failed monitor after a cooldown and leaves a starting or healthy one alone.
enum ReconnectPolicy {
    static func reconnect(retry: Bool, paused: Bool, registered: Bool, verified: Bool, starting: Bool,
                          failed: Bool, foregroundRefresh: Bool, cooldownElapsed: Bool) -> Bool {
        guard !retry, !paused, registered, !verified, !starting else { return false }
        return failed && (foregroundRefresh || cooldownElapsed)
    }
}

/// After a verified setup, one lost reply is a reconnect: the monitor's session can end while the app is in the background.
/// For startWindow seconds after a launch or an install, a missing reply keeps Checking…: launchd's first start can outlast one 5 s request.
enum ConnectionMissPolicy {
    static let startWindow: Double = 60
    static func tolerate(previouslyVerified: Bool, starting: Bool, registered: Bool, paused: Bool,
                         replied: Bool, misses: Int) -> Bool {
        registered && !replied && (starting || (!paused && previouslyVerified && misses == 0))
    }
}

/// A fresh launch starts the monitor once more before it shows a failure.
enum StartupCheck {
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

/// Opens a new build on setup, unless the build before it handed the background service over.
enum LaunchWorkspace {
    static func opens(remembered: String?, build: String, valid: Bool) -> Bool {
        valid && remembered == build
    }
}
