import SwiftUI
import AppKit
@preconcurrency import UserNotifications
import HoneybaitIPC
import HoneybaitCore

public enum HoneybaitUIRuntime {
    @MainActor public static func launch() {
        HoneybaitApplication.main()
    }
}

@MainActor private final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var menuBar: MonitorMenuBarController?
    private var workspaceObserver: NSObjectProtocol?
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        AppModel.shared.start()
        menuBar = MonitorMenuBarController(model: AppModel.shared)
        AppUpdater.shared.start()
        if LoginLaunch.detected() {
            if let close = AppModel.shared.closeWindow { close() }
            else { AppModel.shared.closeWindowOnAppear = true }
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { notification in
            // Read the notification here: it is not Sendable, so it stays out of MainActor.
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == "com.apple.systempreferences" else { return }
            // The observer runs on OperationQueue.main, so assumeIsolated holds.
            MainActor.assumeIsolated {
                AppModel.shared.visitedSystemSettings()
            }
        }
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        AppModel.shared.active()
        AppUpdater.shared.becameActive()
    }
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Otherwise the Window menu shows tab items and then hides them.
        NSWindow.allowsAutomaticWindowTabbing = false
        MenuBarTrim.start()
    }
    func applicationWillUpdate(_ notification: Notification) { MenuBarTrim.apply() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    /// Asks before a quit from a menu or ⌘Q. Logout, restart, the Dock and scripts send an Apple event and quit at once.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if AppUpdater.shared.relaunching { return .terminateNow }
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           event.eventClass == 0x6165_7674, // 'aevt'
           event.eventID == 0x7175_6974 { // 'quit'
            return .terminateNow
        }
        return QuitConfirmation.confirm() ? .terminateNow : .terminateCancel
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows visible: Bool) -> Bool {
        if !visible { AppModel.shared.raiseWindow?() }
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
        AppModel.shared.stop()
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
            didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if info[ReleaseFeed.notification] != nil {
            await MainActor.run { AppUpdater.shared.notificationOpened() }
            return
        }
        guard let id = info["activityID"] as? String else { return }
        await MainActor.run { AppModel.shared.show(id) }
    }
}
/// Hides File, View and Help: SwiftUI puts a removed menu back, and it flickers in the menu bar.
/// Matches menus by English title, since the app runs in English only.
@MainActor enum MenuBarTrim {
    private static let dropped: Set<String> = ["File", "View", "Help"]
    private static var observers: [NSObjectProtocol] = []
    static func start() {
        guard observers.isEmpty else { return }
        for name in [NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification] {
            let observer: NSObjectProtocol = NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: nil
            ) { _ in
                // Runs on the posting thread before the menu bar draws. Menus change on the main thread.
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated { MenuBarTrim.apply() }
            }
            observers.append(observer)
        }
        apply()
    }
    static func apply() {
        guard let bar = NSApp.mainMenu else { return }
        for item in bar.items where !item.isHidden && dropped.contains(item.submenu?.title ?? item.title) {
            item.isHidden = true
        }
    }
}

private struct HoneybaitApplication: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    /// Observing AppModel here rebuilds the commands on every change, and the menus flicker.
    @StateObject var menu = AppModel.shared.menu
    private var model: AppModel { AppModel.shared }
    var body: some Scene {
        Window("honeybait", id: "main") {
            RootView(model: model)
                .windowFullScreenBehavior(.disabled)
        }
            .defaultSize(HoneybaitWindow.openingSize)
            .defaultWindowPlacement { _, context in
                let screen: CGRect = context.defaultDisplay.visibleRect
                let size: CGSize = HoneybaitWindow.fittedSize(in: screen.size)
                return WindowPlacement(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2,
                                       width: size.width, height: size.height)
            }
            .restorationBehavior(.disabled)
            .windowResizability(.contentMinSize)
            .windowToolbarStyle(.unified)
            .commands {
                // macOS hides menu icons unless the item asks for .titleAndIcon.
                CommandGroup(replacing: .appInfo) {
                    Button { model.navigate(.about); model.raiseWindow?() } label: {
                        Label("About", systemImage: "info.circle")
                    }
                    .labelStyle(.titleAndIcon)
                }
                // ⌘, opens Honeypots: honeybait has no Settings window.
                CommandGroup(replacing: .appSettings) {
                    Button("Honeypots") { model.navigate(.pots); model.raiseWindow?() }
                        .keyboardShortcut(",", modifiers: .command)
                        .disabled(!menu.honeypotsEnabled)
                    Button("Check for Updates…") { AppUpdater.shared.checkNow() }
                }
                CommandGroup(replacing: .systemServices) {}
                CommandGroup(after: .windowSize) {
                    Divider()
                    if menu.workspaceShown {
                        Button("Activity") { model.navigate(.activity); model.raiseWindow?() }
                            .keyboardShortcut("1", modifiers: .command)
                        Button("Honeypots") { model.navigate(.pots); model.raiseWindow?() }
                            .keyboardShortcut("2", modifiers: .command)
                        Button("About") { model.navigate(.about); model.raiseWindow?() }
                            .keyboardShortcut("3", modifiers: .command)
                    } else {
                        Button("Setup") { model.navigate(.activity); model.raiseWindow?() }
                            .keyboardShortcut("1", modifiers: .command)
                        Button("About") { model.navigate(.about); model.raiseWindow?() }
                            .keyboardShortcut("2", modifiers: .command)
                    }
                }
                // terminate(_:) asks to confirm the quit.
                CommandGroup(replacing: .appTermination) {
                    Button("Quit") { NSApp.terminate(nil) }
                        .keyboardShortcut("q", modifiers: .command)
                    Divider()
                    Button(role: .destructive) { model.uninstallBackgroundService() } label: {
                        Label("Remove Background Service", systemImage: "xmark.shield")
                    }
                    .labelStyle(.titleAndIcon)
                    .disabled(!menu.removeEnabled)
                }
            }
    }
}
