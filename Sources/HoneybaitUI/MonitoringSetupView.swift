import SwiftUI
import AppKit
import HoneybaitCore
import HoneybaitIPC

@MainActor struct MonitoringSetupView: View {
    @ObservedObject var model: AppModel
    @State private var settledUnavailable = false
    // Lags the model's action, so a busy → idle → busy bounce never flickers the capsule.
    @State private var shownAction: SetupAction?
    @State private var clicks = 0
    // After a click the capsule stays busy long enough to read as a step.
    @State private var busySince: Date?
    // Starts at the model's count, so showing setup again never shakes by itself.
    @State private var answeredDeclines: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: AppModel) {
        _model = ObservedObject(wrappedValue: model)
        _answeredDeclines = State(initialValue: model.authorizationDeclines)
    }

    private var setupComplete: Bool { model.canNavigate && !model.initialCheck }
    private var serviceGranted: Bool { model.setupBackground == .granted }
    private var accessGranted: Bool { !model.awaitingAccessReturn && model.displayAccessGranted }
    private var busy: Bool { model.awaitingAccessReturn || model.retrying || model.changingPause || model.resumeChecking || model.checkingStatus }
    private var state: MonitoringSetupState {
        // A confirmed Full Disk Access denial needs setup.
        if serviceGranted && model.fda == .denied && !model.initialCheck { return .needsSetup }
        return model.monitoringSetupState
    }
    private var settling: Bool { busy || state == .checking || (state == .unavailable && !settledUnavailable) }
    private var nextAction: SetupAction? {
        guard !setupComplete, !model.initialCheck, !busy else { return nil }
        if state == .unavailable && !settledUnavailable { return nil }
        if model.startupFailure != nil || model.setupBackground == .unverified { return .retryMonitoring }
        if model.setupBackground == .checking { return nil }
        if serviceGranted && model.phase == .unavailable && model.fda != .denied && !model.data.paused {
            return settledUnavailable ? .retryMonitoring : nil
        }
        if serviceGranted && model.phase == .connecting && !model.data.paused { return nil }
        return SetupAction.next(background: model.setupBackground,
            complete: model.setupVerified || model.verifiedPause, busy: busy, paused: model.data.paused)
    }
    private var backgroundDetail: String? {
        guard !busy, !model.initialCheck else { return nil }
        if let error = model.startupFailure ?? model.setupFailure { return error }
        guard settledUnavailable else { return nil }
        if model.setupBackground == .unverified { return "The background service status could not be verified." }
        if model.serviceConnectionFailed { return "The background service did not respond. Enable it again to continue." }
        if settledUnavailable && state == .unavailable && serviceGranted { return model.note }
        return nil
    }
    private var serviceStatus: String {
        if serviceGranted { return "Enabled" }
        if settling { return "Checking…" }
        switch model.setupBackground {
        case .checking: return "Checking…"
        case .notRegistered: return "Not enabled"
        case .unavailable: return "Not responding"
        case .unverified, .granted: return "Not verified"
        }
    }
    // Only the background service can check Full Disk Access, so without it the status is unknown.
    private var accessStatus: String {
        if accessGranted || setupComplete { return "Allowed" }
        if !serviceGranted { return "Awaiting check" }
        return "Needs access"
    }
    private struct ActionKey: Equatable {
        let action: SetupAction?
        let clicks: Int
    }
    private var setupTitle: String {
        setupComplete ? "Ready" : shownAction?.title ?? "Checking…"
    }
    var body: some View {
        CenteredPage {
            content.frame(maxWidth: 480)
        }
        // As tall as About's colophon band, so switching tabs moves neither the column nor the action.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actionButton
                .padding(.top, 11)
                .padding(.bottom, 39)
        }
        .accessibilityIdentifier("honeybait.monitoringSetup")
        .task(id: ActionKey(action: nextAction, clicks: clicks)) {
            guard let next = nextAction else { shownAction = nil; return }
            if shownAction != next {
                // A cancelled prompt brings the same action straight back with one shake.
                let declined = model.authorizationDeclines != answeredDeclines
                if shownAction == nil && !declined {
                    // At least 0.24 s of availability and 0.7 s of Checking… after a click, so each step reads as a change.
                    let held = busySince.map { Date.now.timeIntervalSince($0) } ?? 1
                    let wait = max(0.24, 0.7 - held)
                    do { try await Task.sleep(for: .milliseconds(Int(wait * 1000))) } catch { return }
                    guard !Task.isCancelled, nextAction == next else { return }
                }
                shownAction = next
                busySince = nil
                if declined { answeredDeclines = model.authorizationDeclines }
            }
        }
        .task(id: state == .unavailable && !busy) {
            settledUnavailable = false
            guard state == .unavailable, !busy else { return }
            do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
            guard !Task.isCancelled, state == .unavailable, !busy else { return }
            settledUnavailable = true
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .center, spacing: 8) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().interpolation(.high).scaledToFit()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                let headline = setupComplete ? "honeybait is ready" : (settledUnavailable && state == .unavailable ? state.title : "Set up honeybait")
                Text(headline)
                    .font(.title.weight(.medium))
                    .liquidText(headline)
                    .accessibilityIdentifier("honeybait.monitoringState")
                let subtitle = setupComplete ? "Everything set up." : "Leaves fake secret files around. If some process opens one, you’ll know."
                Text(subtitle)
                    .foregroundStyle(HoneyAppearance.secondaryInk)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .liquidText(subtitle)
            }
            .frame(maxWidth: .infinity, minHeight: 128, alignment: .top)
            Divider()
            permission("Background Service", detail: "Monitors honeypots in the background.",
                       status: serviceStatus, granted: serviceGranted,
                       identifier: "background")
            Divider()
            permission("Full Disk Access", detail: "Shows which process opened a honeypot.",
                       status: accessStatus, granted: accessGranted || setupComplete,
                       identifier: "access")
            if let backgroundDetail {
                SelectableText(backgroundDetail, font: SelectableText.callout,
                               color: NSColor.secondaryLabelColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : LiquidMotion.text, value: backgroundDetail)
    }
    private var actionButton: some View {
        Button {
            guard let action = shownAction else { return }
            shownAction = nil
            busySince = .now
            clicks &+= 1
            perform(action)
        } label: {
            // The verified rows carry the checkmarks, so Ready has none.
            Text(setupTitle)
                .frame(width: 220)
                .liquidText(setupTitle)
                .overlay(alignment: .trailing) {
                    let spinning = shownAction == nil && !setupComplete
                    ProgressView().controlSize(.small)
                        .tint(Color.primary)
                        .opacity(spinning ? 1 : 0)
                        .scaleEffect(spinning || reduceMotion ? 1 : LiquidMotion.markScale)
                        .animation(reduceMotion ? LiquidMotion.text : LiquidMotion.mark, value: spinning)
                        .accessibilityHidden(true)
                }
        }
        .modifier(GlassActionStyle(prominent: true))
        .controlSize(.extraLarge)
        .liquidLift(setupTitle)
        .shake(answeredDeclines)
        .disabled(shownAction == nil)
        .accessibilityIdentifier("honeybait.setupAction")
        .frame(maxWidth: .infinity, alignment: .center)
    }
    private func permissionStatus(_ status: String, granted: Bool) -> some View {
        HStack(spacing: 5) {
            ZStack {
                if granted {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .transition(reduceMotion ? AnyTransition.opacity
                                                 : AnyTransition.scale(scale: LiquidMotion.markScale).combined(with: .opacity))
                        .accessibilityHidden(true)
                }
            }
            .animation(LiquidMotion.mark, value: granted)
            Text(status).liquidText(status, alignment: .trailing)
        }
        .foregroundStyle(HoneyAppearance.secondaryInk)
        .fixedSize(horizontal: false, vertical: true)
    }
    private func perform(_ action: SetupAction) {
        guard nextAction == action else { return }
        switch action {
        case .enableService: model.enableBackgroundService()
        case .resumeSetup: model.togglePause()
        case .allowAccess: model.openAccessSettings()
        case .retryMonitoring: model.retryMonitoringStatus()
        }
    }
    private func permission(_ name: String, detail: String, status: String,
                            granted: Bool, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(name).font(.body.weight(.medium))
                    .accessibilityIdentifier("honeybait.setupTitle.\(identifier)")
                Spacer(minLength: 0)
                permissionStatus(status, granted: granted)
                    .font(.callout)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 220, alignment: .trailing)
                    .accessibilityIdentifier("honeybait.setupStatus.\(identifier)")
            }
            Text(detail).font(.callout).foregroundStyle(HoneyAppearance.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
    }
}
