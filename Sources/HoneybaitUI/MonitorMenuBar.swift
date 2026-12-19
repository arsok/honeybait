import AppKit
import OSLog
import ServiceManagement
import HoneybaitCore

enum MenuBarGlyphImage {
    private static func path(_ commands: [MenuBarGlyph.Command]) -> NSBezierPath {
        let path = NSBezierPath()
        for command in commands {
            switch command {
            case let .move(x, y): path.move(to: NSPoint(x: x, y: y))
            case let .line(x, y): path.line(to: NSPoint(x: x, y: y))
            case let .curve(x1, y1, x2, y2, x, y):
                path.curve(to: NSPoint(x: x, y: y), controlPoint1: NSPoint(x: x1, y: y1),
                           controlPoint2: NSPoint(x: x2, y: y2))
            case .close: path.close()
            }
        }
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.flatness = 0.2
        return path
    }
    static func make() -> NSImage {
        guard let page = try? MenuBarGlyph.commands(), let hook = try? MenuBarGlyph.commands(MenuBarGlyph.hookData),
              !page.isEmpty, !hook.isEmpty else {
            return NSImage(systemSymbolName: "doc", accessibilityDescription: "honeybait") ?? NSImage()
        }
        let side = MenuBarGlyph.size
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { _ in
            NSColor.black.set()
            let outline = path(page)
            outline.lineWidth = MenuBarGlyph.lineWidth
            outline.stroke()
            let shape = path(hook)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            shape.lineWidth = MenuBarGlyph.halo * 2
            shape.stroke()
            shape.fill()
            NSGraphicsContext.restoreGraphicsState()
            shape.fill()
            let bead = MenuBarGlyph.bead
            NSBezierPath(ovalIn: NSRect(x: bead.x - bead.radius, y: bead.y - bead.radius,
                                        width: bead.radius * 2, height: bead.radius * 2)).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "honeybait"
        return image
    }
}

@MainActor final class MonitorMenuBarController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let status = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let login = NSMenuItem(title: "Launch at Login", action: nil, keyEquivalent: "")
    private let log = Logger(subsystem: "com.qbutton.honeybait", category: "Login")

    init(model: AppModel) {
        self.model = model
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open honeybait", action: #selector(openApp), keyEquivalent: "")
        open.target = self
        open.image = MenuItemIcon.make("macwindow")
        menu.addItem(open)
        menu.addItem(.separator())
        login.action = #selector(toggleLogin)
        login.target = self
        menu.addItem(login)
        let updates = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        updates.target = self
        updates.image = MenuItemIcon.make("arrow.clockwise")
        menu.addItem(updates)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit honeybait", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = nil
        quit.image = MenuItemIcon.make("power")
        menu.addItem(quit)
        item.menu = menu
        item.button?.image = MenuBarGlyphImage.make()
        item.button?.toolTip = "honeybait"
        item.button?.setAccessibilityLabel("honeybait")
        updateStatus()
        updateLogin()
    }

    /// Reads on open, so a change in System Settings › Login Items shows too.
    func menuNeedsUpdate(_ menu: NSMenu) { updateStatus(); updateLogin() }

    private var configured: Bool { (model.canNavigate || model.workspaceShown) && !model.launchCheckShown }
    private var presentation: (title: String, symbol: String) {
        guard configured else {
            let state = model.monitoringSetupState
            return (state.title, state == .checking ? "clock" : "exclamationmark.circle")
        }
        let footer = model.monitorPresentation
        switch footer.status {
        case .monitoring: return (footer.statusTitle, "checkmark.circle")
        case .paused: return (footer.statusTitle, "pause.circle")
        case .checking: return (footer.statusTitle, "clock")
        case .setup: return (footer.statusTitle, "exclamationmark.circle")
        }
    }
    private func updateStatus() {
        let current = presentation
        status.title = current.title
        status.image = MenuItemIcon.make(current.symbol)
    }

    @objc private func openApp() {
        NSApp.activate()
        model.raiseWindow?()
    }

    private func updateLogin() {
        if SMAppService.mainApp.status == .enabled {
            login.image = MenuItemIcon.make("checkmark")
            login.image?.accessibilityDescription = "On"
        } else {
            login.image = MenuItemIcon.blank()
        }
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() }
            else { try service.register() }
        } catch {
            log.error("Launch at Login change failed: \(error.localizedDescription, privacy: .public)")
        }
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        updateLogin()
    }

    @objc private func checkForUpdates() { AppUpdater.shared.checkNow() }
}

/// Draws each symbol into one fixed-size template image, so icons line up and macOS keeps showing them.
enum MenuItemIcon {
    static let side: CGFloat = 16
    static func make(_ symbol: String) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular, scale: .small)
        guard let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return nil }
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let size = glyph.size
            let scale = min(1, rect.width / max(size.width, 1), rect.height / max(size.height, 1))
            let width = size.width * scale, height = size.height * scale
            glyph.draw(in: NSRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height))
            return true
        }
        image.isTemplate = true
        return image
    }
    /// Keeps the titles' edge on a row without an icon.
    static func blank() -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in true }
        image.isTemplate = true
        return image
    }
}

/// Works only in applicationDidFinishLaunching, while the launch's Apple event is current.
@MainActor enum LoginLaunch {
    static func detected() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == 0x6F61_7070, // 'oapp'
              let property = event.paramDescriptor(forKeyword: 0x7072_6474) // 'prdt'
        else { return false }
        return property.enumCodeValue == 0x6C67_6974 // 'lgit'
    }
}

@MainActor enum QuitConfirmation {
    static func confirm() -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Quit honeybait?"
        alert.informativeText = "Monitoring stops until you open honeybait again."
        // The user chose to quit, so Quit stays the plain default button.
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        // Otherwise macOS 26 draws the alert's app icon inside a grey frame.
        alert.icon = NSApp.applicationIconImage
        return CenteredAlert.run(alert) == .alertFirstButtonReturn
    }
}

@MainActor enum CenteredAlert {
    /// `adjust` runs after layout and before the alert shows.
    static func run(_ alert: NSAlert, adjust: (NSAlert) -> Void = { _ in }) -> NSApplication.ModalResponse {
        let panel = place(alert, adjust: adjust)
        panel.level = .modalPanel
        panel.orderFront(nil)
        let response = NSApp.runModal(for: panel)
        panel.orderOut(nil)
        return response
    }

    /// Shows an alert that stays until the caller orders it out.
    static func show(_ alert: NSAlert) {
        place(alert, adjust: { _ in }).makeKeyAndOrderFront(nil)
    }

    private static func place(_ alert: NSAlert, adjust: (NSAlert) -> Void) -> NSWindow {
        // runModal(for:) centres a hidden window high on the screen, so order the alert in at its place first.
        alert.layout()
        adjust(alert)
        let panel = alert.window
        let host = ([NSApp.mainWindow].compactMap { $0 } + NSApp.orderedWindows).first {
            $0 !== panel && $0.isVisible && !$0.isMiniaturized && $0.canBecomeMain
        }
        let screen = (host?.screen ?? NSScreen.main)?.visibleFrame
        if let area = host?.frame ?? screen {
            panel.setFrameOrigin(centered(panel.frame.size, in: area, within: screen))
        }
        return panel
    }

    private static func centered(_ size: CGSize, in area: CGRect, within screen: CGRect?) -> CGPoint {
        var origin = CGPoint(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded())
        if let screen {
            origin.x = min(max(origin.x, screen.minX), max(screen.minX, screen.maxX - size.width))
            origin.y = min(max(origin.y, screen.minY), max(screen.minY, screen.maxY - size.height))
        }
        return origin
    }
}
