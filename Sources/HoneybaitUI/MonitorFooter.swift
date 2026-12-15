import SwiftUI
import AppKit
import HoneybaitCore
import HoneybaitIPC

struct MonitorControl: View {
    @ObservedObject var model: AppModel
    var body: some View {
        MonitorFooter(presentation: model.monitorPresentation, setupState: model.monitoringSetupState,
                      pendingTitle: model.monitorPendingTitle) {
            // Ignore repeats while a change is pending. The button keeps its look.
            guard !model.changingPause, !model.resumeChecking, !model.retrying,
                  !model.initialCheck else { return }
            guard model.canNavigate else { return }
            model.togglePause()
        }.equatable()
    }
}

// Equatable, so polling and unrelated updates never rebuild the button or swap its style.
struct MonitorFooter: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let presentation: MonitorFooterPresentation
    let setupState: MonitoringSetupState
    let pendingTitle: String?
    let perform: () -> Void
    init(presentation: MonitorFooterPresentation, setupState: MonitoringSetupState = .needsSetup,
         pendingTitle: String? = nil,
         perform: @escaping () -> Void) {
        self.presentation = presentation
        self.setupState = setupState
        self.pendingTitle = pendingTitle
        self.perform = perform
    }
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.presentation == rhs.presentation && lhs.pendingTitle == rhs.pendingTitle &&
            (lhs.presentation.action != .setup || lhs.setupState == rhs.setupState)
    }
    private var statusText: String { presentation.statusTitle }
    private var statusIcon: String { presentation.statusSymbol }
    private var actionText: String {
        switch presentation.action {
        case .setup: "Waiting for setup"
        case .pause: "Pause"
        case .resume: "Resume"
        }
    }
    private var actionTitle: String { pendingTitle ?? actionText }
    private var actionIcon: String { presentation.action == .pause ? "pause.fill" : "play.fill" }
    private var accessibilityStatus: String {
        if let pendingTitle { return "\(statusText), \(pendingTitle)" }
        return presentation.busy ? "\(statusText), waiting for confirmation" : statusText
    }
    private var setupLabel: String {
        switch setupState {
        case .checking: "Checking…"
        case .unavailable: "Monitoring unavailable"
        default: "Waiting for setup"
        }
    }
    var body: some View {
        Group {
            if presentation.action == .setup {
                Text(setupLabel)
                    .font(.body)
                    .foregroundStyle(HoneyAppearance.secondaryInk)
                    .multilineTextAlignment(.center)
                    .frame(minHeight: 28)
                    .accessibilityIdentifier("honeybait.setupStatus")
            } else {
                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        Image(systemName: statusIcon)
                            .liquidSymbol(statusIcon)
                            .frame(width: 16, height: 16, alignment: .center)
                            .foregroundStyle(presentation.status == .monitoring ? Color.green : Color.secondary)
                        Text(statusText).foregroundStyle(.primary)
                            .liquidText(statusText, alignment: .leading)
                            .frame(width: 116, alignment: .leading)
                    }
                    .frame(width: 138, alignment: .leading)
                    .animation(reduceMotion ? nil : LiquidMotion.text, value: presentation.status)
                    Button(action: perform) {
                        HStack(spacing: 6) {
                            ZStack {
                                if pendingTitle != nil {
                                    ProgressView().controlSize(.mini)
                                        .transition(.blurReplace)
                                } else {
                                    Image(systemName: actionIcon)
                                        .liquidSymbol(actionIcon)
                                        .frame(width: 14, alignment: .center)
                                        .transition(.blurReplace)
                                }
                            }
                            .frame(width: 14, height: 14)
                            .accessibilityHidden(true)
                            Text(actionTitle).fixedSize()
                                .liquidText(actionTitle)
                        }
                        .frame(width: 88, alignment: .center)
                        .animation(reduceMotion ? nil : LiquidMotion.text, value: actionTitle)
                    }
                    .modifier(GlassActionStyle(prominent: false))
                    .controlSize(.large)
                    .liquidLift(actionTitle)
                    .disabled(!presentation.enabled)
                    .accessibilityLabel(presentation.action == .pause ? "Pause Monitoring" : "Resume Monitoring")
                    .accessibilityValue(accessibilityStatus)
                    .accessibilityHint(presentation.busy ? "Waiting for monitoring to confirm the change." : "")
                    .accessibilityIdentifier("honeybait.monitorControl")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
}
