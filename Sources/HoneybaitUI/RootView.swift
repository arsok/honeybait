import SwiftUI
import AppKit
import HoneybaitCore
import HoneybaitIPC

@MainActor struct RootView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var alerts = WindowAlerts.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var addSheet = AddSheetPresenter()
    @State private var tableSort = [KeyPathComparator(\Activity.time, order: .reverse)]
    @State private var revealedWorkspace = false
    @State private var showedAccessStep = false
    @State private var setupAlert: UUID?
    /// Set when setup showed a step to act on, so its verified state stays on screen before the hand-off.
    @State private var setupNeeded = false
    /// Kept while About shows, so the workspace fades out and back as one piece.
    @State private var lastWorkspacePage: SectionName = .activity
    private var verifiedReady: Bool { model.canNavigate && !model.initialCheck }
    /// Shows setup only if access is still missing this long into a quiet re-check.
    private static let recheckGrace: Duration = .seconds(8)
    private struct GateKey: Equatable { let ready: Bool; let atOnce: Bool; let starting: Bool }
    /// The model's start window limits this wait.
    private var serviceStarting: Bool { model.initialCheck && !model.serviceConnected }
    /// Nothing is left to re-check, so setup shows without the grace.
    private var setupAtOnce: Bool {
        model.serviceRemoved || model.startupFailure != nil || (model.slowStart && model.serviceConnectionFailed)
    }
    private var ready: Bool { revealedWorkspace }

    init(model: AppModel) {
        _model = ObservedObject(wrappedValue: model)
        // A window opened after the launch check reveals the workspace only while access is verified.
        let opens: Bool = model.opensWorkspace && (model.initialCheck || model.canNavigate)
        _revealedWorkspace = State(initialValue: opens)
    }
    private var page: SectionName {
        if model.section == .about { return .about }
        return ready ? (model.section ?? .activity) : .activity
    }
    private var navigationSections: [SectionName] { ready ? SectionName.allCases : [.activity, .about] }
    private func navigationTitle(_ section: SectionName) -> String {
        section == .activity && !ready ? "Setup" : section.rawValue
    }
    private var workspacePage: SectionName { page == .about ? lastWorkspacePage : page }
    /// Coming back from About the whole workspace fades, so the page inside it switches at once.
    private var pageFades: Bool { !model.cameFromAbout }
    @State private var selectedPot: String?
    @State private var revealedPot: String?
    @State private var newName = ""
    private var potActions: HoneypotActions {
        HoneypotActions(model: model, beginRename: { pot in rename(pot) })
    }
    /// Keeps the inspected selection through transient list relayouts.
    private var potSelection: Binding<String?> {
        Binding(get: { selectedPot }, set: { next in
            if let next { selectedPot = next }
        })
    }
    private var chosenPot: Pot? { model.visiblePots.first { $0.id == selectedPot } }
    private var showsEmptyActivity: Bool { workspacePage == .activity && model.data.events.isEmpty }
    private var showDetails: Bool { ready && !showsEmptyActivity }
    /// The callout band moves the workspace's middle down by half its height, so the empty message moves up as much.
    private var emptyLift: CGFloat {
        guard ready, model.warningEvent != nil else { return 0 }
        return UnexpectedAccessWarning.bandHeight / 2
    }
    private var detailsFade: Bool { pageFades || workspacePage == lastWorkspacePage }
    private func selectInitialRows() {
        guard ready else { return }
        if model.chosen == nil {
            model.selectActivity(model.data.events.sorted(using: tableSort).first?.id)
        }
    }
    var body: some View {
        permissionObservedWindow
            .onChange(of: model.fda, initial: true) { _, grant in
                if grant == .denied { showedAccessStep = true }
            }
            .onChange(of: model.awaitingAccessReturn, initial: true) { _, waiting in
                if waiting { showedAccessStep = true }
            }
            .onChange(of: !verifiedReady && !model.initialCheck && !revealedWorkspace, initial: true) { _, shown in
                if shown { setupNeeded = true }
            }
            .task(id: GateKey(ready: verifiedReady, atOnce: setupAtOnce, starting: serviceStarting)) {
                if verifiedReady {
                    guard !revealedWorkspace else { return }
                    if setupNeeded {
                        // Let the verified checkmarks finish and rest on screen before the hand-off.
                        let hold: Duration = showedAccessStep ? .milliseconds(1650) : .milliseconds(1000)
                        do { try await Task.sleep(for: hold) } catch { return }
                        guard !Task.isCancelled, verifiedReady else { return }
                    }
                    // Already granted at launch: no setup to look at, no hold.
                    showedAccessStep = false
                    setupNeeded = false
                    revealedWorkspace = true
                } else if revealedWorkspace {
                    if !setupAtOnce {
                        guard !serviceStarting else { return }
                        do { try await Task.sleep(for: Self.recheckGrace) } catch { return }
                        guard !Task.isCancelled, !verifiedReady else { return }
                    }
                    if let problem = model.setupProblem {
                        report(problem)
                        // Setup replaces the page once the alert hides it.
                        do { try await Task.sleep(for: .seconds(WindowAlerts.fadeIn)) } catch { return }
                        model.navigate(.activity)
                    }
                    revealedWorkspace = false
                }
            }
            .transaction { if reduceMotion { $0.animation = nil; $0.disablesAnimations = true } }
    }

    private func report(_ problem: SetupProblem) {
        let alert = model.alert(for: problem)
        setupAlert = alert.id
        alerts.showInPlace(alert)
    }

    /// Split out, so each SwiftUI expression stays small enough for the Swift 6 type checker.
    private var workspaceRow: some View {
        ZStack {
            HStack(spacing: 0) {
                workspace.frame(maxWidth: .infinity, maxHeight: .infinity)
                // Always laid out, so the list keeps its width and the pane fades instead of popping in.
                inspectorColumn
                    .modifier(WorkspaceVisibility(visible: showDetails, animated: detailsFade))
            }
            // Over the whole workspace, so it sits in the middle of the window.
            EmptyActivity(model: model, honeypotsOpen: ready)
                .offset(y: -emptyLift)
                .modifier(WorkspaceVisibility(visible: showsEmptyActivity, animated: detailsFade))
        }
        .clipped()
        .onExitCommand {
            if page == .activity { model.clearActivitySelection() }
            else if page == .pots { selectedPot = nil }
        }
    }

    private let inspectorHeaderHeight: CGFloat = 36

    private var inspectorColumn: some View {
        HStack(spacing: 0) {
            Divider()
            VStack(spacing: 0) {
                // 36 pt = the table's 8 pt top inset plus its 28 pt header, so the divider continues the header line.
                Text("Details").font(.body.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .frame(height: inspectorHeaderHeight)
                Divider()
                ZStack {
                    ActivityInspector(model: model, showHoneypot: showHoneypot, honeypotsOpen: ready)
                        .modifier(WorkspaceVisibility(visible: workspacePage == .activity, animated: pageFades))
                    Group {
                        if let pot = chosenPot { PotInspector(pot: pot, status: model.status(of: pot)) }
                        else { ContentUnavailableView("No honeypot selected", systemImage: "doc") }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .modifier(WorkspaceVisibility(visible: workspacePage == .pots, animated: pageFades))
                }
            }
            .frame(width: 300)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 301)
    }

    /// The footer keeps the workspace page's count while About fades in.
    private var itemCount: Int { workspacePage == .activity ? model.data.events.count : model.visiblePots.count }
    private var showsRecreate: Bool { workspacePage == .pots && model.data.recreatable > 0 }

    private var countLabel: some View {
        CounterText(count: itemCount,
                    singular: workspacePage == .activity ? "event" : "honeypot",
                    plural: workspacePage == .activity ? "events" : "honeypots")
            .font(.callout).foregroundStyle(HoneyAppearance.secondaryInk)
            .accessibilityIdentifier("honeybait.itemCount")
    }

    private var recreateAction: some View {
        let count = model.data.recreatable
        return Button("Recreate Default Honeypots") { model.recreateHoneypots() }
            .modifier(GlassActionStyle())
            .controlSize(.regular)
            .fixedSize()
            // A quiet re-check keeps it enabled; a tap then does nothing.
            .disabled(!(model.canRecreateHoneypots || (model.quietRecheck && count > 0 && !model.recreating)))
            .accessibilityIdentifier("honeybait.recreateAll")
            .transition(.scale(scale: 0.6, anchor: .leading).combined(with: .opacity))
    }

    @ViewBuilder private var workspaceFooter: some View {
        if ready {
            Divider()
            HStack(spacing: 12) {
                countLabel
                if showsRecreate { recreateAction }
                Spacer(minLength: 0)
                MonitorControl(model: model).fixedSize(horizontal: true, vertical: false)
            }
            .frame(minHeight: 32)
            // 20 pt lines up the status and Pause with the inspector's content.
            .padding(.horizontal, 20).padding(.vertical, 12)
            .animation(reduceMotion ? nil : LiquidMotion.drop, value: showsRecreate)
        }
    }

    private var workspaceLayout: some View {
        VStack(spacing: 0) {
            workspaceRow
            workspaceFooter
        }
    }

    /// About sits beside the gated slot, so it never cross-fades with itself when setup completes.
    private var gatedContent: some View {
        ZStack {
            if !ready {
                MonitoringSetupView(model: model)
                    .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace))
                    .zIndex(1)
            } else if model.loaded {
                workspaceLayout
                    .transition(.opacity)
                    .zIndex(0)
            }
        }
        // Animate the hand-off only. Losing access hides the workspace at once.
        .animation(ready && !reduceMotion ? LiquidMotion.handoff : nil, value: ready)
        .animation(reduceMotion ? nil : Animation.easeInOut(duration: 0.24), value: model.loaded)
    }

    private var pages: some View {
        ZStack {
            gatedContent
                .modifier(WorkspaceVisibility(visible: page != .about))
            AboutPage()
                .modifier(WorkspaceVisibility(visible: page == .about))
        }
        .onChange(of: page, initial: true) { _, shown in
            if shown != .about { lastWorkspacePage = shown }
        }
    }

    /// The band changes height at once and only the callout's contents fade.
    /// A swap never animates, so two callouts never overlap.
    private var warningArea: some View {
        VStack(spacing: 0) {
            if let event = model.warningEvent {
                UnexpectedAccessWarning(event: event, waiting: model.waitingWarnings, review: {
                    model.navigate(.activity)
                    model.selectActivity(event.id)
                    model.dismissWarning()
                }, dismiss: { model.dismissWarning() })
                .id(event.id)
                .transition(.identity)
            }
        }
        .transaction(value: model.warningEvent?.id) { $0.animation = nil; $0.disablesAnimations = true }
    }

    private var windowLayout: some View {
        VStack(spacing: 0) {
            if ready { warningArea }
            pages
        }
        .frame(minWidth: HoneybaitWindow.minimumSize.width, maxWidth: .infinity,
               minHeight: HoneybaitWindow.minimumSize.height, maxHeight: .infinity)
        .modifier(WindowAlertLayer(alerts: alerts))
        .accessibilityIdentifier("honeybait.mainWorkspace")
        .honeyWindowSurface(onWindowChange: addSheet.attach)
    }

    private var toolbarWindow: some View {
        windowLayout.toolbar {
            navigationToolbar
            primaryToolbar
        }
    }

    private var navigationToolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            LiquidNavigation(selection: page, sections: navigationSections, title: navigationTitle) { destination in
                model.navigate(destination)
            }
            .fixedSize()
            // Follows the page's fade, so the toolbar dims and comes back with it.
            .disabled(alerts.shown)
            .animation(reduceMotion ? nil : WindowAlerts.fade(showing: alerts.shown), value: alerts.shown)
        }
    }

    private var primaryActionEnabled: Bool {
        if page == .activity { return model.canEditLocalRecords && !model.data.events.isEmpty }
        // Opening the sheet is safe during pause or resume. Create still checks the file gate.
        return model.store != nil
    }

    private func toolbarLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).imageScale(.medium).accessibilityHidden(true)
            Text(title)
        }
    }
    private var toolbarTitle: String { page == .pots ? "Add Honeypot" : "Clear Activity" }
    private var toolbarSymbol: String { page == .pots ? "plus" : "trash" }

    private var primaryAction: some View {
        Button {
            guard ready, primaryActionEnabled else { return }
            if page == .activity { confirmClear() }
            else if page == .pots { addSheet.present(model: model) }
        } label: {
            ZStack {
                // The hidden labels size the item, so the toolbar capsule keeps one frame across tabs.
                toolbarLabel("Clear Activity", symbol: "trash").hidden()
                toolbarLabel("Add Honeypot", symbol: "plus").hidden()
                HStack(spacing: 5) {
                    ToolbarGlyph(symbol: toolbarSymbol, clockwise: model.movingRight,
                                 turnsIn: model.cameFromAbout)
                        .accessibilityHidden(true)
                    Text(toolbarTitle).liquidText(toolbarTitle, alignment: .leading)
                }
            }
            .fixedSize()
            .padding(.horizontal, 6)
            .frame(minWidth: 84, alignment: .center)
        }
        .disabled(!primaryActionEnabled || alerts.shown)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: primaryActionEnabled)
        .animation(reduceMotion ? nil : WindowAlerts.fade(showing: alerts.shown), value: alerts.shown)
        .keyboardShortcut(page == .pots ? KeyboardShortcut("n", modifiers: .command) : nil)
        .accessibilityLabel(toolbarTitle)
        .accessibilityIdentifier(page == .activity ? "honeybait.clearActivity" : "honeybait.addHoneypot")
    }

    /// Exists only where it has an action, so About and setup show no empty glass capsule.
    @ToolbarContentBuilder private var primaryToolbar: some ToolbarContent {
        if ready && page != .about {
            ToolbarItem(placement: .primaryAction) { primaryAction }
        }
    }

    private func confirmClear() {
        Task {
            let clear = await WindowAlerts.shared.ask(WindowAlert(
                title: "Clear all activity?",
                message: "This removes recorded activity. Honeypot files and trusted processes stay.",
                action: "Clear Activity", cancel: "Cancel"))
            if clear, ready { model.clearActivity() }
        }
    }

    private func rename(_ pot: Pot) {
        newName = pot.name
        Task {
            let field = WindowAlertField(placeholder: "Filename", text: $newName) { name in
                !name.isEmpty && name != pot.name && model.canUseApp
            }
            let confirmed = await WindowAlerts.shared.ask(WindowAlert(
                title: "Rename File",
                message: "The file stays in the same folder. Monitoring and activity history carry over.",
                field: field, action: "Rename", cancel: "Cancel"))
            guard confirmed, ready else { return }
            let name = newName
            model.mutate { try await $0.rename(pot.id, to: name) }
        }
    }

    private var presentedWindow: some View {
        toolbarWindow
            .onChange(of: model.message, initial: true) { _, text in
                guard let text else { return }
                Task {
                    _ = await WindowAlerts.shared.ask(WindowAlert(title: "honeybait", message: text, action: "OK"))
                    if model.message == text { model.message = nil }
                }
            }
    }

    private var navigationObservedWindow: some View {
        presentedWindow
            .onAppear {
                model.raiseWindow = { openWindow(id: "main") }
                model.closeWindow = { dismissWindow(id: "main") }
                selectInitialRows()
                if model.closeWindowOnAppear {
                    model.closeWindowOnAppear = false
                    // Closes after this appearance ends, as the close button does.
                    Task { @MainActor in model.closeWindow?() }
                }
            }
            .onChange(of: page) { _, _ in selectInitialRows() }
            .onChange(of: ready) { _, _ in selectInitialRows() }
    }

    private var potIDs: [String] { model.visiblePots.map(\.id) }
    private var activityIDs: [String] { model.data.events.map(\.id) }

    private var selectionObservedWindow: some View {
        navigationObservedWindow
            .onChange(of: potIDs) { _, _ in selectInitialRows() }
            .onChange(of: activityIDs) { _, _ in selectInitialRows() }
    }

    /// Leaves the workspace only when setup really shows, after the re-check grace.
    private var permissionObservedWindow: some View {
        selectionObservedWindow
            .onChange(of: revealedWorkspace, initial: true) { _, shown in
                model.workspaceShown = shown
            }
            .onChange(of: revealedWorkspace) { _, shown in
                if !shown {
                    model.forgetWorkspace()
                    addSheet.dismiss()
                    selectedPot = nil
                    model.clearActivitySelection()
                    if model.section != .about { model.navigate(.activity) }
                }
            }
            .task(id: model.setupProblem) {
                if let id = setupAlert { alerts.close(id) }
                // The body's task reports it when the workspace shows.
                guard let problem = model.setupProblem, !revealedWorkspace else { return }
                if problem == .monitor {
                    // The app retries a failed monitor on its own, and that often fixes it.
                    do { try await Task.sleep(for: Self.recheckGrace) } catch { return }
                }
                report(problem)
            }
            // A closed window never reaches setup after the grace, so the menu bar shows the real status.
            .onDisappear {
                if model.quietRecheck { model.workspaceShown = false }
            }
    }

    private var workspace: some View {
        // Keep both native views alive at their final sizes across tab changes.
        ZStack {
            ActivityView(model: model, sort: $tableSort, active: page == .activity, showHoneypot: showHoneypot, honeypotsOpen: ready)
                .accessibilityIdentifier("honeybait.activityPage")
                .modifier(WorkspaceVisibility(visible: workspacePage == .activity, animated: pageFades))
            PotsView(model: model, actions: potActions, selection: potSelection, reveal: $revealedPot)
                .modifier(WorkspaceVisibility(visible: workspacePage == .pots, animated: pageFades))
        }
    }

    /// Selects and scrolls to the honeypot while its page is still transparent, so it arrives in place.
    private func showHoneypot(_ id: String) {
        guard ready, model.visiblePots.contains(where: { $0.id == id }) else { return }
        selectedPot = id
        revealedPot = id
        model.navigate(.pots)
    }
}

/// `animated: false` switches a page inside one that is already fading, so two fades never multiply.
private struct WorkspaceVisibility: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pageShown) private var enclosingShown
    let visible: Bool
    var animated = true
    func body(content: Content) -> some View {
        let fade: Animation? = animated && !reduceMotion ? Animation.easeInOut(duration: 0.24) : nil
        return content
            .environment(\.pageShown, enclosingShown && visible)
            .animation(fade) { layer in
                layer.opacity(visible ? 1 : 0)
            }
            .allowsHitTesting(visible)
            .disabled(!visible)
            .accessibilityHidden(!visible)
    }
}

/// Follows `symbol` one update late, so the turn's direction is on screen before the old glyph leaves.
private struct ToolbarGlyph: View {
    let symbol: String
    let clockwise: Bool
    @State private var shown: String?

    init(symbol: String, clockwise: Bool, turnsIn: Bool) {
        self.symbol = symbol
        self.clockwise = clockwise
        _shown = State(initialValue: turnsIn ? nil : symbol)
    }

    var body: some View {
        Image(systemName: shown ?? symbol).imageScale(.medium)
            .turningSymbol(shown, clockwise: clockwise)
            .onAppear { shown = symbol }
            .onChange(of: symbol) { _, next in shown = next }
    }
}
