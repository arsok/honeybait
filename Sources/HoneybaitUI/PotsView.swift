import SwiftUI
import AppKit
import HoneybaitCore

/// During a quiet re-check the controls keep their state and a click does nothing.
@MainActor struct HoneypotActions {
    let model: AppModel
    let beginRename: (Pot) -> Void

    private var live: Bool { model.canUseApp || model.quietRecheck }
    func canChange(_ pot: Pot) -> Bool { live && [.watching, .paused].contains(pot.state) }
    func canDelete(_ pot: Pot) -> Bool { live && pot.state != .unavailable }

    func showInFinder(_ pot: Pot) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: pot.path)])
    }
    func toggle(_ pot: Pot) {
        model.mutate { try await $0.setWatching(pot.id, active: pot.paused) }
    }
    func rename(_ pot: Pot) {
        guard model.canUseApp else { return }
        beginRename(pot)
    }
    func delete(_ pot: Pot) {
        guard model.canUseApp, DeleteConfirmation.confirm(path: pot.path) else { return }
        model.mutate { try await $0.deleteHoneypot(pot.id) }
    }

    @ViewBuilder func menuItems(for pot: Pot) -> some View {
        Button("Show in Finder") { showInFinder(pot) }
            .disabled(pot.state == .missing)
        Divider()
        Button(pot.paused ? "Turn Honeypot On" : "Turn Honeypot Off") { toggle(pot) }
            .disabled(!canChange(pot))
        Button("Rename File…") { rename(pot) }
            .disabled(!canChange(pot))
        Divider()
        Button("Delete Honeypot…", role: .destructive) { delete(pot) }
            .disabled(!canDelete(pot))
    }
}

struct PotsView: View {
    @ObservedObject var model: AppModel
    let actions: HoneypotActions
    @Binding var selection: String?
    @Binding var reveal: String?
    @Binding var renaming: Pot?
    @Binding var newName: String
    @State private var hoveredPot: String?
    @State private var listAtTop = true
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.visiblePots.isEmpty {
                ContentUnavailableView("No honeypots", systemImage: "doc.on.doc",
                                       description: Text((model.canUseApp || model.quietRecheck) ? "Add a honeypot to monitor a file." : "Honeypot files will appear here after monitoring setup."))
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
                              actions.canDelete(pot) else { return }
                        actions.delete(pot)
                    }
                    .onScrollGeometryChange(for: Bool.self) { geometry in
                        geometry.contentOffset.y <= -geometry.contentInsets.top + 2
                    } action: { _, atTop in listAtTop = atTop }
                    // A scroll in the same update as the page switch leaves an off-screen row in place, so scroll again after it.
                    .onChange(of: reveal, initial: true) { _, id in
                        guard let id else { return }
                        reveal = nil
                        var transaction = Transaction(animation: nil)
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { proxy.scrollTo(id, anchor: .center) }
                        Task { @MainActor in
                            await Task.yield()
                            var settled = Transaction(animation: nil)
                            settled.disablesAnimations = true
                            withTransaction(settled) { proxy.scrollTo(id, anchor: .center) }
                        }
                    }
                    .onChange(of: model.addedPot, initial: true) { _, id in
                        guard let id else { return }
                        model.addedPot = nil
                        selection = id
                        withAnimation(LiquidMotion.surface) { proxy.scrollTo(id, anchor: .top) }
                    }
                    // The callout band changes the list's insets and the system keeps the scroll offset, so pin the first row back to the top.
                    .onChange(of: model.warningEvent != nil) { _, _ in
                        guard listAtTop, let first = model.visiblePots.first?.id else { return }
                        Task { @MainActor in
                            await Task.yield()
                            var transaction = Transaction(animation: nil)
                            transaction.disablesAnimations = true
                            withTransaction(transaction) { proxy.scrollTo(first, anchor: .top) }
                        }
                    }
                    // Stop below the toolbar, so an always-shown scroll bar starts with its whole knob in view.
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
        }
        .accessibilityIdentifier("honeybait.pots")
        .alert("Rename File", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { file in
            TextField("Filename", text: $newName)
            Button("Rename") {
                let name = newName
                model.mutate { try await $0.rename(file.id, to: name) }
                renaming = nil
            }.disabled(newName.isEmpty || newName == file.name || !model.canUseApp)
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: { _ in Text("The file stays in the same folder. Monitoring and activity history carry over.") }
    }

    private func potRow(_ pot: Pot) -> some View {
        HStack(spacing: Self.columnGap) {
            Image(systemName: "doc").foregroundStyle(HoneyAppearance.secondaryInk)
                .frame(width: Self.symbolWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(pot.name).font(.body).lineLimit(1).truncationMode(.middle)
                if let folder = folderLine(pot) {
                    Text(folder).font(.callout).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(HoneyAppearance.secondaryInk)
                }
            }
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

    private func folderLine(_ pot: Pot) -> String? {
        HoneypotPresentation.folderLine(pot.path, defaultFolder: Catalog.defaultDirectory(),
                                        home: FileManager.default.homeDirectoryForCurrentUser)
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
    static let sentences = ["This will delete the file and stop monitoring.", "Activity history stays."]
    static let gap: CGFloat = 4

    static func confirm(path: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Delete this honeypot?"
        // informativeText sits close under the title; an accessory view sits lower.
        alert.informativeText = path
        alert.addButton(withTitle: "Delete Honeypot")
        alert.addButton(withTitle: "Cancel")
        alert.icon = NSApp.applicationIconImage
        alert.accessoryView = note()
        let response = CenteredAlert.run(alert) { shown in greyPath(path, in: shown.window.contentView) }
        return response == .alertFirstButtonReturn
    }

    /// macOS draws informative text in the label colour, so find its field after layout and grey it.
    private static func greyPath(_ path: String, in view: NSView?) {
        guard let view else { return }
        if let field = view as? NSTextField, field.stringValue == path {
            field.textColor = NSColor.secondaryLabelColor
            return
        }
        for child in view.subviews { greyPath(path, in: child) }
    }

    private static func note() -> NSView {
        let width: CGFloat = 220
        let labels: [NSTextField] = sentences.map { sentence in
            let label = NSTextField(wrappingLabelWithString: sentence)
            label.font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            label.textColor = NSColor.labelColor
            label.alignment = .left
            label.preferredMaxLayoutWidth = width
            label.isSelectable = false
            return label
        }
        let heights: [CGFloat] = labels.map { $0.fittingSize.height.rounded(.up) }
        let total = heights.reduce(0, +) + gap * CGFloat(max(labels.count - 1, 0))
        let box = NSView(frame: NSRect(x: 0, y: 0, width: width, height: total))
        var top = total
        for (label, height) in zip(labels, heights) {
            top -= height
            label.frame = NSRect(x: 0, y: top, width: width, height: height)
            box.addSubview(label)
            top -= gap
        }
        return box
    }
}

struct PotStatusLabel: View {
    let status: HoneypotPresentation.Status
    private var active: Bool { status == HoneypotPresentation.status(.watching, confirmed: true) }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position = ScrollPosition(edge: .top)

    /// Swaps the content inside a fixed ScrollView, so nothing shifts as it settles.
    var body: some View {
        ScrollView {
            ZStack(alignment: .topLeading) {
                details
                    .id(pot.id)
                    .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace))
            }
            // At rest the 20 pt padding keeps the text clear of the fade.
            .background { DetailsEdgeFade().allowsHitTesting(false).accessibilityHidden(true) }
        }
        .scrollPosition($position)
        .scrollIndicators(.automatic, axes: .vertical)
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
                InspectorField(label: "Path", value: pot.path,
                               jump: FieldJump.finder(pot.path, identifier: "honeybait.revealHoneypot"))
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
    @State private var folder = Catalog.defaultDirectory()
    /// A folder path, or Other… until the folder panel opens.
    @State private var locationChoice = Catalog.defaultDirectory().standardizedFileURL.path
    @State private var working = false
    @State private var error: String?
    @FocusState private var nameFocused: Bool
    private var url: URL { folder.appendingPathComponent(name) }
    private var valid: Bool { !name.isEmpty && !name.contains("/") && !name.contains("\0") && ![".", ".."].contains(name) }
    private static let otherLocation = "\u{0}other"
    /// The sheet's 420 pt less 20 pt each side.
    private static let formWidth: CGFloat = 380
    private static let labels: [String] = ["Template:", "Filename:", "Location:"]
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

    private var locations: [URL] {
        var list: [URL] = []
        if let seeds = model.store?.seedDirectory { list.append(seeds.standardizedFileURL) }
        let current = folder.standardizedFileURL
        if !list.contains(where: { $0.path == current.path }) { list.append(current) }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add Honeypot").font(.title3.weight(.medium))
                Text("Places a fake secret file. If a process opens it, you’ll know.")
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
                formRow("Filename:") {
                    TextField("Filename", text: $name)
                        .labelsHidden()
                        .focused($nameFocused)
                }
                VStack(alignment: .leading, spacing: 6) {
                    formRow("Location:") {
                        Picker("Location", selection: $locationChoice) {
                            ForEach(locations, id: \.self) { dir in
                                Label(FileManager.default.displayName(atPath: dir.path), systemImage: "folder")
                                    .tag(dir.path)
                            }
                            Divider()
                            Text("Other…").tag(Self.otherLocation)
                        }
                        .labelsHidden()
                        .buttonSizing(.flexible)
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
                    .modifier(GlassActionStyle(prominent: false))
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
            // Keep the chosen folder, so a template change never moves the file into SSH, browser or other app storage.
            clear()
        }
        .onChange(of: name) { _, _ in clear() }
        .onChange(of: locationChoice) { _, picked in
            let current = folder.standardizedFileURL.path
            if picked == Self.otherLocation {
                locationChoice = current
                Task { @MainActor in choose() }
            } else if picked != current {
                folder = URL(fileURLWithPath: picked, isDirectory: true)
                clear()
            }
        }
        .onChange(of: folder) { _, next in locationChoice = next.standardizedFileURL.path }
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
            Text((url.path as NSString).abbreviatingWithTildeInPath)
                .foregroundStyle(HoneyAppearance.secondaryInk)
                .accessibilityLabel("File to create: \(url.path)")
        }
    }
    private func clear() { error = nil }
    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.showsHiddenFiles = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.directoryURL = FileManager.default.fileExists(atPath: folder.path)
            ? folder : FileManager.default.homeDirectoryForCurrentUser
        if panel.runModal() == .OK, let chosen = panel.url {
            folder = chosen
            clear()
        }
    }
    private func create() {
        guard model.canUseApp, let store = model.store, valid, !working else { return }
        working = true; clear()
        Task { @MainActor in
            defer { working = false }
            do {
                let pot = try await store.add(template: template, url: url)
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
