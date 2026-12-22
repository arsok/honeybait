import AppKit
import SwiftUI

enum HoneyAppearance {
    static let surface = Color(.sRGB, red: 24 / 255, green: 45 / 255, blue: 48 / 255, opacity: 1)
    /// Matches the AccentColor asset's dark value (#0B8187), which native selection uses.
    static let accent = Color(.sRGB, red: 11 / 255, green: 129 / 255, blue: 135 / 255, opacity: 1)
    static let secondaryInk = Color.secondary
    /// Low, so the desktop shows through. The dark material keeps the text contrast.
    static let tintOpacity = 0.08
    static let accentWashOpacity = 0.04
    /// Keeps a white label above 4.5:1 contrast (about 5.8:1).
    static let prominentTintOpacity = 0.79
    /// Solid fills for Reduce Transparency and Increase Contrast.
    static let prominentSolid = Color(.sRGB, red: 31 / 255, green: 104 / 255, blue: 110 / 255, opacity: 1)
    static let standardSolid = Color(.sRGB, red: 45 / 255, green: 66 / 255, blue: 69 / 255, opacity: 1)
    /// Lightens with the alert panel under it, so a secondary alert button keeps one contrast on any desktop.
    static let standardWash = Color(.sRGB, red: 65 / 255, green: 198 / 255, blue: 206 / 255, opacity: 0.155)
    static let calloutFill = Color.primary.opacity(0.06)
    static let calloutEdge = Color.primary.opacity(0.09)
}

struct HoneyBackdrop: View {
    var material: NSVisualEffectView.Material = .underWindowBackground
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            if reduceTransparency || contrast == .increased {
                HoneyAppearance.surface
            } else {
                BehindWindowMaterial(material: material)
                HoneyAppearance.surface.opacity(HoneyAppearance.tintOpacity)
                HoneyAppearance.accent.opacity(HoneyAppearance.accentWashOpacity)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct BehindWindowMaterial: NSViewRepresentable {
    let material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        if view.material != material { view.material = material }
    }
}

extension View {
    /// Install once on each titled window, outside all page transitions.
    func honeyWindowSurface(onWindowChange: @escaping (NSWindow?) -> Void = { _ in }) -> some View {
        self
            .background { HoneyBackdrop().ignoresSafeArea() }
            .background {
                WindowChromeConfigurator(onWindowChange: onWindowChange)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .containerBackground(.clear, for: .window)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .preferredColorScheme(.dark)
    }
}

private struct WindowChromeConfigurator: NSViewRepresentable {
    let onWindowChange: (NSWindow?) -> Void

    func makeNSView(context: Context) -> WindowProbe {
        let view = WindowProbe()
        view.onWindowChange = onWindowChange
        return view
    }
    func updateNSView(_ view: WindowProbe, context: Context) {
        view.onWindowChange = onWindowChange
    }

    final class WindowProbe: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?
        private weak var observed: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?(window)
            observe(window)
            guard let window else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            if !window.styleMask.contains(.fullSizeContentView) {
                window.styleMask.insert(.fullSizeContentView)
            }
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            WindowLock.apply(window)
        }

        override func layout() {
            super.layout()
            if let window { WindowLock.apply(window) }
        }

        /// AppKit and SwiftUI can reset the window at any update, so check the lock on layout, update and resize.
        private func observe(_ next: NSWindow?) {
            guard observed !== next else { return }
            let center = NotificationCenter.default
            if let observed {
                center.removeObserver(self, name: NSWindow.didUpdateNotification, object: observed)
                center.removeObserver(self, name: NSWindow.didResizeNotification, object: observed)
            }
            observed = next
            guard let next else { return }
            center.addObserver(self, selector: #selector(WindowProbe.windowDidChange(_:)),
                               name: NSWindow.didUpdateNotification, object: next)
            center.addObserver(self, selector: #selector(WindowProbe.windowDidChange(_:)),
                               name: NSWindow.didResizeNotification, object: next)
        }

        @objc private func windowDidChange(_ notification: Notification) {
            if let window { WindowLock.apply(window) }
        }
    }
}

/// Blocks tiling by blocking resize, since macOS has no public switch for one window's tiling.
/// SwiftUI's windowFullScreenBehavior(.disabled) alone leaves full screen available.
enum WindowLock {
    @MainActor static func apply(_ window: NSWindow) {
        var behavior: NSWindow.CollectionBehavior = window.collectionBehavior
        behavior.remove(.fullScreenPrimary)
        behavior.insert(.fullScreenNone)
        behavior.insert(.fullScreenDisallowsTiling)
        if behavior != window.collectionBehavior { window.collectionBehavior = behavior }
        if window.styleMask.contains(.resizable) { window.styleMask.remove(.resizable) }
        if let zoom: NSButton = window.standardWindowButton(.zoomButton), zoom.isEnabled {
            zoom.isEnabled = false
        }
    }
}

/// Liquid Glass ignores its page's fade, so a glass button reads this to dissolve its glass.
private struct PageShownKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var pageShown: Bool {
        get { self[PageShownKey.self] }
        set { self[PageShownKey.self] = newValue }
    }
}

/// An explicit capsule, since a macOS glass button can pick a rectangular bezel in an inspector.
struct GlassActionStyle: ViewModifier {
    var prominent = false
    /// Draws plain fills, since glass inside a fading or growing view turns milky.
    var solid = false

    func body(content: Content) -> some View {
        content.buttonStyle(CapsuleGlassButtonStyle(prominent: prominent, solid: solid))
    }
}

private struct CapsuleGlassButtonStyle: ButtonStyle {
    let prominent: Bool
    let solid: Bool

    func makeBody(configuration: Configuration) -> some View {
        GlassCapsuleButton(configuration: configuration, prominent: prominent, solid: solid)
    }
}

private struct GlassCapsuleButton: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    let solid: Bool
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.pageShown) private var pageShown
    /// Lets the glass grow in when the button appears instead of popping in with its page.
    @State private var appeared = false
    @State private var pointer: CGPoint?
    @State private var bounds = CGSize(width: 80, height: 28)

    private var height: CGFloat {
        switch size {
        case .extraLarge: return 36
        case .large: return 32
        default: return 28
        }
    }
    private var horizontalPadding: CGFloat {
        switch size {
        case .extraLarge: return 16
        case .large: return 14
        default: return 12
        }
    }
    private var accessible: Bool { reduceTransparency || contrast == .increased }
    private var filled: Bool { solid || accessible }
    private var standardFill: Color { accessible ? HoneyAppearance.standardSolid : HoneyAppearance.standardWash }
    private var pressed: Bool { configuration.isPressed && enabled }
    private var hovering: Bool { pointer != nil && enabled }

    private var glass: Glass {
        // A disabled prominent action keeps a faint accent, so a busy step still reads as the same control.
        let tint = HoneyAppearance.accent.opacity(enabled ? HoneyAppearance.prominentTintOpacity : 0.14)
        return prominent ? Glass.regular.tint(tint) : Glass.clear
    }

    private var ink: Color {
        guard enabled else { return Color.primary.opacity(0.62) }
        return Color.primary.opacity(pressed ? 0.78 : 1)
    }

    private var lift: CGFloat {
        guard pressed, !reduceMotion else { return 1 }
        return 1 + LiquidMotion.pressedSizeIncrease / max(bounds.width, bounds.height, 1)
    }

    private var specularCenter: UnitPoint {
        guard let pointer else { return .center }
        return UnitPoint(x: pointer.x / max(bounds.width, 1), y: pointer.y / max(bounds.height, 1))
    }

    var body: some View {
        let shape = Capsule()
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(ink)
            .lineLimit(1)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: height)
            .contentShape(shape)
            .background { surface(shape) }
            .overlay { response(shape) }
            .overlay { edge(shape) }
            .animation(reduceMotion ? nil : LiquidMotion.quick, value: enabled)
            .scaleEffect(lift)
            // Keyed on pressed, so the lift-off still runs when the action disables the button in the same update.
            .animation(pressed ? LiquidMotion.liftOn : LiquidMotion.liftOff, value: pressed)
            .onGeometryChange(for: CGSize.self) { proxy in proxy.size } action: { bounds = $0 }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let location): pointer = location
                case .ended: pointer = nil
                }
            }
    }

    @ViewBuilder private func surface(_ shape: Capsule) -> some View {
        if filled {
            shape.fill(prominent && enabled ? HoneyAppearance.prominentSolid : standardFill)
        } else {
            let shown = pageShown && appeared
            Color.clear
                .glassEffect(shown ? glass : Glass.identity, in: shape)
                .glassEffectTransition(.materialize)
                .animation(reduceMotion ? nil : Animation.easeInOut(duration: 0.24), value: shown)
                .onAppear { appeared = true }
        }
    }

    @ViewBuilder private func response(_ shape: Capsule) -> some View {
        if filled {
            shape.fill(Color.primary.opacity(hovering ? 0.08 : 0))
                .allowsHitTesting(false)
        } else {
            let reach = max(bounds.width, bounds.height) * 0.8
            ZStack {
                shape.fill(Color.white.opacity(hovering ? (pressed ? 0.09 : 0.05) : 0))
                shape.fill(RadialGradient(colors: [Color.white.opacity(pressed ? 0.24 : 0.15), Color.white.opacity(0)],
                                          center: specularCenter, startRadius: 0, endRadius: reach))
                    .opacity(hovering ? 1 : 0)
            }
            .animation(.easeOut(duration: hovering ? 0.12 : 0.22), value: hovering)
            .animation(.easeOut(duration: 0.12), value: pressed)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func edge(_ shape: Capsule) -> some View {
        if focused {
            shape.strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
                .allowsHitTesting(false)
        } else if accessible {
            shape.strokeBorder(Color.primary.opacity(0.6), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

/// SwiftUI's `.help` has no "none", and an if/else around it restarts the label's animation.
struct ToolTipRegion: NSViewRepresentable {
    let text: String?

    func makeNSView(context: Context) -> ToolTipView {
        let view = ToolTipView()
        view.toolTip = text
        return view
    }

    func updateNSView(_ view: ToolTipView, context: Context) {
        if view.toolTip != text { view.toolTip = text }
    }

    final class ToolTipView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

