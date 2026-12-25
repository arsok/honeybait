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
    /// IDs of the honeypots that the monitor last confirmed.
    @Published private var confirmed = Set<String>()
    /// Rows in this set keep their status through a quiet re-check instead of flashing Starting….
    private var rechecked = Set<String>()
    /// The revision that the service has. It gets the files again only when this differs.
    private var served: UUID?
    @Published private(set) var recreating = false
    private var hasVerifiedSetup = false
    private var connectionMisses = 0
    /// Nil once the service replies or the start window ends.
    private var serviceStartDeadline: Date?
    /// True from the first missed reply in the start window until the service replies.
    @Published private(set) var slowStart = false
    private var pauseTarget: Bool?
    @Published var data = Snapshot()
    /// The links in ~/.ssh by honeypot path.
    @Published private(set) var keyLinks = [String: String]()
    @Published var phase = Phase.connecting { didSet { updateMenu() } }
    @Published var background = ServiceStatus.unverified { didSet { updateMenu() } }
    @Published var notifications = NotificationStatus.unverified
    @Published var note = "Connecting to the background service."
    private let log = Logger(subsystem: "com.qbutton.honeybait", category: "Monitoring")
    private var lastReply: Date?
    private var losses: UInt64 = 0
    private var lastReconnect = Date.distantPast
    private var monitorStarting = false
    private var startupRetried = false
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
    func dismissAllWarnings() { warnings.clear() }
    @Published var retrying = false { didSet { updateMenu() } }
    /// Holds the monitor's reason for a failure until it works, stops answering or a retry starts.
    @Published private var monitorFailure: String?
    @Published private(set) var authorizationDeclines = 0
    @Published private(set) var startupFailure: String?
    @Published private(set) var checkingStatus = false
    @Published private(set) var serviceConnectionFailed = false { didSet { updateMenu() } }
    @Published private(set) var serviceConnected = false
    @Published private(set) var serviceOutdated = false
    @Published private(set) var folderAccess = FolderAccess.unknown
    private var checkingFolder = false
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
    private var loop: Task<Void, Never>?, revision = UUID(), active = Set<Pot>()
    private var launched = false
    private let polls = PollQueue()
    /// While true, the footer and menu keep the last status through a quiet re-check.
    @Published var workspaceShown = false { didSet { updateMenu() } }
    /// Shows setup at once, skipping the re-check grace.
    @Published private(set) var serviceRemoved = false
    /// The workspace stays on screen while the app checks the monitor again, and nothing visible changes.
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
    private var ticks = 0, lastAttempt = Date.distantPast
    private var acknowledgement: UUID?, pendingShow: String?
    /// Holds this build's pin during a hand-off. Polls stop meanwhile, because a reconnect would cut it off.
    private var ownPin: String?
    var raiseWindow: (() -> Void)?
    var closeWindow: (() -> Void)?
    var closeWindowOnAppear = false
    /// Brings the window forward and opens it if it is closed or minimized.
    func showWindow() {
        raiseWindow?()
        guard !NSApp.isActive else { return }
        // macOS can ignore NSApp.activate() from the menu bar icon, so Launch Services brings honeybait forward.
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
    }
    static let shared = AppModel()
    var setupVerified: Bool {
        setupBackground == .granted && phase == .monitoring && !data.paused &&
            (verifiedRevision == revision || store == nil) && folderAccess == .allowed && !changingPause
    }
    /// The service serves nothing while paused, so this relies on the monitoring verified before the pause.
    var verifiedPause: Bool {
        data.paused && verifiedBeforePause && setupBackground == .granted && phase == .paused && !changingPause
    }
    var canUseApp: Bool { setupVerified || verifiedPause }
    /// A verified setup stays navigable while the monitor pauses, resumes or reconnects.
    var canNavigate: Bool {
        guard background == .granted, !serviceConnectionFailed else { return false }
        return canUseApp || (hasVerifiedSetup && (changingPause || resumeChecking || phase == .connecting || phase == .monitoring))
    }
    var configured: Bool { (canNavigate || workspaceShown) && !launchCheckShown }
    var monitoringSetupState: MonitoringSetupState {
        MonitoringSetupState.resolve(initial: initialCheck || checkingStatus,
            verified: setupVerified, pausedVerified: verifiedPause,
            background: setupBackground,
            failed: startupFailure != nil || serviceConnectionFailed ||
                (setupBackground == .granted && phase == .unavailable),
            connecting: phase == .connecting || (phase == .monitoring && folderAccess.pending))
    }
    var setupProblem: SetupProblem? {
        if startupFailure != nil { return .startup }
        if initialCheck { return nil }
        if setupBackground == .unverified { return .unverified }
        if serviceConnectionFailed { return serviceOutdated ? .outdated : .silent }
        if monitorFailure != nil { return .monitor }
        return phase == .monitoring && folderAccess == .denied ? .access : nil
    }
    func alert(for problem: SetupProblem) -> WindowAlert {
        switch problem {
        case .startup:
            return WindowAlert(title: "honeybait", message: startupFailure, action: "OK")
        case .unverified:
            return WindowAlert(title: "honeybait", message: "The background service status could not be verified.", action: "OK")
        case .outdated:
            return WindowAlert(title: "honeybait", message: "This version needs a new background service. Enable it again to continue.", action: "OK")
        case .silent:
            return WindowAlert(title: "The background service didn't respond.", message: "Enable it again to continue.", action: "OK")
        case .monitor:
            return WindowAlert(title: "honeybait", message: monitorFailure, action: "OK")
        case .access:
            return WindowAlert(title: "honeybait needs access to network volumes.", message: "Try again and click Allow.", action: "OK")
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
        if !confirmed.isEmpty { rechecked = confirmed }
        confirmed = []
        verifiedBeforePause = false
    }
    #if DEBUG
    func markPreviewStarted(connected: Bool) { serviceConnected = connected; folderAccess = connected ? .allowed : .unknown; initialCheck = false; loaded = true }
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
    /// Runs at once on setup, service and connection changes, and on every registration check for the rest.
    func updateMenu() {
        menu.update(workspaceShown: workspaceShown,
                    honeypotsEnabled: configured,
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
                let folder = Catalog.defaultDirectory()
                let opened = try await Task.detached {
                    try Store(root: root, folder: folder,
                              refreshSystemIdentities: { SystemSignatures.read() },
                              verifySigner: { SystemSignatures.signedThroughApple($0) })
                }.value
                serviceStartDeadline = Date.now.addingTimeInterval(ConnectionMissPolicy.startWindow)
                store = opened
                if try await opened.globalPause() { try await opened.setPaused(false) }
                try await opened.seedDefaults()
                try await refresh()
                if opensWorkspace { rechecked = Set(active.map(\.id)) }
                loaded = true
                // Checking these signatures is slow, so Activity opens first.
                Task.detached { await opened.use(systemIdentities: SystemSignatures.read()) }
                await sync(retry: true)
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(canUseApp ? 500 : 300))
                    if clearingActivity { continue }
                    ticks += 1
                    if ticks % 8 == 0 { await permissions() }
                    if !canUseApp || phase == .monitoring || phase == .connecting || monitorStarting || Date.now.timeIntervalSince(lastAttempt) >= 3 {
                        await sync()
                    }
                }
            } catch is CancellationError { }
            catch { phase = .unavailable; note = error.localizedDescription; startupFailure = error.localizedDescription; initialCheck = false; launched = false }
        }
    }
    func stop() {
        registrationLoop?.cancel(); loop?.cancel()
        linkKeys(to: [])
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
        if status == .granted {
            serviceRemoved = false
            // Show the approval now, before the monitor replies.
            Task { await sync(foregroundRefresh: true) }
        } else {
            serviceConnectionFailed = false; serviceConnected = false; serviceOutdated = false
            slowStart = false; monitorFailure = nil
            resetSetupPresentation()
            folderAccess = .unknown
            monitorStarting = false
            if phase != .unavailable { phase = .unavailable }
        }
    }
    func refresh() async throws {
        // Until the store is clear, its events would come back on the page.
        guard let store, !clearingActivity else { return }
        let epoch = activityEpoch
        let value = try await store.snapshot()
        guard epoch == activityEpoch else { return }
        let new = Set(value.pots.filter { !$0.paused })
        if new != active || data.paused != value.paused { revision = UUID(); active = new }
        if data.pots != value.pots || data.events != value.events || data.rules != value.rules || data.paused != value.paused ||
            data.recreatable != value.recreatable || data.folder != value.folder {
            if let id = selected, !value.events.contains(where: { $0.id == id }) {
                withoutAnimation {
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
                // A poll would start the service again while the installer replaces it.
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
        let folder = (data.folder as NSString).abbreviatingWithTildeInPath
        Task {
            let remove = await WindowAlerts.shared.ask(WindowAlert(
                title: "Remove honeybait's background service?",
                message: "Monitoring will stop and honeybait will remove \(folder). Your honeypots and activity history will remain in honeybait.",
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
                linkKeys(to: [])
                forgetWorkspace()
                // Setup shows on the first tab: go there, even from About.
                navigate(nil)
                await refreshRegistration()
            } catch is AuthorizationCancelled {
                // Cancelled: the service stays installed and the app reports nothing.
            } catch { message = error.localizedDescription }
        }
    }
    func becameActive() {
        Task { await permissions() }
        Task { await refreshRegistration() }
        Task { await sync(foregroundRefresh: true) }
        // The user may have changed it in System Settings.
        if folderAccess == .denied { checkFolder() }
    }
    func askForFolderAgain() {
        guard folderAccess == .denied, !checkingFolder else { return }
        folderAccess = .unknown
        checkFolder(resetting: config.appID)
    }
    private func checkFolder(resetting appID: String? = nil) {
        guard !checkingFolder else { return }
        checkingFolder = true
        let folder = data.folder
        let asking = Task {
            // macOS answers at once unless it asks the user.
            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            guard !Task.isCancelled else { return }
            folderAccess = .asking
            initialCheck = false
        }
        Task {
            let access = await FolderAccess.request(folder, resetting: appID)
            asking.cancel()
            checkingFolder = false
            if folderAccess != access { folderAccess = access }
            if access == .denied { initialCheck = false }
            // After any other failure the next poll opens the folder again.
            if access != .unknown { await sync() }
        }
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
    private func monitorRequest(decoys: [Decoy]? = nil, acknowledgement: UUID? = nil, successor: String? = nil) -> Request {
        Request(revision: revision, decoys: decoys, paused: data.paused,
                acknowledgement: acknowledgement, successor: successor)
    }
    private func decoysToSend(_ store: Store) async throws -> [Decoy]? {
        guard !data.paused, served != revision else { return nil }
        return try await store.decoys()
    }
    /// Passes the background service to the updated app, so the service keeps running.
    func handOff(to successor: String, enter: (UpdateProgress.Step) -> Void) async throws {
        let deadline = ContinuousClock.now + .seconds(ConnectionMissPolicy.startWindow)
        var service = await driver.presence(monitorRequest())
        while service == .silent {
            guard ContinuousClock.now < deadline else { throw ServiceSilence() }
            enter(.waiting)
            try await Task.sleep(for: .seconds(1))
            service = await driver.presence(monitorRequest())
        }
        try Task.checkCancellation()
        enter(.installing)
        guard service == .ready else { return }
        ownPin = try config.installedClientHash()
        await polls.waitForIdle()
        guard await driver.handOff(monitorRequest(successor: successor)) else { throw ServiceSilence() }
    }
    /// Opens the updated app on Activity when it gets a verified service.
    func carryWorkspace(to build: String) {
        guard ownPin != nil, UserDefaults.standard.string(forKey: AppModel.workspaceBuildKey) == config.build else { return }
        UserDefaults.standard.set(build, forKey: AppModel.workspaceBuildKey)
    }
    /// Returns the background service to this build after a failed update.
    func takeBack() async {
        guard let own = ownPin else { return }
        let returned = await driver.handOff(monitorRequest(successor: own))
        ownPin = nil
        if !returned { log.error("The background service belongs to the failed update; honeybait asks to enable it again.") }
    }
    func sync(retry: Bool = false, foregroundRefresh: Bool = false) async {
        guard let store, loaded, !retrying, !clearingActivity, ownPin == nil else { return }
        let options = PollQueue.Options(retry: retry, foregroundRefresh: foregroundRefresh)
        guard polls.start(options) else { return }
        let wasLive = phase == .monitoring
        let reconnect = ReconnectPolicy.reconnect(
            retry: retry, paused: data.paused, registered: background == .granted,
            verified: setupVerified, starting: monitorStarting, failed: phase == .unavailable,
            foregroundRefresh: foregroundRefresh, cooldownElapsed: Date.now.timeIntervalSince(lastReconnect) >= 2)
        if retry || reconnect { lastReconnect = .now; monitorStarting = false; served = nil; losses = 0 }
        if retry && monitorFailure != nil { monitorFailure = nil }
        defer {
            if let next = polls.finish() {
                Task { await self.sync(retry: next.retry, foregroundRefresh: next.foregroundRefresh) }
            }
        }
        let decoys: [Decoy]?
        do { decoys = try await decoysToSend(store) }
        catch {
            phase = .unavailable; note = error.localizedDescription; initialCheck = false
            if monitorFailure == nil { monitorFailure = note }
            return
        }
        let generation = revision
        let registrationAtRequest = registrationEpoch
        let request = monitorRequest(decoys: decoys, acknowledgement: acknowledgement)
        lastAttempt = .now
        let update = await driver.poll(request, retry: retry, reconnect: reconnect)
        served = update.response?.served
        lastAttempt = .now
        if retry || reconnect { lastReconnect = .now }
        guard generation == revision else { polls.queue(); return }
        if !data.paused && (wasLive && update.response == nil) {
            log.warning("Monitoring connection interrupted; events during the interruption may be missing.")
        }
        if update.response == nil || request.paused { losses = 0 }
        // Re-read a changed registration, so a stale XPC reply never counts as approval.
        if update.status != background { await refreshRegistration() }
        guard generation == revision, registrationAtRequest == registrationEpoch, update.status == background else {
            polls.queue()
            return
        }
        if StartupCheck.shouldRetry(initial: initialCheck, retried: startupRetried,
                                    installed: update.status == .granted, replied: update.response != nil,
                                    failed: update.phase == .unavailable, paused: request.paused) {
            startupRetried = true
            log.notice("The monitor failed at launch; trying one fresh session before showing setup.")
            polls.queue(PollQueue.Options(retry: true))
            return
        }
        let starting = !update.outdated && (serviceStartDeadline.map { Date.now < $0 } ?? false)
        if update.response != nil || !starting { serviceStartDeadline = nil }
        let toleratedMiss = ConnectionMissPolicy.tolerate(previouslyVerified: hasVerifiedSetup, starting: starting,
            registered: update.status == .granted, paused: request.paused,
            replied: update.response != nil, misses: connectionMisses)
        if update.response != nil { connectionMisses = 0 }
        else if update.status == .granted && !request.paused { connectionMisses += 1 }
        if toleratedMiss && starting {
            // Still starting: the next regular poll asks again.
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
        if initialCheck && (update.status != .granted || update.phase == .unavailable || update.phase == .paused) {
            initialCheck = false
        }
        if serviceOutdated != update.outdated { serviceOutdated = update.outdated }
        if update.response != nil {
            if serviceConnectionFailed { serviceConnectionFailed = false }
            if !serviceConnected { serviceConnected = true }
            if slowStart { slowStart = false }
        } else if update.status == .granted {
            if !serviceConnectionFailed { serviceConnectionFailed = true }
            if serviceConnected { serviceConnected = false }
            resetSetupPresentation()
        }
        switch update.response?.phase {
        case .unavailable: if monitorFailure == nil { monitorFailure = update.note }
        // A new session is starting, so the last failure stands.
        case .connecting: break
        default: if monitorFailure != nil { monitorFailure = nil }
        }
        if verifiedBeforePause && data.paused && update.status != .granted {
            verifiedBeforePause = false
        }
        monitorStarting = update.phase == .connecting
        // On background retries keep the failure on screen while the new session starts, so it never flashes to Checking….
        let quietRetry = !retry && monitorStarting && phase == .unavailable
        let live = update.phase == .monitoring
        let nextNote = live ? "Monitoring" : update.note
        // Success shows below, once the reply's events are saved.
        if !quietRetry && !live {
            if phase != update.phase { phase = update.phase }
            if note != nextNote { note = nextNote }
        }
        if let r = update.response {
            if lastReply.map({ Date.now.timeIntervalSince($0) >= 5 }) ?? true { lastReply = .now }
            if r.lost > 0 && r.lost != losses {
                log.warning("The background service lost \(r.lost) events.")
            }
            losses = r.lost
            do {
                // Before the events, so Activity saves them with their real path.
                var changed = false
                if let folder = r.folder, try await store.use(folder: folder) {
                    linkKeys(to: [])
                    changed = true
                }
                var alerts = [Activity]()
                for event in r.events {
                    // Activity leaves out a refusal of honeybait's own check.
                    if event.honeypot == nil && event.origin.pid == getpid() { continue }
                    guard let saved = try await store.record(event) else { continue }
                    changed = true
                    if saved.notify { alerts.append(saved.activity) }
                }
                if let batch = r.batch {
                    acknowledgement = batch; polls.queue()
                    if let oldest = r.events.map(\.time).min() {
                        let delay = max(0, Date.now.timeIntervalSince(oldest))
                        log.info("Received \(r.events.count) events; oldest delivery age \(delay, privacy: .public) seconds.")
                    }
                }
                if changed { try await refresh() }
                if !alerts.isEmpty { announce(alerts, store: store) }
                if live && r.served == generation && registrationAtRequest == registrationEpoch && background == .granted {
                    if generation == revision && !data.paused {
                        if verifiedRevision != generation {
                            verifiedRevision = generation
                            linkKeys(to: active)
                        }
                        let ids = Set(active.map(\.id))
                        if confirmed != ids { confirmed = ids }
                        if phase != .monitoring { phase = .monitoring }
                        if note != nextNote { note = nextNote }
                        if folderAccess == .unknown { checkFolder() }
                        if folderAccess == .allowed { completeSetup() }
                    } else if !data.paused {
                        // The honeypots changed meanwhile: wait until the monitor serves them.
                        if phase != .connecting { phase = .connecting }
                        polls.queue()
                    }
                }
            } catch {
                phase = .unavailable; note = error.localizedDescription
                log.error("Could not process monitor response: \(error.localizedDescription, privacy: .private)")
            }
        }
        // Only the service's reply to this request ends a pause or resume.
        if let target = pauseTarget, request.paused == target && generation == revision {
            let done: Bool
            if target { done = update.response?.phase == .paused }
            else { done = setupBackground == .granted && verifiedRevision == generation && phase == .monitoring }
            if done || update.phase == .unavailable || update.response == nil {
                if !done || !target { verifiedBeforePause = false }
                pauseTarget = nil; resumeChecking = false; changingPause = false
            }
        }
    }
    private func linkKeys(to pots: Set<Pot>) {
        // Without the store, the links can belong to another running copy.
        guard store != nil else { return }
        let links = KeyLinks.update(folder: data.folder, monitored: Set(pots.map(\.path)))
        if keyLinks != links { keyLinks = links }
    }
    private func completeSetup() {
        hasVerifiedSetup = true
        rememberWorkspace()
        if initialCheck { initialCheck = false }
        if let id = pendingShow, data.events.contains(where: { $0.id == id }) { show(id) }
        if !notificationPromptAttempted && canNavigate {
            notificationPromptAttempted = true
            Task { await requestNotificationsIfNeeded() }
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
    private func deliverAlerts(_ alerts: [Activity], store: Store, epoch: UInt64) async {
        await permissions()
        guard notifications == .granted else { return }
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
        // Clearing the store can wait for a poll, so the page empties first.
        updateActivityPresentation { $0.clear() }
        data.events = []
        warnings.clear()
        pendingShow = nil
        Task {
            do {
                // A poll in flight would save its events after the delete.
                await polls.waitForIdle()
                try await store.clearActivity()
                activityEpoch &+= 1
                UNUserNotificationCenter.current().removeAllDeliveredNotifications()
                UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
            } catch { message = error.localizedDescription }
            clearingActivity = false
            do { try await refresh() } catch { message = error.localizedDescription }
            await sync()
        }
    }
    var visiblePots: [Pot] { HoneypotPresentation.ordered(data.pots) }
    @Published var addedPot: String?
    func honeypot(for event: Activity) -> Pot? { HoneypotPresentation.honeypot(for: event, in: data.pots) }
    func status(of pot: Pot) -> HoneypotPresentation.Status {
        let kept = workspaceShown && !setupVerified && rechecked.contains(pot.id)
        return HoneypotPresentation.status(turnedOff: pot.paused, confirmed: confirmed.contains(pot.id) || kept,
                                           monitoringPaused: displayedPaused)
    }
    var monitorPresentation: MonitorFooterPresentation {
        MonitorFooterPresentation(initialCheck: launchCheckShown,
            configured: configured,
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
                try await store.recreateDefaults()
                try await refresh(); await sync()
            } catch { try? await refresh(); await sync(); message = error.localizedDescription }
        }
    }
    /// Honeypots need verified monitoring; trust and Activity records need only the store.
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
        // setupVerified turns false as soon as the change starts.
        if pausing { verifiedBeforePause = setupVerified }
        else if verifiedPause { resumeChecking = true }
        pauseTarget = pausing; changingPause = true
        Task {
            do {
                try await store.setPaused(pausing)
                if !pausing { phase = .connecting }
                try await refresh()
                if pausing { linkKeys(to: []) }
                await sync(retry: !pausing)
            } catch {
                if !data.paused { verifiedBeforePause = false }
                pauseTarget = nil; resumeChecking = false; changingPause = false
                message = error.localizedDescription
            }
        }
    }
    var canTestAlert: Bool { setupVerified && !active.isEmpty }
    @Published private(set) var testingAlert = false
    /// Has a system tool read a honeypot, so the alert comes through monitoring like any other open.
    func testAlert() {
        guard canTestAlert, !testingAlert else { return }
        guard let path = data.pots.first(where: { !$0.paused })?.path else { return }
        testingAlert = true
        Task {
            do { _ = try await Task.detached { try SystemCommand.run("/usr/bin/head", ["-c", "1", "--", path]) }.value }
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
        showWindow()
    }
    func permissions() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let status: NotificationStatus
        switch settings.authorizationStatus {
        case .authorized: status = .granted
        case .denied: status = .denied
        case .notDetermined: status = .notRequested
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
