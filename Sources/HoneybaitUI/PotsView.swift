import SwiftUI
import AppKit
import HoneybaitCore

/// During a quiet re-check the controls keep their state and a click does nothing.
@MainActor struct HoneypotActions {
    let model: AppModel
    let beginRename: (Pot) -> Void

    var canChange: Bool { model.canUseApp || model.quietRecheck }
    func toggle(_ pot: Pot) {
        model.mutate { try await $0.setActive(pot.id, pot.paused) }
    }
    func rename(_ pot: Pot) {
        guard model.canUseApp else { return }
        beginRename(pot)
    }
    func delete(_ pot: Pot) {
        guard model.canUseApp else { return }
        Task {
            guard await DeleteConfirmation.confirm(path: pot.path), model.canUseApp else { return }
            model.mutate { try await $0.deleteHoneypot(pot.id) }
        }
    }

    @ViewBuilder func menuItems(for pot: Pot) -> some View {
        let file = FieldJump.honeypot(pot, status: model.status(of: pot))
        Button("Show in Finder", action: file.action)
            .disabled(!file.available)
        Divider()
        Button(pot.paused ? "Turn Honeypot On" : "Turn Honeypot Off") { toggle(pot) }
            .disabled(!canChange)
        Button("Rename File…") { rename(pot) }
            .disabled(!canChange)
        Divider()
        Button("Delete Honeypot…", role: .destructive) { delete(pot) }
            .disabled(!canChange)
    }
}

struct PotsView: View {
    @ObservedObject var model: AppModel
    let actions: HoneypotActions
    @Binding var selection: String?
    @Binding var reveal: String?
    @State private var hoveredPot: String?
    @State private var listAtTop = true
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.visiblePots.isEmpty {
                ContentUnavailableView("No honeypots", systemImage: "doc.on.doc",
                                       description: Text(actions.canChange ? "Add a honeypot to monitor a file." : "Honeypot files will appear here after monitoring setup."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(selection: $selection) {
                        Section {
                            ForEach(model.visiblePots) { pot in
                                potRow(pot)
                            }
                        } header: {
                            columnHeader
                        }
                    }
                    .listStyle(.inset)
                    // Lets the header be as short as its 21 pt.
                    .environment(\.defaultMinListHeaderHeight, 0)
                    .scrollContentBackground(.hidden)
                    .background { ListEdgeFade().allowsHitTesting(false).accessibilityHidden(true) }
                    .scrollIndicators(.automatic, axes: .vertical)
                    .onDeleteCommand {
                        guard let id = selection, let pot = model.visiblePots.first(where: { $0.id == id }),
                              actions.canChange else { return }
                        actions.delete(pot)
                    }
                    .onScrollGeometryChange(for: Bool.self) { geometry in
                        geometry.contentOffset.y <= -geometry.contentInsets.top + 2
                    } action: { _, atTop in listAtTop = atTop }
                    // The list ignores a scroll to an off-screen row while the page switches, so scroll again after it.
                    .onChange(of: reveal, initial: true) { _, id in
                        guard let id else { return }
                        reveal = nil
                        withoutAnimation { proxy.scrollTo(id, anchor: .center) }
                        Task { @MainActor in
                            await Task.yield()
                            withoutAnimation { proxy.scrollTo(id, anchor: .center) }
                        }
                    }
                    .onChange(of: model.addedPot, initial: true) { _, id in
                        guard let id else { return }
                        model.addedPot = nil
                        selection = id
                        // The list has the new row only after this update.
                        Task { @MainActor in
                            await Task.yield()
                            withAnimation(LiquidMotion.surface) { proxy.scrollTo(id, anchor: .center) }
                        }
                    }
                    // The callout band changes the list's insets but not its scroll offset, so scroll the first row back to the top.
                    .onChange(of: model.warningEvent != nil) { _, _ in
                        guard listAtTop, let first = model.visiblePots.first?.id else { return }
                        Task { @MainActor in
                            await Task.yield()
                            withoutAnimation { proxy.scrollTo(first, anchor: .top) }
                        }
                    }
                    // Stop below the toolbar, so an always-shown scroll bar starts with its whole knob in view.
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
        }
        .accessibilityIdentifier("honeybait.pots")
    }

    private func potRow(_ pot: Pot) -> some View {
        HStack(spacing: Self.columnGap) {
            Image(systemName: "doc").foregroundStyle(HoneyAppearance.secondaryInk)
                .frame(width: Self.symbolWidth)
                .accessibilityHidden(true)
            Text(pot.name).font(.body).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            PotStatusCell(model: model, pot: pot)
                .frame(width: Self.statusWidth, alignment: .leading)
            moreButton(for: pot)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hoveredPot = pot.id }
            else if hoveredPot == pot.id { hoveredPot = nil }
        }
        .contextMenu { actions.menuItems(for: pot) }
        .listRowSeparator(.hidden)
        .tag(pot.id)
        .id(pot.id)
        .accessibilityIdentifier("honeybait.potRow.\(pot.id)")
    }

    private static let columnGap: CGFloat = 10
    private static let symbolWidth: CGFloat = 16
    /// Fits Starting…, the longest status.
    private static let statusWidth: CGFloat = 84
    private static let moreWidth: CGFloat = 20

    /// The list draws the line under its section header, so the header draws none.
    /// 21 pt: the list adds about 3 pt above a section header and 4 pt below, so the line lands 36 pt down, level with Details.
    private var columnHeader: some View {
        HStack(spacing: Self.columnGap) {
            Text("Name").frame(maxWidth: .infinity, alignment: .leading)
            Text("Status")
                .frame(width: Self.statusWidth, alignment: .leading)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.primary.opacity(0.12))
                        .frame(width: 1, height: 14)
                        .offset(x: -Self.columnGap / 2 - 0.5)
                }
            Color.clear.frame(width: Self.moreWidth, height: 1)
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(HoneyAppearance.secondaryInk)
        .frame(height: 21)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func moreButton(for pot: Pot) -> some View {
        let shown = hoveredPot == pot.id || selection == pot.id
        return Menu {
            actions.menuItems(for: pot)
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(HoneyAppearance.secondaryInk)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .tint(Color.primary)
        .fixedSize()
        .frame(width: Self.moreWidth)
        .help("Actions")
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .accessibilityLabel("Actions for \(pot.name)")
    }
}

@MainActor enum DeleteConfirmation {
    static let sentences = ["Deletes the file and stops monitoring.", "Activity history stays."]

    static func confirm(path: String) async -> Bool {
        await WindowAlerts.shared.ask(WindowAlert(
            title: "Delete this honeypot?", message: path, notes: sentences,
            action: "Delete", cancel: "Cancel"))
    }
}

struct PotStatusLabel: View {
    let status: HoneypotPresentation.Status
    private var active: Bool { status == .active }
    var body: some View {
        let symbol = active ? status.symbol + ".fill" : status.symbol
        Label {
            Text(status.title)
                .foregroundStyle(active ? Color.primary : HoneyAppearance.secondaryInk)
                .liquidText(status.title, alignment: .leading)
        } icon: {
            // The colour belongs to the symbol that grows in, so both change together.
            Image(systemName: symbol)
                .foregroundStyle(active ? Color.green : HoneyAppearance.secondaryInk)
                .liquidSymbol(symbol)
        }
        .font(.body.weight(.medium))
        .overlay { ToolTipRegion(text: status.help) }
    }
}

/// macOS List rows take outside changes without animation, so the cell observes the model itself.
struct PotStatusCell: View {
    @ObservedObject var model: AppModel
    let pot: Pot
    @State private var shown: HoneypotPresentation.Status?
    var body: some View {
        let status = model.status(of: pot)
        PotStatusLabel(status: shown ?? status)
            .onAppear { shown = status }
            .onChange(of: status) { _, next in
                withAnimation(LiquidMotion.mark) { shown = next }
            }
    }
}

struct PotInspector: View {
    let pot: Pot
    let status: HoneypotPresentation.Status
    /// The link in ~/.ssh that leads to this honeypot.
    let link: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position = ScrollPosition(edge: .top)

    /// Swaps the content inside a fixed ScrollView, so nothing shifts as it settles.
    var body: some View {
        DetailsScroll(position: $position) {
            ZStack(alignment: .topLeading) {
                details
                    .id(pot.id)
                    .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace))
            }
        }
        .animation(reduceMotion ? nil : LiquidMotion.surface, value: pot.id)
        .onChange(of: pot.id) { _, _ in position.scrollTo(edge: .top) }
        .accessibilityIdentifier("honeybait.potDetails")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                SelectableText(pot.name, font: SelectableText.title)
                    .fixedSize(horizontal: false, vertical: true)
                    .copyable(pot.name)
                PotStatusLabel(status: status)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                InspectorField(label: "Path", value: pot.path, jump: FieldJump.honeypot(pot, status: status), link: link)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }
    }
}

/// Owns the sheet window, so its backing can be transparent.
@MainActor final class AddSheetPresenter {
    private weak var parent: NSWindow?
    private var sheet: NSWindow?

    func attach(_ window: NSWindow?) {
        guard parent !== window else { return }
        dismiss()
        parent = window
    }

    func present(model: AppModel) {
        guard sheet == nil, let parent, parent.attachedSheet == nil else { return }
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .fullSizeContentView],
                              backing: .buffered, defer: true)
        window.title = "Add Honeypot"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AddSheet(model: model) { [weak window] in
            guard let window, let owner = window.sheetParent else { return }
            owner.endSheet(window)
        })
        window.contentView = host
        window.setContentSize(host.fittingSize)
        sheet = window
        parent.beginSheet(window) { [weak self, weak window] _ in
            guard let self, self.sheet === window else { return }
            self.sheet = nil
        }
    }

    func dismiss() {
        guard let sheet, let owner = sheet.sheetParent else { return }
        owner.endSheet(sheet)
    }
}

struct AddSheet: View {
    @ObservedObject var model: AppModel
    let dismiss: () -> Void
    @State private var template = Catalog.names[0]
    @State private var name = Catalog.names[0]
    @State private var working = false
    @State private var error: String?
    @FocusState private var nameFocused: Bool
    private var path: String { model.data.folder + "/" + name }
    private var valid: Bool { Decoy.allows(name: name) }
    /// The sheet's 420 pt less 20 pt each side.
    private static let formWidth: CGFloat = 380
    private static let labels: [String] = ["Template:", "Filename:"]
    private static let labelWidth: CGFloat = {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]
        let widths: [CGFloat] = labels.map { (label: String) -> CGFloat in
            (label as NSString).size(withAttributes: attributes).width
        }
        // Rounded up to the half point: one pixel at most on Retina.
        let widest: CGFloat = widths.max() ?? 70
        return (widest * 2).rounded(.up) / 2
    }()
    private static let controlWidth: CGFloat = formWidth - 8 - labelWidth
    /// An 80 pt capsule less its 12 pt padding on each side.
    private static let buttonLabelWidth: CGFloat = 80 - 2 * 12

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add Honeypot").font(.title3.weight(.medium))
                Text("Places a fake secret file. If a process opens it, you'll know.")
                    .font(.callout)
                    .foregroundStyle(HoneyAppearance.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 10) {
                formRow("Template:") {
                    // macOS 26 sizes a pop-up to its text without flexible button sizing.
                    Picker("Template", selection: $template) { ForEach(Catalog.names, id: \.self) { Text($0).tag($0) } }
                        .labelsHidden()
                        .buttonSizing(.flexible)
                }
                VStack(alignment: .leading, spacing: 6) {
                    formRow("Filename:") {
                        TextField("Filename", text: $name)
                            .labelsHidden()
                            .focused($nameFocused)
                    }
                    // Two fixed lines, so the sheet never changes size.
                    HStack(alignment: .top, spacing: 8) {
                        Color.clear.frame(width: Self.labelWidth, height: 1)
                        outcome
                            .font(.callout)
                            .lineLimit(2, reservesSpace: true)
                            .truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: Self.controlWidth, alignment: .leading)
                    }
                }
            }
            HStack(spacing: 12) {
                ProgressView().controlSize(.small).opacity(working ? 1 : 0)
                    .accessibilityHidden(!working)
                Spacer(minLength: 0)
                Button { dismiss() } label: { Text("Cancel").frame(minWidth: Self.buttonLabelWidth) }
                    .modifier(GlassActionStyle())
                    .keyboardShortcut(.cancelAction)
                    .disabled(working)
                Button(action: create) { Text("Create").frame(minWidth: Self.buttonLabelWidth) }
                    .modifier(GlassActionStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!valid || working || !model.canUseApp)
            }
            .controlSize(.regular)
        }.padding(20).frame(width: 420)
        .background { HoneyBackdrop(material: .sheet).ignoresSafeArea() }
        .preferredColorScheme(.dark)
        .onChange(of: template) { _, next in
            name = next
            clear()
        }
        .onChange(of: name) { _, _ in clear() }
    }
    private func formRow<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).fixedSize().frame(width: Self.labelWidth, alignment: .trailing)
            control().frame(width: Self.controlWidth, alignment: .leading)
        }
    }
    @ViewBuilder private var outcome: some View {
        if let error {
            Text(error).foregroundStyle(.red)
        } else {
            Text((path as NSString).abbreviatingWithTildeInPath)
                .foregroundStyle(HoneyAppearance.secondaryInk)
                .accessibilityLabel("File to create: \(path)")
        }
    }
    private func clear() { error = nil }
    private func create() {
        guard model.canUseApp, let store = model.store, valid, !working else { return }
        working = true; clear()
        Task { @MainActor in
            defer { working = false }
            do {
                let pot = try await store.add(template: template, name: name)
                try await model.refresh()
                model.addedPot = pot.id
                dismiss(); await model.sync()
            }
            catch {
                self.error = error.localizedDescription
                nameFocused = true
            }
        }
    }
}
