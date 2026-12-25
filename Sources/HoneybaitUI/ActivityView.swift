import AppKit
import QuartzCore
import SwiftUI
import HoneybaitCore

extension HoneybaitCore.Category {
    var symbol: String {
        switch self {
        case .unexpected, .blocked, .change, .rename, .delete: "exclamationmark.triangle.fill"
        case .listing: "hand.raised"
        case .trusted: "checkmark.shield"
        case .background: "gearshape"
        }
    }
    var tint: Color { alerts ? .red : .secondary }
}

struct ActivityView: View {
    @ObservedObject var model: AppModel
    @Binding var sort: [KeyPathComparator<Activity>]
    var active = true
    var animated = true
    var showHoneypot: (String) -> Void = { _ in }
    var honeypotsOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var ordered: [Activity] {
        if sort == [KeyPathComparator(\Activity.time, order: .reverse)] { return model.data.events }
        if sort == [KeyPathComparator(\Activity.time, order: .forward)] { return Array(model.data.events.reversed()) }
        return model.data.events.sorted(using: sort)
    }
    private var selection: Binding<String?> {
        Binding(get: { model.selected }, set: { model.selectActivity($0) })
    }
    private var sortOrder: Binding<[KeyPathComparator<Activity>]> {
        Binding(get: { sort }, set: { next in
            var transaction = Transaction(animation: reduceMotion ? nil : LiquidMotion.surface)
            transaction.sortsActivity = true
            withTransaction(transaction) { sort = next }
        })
    }
    var body: some View {
        let empty = ordered.isEmpty
        return VStack(spacing: 0) {
            Table(ordered, selection: selection, sortOrder: sortOrder) {
                TableColumn(Text("Time").font(.callout.weight(.medium)), value: \.time) { e in
                    Text(ActivityTimestamp.compact(e.time))
                        .font(.body.monospacedDigit()).lineLimit(1)
                        .accessibilityIdentifier("honeybait.activityRow.\(e.id)")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.width(TimeColumn.width(for: model.data.events))
                TableColumn(Text("File").font(.callout.weight(.medium))) { e in
                    Text(e.name).font(.body).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.width(min: 96, ideal: 124, max: .infinity)
                TableColumn(Text("Event").font(.callout.weight(.medium))) { e in
                    Label {
                        Text(e.category.displayName)
                    } icon: {
                        Image(systemName: e.category.symbol).foregroundStyle(e.category.tint)
                    }
                    .lineLimit(1)
                }.width(min: 124, ideal: 134, max: .infinity)
                TableColumn(Text("Process").font(.callout.weight(.medium))) { e in
                    Text(e.origin.name).font(.body).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.width(min: 96, ideal: 140, max: .infinity)
            }
            .tableStyle(.inset)
            .contextMenu(forSelectionType: String.self) { ids in
                if honeypotsOpen, let id = ids.first,
                   let event = model.data.events.first(where: { $0.id == id }),
                   let pot = model.honeypot(for: event) {
                    Button("Show Honeypot") { showHoneypot(pot.id) }
                }
            }
            .background { ActivityHeaderEdges(active: active && !empty, rows: ordered.count).allowsHitTesting(false).accessibilityHidden(true) }
            .tint(HoneyAppearance.accent)
            .alternatingRowBackgrounds(.disabled)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.hidden, axes: .horizontal)
            .scrollIndicators(.automatic, axes: .vertical)
            // Only a sort change animates the table.
            .transaction { transaction in
                if !transaction.sortsActivity {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .opacity(empty ? 0 : 1)
        .allowsHitTesting(!empty)
        .accessibilityHidden(empty)
        .animation(animated && !reduceMotion ? Animation.easeInOut(duration: 0.24) : nil, value: empty)
        .accessibilityIdentifier("honeybait.activity")
    }
}

struct EmptyActivity: View {
    @ObservedObject var model: AppModel
    var honeypotsOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var monitoring: Bool { model.monitorPresentation.status == .monitoring }

    var body: some View {
        let steps = EmptyActivityWording.steps
        VStack(spacing: 0) {
            Image(nsImage: EmptyActivityLayout.pulse)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(height: EmptyActivityLayout.pulseHeight)
                .foregroundStyle(monitoring ? Color.green : Color.secondary)
                .animation(reduceMotion ? nil : LiquidMotion.text, value: monitoring)
                .accessibilityHidden(true)
            Text(EmptyActivityWording.title)
                .font(.system(size: EmptyActivityLayout.titleSize, weight: .bold))
                .lineLimit(1)
                .fixedSize()
                .accessibilityAddTraits(.isHeader)
                .padding(.top, EmptyActivityLayout.titleTop)
            VStack(alignment: .leading, spacing: 7) {
                ForEach(steps.indices, id: \.self) { index in
                    HStack(spacing: 8) {
                        Image(systemName: "\(index + 1).circle")
                            .frame(width: 17, alignment: .center)
                            .accessibilityHidden(true)
                        Text(steps[index])
                    }
                }
            }
            .font(.body)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .padding(.top, EmptyActivityLayout.stepsTop)
            HStack(spacing: 12) {
                TestAlertButton(model: model)
                Button("View Honeypots") { model.navigate(.pots) }
                    .modifier(GlassActionStyle())
                    .controlSize(.large)
                    .disabled(!honeypotsOpen)
            }
            .padding(.top, EmptyActivityLayout.actionsTop)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("honeybait.emptyActivity")
    }
}

/// ContentUnavailableView sizes its title differently from Mac to Mac, so this lays out the column itself.
/// Each gap is 21 pt of visible space, so the gaps next to the title subtract the font's room above the capitals and below the baseline.
@MainActor
enum EmptyActivityLayout {
    static let gap: CGFloat = 21
    static let titleSize: CGFloat = 26
    static let pulseHeight: CGFloat = 36
    /// Pulse strokes to the top of the title's capitals.
    static var titleTop: CGFloat {
        let font = NSFont.systemFont(ofSize: titleSize, weight: .bold)
        return gap - (font.ascender - font.capHeight)
    }
    /// From the title's baseline to the top of the first number circle.
    static var stepsTop: CGFloat {
        let font = NSFont.systemFont(ofSize: titleSize, weight: .bold)
        return gap + font.descender
    }
    /// The last step's line to the top of the button capsules.
    static var actionsTop: CGFloat { gap }
    /// Cropped to its strokes.
    static let pulse: NSImage = strokes(of: "waveform.path.ecg")

    private static func strokes(of name: String) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: pulseHeight, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.black]))
        guard let glyph = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return NSImage() }
        // Pixel rows and image rows both start at the top, so the rows found here are the rows cut below.
        let density: CGFloat = 4
        let width = Int((glyph.size.width * density).rounded(.up))
        let height = Int((glyph.size.height * density).rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return glyph }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        glyph.draw(in: NSRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = context.data, let drawn = context.makeImage() else { return glyph }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        let rowBytes = context.bytesPerRow
        var top = height, bottom = -1, left = width, right = -1
        for row in 0..<height {
            for column in 0..<width where pixels[row * rowBytes + column * 4 + 3] > 0 {
                top = min(top, row)
                bottom = max(bottom, row)
                left = min(left, column)
                right = max(right, column)
            }
        }
        guard bottom >= top, right >= left,
              let cut = drawn.cropping(to: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1))
        else { return glyph }
        let image = NSImage(cgImage: cut, size: NSSize(width: CGFloat(cut.width) / density,
                                                       height: CGFloat(cut.height) / density))
        image.isTemplate = true
        return image
    }
}

/// Keeps a fixed label width, so the capsule never resizes, and ignores repeats instead of greying out.
private struct TestAlertButton: View {
    @ObservedObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var title: String { model.testingAlert ? EmptyActivityWording.testing : EmptyActivityWording.test }
    /// The button keeps its look through a quiet re-check, and testAlert ignores a click until monitoring is verified.
    private var shownEnabled: Bool {
        model.canTestAlert || (model.quietRecheck && model.data.pots.contains { !$0.paused })
    }

    var body: some View {
        Button { model.testAlert() } label: {
            HStack(spacing: 6) {
                if model.testingAlert {
                    ProgressView().controlSize(.mini)
                        .tint(Color.primary)
                        .frame(width: 14, height: 14)
                        .transition(.blurReplace)
                        .accessibilityHidden(true)
                }
                Text(title).fixedSize()
                    .liquidText(title)
            }
            .frame(width: 88, alignment: .center)
            .animation(reduceMotion ? nil : LiquidMotion.text, value: title)
        }
        .modifier(GlassActionStyle(prominent: true))
        .controlSize(.large)
        .disabled(!shownEnabled)
        .accessibilityLabel(EmptyActivityWording.test)
        .accessibilityValue(model.testingAlert ? EmptyActivityWording.testing : "")
        .accessibilityIdentifier("honeybait.testAlert")
    }
}

private struct SortsActivityKey: TransactionKey {
    static let defaultValue = false
}

extension Transaction {
    var sortsActivity: Bool {
        get { self[SortsActivityKey.self] }
        set { self[SortsActivityKey.self] = newValue }
    }
}

/// Measures the widest timestamp in the current locale, plus 4 pt so rounding never truncates.
@MainActor enum TimeColumn {
    private static var widths: [String: CGFloat] = [:]

    static func width(for events: [Activity], now: Date = .now) -> CGFloat {
        let calendar = Calendar.autoupdatingCurrent
        let year = calendar.component(.year, from: now)
        let olderYear = events.contains { calendar.component(.year, from: $0.time) != year }
        let size = NSFont.preferredFont(forTextStyle: .body).pointSize
        func sample(month: Int, hour: Int) -> String? {
            calendar.date(from: DateComponents(year: olderYear ? year - 1 : year, month: month, day: 28,
                                               hour: hour, minute: 58, second: 58))
                .map { ActivityTimestamp.compact($0, now: now) }
        }
        // The key holds a sample, so a change of locale, 12/24-hour time or text size measures again.
        let key = "\(sample(month: 12, hour: 22) ?? "")|\(size)"
        if let known = widths[key] { return known }
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        var widest: CGFloat = 0
        for month in 1...12 {
            for hour in [10, 22] {
                guard let text = sample(month: month, hour: hour) else { continue }
                widest = max(widest, (text as NSString).size(withAttributes: [.font: font]).width)
            }
        }
        let width = widest.rounded(.up) + 4
        widths[key] = width
        return width
    }
}

/// A separate view, so the inspector never rebuilds with the table's changing rows.
struct ActivityInspector: View {
    @ObservedObject var model: AppModel
    var showHoneypot: (String) -> Void = { _ in }
    var honeypotsOpen = false
    /// The switch moves at once, before the store saves the rule. If the save fails, it moves back.
    @State private var pending: PendingTrust?
    @State private var detailsPosition = ScrollPosition(edge: .top)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct PendingTrust: Equatable {
        let event: String
        let trusted: Bool
    }

    var body: some View {
        let change = reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace)
        ZStack {
            if let e = model.chosen {
                // Each part changes in place. The details' ScrollView is never scaled, faded or re-created, so its text never shifts.
                VStack(spacing: 0) {
                    // The summary stays in view while the details scroll.
                    ZStack(alignment: .topLeading) {
                        summary(e)
                            .id(e.id)
                            .transition(change)
                    }
                    Divider()
                    DetailsScroll(position: $detailsPosition) {
                        ZStack(alignment: .topLeading) {
                            details(e)
                                .id(e.id)
                                .transition(change)
                        }
                    }
                    Divider()
                    ZStack(alignment: .top) {
                        VStack(spacing: 0) {
                            trustRow(e)
                            if e.category.alerts { QuitProcessButton(model: model, event: e) }
                        }
                        .id(e.id)
                        .transition(change)
                    }
                    .padding(14)
                }
                .transition(.opacity)
            } else if !model.data.events.isEmpty {
                Text("Event details will appear here.")
                    .font(.callout)
                    .foregroundStyle(HoneyAppearance.secondaryInk)
                    .multilineTextAlignment(.center)
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .animation(reduceMotion ? nil : LiquidMotion.surface, value: model.chosen?.id)
        .accessibilityIdentifier("honeybait.eventDetails")
        .task(id: pending) {
            guard pending != nil else { return }
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            pending = nil
        }
        .onChange(of: model.chosen?.id) { _, _ in
            pending = nil
            detailsPosition.scrollTo(edge: .top)
        }
    }

    private func summary(_ e: Activity) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SelectableText(e.name, font: SelectableText.title)
                .fixedSize(horizontal: false, vertical: true)
                .copyable(e.name)
                .accessibilityIdentifier("honeybait.detailEvent.\(e.id)")
            Label {
                Text(e.category.displayName)
            } icon: {
                Image(systemName: e.category.symbol).foregroundStyle(e.category.tint)
            }
            .font(.body.weight(.medium))
            VStack(alignment: .leading, spacing: 4) {
                Text("Process").font(.callout).foregroundStyle(HoneyAppearance.secondaryInk)
                SelectableText(e.origin.name, lines: 1)
                    .copyable(e.origin.name)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }

    private func details(_ e: Activity) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            let pot = model.honeypot(for: e)
            field("Monitored path", e.path, jump: FieldJump(help: "Show Honeypot", identifier: "honeybait.showHoneypot",
                                                          available: pot != nil && honeypotsOpen) {
                guard let pot else { return }
                showHoneypot(pot.id)
            })
            let history = OpenHistory(of: e, in: model.data.events)
            let stopped = e.category.stopped
            field(stopped ? "First attempt" : "First opened", history.first.formatted(date: .abbreviated, time: .standard))
            field(stopped ? "Last attempt" : "Last opened", history.last.formatted(date: .abbreviated, time: .standard))
            field(stopped ? "Attempts" : "Times opened", String(history.count))
            Divider()
            Text("Process details").font(.body.weight(.medium))
            field("PID", String(e.origin.pid))
            field("Executable", e.origin.executable, jump: FieldJump.finder(e.origin.executable))
            field("Signing ID", e.origin.signingID.isEmpty ? "Unavailable" : e.origin.signingID)
            if !e.origin.teamID.isEmpty { field("Team ID", e.origin.teamID) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(20)
    }
    private func isTrusted(_ key: String) -> Bool {
        model.data.rules.contains { $0.id == key }
    }
    private func flipTrust(_ e: Activity, on: Bool) {
        guard let key = e.origin.ruleKey, model.chosen?.id == e.id, model.canEditLocalRecords else { return }
        pending = PendingTrust(event: e.id, trusted: !on)
        model.mutate(.records) { store in
            if on { try await store.revoke(key) } else { try await store.trust(event: e.id) }
        }
    }

    private func trustRow(_ e: Activity) -> some View {
        let key = e.origin.ruleKey
        let on = pending.flatMap { $0.event == e.id ? $0.trusted : nil } ?? key.map(isTrusted) ?? false
        let detail = on ? TrustWording.on : TrustWording.off
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: TrustSentences.gap) {
                Text("Trust process")
                ZStack(alignment: .topLeading) {
                    // The hidden wordings keep the card at one height.
                    TrustSentences(text: TrustWording.on).hidden().accessibilityHidden(true)
                    TrustSentences(text: TrustWording.off).hidden().accessibilityHidden(true)
                    TrustSentences(text: detail)
                        .liquidFadeThrough(detail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // A trust rule needs the path of the process.
            LiquidSwitch(title: "Trust process", isOn: on) { flipTrust(e, on: on) }
                .disabled(key == nil || !model.canEditLocalRecords)
                .accessibilityIdentifier("honeybait.trustToggle")
        }
        .padding(14)
        .background {
            ZStack {
                shape.fill(Color.primary.opacity(0.06))
                shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("honeybait.trustSection")
    }

    private func field(_ label: String, _ value: String, jump: FieldJump? = nil) -> some View {
        InspectorField(label: label, value: value, jump: jump)
    }
}

/// Shows only while the event's process runs.
private struct QuitProcessButton: View {
    let model: AppModel
    let event: Activity
    @State private var running: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: AppModel, event: Activity) {
        self.model = model
        self.event = event
        _running = State(initialValue: EventProcess.runs(event))
    }

    var body: some View {
        ZStack {
            if running {
                Button(action: confirm) { Text("Quit Process").frame(maxWidth: .infinity) }
                    .modifier(GlassActionStyle(solid: true))
                    .controlSize(.regular)
                    .padding(.top, 10)
                    .transition(.opacity)
                    .accessibilityIdentifier("honeybait.quitProcess")
            }
        }
        .task {
            while running {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if !EventProcess.runs(event) { hide(animated: !reduceMotion && !WindowAlerts.shared.covering) }
            }
        }
    }

    private func confirm() {
        Task {
            let quit = await WindowAlerts.shared.ask(WindowAlert(
                title: "Quit this process?", message: event.origin.name,
                notes: ["Be sure to change your actual keys and passwords."],
                action: "Quit", cancel: "Cancel"))
            guard quit else { return }
            do {
                try EventProcess.quit(event)
                hide(animated: false)
            } catch { model.message = error.localizedDescription }
        }
    }
    /// Animates the whole window, because the Trust card and the details move too.
    private func hide(animated: Bool) {
        if animated { withAnimation(LiquidMotion.surface) { running = false } }
        else { withoutAnimation { running = false } }
    }
}

enum TrustWording {
    static let on = "All alerts are disabled for this process.\nTurn off to resume its alerts."
    static let off = "You get an alert when this process opens a honeypot.\nTurn on to mute its alerts."
}

private struct TrustSentences: View {
    let text: String
    static let gap: CGFloat = 4

    var body: some View {
        VStack(alignment: .leading, spacing: Self.gap) {
            ForEach(text.components(separatedBy: "\n"), id: \.self) { sentence in
                Text(sentence)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
        .foregroundStyle(HoneyAppearance.secondaryInk)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct InspectorField: View {
    let label: String
    let value: String
    var jump: FieldJump? = nil
    var link: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 4) {
                Text(label)
                    .font(.callout)
                    .foregroundStyle(HoneyAppearance.secondaryInk)
                if let jump, jump.available {
                    FieldJumpButton(jump: jump) {
                        // The click area reaches 4 pt past the glyph on every side without moving the label line.
                        Image(systemName: "arrow.forward.circle.fill")
                            .font(.callout)
                            .contentShape(Rectangle().inset(by: -4))
                    }
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                SelectableText(value)
                    .fixedSize(horizontal: false, vertical: true)
                if let link {
                    let jump = FieldJump.link(link)
                    FieldJumpButton(jump: jump) {
                        Text("(\((link as NSString).abbreviatingWithTildeInPath))")
                    }
                    .copyable(link, jump: jump)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .copyable(value, jump: jump)
    }
}

/// Uses an AppKit label: SwiftUI's `.textSelection` moves or blanks a clicked Text on macOS.
/// `lines: 1` keeps one line and truncates the middle; otherwise the text wraps.
struct SelectableText: NSViewRepresentable {
    /// `.title3.weight(.medium)`, the inspectors' name.
    static let title = NSFont.systemFont(ofSize: 15, weight: .medium)
    static let callout = NSFont.systemFont(ofSize: 12)

    let text: String
    var font: NSFont
    var color: NSColor
    var alignment: NSTextAlignment
    var lines: Int

    init(_ text: String, font: NSFont = NSFont.systemFont(ofSize: NSFont.systemFontSize),
         color: NSColor = NSColor.labelColor, alignment: NSTextAlignment = .natural, lines: Int = 0) {
        self.text = text
        self.font = font
        self.color = color
        self.alignment = alignment
        self.lines = lines
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.isEditable = false
        field.isSelectable = true
        field.allowsEditingTextAttributes = false
        field.drawsBackground = false
        field.isBordered = false
        field.focusRingType = .none
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        configure(field)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        configure(field)
    }

    private func configure(_ field: NSTextField) {
        if field.stringValue != text { field.stringValue = text }
        field.font = font
        field.textColor = color
        field.alignment = alignment
        let single = lines == 1
        field.usesSingleLineMode = single
        field.cell?.wraps = !single
        field.cell?.isScrollable = false
        field.lineBreakMode = single ? .byTruncatingMiddle : .byWordWrapping
        field.maximumNumberOfLines = lines
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: NSTextField, context: Context) -> CGSize? {
        let open = CGFloat.greatestFiniteMagnitude
        let natural = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: open, height: open)) ?? field.fittingSize
        guard let proposed = proposal.width, proposed.isFinite else {
            return CGSize(width: natural.width.rounded(.up), height: natural.height.rounded(.up))
        }
        let width = max(proposed, 1)
        let fitted = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: open)) ?? natural
        return CGSize(width: width, height: fitted.height.rounded(.up))
    }
}

extension View {
    func copyable(_ value: String, jump: FieldJump? = nil) -> some View {
        contentShape(Rectangle())
            .contextMenu {
                if let jump, jump.available {
                    Button(jump.help, action: jump.action)
                    Divider()
                }
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                }
            }
    }
}

struct FieldJump {
    let help: String
    let identifier: String
    let available: Bool
    let action: () -> Void

    static func finder(_ path: String) -> FieldJump {
        finder(path, identifier: "honeybait.revealExecutable",
               available: !path.isEmpty && FileManager.default.fileExists(atPath: path))
    }
    /// Only an active honeypot has a file, so this needs no look at the disk.
    static func honeypot(_ pot: Pot, status: HoneypotPresentation.Status) -> FieldJump {
        finder(pot.path, identifier: "honeybait.revealHoneypot", available: status == .active)
    }
    static func link(_ path: String) -> FieldJump {
        finder(path, help: "Show Link in Finder", identifier: "honeybait.revealLink", available: true)
    }
    private static func finder(_ path: String, help: String = "Show in Finder", identifier: String, available: Bool) -> FieldJump {
        FieldJump(help: help, identifier: identifier, available: available) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path, isDirectory: false)])
        }
    }
}

struct FieldJumpButton<Label: View>: View {
    let jump: FieldJump
    @ViewBuilder let label: Label
    @State private var hovering = false

    var body: some View {
        Button(action: jump.action) {
            label.foregroundStyle(hovering ? Color.primary : HoneyAppearance.secondaryInk)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointerStyle(.link)
        .animation(LiquidMotion.quick, value: hovering)
        .help(jump.help)
        .accessibilityLabel(jump.help)
        .accessibilityIdentifier(jump.identifier)
    }
}

/// Stays enabled under an alert and on a hidden page: a disabled ScrollView drops its scroll bar, and the text moves.
struct DetailsScroll<Content: View>: View {
    @Binding var position: ScrollPosition
    @ViewBuilder let content: Content
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        ScrollView {
            content
                .environment(\.isEnabled, enabled)
                // At rest the content's 20 pt padding keeps the text clear of the fade.
                .background { DetailsEdgeFade().allowsHitTesting(false).accessibilityHidden(true) }
        }
        .scrollPosition($position)
        .scrollIndicators(.automatic, axes: .vertical)
        .environment(\.isEnabled, true)
    }
}

/// Masks the scroll view's own layer: under a SwiftUI `.mask`, AppKit-drawn text such as a selection comes out blank.
struct DetailsEdgeFade: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.attach() }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.detach() }

    final class Probe: NSView {
        static let top: CGFloat = 12
        static let bottom: CGFloat = 18
        private weak var scroll: NSScrollView?
        private let fade = CAGradientLayer()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { detach() } else { attach() }
        }

        override func layout() {
            super.layout()
            update()
        }

        func attach() {
            guard window != nil, let found = enclosingScrollView else { return }
            if scroll !== found {
                detach()
                scroll = found
                found.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(Probe.scrollDidResize(_:)),
                                                       name: NSView.frameDidChangeNotification, object: found)
            }
            update()
        }

        @objc private func scrollDidResize(_ notification: Notification) { update() }

        private func update() {
            guard let scroll else { return }
            scroll.wantsLayer = true
            guard let layer = scroll.layer, layer.mask == nil || layer.mask === fade else { return }
            let bounds = scroll.bounds
            guard bounds.height > Self.top + Self.bottom else { return }
            // Find the layer's top end, whichever way the layer flips.
            let viewTop = NSPoint(x: bounds.midX, y: scroll.isFlipped ? bounds.minY : bounds.maxY)
            let start: CGFloat = scroll.convertToLayer(viewTop).y > layer.bounds.midY ? 1 : 0
            let stops: [CGFloat] = [0, Self.top / bounds.height, 1 - Self.bottom / bounds.height, 1]
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fade.frame = layer.bounds
            fade.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
            fade.locations = stops.map { NSNumber(value: Double($0)) }
            fade.startPoint = CGPoint(x: 0.5, y: start)
            fade.endPoint = CGPoint(x: 0.5, y: 1 - start)
            if layer.mask !== fade { layer.mask = fade }
            CATransaction.commit()
        }

        func detach() {
            if let scroll {
                NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: scroll)
                if let layer = scroll.layer, layer.mask === fade { layer.mask = nil }
            }
            scroll = nil
        }
    }
}
