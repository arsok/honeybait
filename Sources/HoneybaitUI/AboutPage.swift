import SwiftUI
import AppKit
import HoneybaitCore
import HoneybaitIPC

struct AboutPage: View {
    @State private var iconTaps = 0

    var body: some View {
        CenteredPage(horizontalPadding: 28, verticalPadding: 28) {
            VStack(spacing: 0) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().interpolation(.high).scaledToFit()
                    .frame(width: 112, height: 112)
                    .modifier(IconWobble(trigger: iconTaps))
                    .modifier(IconHover())
                    .shadow(color: .black.opacity(0.28), radius: 12, y: 5)
                    .contentShape(Rectangle())
                    .onTapGesture { iconTaps += 1 }
                    .accessibilityHidden(true)
                Text("honeybait")
                    .font(.title.weight(.medium))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 16)
                Text("Placing honeypots since 2026")
                    .font(.body)
                    .foregroundStyle(HoneyAppearance.secondaryInk)
                    .padding(.top, 2)
                Text("Leaves fake secret files around.\nIf some process opens one, you'll know.")
                    .font(.title3)
                    .foregroundStyle(Color.primary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 20)
            }
            .frame(maxWidth: 520)
        }
        // An inset, so on a short window the column moves up or scrolls and stays clear of the colophon.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 5) {
                SelectableText("Version \(AboutInfo.version)", font: SelectableText.callout,
                               color: NSColor.secondaryLabelColor, alignment: .center, lines: 1)
                    .fixedSize()
                    // Cancels the text field's side insets, so the gaps around both dots match.
                    .padding(.horizontal, -4)
                FooterDot()
                UpdateLink()
                FooterDot()
                RepositoryLink()
            }
            .frame(maxWidth: .infinity, minHeight: 32)
            .padding(.bottom, 32)
            // As tall as the setup page's action band.
            .padding(.top, 22)
        }
        .accessibilityIdentifier("honeybait.aboutPage")
    }
}

private struct FooterDot: View {
    var body: some View {
        Text("·").font(.callout).foregroundStyle(HoneyAppearance.secondaryInk).accessibilityHidden(true)
    }
}

/// Looks like a link and runs the same check as the menus.
private struct UpdateLink: View {
    @ObservedObject private var updater = AppUpdater.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pageShown) private var pageShown
    @State private var degrees = 0.0
    @State private var spinning = false

    var body: some View {
        Button { updater.checkNow() } label: {
            HStack(spacing: 3) {
                Text("Check for Updates")
                Image(systemName: "arrow.clockwise")
                    .imageScale(.small)
                    .rotationEffect(.degrees(degrees))
                    .accessibilityHidden(true)
            }
        }
        .modifier(FooterLinkStyle(dimmed: updater.busy))
        .disabled(updater.busy)
        .onChange(of: updater.busy) { _, busy in
            if busy && !spinning && !reduceMotion { spin(.speedUp) }
        }
        .onChange(of: pageShown) { _, shown in
            if shown && !spinning && !reduceMotion { spin(.arrive) }
        }
    }

    private func spin(_ phase: SpinPhase) {
        spinning = true
        withAnimation(phase.animation) { degrees += phase.degrees } completion: {
            switch phase {
            case .speedUp, .cruise:
                spin(updater.busy ? .cruise : .slowDown)
            case .arrive, .slowDown:
                if updater.busy { spin(.speedUp) } else { spinning = false }
            }
        }
    }
}

/// Turns the arrow clockwise in whole turns: once when About opens, and for as long as a check runs.
private enum SpinPhase {
    case arrive, speedUp, cruise, slowDown

    var degrees: Double { self == .speedUp || self == .slowDown ? 180 : 360 }

    // Quadratic half turns start and end at the cruise speed, so the arrow never jerks.
    var animation: Animation {
        switch self {
        // Lets the page fade in partly first, so the turn stays visible.
        case .arrive: return Animation.smooth(duration: 0.7).delay(0.1)
        case .speedUp: return Animation.timingCurve(1 / 3, 0, 2 / 3, 1 / 3, duration: 0.6)
        case .cruise: return Animation.linear(duration: 0.6)
        case .slowDown: return Animation.timingCurve(1 / 3, 2 / 3, 2 / 3, 1, duration: 0.6)
        }
    }
}

private struct RepositoryLink: View {
    var body: some View {
        Button { NSWorkspace.shared.open(AboutInfo.repository) } label: {
            HStack(spacing: 2) {
                Text("GitHub")
                Image(systemName: "arrow.up.right").imageScale(.small).accessibilityHidden(true)
            }
        }
        .modifier(FooterLinkStyle())
        .help("github.com/arsok/honeybait")
        .accessibilityLabel("honeybait on GitHub")
        .accessibilityAddTraits(.isLink)
    }
}

private struct FooterLinkStyle: ViewModifier {
    var dimmed = false
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        // A Link draws in the system link colour on macOS, so a button keeps the grey.
        content
            .buttonStyle(FooterLinkButtonStyle())
            .font(.callout)
            .foregroundStyle(hovering && enabled ? Color.primary : HoneyAppearance.secondaryInk)
            .opacity(dimmed ? 0.5 : 1)
            .onHover { hovering = $0 }
            .pointerStyle(.link)
            .animation(LiquidMotion.quick, value: hovering)
    }
}

/// Draws the label without the plain style's disabled look, so the footer fades as one line under an alert.
private struct FooterLinkButtonStyle: ButtonStyle {
    // HoneybaitIPC's Configuration hides the protocol's alias in this file.
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

enum AboutInfo {
    /// SwiftUI previews run outside the app bundle and have no version.
    static let version: String = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        .map { AppVersion($0)?.description ?? $0 } ?? "—"
    static let repository = URL(string: "https://github.com/arsok/honeybait")!
}
