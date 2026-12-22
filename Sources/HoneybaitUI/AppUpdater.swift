import AppKit
import CryptoKit
import OSLog
import Security
import SwiftUI
@preconcurrency import UserNotifications
import HoneybaitCore

/// Checks GitHub at launch and once a day, offers a newer release, and installs it over the running app.
@MainActor final class AppUpdater: ObservableObject {
    static let shared = AppUpdater()
    @Published private(set) var busy = false
    /// Lets the quit after an install skip the quit confirmation.
    private(set) var relaunching = false
    private let current = AppVersion(AboutInfo.version)
    private var lastCheck: Date?
    private var running: Task<ReleaseFeed.Outcome, Never>?
    private var latest: AvailableUpdate?
    /// Holds an offer that found honeybait in the background until the person brings it to the front.
    private var pending: AvailableUpdate?
    private var presenting = false
    private var progress: UpdateProgress?
    private var installation: Task<Void, Never>?
    private var schedule: Task<Void, Never>?
    private let log = Logger(subsystem: "com.qbutton.honeybait", category: "Update")
    private static let offeredKey = "updateOffered"

    func start() {
        guard schedule == nil, current != nil else { return }
        schedule = Task {
            while !Task.isCancelled {
                if progress == nil, UpdateSchedule.checkDue(last: lastCheck, now: .now),
                   case .available(let update) = await fetchLatest() {
                    offer(update)
                }
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    /// Opens About and shows every result of the check there, up to date and failures included.
    func checkNow() {
        let model = AppModel.shared
        if progress != nil { model.showWindow(); return }
        // Leaves a window that already shows About untouched.
        if model.section != .about { model.navigate(.about) }
        model.showWindow()
        Task {
            // The alert opens in the same update that ends the check, so About's link never flashes enabled.
            switch await fetchLatest() {
            case .available(let update): await present(update)
            case .current: inform("honeybait is up to date.", "Version \(AboutInfo.version) is the latest version.")
            case .failed(let reason): inform("Couldn't check for updates.", reason)
            }
        }
    }

    func becameActive() {
        guard let update = pending, NSApp.modalWindow == nil else { return }
        pending = nil
        // Lets the activation finish before the alert opens.
        Task { await present(update) }
    }

    func notificationOpened() {
        if let update = pending {
            pending = nil
            Task { await present(update) }
        } else if latest == nil {
            checkNow()
        }
    }

    private func fetchLatest() async -> ReleaseFeed.Outcome {
        if let running { return await running.value }
        guard let current else { return .failed("This copy of honeybait has no version.") }
        busy = true
        let task = Task { await ReleaseFeed.fetch(newerThan: current) }
        running = task
        let outcome = await task.value
        running = nil
        busy = progress != nil
        switch outcome {
        case .available(let update): latest = update; lastCheck = .now
        case .current: lastCheck = .now
        case .failed(let reason): log.notice("Update check failed: \(reason, privacy: .public)")
        }
        return outcome
    }

    /// Shows the alert at once when honeybait is in front, and a notification otherwise.
    private func offer(_ update: AvailableUpdate) {
        let offered = UserDefaults.standard.object(forKey: Self.offeredKey) as? Date
        guard UpdateSchedule.offerDue(last: offered, now: .now, calendar: .current) else { return }
        if NSApp.isActive && NSApp.modalWindow == nil {
            Task { await present(update) }
            return
        }
        recordOffer()
        pending = update
        Task {
            let content = UNMutableNotificationContent()
            content.title = Self.offerTitle
            content.body = Self.offerText(update)
            content.userInfo = [ReleaseFeed.notification: true]
            do {
                try await UNUserNotificationCenter.current().add(.init(identifier: ReleaseFeed.notification, content: content, trigger: nil))
            } catch { log.notice("Update notification failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    private func present(_ update: AvailableUpdate) async {
        guard !presenting, progress == nil else { return }
        presenting = true
        pending = nil
        recordOffer()
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [ReleaseFeed.notification])
        let installable = update.download != nil && UpdateInstaller.replaceable(Bundle.main.bundleURL)
        let accepted = await WindowAlerts.shared.ask(WindowAlert(
            title: Self.offerTitle, message: Self.offerText(update),
            action: installable ? "Update" : "Download", cancel: "Not Now"))
        presenting = false
        guard accepted else { return }
        if installable { install(update) } else { NSWorkspace.shared.open(update.page) }
    }

    private func install(_ update: AvailableUpdate) {
        guard let download = update.download, progress == nil else { return }
        let app = Bundle.main.bundleURL
        let window = UpdateProgress { [weak self] in self?.installation?.cancel() }
        progress = window
        busy = true
        window.show()
        installation = Task {
            do {
                let successor = try await UpdateInstaller.install(download, version: update.version, over: app,
                    progress: { fraction in Task { @MainActor in window.advance(fraction) } },
                    installing: { Task { @MainActor in window.enter(.installing) } },
                    handOff: { codeHash in try await AppModel.shared.handOff(to: codeHash) { window.enter($0) } })
                AppModel.shared.carryWorkspace(to: successor.build)
                relaunch(app)
            } catch {
                await AppModel.shared.takeBack()
                window.close()
                progress = nil
                installation = nil
                busy = false
                let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
                guard !cancelled else { return }
                log.error("Update failed: \(error.localizedDescription, privacy: .public)")
                showFailure(error, update: update)
            }
        }
    }

    private func relaunch(_ app: URL) {
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Opens the new copy after this process exits, so the two never run at once.
        // macOS can still count this process as open then, and plain open would start nothing.
        waiter.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open -n \"$2\"",
                            "honeybait-relaunch", String(ProcessInfo.processInfo.processIdentifier), app.path]
        do { try waiter.run() } catch { log.error("Relaunch failed: \(error.localizedDescription, privacy: .public)") }
        relaunching = true
        NSApp.terminate(nil)
    }

    private func showFailure(_ error: Error, update: AvailableUpdate) {
        // The release page can't open offline either.
        if ReleaseFeed.unreachable(error) {
            inform("Couldn't install the update.", ReleaseFeed.unreachableMessage)
            return
        }
        let retry = error is ServiceSilence
        Task {
            let accepted = await WindowAlerts.shared.ask(WindowAlert(
                title: "Couldn't install the update.", message: error.localizedDescription,
                action: retry ? "Try Again" : "Download", cancel: "Cancel"))
            guard accepted else { return }
            if retry { install(update) } else { NSWorkspace.shared.open(update.page) }
        }
    }

    private func inform(_ title: String, _ text: String) {
        WindowAlerts.shared.show(WindowAlert(title: title, message: text, action: "OK"))
    }

    private static let offerTitle = "Update Available"

    private static func offerText(_ update: AvailableUpdate) -> String { "Version \(update.version) is ready to install." }

    private func recordOffer() { UserDefaults.standard.set(Date.now, forKey: Self.offeredKey) }
}

enum ReleaseFeed {
    enum Outcome: Sendable {
        case available(AvailableUpdate), current, failed(String)
    }

    static let notification = "update"
    static let file = "honeybait.dmg"
    static let endpoint = URL(string: "https://api.github.com/repos" + AboutInfo.repository.path + "/releases/latest")!

    static func fetch(newerThan current: AppVersion) async -> Outcome {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // GitHub answers 404 until the first release.
            if status == 404 { return .current }
            guard status == 200 else { return .failed("GitHub returned error \(status). Try again later.") }
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            if let update = release.update(from: current, file: file) { return .available(update) }
            return .current
        } catch {
            return .failed(unreachable(error) ? unreachableMessage : error.localizedDescription)
        }
    }

    static let unreachableMessage = "No connection to GitHub.\n\nCheck your network and try again."

    /// Returns true for errors that mean GitHub is out of reach, whether before or during a download.
    static func unreachable(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        let codes: [URLError.Code] = [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                                      .dnsLookupFailed, .timedOut, .secureConnectionFailed, .internationalRoamingOff, .dataNotAllowed]
        return codes.contains(code)
    }
}

/// Changes nothing on disk until the download passes every check; then swaps the whole bundle in one step.
enum UpdateInstaller {
    struct Successor: Sendable {
        let codeHash: String, build: String
    }

    struct Refusal: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason + " Nothing changed." }
    }

    #if arch(arm64)
    private static let architecture = NSBundleExecutableArchitectureARM64
    #else
    private static let architecture = NSBundleExecutableArchitectureX86_64
    #endif

    /// Rules out a translocated or read-only copy, which can't replace itself.
    static func replaceable(_ app: URL) -> Bool {
        let files = FileManager.default
        return !app.path.contains("/AppTranslocation/") && files.isWritableFile(atPath: app.path) &&
            files.isWritableFile(atPath: app.deletingLastPathComponent().path)
    }

    static func install(_ download: AvailableUpdate.Download, version: AppVersion, over app: URL,
                        progress: @escaping @Sendable (Double) -> Void,
                        installing: @escaping @Sendable () -> Void,
                        handOff: @MainActor @Sendable (String) async throws -> Void) async throws -> Successor {
        let files = FileManager.default
        // Keeps the work folder on the app's volume, so the swap is a rename.
        let work = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? files.removeItem(at: work) }
        let (downloaded, response) = try await URLSession.shared.download(from: download.url, delegate: DownloadProgress(progress))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? files.removeItem(at: downloaded)
            throw Refusal("The download failed.")
        }
        let image = work.appendingPathComponent(ReleaseFeed.file)
        try files.moveItem(at: downloaded, to: image)
        guard try sha256(of: image) == download.sha256 else { throw Refusal("The download doesn't match the release.") }
        try Task.checkCancellation()
        installing()
        let volume = work.appendingPathComponent("volume")
        try files.createDirectory(at: volume, withIntermediateDirectories: false)
        try run("/usr/sbin/diskutil", ["image", "attach", "--readOnly", "--nobrowse", "--mountPoint", volume.path, image.path])
        defer { try? run("/usr/sbin/diskutil", ["eject", volume.path]) }
        let source = volume.appendingPathComponent("honeybait.app")
        guard files.fileExists(atPath: source.path) else { throw Refusal("The disk image has no honeybait app.") }
        let staged = work.appendingPathComponent("honeybait.app")
        // The signature lives in the bundle's files, so dropping quarantine and other extended attributes keeps it valid.
        try run("/usr/bin/ditto", ["--norsrc", "--noextattr", "--noacl", "--noqtn", source.path, staged.path])
        let successor = try verify(staged, version: version)
        // Comes before the swap, so a service that doesn't answer leaves this app in place.
        try await handOff(successor.codeHash)
        _ = try files.replaceItemAt(app, withItemAt: staged, backupItemName: nil, options: .usingNewMetadataOnly)
        return successor
    }

    private static func verify(_ app: URL, version: AppVersion) throws -> Successor {
        let kind = try app.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard kind.isDirectory == true, kind.isSymbolicLink != true,
              let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let identifier = info["CFBundleIdentifier"] as? String, identifier == Bundle.main.bundleIdentifier,
              let build = info["HoneybaitBuild"] as? String, !build.isEmpty
        else { throw Refusal("The downloaded app isn't honeybait.") }
        let shown = info["CFBundleShortVersionString"] as? String ?? "?"
        guard AppVersion(shown) == version else { throw Refusal("The downloaded app is version \(shown), not \(version).") }
        guard Bundle(url: app)?.executableArchitectures?.contains(where: { $0.intValue == architecture }) == true else {
            throw Refusal("The downloaded app doesn't run on this Mac.")
        }
        guard let codeHash = signedHash(app, identifier: identifier) else { throw Refusal("The downloaded app's signature isn't valid.") }
        return Successor(codeHash: codeHash, build: build)
    }

    /// Returns the code hash of a valid signature for the same identifier, and for the same team when this copy has one.
    private static func signedHash(_ app: URL, identifier: String) -> String? {
        var text = "identifier \"\(identifier)\""
        if let team = team() { text += " and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"" }
        var requirement: SecRequirement?, code: SecStaticCode?, info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any], let unique = values[kSecCodeInfoUnique as String] as? Data,
              unique.count == 20 else { return nil }
        return unique.map { String(format: "%02x", $0) }.joined()
    }

    /// Returns nil for an ad-hoc signature, which has no team.
    private static func team() -> String? {
        var code: SecCode?, image: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &image) == errSecSuccess, let image,
              SecCodeCopySigningInformation(image, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any], let team = values[kSecCodeInfoTeamIdentifier as String] as? String,
              team.utf8.count == 10, team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) })
        else { return nil }
        return team
    }

    private static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        let detail = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let reason = String(decoding: detail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Refusal("\(URL(fileURLWithPath: tool).lastPathComponent) failed: \(reason)")
        }
    }
}

/// Reports download progress, which the async download call exposes only on the task it creates.
private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(_ report: @escaping @Sendable (Double) -> Void) {
        self.report = report
        super.init()
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let report = report
        observation = task.progress.observe(\.fractionCompleted) { progress, _ in report(progress.fractionCompleted) }
    }
}

/// Shows the download in a window alert that nobody awaits, so the download runs and Cancel answers.
@MainActor final class UpdateProgress: ObservableObject {
    enum Step: Sendable { case downloading, installing, waiting }
    /// Stays nil while the server sends no length.
    @Published private(set) var fraction: Double?
    @Published private(set) var step = Step.downloading
    let cancel: @MainActor () -> Void
    private var shown: UUID?

    init(cancel: @escaping @MainActor () -> Void) {
        self.cancel = cancel
    }

    func show() {
        let alert = WindowAlert(title: "Updating honeybait…", progress: self)
        shown = alert.id
        WindowAlerts.shared.show(alert)
    }

    func advance(_ fraction: Double) {
        guard fraction > 0, step == .downloading else { return }
        self.fraction = fraction
    }

    func enter(_ step: Step) {
        guard step != self.step else { return }
        fraction = nil
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduceMotion ? nil : WindowAlerts.fade(showing: step == .waiting)) { self.step = step }
    }

    func close() {
        if let shown { WindowAlerts.shared.close(shown) }
    }
}
