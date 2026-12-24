import SwiftUI
import AppKit

/// Draws inside the window, so the alert fades and grows with the window's own layers.
struct WindowAlert: Identifiable {
    let id = UUID()
    let title: String
    var message: String? = nil
    /// Adds medium-weight lines under the message.
    var notes: [String] = []
    var field: WindowAlertField? = nil
    /// Names the default button, which Return presses.
    var action: String? = nil
    /// Names the button that Escape presses.
    var cancel: String? = nil
    /// Replaces the buttons with a progress bar and its own Cancel button.
    var progress: UpdateProgress? = nil
}

struct WindowAlertField {
    let placeholder: String
    let text: Binding<String>
    /// Enables the action only for text it can use.
    let accepts: (String) -> Bool
}

/// Shows one alert at a time and queues the rest.
@MainActor final class WindowAlerts: ObservableObject {
    static let shared = WindowAlerts()
    static let fadeIn: Double = 0.35
    static let fadeOut: Double = 0.3
    /// The content fades out faster than the alert fades in, and the alert starts later.
    static let contentFadeOut: Double = 0.15
    static let lead: Double = 0.1

    /// Starts fast and slows down.
    static func fade(showing: Bool) -> Animation {
        .easeOut(duration: showing ? fadeIn : fadeOut)
    }
    /// Fades the window's content and toolbar under an alert.
    static func contentFade(showing: Bool) -> Animation {
        .easeOut(duration: showing ? contentFadeOut : fadeOut)
    }

    @Published private(set) var current: WindowAlert?
    @Published private(set) var leaving = false
    private var queue: [WindowAlert] = []
    private var answers: [UUID: CheckedContinuation<Bool, Never>] = [:]

    /// Holds from the moment an alert opens until it has faded out, so nothing under it takes input.
    var covering: Bool { current != nil }
    var shown: Bool { current != nil && !leaving }

    /// Returns true for the action, and false for Cancel or a closed window.
    func ask(_ alert: WindowAlert) async -> Bool {
        await withCheckedContinuation { (answer: CheckedContinuation<Bool, Never>) in
            answers[alert.id] = answer
            open(alert)
        }
    }

    /// Opens an alert without waiting for its answer.
    func show(_ alert: WindowAlert) { open(alert) }

    /// Opens an alert in the current window without bringing honeybait forward.
    func showInPlace(_ alert: WindowAlert) { enqueue(alert) }

    func answer(_ id: UUID, _ accepted: Bool) {
        guard current?.id == id, !leaving else { return }
        answers.removeValue(forKey: id)?.resume(returning: accepted)
        dismiss()
    }

    func close(_ id: UUID) {
        if current?.id == id {
            if !leaving { dismiss() }
        } else {
            queue.removeAll { $0.id == id }
        }
    }

    /// Answers each question with Cancel and keeps a progress alert for the next window.
    func windowClosed() {
        let pending: [WindowAlert] = (current.map { [$0] } ?? []) + queue
        for alert in pending { answers.removeValue(forKey: alert.id)?.resume(returning: false) }
        let kept: [WindowAlert] = pending.filter { $0.progress != nil }
        leaving = false
        current = kept.first
        queue = Array(kept.dropFirst())
    }

    private func open(_ alert: WindowAlert) {
        AppModel.shared.showWindow()
        enqueue(alert)
    }

    private func enqueue(_ alert: WindowAlert) {
        if current == nil { current = alert } else { queue.append(alert) }
    }

    private func dismiss() {
        leaving = true
        let id = current?.id
        let delay: Double = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Self.fadeOut
        Task {
            try? await Task.sleep(for: .seconds(delay))
            guard current?.id == id else { return }
            leaving = false
            current = queue.isEmpty ? nil : queue.removeFirst()
        }
    }
}

/// Fades the window's content out and draws the current alert on the bare window surface.
struct WindowAlertLayer: ViewModifier {
    @ObservedObject var alerts: WindowAlerts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .disabled(alerts.covering)
            .animation(reduceMotion ? nil : WindowAlerts.contentFade(showing: alerts.shown)) {
                $0.opacity(alerts.shown ? 0 : 1)
            }
            .overlay {
                ZStack {
                    // Takes the clicks that AppKit views in the faded content would still get.
                    Color.clear
                        .contentShape(Rectangle())
                        .allowsHitTesting(alerts.covering)
                        .accessibilityHidden(true)
                    if let alert = alerts.current {
                        WindowAlertPanel(alert: alert, leaving: alerts.leaving) { accepted in
                            alerts.answer(alert.id, accepted)
                        }
                        .id(alert.id)
                    }
                }
                // Centres the alert in the whole window, title bar included.
                .ignoresSafeArea()
            }
            .onDisappear { alerts.windowClosed() }
    }
}

private struct WindowAlertPanel: View {
    let alert: WindowAlert
    let leaving: Bool
    let answer: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false
    @FocusState private var typing: Bool

    static let width: CGFloat = 300

    private var visible: Bool { arrived && !leaving }
    private var zoom: CGFloat { visible || reduceMotion ? 1 : 0.96 }
    private var accepted: Bool {
        guard let field = alert.field else { return true }
        return field.accepts(field.text.wrappedValue)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        VStack(spacing: 0) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().interpolation(.high).scaledToFit()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            Text(alert.title)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 14)
            if let message = alert.message {
                Text(message)
                    .font(.body)
                    .padding(.top, 6)
            }
            if !alert.notes.isEmpty {
                VStack(spacing: 4) {
                    ForEach(alert.notes, id: \.self) { note in
                        Text(note).font(.body.weight(.medium))
                    }
                }
                .padding(.top, 10)
            }
            if let field = alert.field {
                TextField(field.placeholder, text: field.text)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                    .focused($typing)
                    .onSubmit { if accepted { answer(true) } }
                    .padding(.top, 14)
            }
            if let progress = alert.progress {
                ProgressRow(progress: progress)
            } else {
                buttons.padding(.top, 22)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        // The icon's artwork starts 5 pt below its frame, so the top inset is 5 pt smaller.
        .padding(EdgeInsets(top: 23, leading: 28, bottom: 28, trailing: 28))
        .frame(width: Self.width)
        .background {
            shape.fill(.regularMaterial)
                .shadow(color: Color.black.opacity(0.45), radius: 25, y: 18)
        }
        .overlay { shape.strokeBorder(Color.white.opacity(0.13), lineWidth: 1).allowsHitTesting(false) }
        .animation(reduceMotion ? nil : WindowAlerts.fade(showing: !leaving).delay(leaving ? 0 : WindowAlerts.lead)) {
            $0.opacity(visible ? 1 : 0).scaleEffect(zoom)
        }
        .onAppear {
            arrived = true
            // The field takes focus only after it is in the window.
            if alert.field != nil { Task { typing = true } }
            NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                                 userInfo: [.announcement: alert.title, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if let cancel = alert.cancel {
                Button { answer(false) } label: { Text(cancel).frame(maxWidth: .infinity) }
                    .modifier(GlassActionStyle(solid: true))
                    .keyboardShortcut(.cancelAction)
            }
            if let action = alert.action {
                Button { answer(true) } label: { Text(action).frame(maxWidth: .infinity) }
                    .modifier(GlassActionStyle(prominent: true, solid: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!accepted)
            }
        }
        .controlSize(.regular)
        .background {
            if alert.cancel == nil {
                EscapeKey { answer(false) }.allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

/// Closes a one-button alert on Escape: a SwiftUI button takes one shortcut, and Return has it.
private struct EscapeKey: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> Catcher {
        let view = Catcher()
        view.action = action
        return view
    }
    func updateNSView(_ view: Catcher, context: Context) {
        view.action = action
    }

    final class Catcher: NSView {
        var action: () -> Void = {}

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.charactersIgnoringModifiers == "\u{1b}",
                  event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
            else { return super.performKeyEquivalent(with: event) }
            action()
            return true
        }
    }
}

private struct ProgressRow: View {
    @ObservedObject var progress: UpdateProgress

    var body: some View {
        VStack(spacing: 0) {
            if progress.step == .waiting {
                Text("Waiting for the background service\n(takes up to a minute)…")
                    .font(.body)
                    .padding(.top, 6)
            }
            Group {
                if let fraction = progress.fraction {
                    ProgressView(value: fraction).progressViewStyle(.linear)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            .padding(.vertical, 18)
            Button { progress.cancel() } label: { Text("Cancel").frame(maxWidth: .infinity) }
                .modifier(GlassActionStyle(solid: true))
                .keyboardShortcut(.cancelAction)
                .disabled(progress.step == .installing)
                .controlSize(.regular)
        }
    }
}
