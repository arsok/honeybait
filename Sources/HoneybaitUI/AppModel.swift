import AppKit
import SwiftUI
@preconcurrency import UserNotifications
import OSLog
import HoneybaitCore
import HoneybaitIPC

enum SectionName: String, CaseIterable, Identifiable {
    case activity = "Activity", pots = "Honeypots", about = "About"
    var id: Self { self }
}
struct ServiceSilence: LocalizedError {
    let errorDescription: String? = "The background service didn't respond."
}
@MainActor final class AppModel: ObservableObject {
    @Published var section: SectionName? = .activity {
        didSet {
            guard let from = oldValue, let to = section, from != to,
                  let a = SectionName.allCases.firstIndex(of: from),
                  let b = SectionName.allCases.firstIndex(of: to) else { return }
            movingRight = b > a
            cameFromAbout = from == .about
        }
    }
    @Published private(set) var movingRight = true
    @Published private(set) var cameFromAbout = false
    @Published private(set) var initialCheck = true { didSet { updateMenu() } }
    var launchCheckShown: Bool { initialCheck && !workspaceShown }
    /// True once `data` holds the store's first snapshot, so Activity never opens empty and then fills.
    @Published private(set) var loaded = false
    @Published private var verifiedRevision: UUID?
    /// The watch set the monitor last acknowledged.
    @Published private var confirmedKeys = Set<FileKey>()
    /// Rows in this set keep their status through a quiet re-check instead of flashing Starting….
    private var recheckedKeys = Set<FileKey>()
    @Published private(set) var recreating = false
    private var hasVerifiedSetup = false
    private var connectionMisses = 0
    /// Nil once the service replies or the start window ends.
    private var serviceStartDeadline: Date?
    /// True from the first missed reply in the start window until the service replies.
    @Published private(set) var slowStart = false
    private var pauseTarget: Bool?
    @Published var data = Snapshot() { didSet { if data.paused && !oldValue.paused { forgetWorkspace() } } }
    @Published var phase = Phase.connecting { didSet { updateMenu() } }
    @Published var fda = Grant.unknown { didSet { updateMenu() } }
    @Published var background = ServiceStatus.unverified { didSet { updateMenu() } }
    @Published var notifications = NotificationStatus.unverified
    @Published var note = "Connecting to the background service."
    private let log = Logger(subsystem: "com.qbutton.honeybait", category: "Monitoring")
    private var probe: (url: URL, key: FileKey)?
    private var lastReply: Date?
    private var providerLosses: UInt64 = 0
    private var lastReconnect = Date.distantPast
    private var awaitingProbe = false
    private var seededThisRun = false
    /// Set on Resume, so the next file check repairs changes made while paused without alerting.
    private var tamperQuiet = false
    private var fileCheckFailures = 0
    private var startupAccessRetried = false
    private var notificationPromptAttempted = false
    private var activityEpoch: UInt64 = 0
    @Published private(set) var clearingActivity = false
    @Published private(set) var resumeChecking = false
    @Published private var activityPresentation = ActivityPresentation()
    var selected: String? { activityPresentation.selected }
    var inspector: Bool {
        get { activityPresentation.inspector }
        set { updateActivityPresentation { $0.setInspector(newValue, currentExists: chosen != nil) } }
    }
    @Published var message: String?
    @Published private(set) var warnings = WarningQueue()
    private var alertIDs: Set<String> { Set(data.events.lazy.filter { $0.category.alerts }.map(\.id)) }
    var warningEvent: Activity? {
        guard let id = warnings.current(in: alertIDs) else { return nil }
        return data.events.first { $0.id == id }
    }
    var waitingWarnings: Int { warnings.waiting(in: alertIDs) }
    func dismissWarning() { if let id = warningEvent?.id { warnings.dismiss(id) } }
    @Published var retrying = false { didSet { updateMenu() } }
    /// Holds the monitor's reason for a failure until it works, stops answering or a retry starts.
    @Published private var monitorFailure: String?
    @Published private(set) var authorizationDeclines = 0
    @Published private(set) var startupFailure: String?
    @Published private(set) var checkingStatus = false
    @Published private(set) var serviceConnectionFailed = false { didSet { updateMenu() } }
    @Published private(set) var serviceConnected = false
    var setupBackground: ServiceStatus {
        guard background == .granted else { return background }
        if serviceConnectionFailed { return .unavailable }
        if serviceConnected { return .granted }
        return .checking
    }
    @Published private(set) var requestingNotifications = false
    @Published private(set) var changingPause = false
    @Published private(set) var verifiedBeforePause = false
    private(set) var store: Store?
    let config = Configuration()
    let driver = Connection()
    private let registrationReader = RegistrationReader()
    private var registrationLoop: Task<Void, Never>?
    private var registrationReading = false
    private var registrationEpoch: UInt64 = 0
    private var registrationRefreshRequested = false
    private var loop: Task<Void, Never>?, revision = UUID(), keys = Set<FileKey>()
    private var launched = false
    private let polls = PollQueue()
    @Published private(set) var awaitingAccessReturn = false { didSet { updateMenu() } }
    /// While true, the footer and menu keep the last status through a quiet re-check.
    @Published var workspaceShown = false { didSet { updateMenu() } }
    /// Shows setup at once, skipping the re-check grace.
    @Published private(set) var serviceRemoved = false
    /// The workspace stays on screen while the app checks access again, and nothing visible changes.
    var quietRecheck: Bool {
        workspaceShown && !canUseApp && !changingPause && !resumeChecking && !retrying
    }
    private static let workspaceBuildKey = "workspaceBuild"
    var opensWorkspace: Bool {
        LaunchWorkspace.opens(remembered: UserDefaults.standard.string(forKey: AppModel.workspaceBuildKey),
                              build: config.build, valid: config.valid)
    }
    private func rememberWorkspace() {
        guard config.valid, UserDefaults.standard.string(forKey: AppModel.workspaceBuildKey) != config.build else { return }
        UserDefaults.standard.set(config.build, forKey: AppModel.workspaceBuildKey)
    }
    func forgetWorkspace() {
        guard UserDefaults.standard.object(forKey: AppModel.workspaceBuildKey) != nil else { return }
        UserDefaults.standard.removeObject(forKey: AppModel.workspaceBuildKey)
    }
    private var returningFromAccessSettings = false
    private var systemSettingsVisited = false
    private var settingsVisit: Date?, sessionStart = Date.distantPast
    private var ticks = 0, lastAttempt = Date.distantPast
    private var acknowledgement: UUID?, pendingShow: String?
    /// Holds this build's pin during a hand-off. Polls stop meanwhile, because a reconnect would cut it off.
    private var ownPin: String?
    var raiseWindow: (() -> Void)?
    var closeWindow: (() -> Void)?
    var closeWindowOnAppear = false
    /// Brings the window forward, reopening it only when it is closed or minimized.
    func showWindow() {
        if !NSApp.isActive { NSApp.activate() }
        if !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) { raiseWindow?() }
    }
    static let shared = AppModel()
    var setupVerified: Bool {
        setupBackground == .granted && fda == .granted && phase.live && !data.paused &&
            (verifiedRevision == revision || store == nil) && !changingPause
    }
    /// The provider stops probing Full Disk Access while paused, so this relies on the grant verified before the pause.
    var verifiedPause: Bool {
        data.paused && verifiedBeforePause && setupBackground == .granted && fda != .denied &&
            phase == .paused && !changingPause
    }
    /// A pause stops the subscription and keeps the permission, so show the last verified grant until a failure or denial.
    var displayAccessGranted: Bool {
        AccessPresentation.granted(serviceGranted: setupBackground == .granted, denied: fda == .denied,
                                   verified: setupVerified, pausedVerified: verifiedPause,
                                   transitioning: changingPause, verifiedBeforePause: verifiedBeforePause)
    }
    var canUseApp: Bool { setupVerified || verifiedPause }
    /// A verified setup stays navigable while the monitor pauses, resumes or reconnects.
    var canNavigate: Bool {
        guard !awaitingAccessReturn, background == .granted, fda != .denied, !serviceConnectionFailed else { return false }
        return canUseApp || (hasVerifiedSetup && (changingPause || resumeChecking || phase == .connecting || phase.live))
    }
    var monitoringSetupState: MonitoringSetupState {
        MonitoringSetupState.resolve(initial: initialCheck || checkingStatus,
            verified: setupVerified, pausedVerified: verifiedPause,
            background: setupBackground,
            failed: startupFailure != nil || serviceConnectionFailed ||
                (setupBackground == .granted && phase == .unavailable),
            connecting: phase == .connecting)
    }
    var setupProblem: SetupProblem? {
        if startupFailure != nil { return .startup }
        if initialCheck { return nil }
        if setupBackground == .unverified { return .unverified }
        if serviceConnectionFailed { return .silent }
        return monitorFailure == nil ? nil : .monitor
    }
    func alert(for problem: SetupProblem) -> WindowAlert {
        switch problem {
        case .startup:
            return WindowAlert(title: "honeybait", message: startupFailure, action: "OK")
        case .unverified:
            return WindowAlert(title: "honeybait", message: "The background service status could not be verified.", action: "OK")
        case .silent:
            return WindowAlert(title: "The background service didn't respond.", message: "Enable it again to continue.", action: "OK")
        case .monitor:
            return WindowAlert(title: "honeybait", message: monitorFailure, action: "OK")
        }
    }
    var canEditLocalRecords: Bool { store != nil && !clearingActivity }
    var monitorPendingTitle: String? {
        MonitorFooterPresentation.pendingTitle(pauseTarget: pauseTarget, resumeChecking: resumeChecking)
    }
    var displayedPaused: Bool { pauseTarget.map { !$0 } ?? data.paused }
    var canPauseMonitoring: Bool { setupVerified && store != nil && !changingPause && !retrying }
    var canResumeMonitoring: Bool { data.paused && store != nil && !changingPause && !retrying }
    func navigate(_ destination: SectionName?) {
        let target = destination ?? .activity
        section = target == .pots && !(canNavigate || workspaceShown) ? .activity : target
    }
    private func resetSetupPresentation() {
        hasVerifiedSetup = false
        verifiedRevision = nil
        if !confirmedKeys.isEmpty { recheckedKeys = confirmedKeys }
        confirmedKeys = []
        verifiedBeforePause = false
    }
    #if DEBUG
    func markPreviewStarted(connected: Bool) { serviceConnected = connected; initialCheck = false; loaded = true }
    func showPreviewWarning(_ id: String?) { warnings.clear(); if let id { warnings.enqueue([id]) } }
    #endif
    var chosen: Activity? { data.events.first { $0.id == selected } }
    func clearActivitySelection() { updateActivityPresentation { $0.clear() } }
    func selectActivity(_ id: String?) {
        guard id == nil || data.events.contains(where: { $0.id == id }) else { return }
        updateActivityPresentation { $0.select(id, currentExists: chosen != nil) }
    }
    private func updateActivityPresentation(_ change: (inout ActivityPresentation) -> Void) {
        var next = activityPresentation
        change(&next)
        guard next != activityPresentation else { return }
        // No animation on the table's selection. The inspector animates its own content.
        withTransaction(Transaction(animation: nil)) { activityPresentation = next }
    }
    let menu = MenuState()
    /// Runs at once on setup, service, access and connection changes, and on every registration check for the rest.
    func updateMenu() {
        menu.update(workspaceShown: workspaceShown,
                    honeypotsEnabled: (canNavigate || workspaceShown) && !launchCheckShown,
                    removeEnabled: !retrying && background == .granted)
    }
    func start() {
        guard !launched else { return }; launched = true
        updateMenu()
        startupFailure = nil
        registrationLoop?.cancel()
        registrationLoop = Task {
            while !Task.isCancelled {
                await refreshRegistration()
                updateMenu()
                do { try await Task.sleep(for: .milliseconds(canUseApp ? 1000 : 300)) }
                catch { return }
            }
        }
        loop = Task {
            do {
                let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                    appropriateFor: nil, create: true).appendingPathComponent("honeybait", isDirectory: true)
                let seeds = Catalog.defaultDirectory()
                let opened = try await Task.detached {
                    try Store(root: root, systemIdentities: SystemSignatures.read(), seedDirectory: seeds,
                              refreshSystemIdentities: { SystemSignatures.read() },
                              verifySigner: { SystemSignatures.signedThroughApple($0) })
                }.value
                serviceStartDeadline = Date.now.addingTimeInterval(ConnectionMissPolicy.startWindow)
                store = opened
                probe = try await opened.monitorProbe()
                let issues = try await opened.bootstrap(seed: false)
                if !issues.isEmpty { message = issues.joined(separator: "\n") }
                // A honeypot replaced while honeybait was not running alerts once now.
                await releaseReplaced(opened, recordTamper: true)
                try await refresh(); await permissions()
                if opensWorkspace { recheckedKeys = keys }
                loaded = true
                await announceTamper(opened)
                await sync(retry: true)
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(canUseApp ? 500 : 300))
                    if clearingActivity { continue }
                    ticks += 1
                    if ticks % 8 == 0 { await checkFiles(opened) }
                    if !canUseApp || phase.live || phase == .connecting || awaitingProbe || Date.now.timeIntervalSince(lastAttempt) >= 3 {
                        await sync()
                    }
                }
            } catch is CancellationError { }
            catch { phase = .unavailable; note = error.localizedDescription; startupFailure = error.localizedDescription; initialCheck = false; launched = false }
        }
    }
    func stop() {
        registrationLoop?.cancel(); loop?.cancel()
        Task { await driver.disconnect() }
    }
    private func refreshRegistration() async {
        if registrationReading { registrationRefreshRequested = true; return }
        registrationReading = true
        defer {
            registrationReading = false
            if registrationRefreshRequested {
                registrationRefreshRequested = false
                Task { await refreshRegistration() }
            }
        }
        let status = await registrationReader.status(mach: config.mach)
        guard !Task.isCancelled, status != background else { return }
        registrationEpoch &+= 1
        background = status
        if status == .granted { serviceRemoved = false }
        if status != .granted { serviceConnectionFailed = false; serviceConnected = false; slowStart = false; monitorFailure = nil }
        if status != .granted {
            resetSetupPresentation()
            if fda != .unknown { fda = .unknown }
            verifiedBeforePause = false
            awaitingProbe = false
            let next: Phase = .unavailable
            if phase != next { phase = next }
        }
        if status == .granted {
            // Show the approval now, before the monitor replies.
            Task { await sync(foregroundRefresh: true) }
        }
    }
    func refresh() async throws {
        guard let store else { return }
        let epoch = activityEpoch
        let value = try await store.snapshot()
        guard epoch == activityEpoch else { return }
        let new = Set(value.pots.filter { $0.state == .watching }.map(\.key))
        if new != keys || data.paused != value.paused { revision = UUID(); keys = new }
        if data.pots != value.pots || data.events != value.events || data.rules != value.rules || data.paused != value.paused ||
            data.recreatable != value.recreatable {
            if let id = selected, !value.events.contains(where: { $0.id == id }) {
                // Remove an expired selection in the same nonanimated update.
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    updateActivityPresentation { $0.reconcile(currentExists: false) }
                    data = value
                }
            } else {
                data = value
            }
            var kept = warnings
            kept.prune(keeping: alertIDs)
            if kept != warnings { warnings = kept }
        }
        if canNavigate, let id = pendingShow, value.events.contains(where: { $0.id == id }) { pendingShow = nil; show(id) }
    }
    /// Only a click installs the service, and macOS owns the password prompt.
    func enableBackgroundService() {
        guard !retrying, !changingPause, setupBackground != .granted, setupBackground != .checking else { return }
        guard let store else { return }
        retrying = true
        let configuration = config
        Task {
            defer { retrying = false; Task { await refreshRegistration(); await sync(foregroundRefresh: true) } }
            do {
                // Wait for a bounded in-flight poll before changing the helper.
                await polls.waitForIdle()
                await driver.disconnect()
                try await Task.detached { try ServiceInstaller.run(configuration) }.value
                serviceConnectionFailed = false
                serviceConnected = false
                // Installed and loaded: the signal to wait for its first reply.
                serviceStartDeadline = Date.now.addingTimeInterval(ConnectionMissPolicy.startWindow)
                connectionMisses = 0
                if data.paused && !verifiedPause {
                    try await store.setPaused(false)
                    verifiedBeforePause = false
                    try await refresh()
                }
                await refreshRegistration()
            } catch is AuthorizationCancelled {
                authorizationDeclines &+= 1
            } catch {
                message = error.localizedDescription
                log.error("Service installation failed: \(error.localizedDescription, privacy: .private)")
            }
        }
    }
    func uninstallBackgroundService() {
        guard !retrying, config.valid else { return }
        Task {
            let remove = await WindowAlerts.shared.ask(WindowAlert(
                title: "Remove honeybait's background service?",
                message: "Monitoring will stop. Your honeypot files and activity history will remain.",
                action: "Remove", cancel: "Cancel"))
            guard remove, !retrying, config.valid else { return }
            retrying = true
            let configuration = config
            defer { retrying = false; Task { await refreshRegistration(); await sync() } }
            do {
                await polls.waitForIdle()
                await driver.disconnect()
                try await Task.detached { try ServiceInstaller.run(configuration, remove: true) }.value
                serviceConnectionFailed = false
                serviceConnected = false
                serviceStartDeadline = nil
                serviceRemoved = true
                forgetWorkspace()
                // Setup shows on the first tab: go there, even from About.
                navigate(nil)
                await refreshRegistration()
            } catch is AuthorizationCancelled {
                // Cancelled: the service stays installed and the app reports nothing.
            } catch { message = error.localizedDescription }
        }
    }
    func visitedSystemSettings() {
        systemSettingsVisited = true
        if settingsVisit == nil { settingsVisit = .now }
        // Keep the workspace hidden while the user makes the first grant.
        if !hasVerifiedSetup { awaitingAccessReturn = true }
    }
    func active() {
        let accessRefresh = returningFromAccessSettings
        // A session that started during the visit already proves the new access, so the return needs no second check.
        let proven = settingsVisit.map { sessionStart > $0 && setupVerified } ?? false
        let revalidate = !proven && AccessReturnPolicy.revalidate(awaitingReturn: awaitingAccessReturn,
            visitedSettings: systemSettingsVisited, previouslyVerified: hasVerifiedSetup)
        returningFromAccessSettings = false
        systemSettingsVisited = false
        settingsVisit = nil
        // After a System Settings change a live subscription proves nothing about access, so require a fresh provider.
        if revalidate {
            resetSetupPresentation()
            fda = .unknown
            phase = .connecting
            revision = UUID()
        }
        // Clear the presentation gate only after invalidating the old revision.
        awaitingAccessReturn = false
        // Do not wait for the notification status before starting the monitor check.
        Task { await permissions() }
        Task { await refreshRegistration() }
        Task { await sync(retry: revalidate, foregroundRefresh: true, accessRefresh: accessRefresh) }
    }
    func retryMonitoringStatus() {
        guard !checkingStatus, !retrying else { return }
        if !launched { initialCheck = true; start(); return }
        checkingStatus = true
        Task {
            defer { checkingStatus = false }
            await refreshRegistration()
            await sync(retry: true)
        }
    }
    func openAccessSettings() {
        returningFromAccessSettings = true
        if settingsVisit == nil { settingsVisit = .now }
        if !hasVerifiedSetup { awaitingAccessReturn = true }
        // The root instance of this same signed app runs the session that needs the grant.
        if !settings("com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
                     title: "Privacy & Security → Full Disk Access") {
            returningFromAccessSettings = false
            awaitingAccessReturn = false
            settingsVisit = nil
        }
    }
    private func monitorRequest(acknowledgement: UUID?, successor: String? = nil) -> Request {
        Request(build: config.build, revision: revision, keys: Array(keys), paused: data.paused, acknowledgement: acknowledgement,
                probe: config.experimental && !data.paused ? probe?.key : nil, successor: successor)
    }
    /// Passes the background service to the updated app, so the service keeps running with its Full Disk Access.
    func handOff(to successor: String, enter: (UpdateProgress.Step) -> Void) async throws {
        let deadline = ContinuousClock.now + .seconds(ConnectionMissPolicy.startWindow)
        var service = await driver.presence(monitorRequest(acknowledgement: nil))
        while service == .silent {
            guard ContinuousClock.now < deadline else { throw ServiceSilence() }
            enter(.waiting)
            try await Task.sleep(for: .seconds(1))
            service = await driver.presence(monitorRequest(acknowledgement: nil))
        }
        try Task.checkCancellation()
        enter(.installing)
        guard service == .ready else { return }
        ownPin = try config.installedClientHash()
        await polls.waitForIdle()
        guard await driver.handOff(monitorRequest(acknowledgement: nil, successor: successor)) else { throw ServiceSilence() }
    }
    /// Opens the updated app on Activity when it gets a verified service.
    func carryWorkspace(to build: String) {
        guard ownPin != nil, UserDefaults.standard.string(forKey: AppModel.workspaceBuildKey) == config.build else { return }
        UserDefaults.standard.set(build, forKey: AppModel.workspaceBuildKey)
    }
    /// Returns the background service to this build after a failed update.
    func takeBack() async {
        guard let own = ownPin else { return }
        let returned = await driver.handOff(monitorRequest(acknowledgement: nil, successor: own))
        ownPin = nil
        if !returned { log.error("The background service belongs to the failed update; honeybait asks to enable it again.") }
    }
    private func finishSettingsVisit() {
        returningFromAccessSettings = false
        systemSettingsVisited = false
        settingsVisit = nil
        if awaitingAccessReturn { awaitingAccessReturn = false }
    }
    func sync(retry: Bool = false,
              foregroundRefresh: Bool = false, accessRefresh: Bool = false) async {
        guard let store, !retrying, !clearingActivity, ownPin == nil else { return }
        let options = PollQueue.Options(retry: retry, foregroundRefresh: foregroundRefresh, accessRefresh: accessRefresh)
        guard polls.start(options) else { return }
        let wasLive = phase.live
        // Reconnect a failed provider after a cooldown and let a new provider's probe finish first. Healthy monitoring keeps running.
        let failed = phase == .fda || phase == .unavailable
        let reconnect = AccessRefreshPolicy.reconnect(
            retry: retry, paused: data.paused, registered: background == .granted,
            verified: setupVerified, accessGranted: fda == .granted, accessRefresh: accessRefresh,
            awaitingProbe: awaitingProbe, failed: failed, foregroundRefresh: foregroundRefresh,
            cooldownElapsed: Date.now.timeIntervalSince(lastReconnect) >= 2)
        if retry || reconnect { lastReconnect = .now; sessionStart = .now; awaitingProbe = false; providerLosses = 0 }
        if retry && monitorFailure != nil { monitorFailure = nil }
        defer {
            if let next = polls.finish() {
                Task { await self.sync(retry: next.retry, foregroundRefresh: next.foregroundRefresh,
                                       accessRefresh: next.accessRefresh) }
            }
        }
        let generation = revision
        let registrationAtRequest = registrationEpoch
        let request = monitorRequest(acknowledgement: acknowledgement)
        lastAttempt = .now
        let update = await driver.poll(request, retry: retry, reconnect: reconnect)
        // The helper accepts only this client's read-open of the app's lock file, after it installs the watch set.
        if update.phase == .connecting, update.response != nil, !request.paused,
           config.experimental, let url = probe?.url {
            await Task.detached(priority: .utility) {
                if let file = try? FileHandle(forReadingFrom: url) { try? file.close() }
            }.value
        }
        lastAttempt = .now
        if retry || reconnect { lastReconnect = .now }
        guard generation == revision else { polls.queue(); return }
        if !data.paused && (wasLive && update.response == nil) {
            log.warning("Monitoring connection interrupted; events during the interruption may be missing.")
        }
        if update.response == nil || request.paused { providerLosses = 0 }
        // Re-read a changed registration, so a stale XPC reply never counts as approval.
        if update.status != background { await refreshRegistration() }
        guard generation == revision, registrationAtRequest == registrationEpoch, update.status == background else {
            polls.queue()
            return
        }
        if StartupAccessCheck.shouldRetry(initial: initialCheck, retried: startupAccessRetried,
                                          installed: update.status == .granted, replied: update.response != nil,
                                          failed: update.phase == .fda || update.phase == .unavailable,
                                          paused: request.paused) {
            startupAccessRetried = true
            log.notice("Initial access verification failed; attempting one fresh provider session before showing setup.")
            polls.queue(PollQueue.Options(retry: true))
            return
        }
        let starting = serviceStartDeadline.map { Date.now < $0 } ?? false
        if update.response != nil || !starting { serviceStartDeadline = nil }
        let toleratedMiss = ConnectionMissPolicy.tolerate(previouslyVerified: hasVerifiedSetup, starting: starting,
            registered: update.status == .granted, paused: request.paused,
            replied: update.response != nil, misses: connectionMisses)
        if update.response != nil { connectionMisses = 0 }
        else if update.status == .granted && !request.paused { connectionMisses += 1 }
        if toleratedMiss && starting {
            // Still starting: keep Checking… and let the setup tick ask again, so a failing service sees no tight loop.
            log.notice("Background service has not replied yet; it may still be starting.")
            if !slowStart { slowStart = true }
            if phase != .connecting { phase = .connecting }
            return
        }
        if toleratedMiss {
            // Keep the workspace and its last status until the fresh session replies. Actions stay gated until then.
            log.notice("Monitor reply missing after verification; reconnecting once before reporting a failure.")
            if phase != .connecting { phase = .connecting }
            polls.queue(PollQueue.Options(retry: true))
            return
        }
        if initialCheck && (update.status != .granted || update.phase == .fda || update.phase == .unavailable || update.phase == .paused) {
            initialCheck = false
        }
        if update.response != nil {
            if serviceConnectionFailed { serviceConnectionFailed = false }
            if !serviceConnected { serviceConnected = true }
            if slowStart { slowStart = false }
        } else if update.status == .granted && (update.phase == .unavailable || update.response == nil) {
            if !serviceConnectionFailed { serviceConnectionFailed = true }
            if serviceConnected { serviceConnected = false }
            resetSetupPresentation()
        }
        switch update.response?.phase {
        case .unavailable: if monitorFailure == nil { monitorFailure = update.note }
        // A new provider is starting, so the last failure stands.
        case .connecting: break
        default: if monitorFailure != nil { monitorFailure = nil }
        }
        if verifiedBeforePause && data.paused && (update.status != .granted || update.response?.fda == .denied) {
            verifiedBeforePause = false
        }
        awaitingProbe = update.phase == .connecting
        // On background retries keep the failure on screen while the new provider starts, so it never flashes to Checking….
        let passiveProbe = !retry && awaitingProbe && (phase == .fda || phase == .unavailable)
        // Dropped events keep a subscribed provider on; a failure turns it off.
        let nextPhase: Phase = update.phase == .reduced ? .monitoring : update.phase
        let nextNote = nextPhase.live ? "Monitoring" : update.note
        if !passiveProbe {
            // Publish success only after processing the reply.
            if !nextPhase.live && phase != nextPhase { phase = nextPhase }
            if !nextPhase.live && note != nextNote { note = nextNote }
            if update.response == nil && fda != .unknown { fda = .unknown }
        }
        if let r = update.response {
            if lastReply.map({ Date.now.timeIntervalSince($0) >= 5 }) ?? true { lastReply = .now }
            if !passiveProbe && fda != r.fda { fda = r.fda }
            if r.fda == .denied { resetSetupPresentation() }
            if r.lost > 0 && (providerLosses == 0 || r.lost < providerLosses) {
                log.warning("Provider reported event loss (\(r.lost)); some opens may be missing.")
            }
            providerLosses = r.lost
            do {
                var changed = false
                var alerts = [Activity]()
                for event in r.events {
                    guard let saved = try await store.record(event) else { continue }
                    changed = true
                    if saved.notify { alerts.append(saved.activity) }
                }
                if let batch = r.batch {
                    acknowledgement = batch; polls.queue()
                    if let oldest = r.events.map(\.time).min() {
                        let delay = max(0, Date.now.timeIntervalSince(oldest))
                        log.info("Received \(r.events.count) watched opens; oldest delivery age \(delay, privacy: .public) seconds.")
                    }
                }
                if changed { try await refresh() }
                if !alerts.isEmpty { announce(alerts, store: store) }
                // Do not place new files until required access is actually verified.
                if update.status == .granted && r.fda == .granted && r.phase.live && !data.paused && !seededThisRun {
                    let issues = try await store.seedDefaults(recordTamper: !tamperQuiet)
                    seededThisRun = true
                    if !issues.isEmpty { message = issues.joined(separator: "\n") }
                    try await refresh()
                    await announceTamper(store)
                    if generation != revision { polls.queue() }
                }
                if nextPhase.live && registrationAtRequest == registrationEpoch && background == .granted {
                    if generation == revision && !data.paused {
                        if verifiedRevision != generation { verifiedRevision = generation }
                        let acknowledged = Set(request.keys)
                        if confirmedKeys != acknowledged { confirmedKeys = acknowledged }
                        hasVerifiedSetup = true
                        rememberWorkspace()
                        if let visit = settingsVisit, sessionStart > visit,
                           Date.now.timeIntervalSince(visit) >= AccessReturnPolicy.backgroundFinishDelay { finishSettingsVisit() }
                        if phase != nextPhase { phase = nextPhase }
                        if note != nextNote { note = nextNote }
                        if initialCheck { initialCheck = false }
                        if let id = pendingShow, data.events.contains(where: { $0.id == id }) { show(id) }
                        if !notificationPromptAttempted && canNavigate {
                            notificationPromptAttempted = true
                            Task { await requestNotificationsIfNeeded() }
                        }
                    } else if !data.paused {
                        // Fresh seeds changed the watch set: wait for the monitor to acknowledge it before unlocking setup.
                        if phase != .connecting { phase = .connecting }
                        polls.queue()
                    }
                }
            } catch {
                phase = .unavailable; note = error.localizedDescription
                log.error("Could not process monitor response: \(error.localizedDescription, privacy: .private)")
            }
        }
        // Only the matching daemon reply may finish a pause/resume transition.
        if let target = pauseTarget, request.paused == target && generation == revision {
            let confirmed: Bool
            if target { confirmed = update.response?.phase == .paused }
            else { confirmed = setupBackground == .granted && verifiedRevision == generation && phase.live }
            if confirmed || update.phase == .unavailable || update.phase == .fda || update.response == nil {
                if !confirmed || !target { verifiedBeforePause = false }
                pauseTarget = nil; resumeChecking = false; changingPause = false
            }
        }
    }
    /// Queues each new alert's callout, then sends its notification. The callout needs no notification permission.
    private func announce(_ alerts: [Activity], store: Store) {
        let shown = alertIDs
        let fresh = alerts.filter { $0.category.alerts && shown.contains($0.id) }.sorted { $0.time < $1.time }
        if !fresh.isEmpty { warnings.enqueue(fresh.map(\.id)) }
        let epoch = activityEpoch
        Task { await deliverAlerts(alerts, store: store, epoch: epoch) }
    }
    private func announceTamper(_ store: Store) async {
        let found = await store.takeTamper()
        guard !found.isEmpty else { return }
        do { try await refresh() }
        catch { log.warning("Activity refresh deferred: \(error.localizedDescription, privacy: .private)") }
        announce(found, store: store)
    }
    private func deliverAlerts(_ alerts: [Activity], store: Store, epoch: UInt64) async {
        await permissions()
        guard notifications.delivers else { return }
        for activity in alerts {
            // Check after every wait: the user may have cleared Activity or paused monitoring meanwhile.
            guard !clearingActivity, activityEpoch == epoch, !data.paused,
                  (try? await store.shouldNotify(activity)) == true,
                  !clearingActivity, activityEpoch == epoch else { continue }
            let content = UNMutableNotificationContent()
            content.title = AlertWording.title(activity.category)
            content.body = AlertWording.notification(activity.category)
            content.sound = .default
            content.userInfo = ["activityID": activity.id]
            do {
                try await UNUserNotificationCenter.current().add(.init(identifier: activity.id, content: content, trigger: nil))
                if activityEpoch != epoch {
                    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [activity.id])
                    UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [activity.id])
                }
            } catch { log.error("Notification delivery failed: \(error.localizedDescription, privacy: .private)") }
        }
    }
    func clearActivity() {
        guard canEditLocalRecords, let store, !data.events.isEmpty else { return }
        clearingActivity = true
        activityEpoch &+= 1
        Task {
            defer { clearingActivity = false; Task { await sync() } }
            do {
                // Drain the current UI transaction before deleting the log.
                await polls.waitForIdle()
                try await store.clearActivity()
                activityEpoch &+= 1
                warnings.clear()
                pendingShow = nil
                updateActivityPresentation { $0.clear() }
                UNUserNotificationCenter.current().removeAllDeliveredNotifications()
                UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
                try await refresh()
            } catch { message = error.localizedDescription }
        }
    }
    /// A failure waits for the next pass and never stops monitoring.
    private func releaseReplaced(_ store: Store, recordTamper: Bool) async {
        do { try await store.releaseReplaced(recordTamper: recordTamper) }
        catch { log.warning("Replaced honeypot release deferred: \(error.localizedDescription, privacy: .private)") }
    }
    /// Runs every 8 ticks (about 4 s). A failure waits for the next check, and after three in a row honeybait says so once.
    private func checkFiles(_ store: Store) async {
        await permissions()
        let live = canUseApp && !data.paused
        do {
            if live {
                let repair = try await store.seedDefaults(recordTamper: !tamperQuiet)
                if let issue = repair.first { log.warning("Honeypot repair deferred: \(issue, privacy: .private)") }
            }
            await releaseReplaced(store, recordTamper: live && !tamperQuiet)
            await announceTamper(store)
            let files = try await store.files()
            let recreatable = (try? await store.recreatableCount()) ?? data.recreatable
            if files != data.pots || recreatable != data.recreatable { try await refresh() }
            fileCheckFailures = 0
        } catch {
            fileCheckFailures += 1
            log.error("File check failed (\(self.fileCheckFailures)): \(error.localizedDescription, privacy: .private)")
            if fileCheckFailures == 3 { message = error.localizedDescription }
        }
        if live { tamperQuiet = false }
    }
    /// Newest first, so a honeypot just added is the first row.
    var visiblePots: [Pot] { data.pots.reversed().filter { HoneypotPresentation.isListed($0.state) } }
    @Published var addedPot: String?
    func honeypot(for event: Activity) -> Pot? { HoneypotPresentation.honeypot(for: event, in: data.pots) }
    func status(of pot: Pot) -> HoneypotPresentation.Status {
        let kept = workspaceShown && !setupVerified && recheckedKeys.contains(pot.key)
        return HoneypotPresentation.status(pot.state, confirmed: confirmedKeys.contains(pot.key) || kept,
                                           monitoringPaused: displayedPaused)
    }
    var monitorPresentation: MonitorFooterPresentation {
        MonitorFooterPresentation(initialCheck: launchCheckShown,
            configured: (canNavigate || workspaceShown) && !launchCheckShown,
            transitioning: changingPause || resumeChecking,
            retrying: retrying, displayedPaused: displayedPaused,
            verified: setupVerified, pausedVerified: verifiedPause,
            canPause: canPauseMonitoring, canResume: canResumeMonitoring,
            quietRecheck: quietRecheck && !slowStart)
    }
    var canRecreateHoneypots: Bool { canUseApp && !clearingActivity && !recreating && data.recreatable > 0 }
    func recreateHoneypots() {
        guard canRecreateHoneypots, let store else { return }
        recreating = true
        Task {
            defer { recreating = false }
            do {
                let issues = try await store.recreateDefaults()
                try await refresh(); await sync()
                if !issues.isEmpty { message = issues.joined(separator: "\n") }
            } catch { try? await refresh(); await sync(); message = error.localizedDescription }
        }
    }
    /// Honeypot files need verified monitoring; trust and Activity records need only the store.
    enum Change { case honeypots, records }
    func mutate(_ change: Change = .honeypots, _ work: @escaping @Sendable (Store) async throws -> Void) {
        let allowed: Bool
        switch change {
        case .honeypots: allowed = canUseApp && !clearingActivity
        case .records: allowed = canEditLocalRecords
        }
        guard allowed, let store else { return }
        Task {
            do { try await work(store); try await refresh() }
            catch { try? await refresh(); message = error.localizedDescription }
            await sync()
        }
    }
    func togglePause() {
        let pausing = !data.paused
        guard !clearingActivity, (pausing ? canPauseMonitoring : canResumeMonitoring), let store else { return }
        // Capture the prior verified state before the transition gates actions.
        if pausing { verifiedBeforePause = setupVerified }
        else if verifiedPause { resumeChecking = true }
        if !pausing { tamperQuiet = true }
        pauseTarget = pausing; changingPause = true
        Task {
            do {
                try await store.setPaused(pausing)
                if !pausing {
                    // A resumed provider needs a fresh subscription and grant.
                    fda = .unknown
                    phase = .connecting
                }
                try await refresh()
                await sync(retry: !pausing)
            } catch {
                if !data.paused { verifiedBeforePause = false }
                pauseTarget = nil; resumeChecking = false; changingPause = false
                message = error.localizedDescription
            }
        }
    }
    var canTestAlert: Bool { setupVerified && data.pots.contains { $0.state == .watching } }
    @Published private(set) var testingAlert = false
    /// Has a system tool read a honeypot, so the alert comes through monitoring like any other open.
    func testAlert() {
        guard canTestAlert, !testingAlert else { return }
        let secrets = Catalog.defaultDirectory().standardizedFileURL.path
        let monitored = data.pots.filter { $0.state == .watching }
        // The default folder needs no folder permission.
        let inSecrets = monitored.first { URL(fileURLWithPath: $0.path).deletingLastPathComponent().standardizedFileURL.path == secrets }
        guard let pot = inSecrets ?? monitored.first else { return }
        let path = pot.path
        testingAlert = true
        Task {
            do { try await Task.detached { try AlertTest.read(path) }.value }
            catch { message = error.localizedDescription }
            // The empty page fades out with the first row; stop after 10 s.
            var waited = 0
            while data.events.isEmpty && waited < 20 {
                try? await Task.sleep(for: .milliseconds(500))
                waited += 1
            }
            testingAlert = false
        }
    }
    func show(_ id: String) {
        navigate(.activity)
        if canNavigate && data.events.contains(where: { $0.id == id }) {
            updateActivityPresentation { $0.reveal(id) }
            pendingShow = nil
        }
        else { pendingShow = id; if canNavigate && store != nil { message = "This event is no longer in Activity." } }
        NSApp.activate(); raiseWindow?()
    }
    func permissions() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let status: NotificationStatus
        switch settings.authorizationStatus {
        case .authorized: status = .granted
        case .denied: status = .denied
        case .notDetermined: status = .notRequested
        case .provisional: status = .provisional
        default: status = .unverified
        }
        if notifications != status { notifications = status }
    }
    private func requestNotificationsIfNeeded() async {
        await permissions()
        guard notifications == .notRequested else { return }
        await requestNotifications()
    }
    func requestNotifications() async {
        guard !requestingNotifications else { return }
        requestingNotifications = true
        defer { requestingNotifications = false }
        do { _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]); await permissions() }
        catch { log.error("Notification authorization failed: \(error.localizedDescription, privacy: .private)") }
    }
    func settings(_ pane: String, title: String) -> Bool {
        let url = URL(string: "x-apple.systempreferences:" + pane)
        if let url, NSWorkspace.shared.open(url) { return true }
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences"),
           NSWorkspace.shared.open(app) { return true }
        message = "Open System Settings and go to \(title)."
        return false
    }
}

enum AlertTest {
    static func read(_ path: String) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/head")
        task.arguments = ["-c", "1", "--", path]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
    }
}

@MainActor final class MenuState: ObservableObject {
    @Published private(set) var workspaceShown = false
    @Published private(set) var honeypotsEnabled = false
    @Published private(set) var removeEnabled = false

    /// Publishes only the values that changed.
    func update(workspaceShown: Bool, honeypotsEnabled: Bool, removeEnabled: Bool) {
        if self.workspaceShown != workspaceShown { self.workspaceShown = workspaceShown }
        if self.honeypotsEnabled != honeypotsEnabled { self.honeypotsEnabled = honeypotsEnabled }
        if self.removeEnabled != removeEnabled { self.removeEnabled = removeEnabled }
    }
}
