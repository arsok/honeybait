import AppKit
import QuartzCore
import SwiftUI

/// Fixes the Activity table where SwiftUI's `Table` gives no access: column fit, header line, last separator, corner, resize cursor.
struct ActivityHeaderEdges: NSViewRepresentable {
    var active = true
    /// A new row moves the last separator, so a new count updates the view.
    let rows: Int
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        view.active = active
        view.scheduleLayout()
    }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.detach() }

    final class Probe: NSView {
        private weak var header: NSTableHeaderView?
        private weak var observedTable: NSTableView?
        private weak var observedClip: NSClipView?
        private var wasPostingFrameChanges = false
        private let visibleArea = CALayer()
        private var scheduled = false
        private var fitting = false
        private var cursorArea: NSTrackingArea?
        private var showsResize = false
        private var hiding: Task<Void, Never>?
        private let edgeFade = TableEdgeFade(hidesLastSeparator: true)
        /// Outlasts WorkspaceVisibility's 0.24 s page fade.
        private static let fadeOut: Duration = .milliseconds(300)

        var active = true {
            didSet { if active != oldValue { applyActive() } }
        }

        /// AppKit still shows hover and tooltips at zero opacity, so hide the table once its page has faded out.
        private func applyActive() {
            hiding?.cancel()
            hiding = nil
            if active {
                observedTable?.enclosingScrollView?.isHidden = false
                return
            }
            hiding = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: Self.fadeOut) } catch { return }
                guard let self, !self.active else { return }
                self.observedTable?.enclosingScrollView?.isHidden = true
                self.setResizeCursor(nil)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { detach() } else { scheduleLayout() }
        }

        override func layout() {
            super.layout()
            scheduleLayout()
        }

        func scheduleLayout() {
            guard !scheduled, window != nil else { return }
            scheduled = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.scheduled = false
                guard let root = self.window?.contentView, !self.bounds.isEmpty else { return }
                if self.header?.window !== self.window {
                    self.detach()
                    guard let header = self.activityHeader(in: root), let table = header.tableView else { return }
                    self.header = header
                    self.observedTable = table
                    self.wasPostingFrameChanges = header.postsFrameChangedNotifications
                    header.postsFrameChangedNotifications = true
                    let center = NotificationCenter.default
                    center.addObserver(self, selector: #selector(Probe.headerDidChange(_:)),
                                       name: NSView.frameDidChangeNotification, object: header)
                    for change in [NSTableView.columnDidResizeNotification, NSTableView.columnDidMoveNotification] {
                        center.addObserver(self, selector: #selector(Probe.headerDidChange(_:)), name: change, object: table)
                    }
                    if let clip = table.enclosingScrollView?.contentView {
                        self.observedClip = clip
                        center.addObserver(self, selector: #selector(Probe.headerDidChange(_:)),
                                           name: NSView.frameDidChangeNotification, object: clip)
                    }
                    if let scroll = table.enclosingScrollView {
                        // Columns share a width change in proportion; the fit below removes the remainder.
                        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
                        scroll.horizontalScrollElasticity = .none
                    }
                    table.allowsColumnSelection = false
                    table.allowsColumnReordering = false
                    table.focusRingType = .none
                    let area = NSTrackingArea(rect: .zero,
                                              options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate,
                                                        .activeInKeyWindow, .inVisibleRect],
                                              owner: self, userInfo: nil)
                    header.addTrackingArea(area)
                    self.cursorArea = area
                    self.applyActive()
                }
                // With always-visible scroll bars the corner view is an opaque block on the translucent window.
                if let table = self.observedTable, table.cornerView != nil {
                    table.cornerView = nil
                    table.enclosingScrollView?.tile()
                }
                self.fitColumns()
                self.updateMask()
                if let table = self.observedTable { self.edgeFade.attach(table) }
            }
        }

        private func activityHeader(in view: NSView) -> NSTableHeaderView? {
            if let table = view as? NSTableView, let header = table.headerView,
               table.convert(table.visibleRect, to: self).intersects(bounds) {
                // Count columns: some SwiftUI header cells host a title view and leave NSTableColumn.title empty.
                if table.tableColumns.filter({ !$0.isHidden }).count >= 4 { return header }
            }
            for child in view.subviews {
                if let found = activityHeader(in: child) { return found }
            }
            return nil
        }

        override func mouseEntered(with event: NSEvent) { updateCursor(event) }
        override func mouseMoved(with event: NSEvent) { updateCursor(event) }
        override func cursorUpdate(with event: NSEvent) { updateCursor(event) }
        override func mouseExited(with event: NSEvent) { setResizeCursor(nil) }

        private func updateCursor(_ event: NSEvent) {
            guard active, let header, let table = header.tableView else { return setResizeCursor(nil) }
            setResizeCursor(resizeDirections(at: header.convert(event.locationInWindow, from: nil), in: table, header: header))
        }

        private func setResizeCursor(_ directions: NSHorizontalDirection.Set?) {
            if let directions {
                NSCursor.columnResize(directions: directions).set()
                showsResize = true
            } else if showsResize {
                NSCursor.arrow.set()
                showsResize = false
            }
        }

        private func resizeDirections(at point: NSPoint, in table: NSTableView,
                                      header: NSTableHeaderView) -> NSHorizontalDirection.Set? {
            let visible = table.tableColumns.indices.filter { !table.tableColumns[$0].isHidden }
            for index in visible.dropLast() {
                let column = table.tableColumns[index]
                guard column.resizingMask.contains(.userResizingMask),
                      abs(point.x - header.headerRect(ofColumn: index).maxX) <= 3 else { continue }
                // Wider needs room: other columns above their minimum, or leftover space.
                let spare = visible.filter { $0 != index }.reduce(CGFloat(0)) { sum, other in
                    sum + max(0, table.tableColumns[other].width - table.tableColumns[other].minWidth)
                }
                let leftover = max(0, (table.enclosingScrollView?.contentView.bounds.width ?? table.frame.width) - table.frame.width)
                let wider = column.width < column.maxWidth - 0.5 && spare + leftover > 0.5
                let narrower = column.width > column.minWidth + 0.5
                switch (wider, narrower) {
                case (true, true): return .all
                case (true, false): return .right
                case (false, true): return .left
                case (false, false): return nil
                }
            }
            return nil
        }

        @objc private func headerDidChange(_ notification: Notification) {
            fitColumns()
            updateMask()
            edgeFade.update()
        }

        /// Removes overflow: the inset style pads outside SwiftUI's widths, and a narrowed table keeps its column widths.
        private func fitColumns() {
            guard !fitting, let table = observedTable, let scroll = table.enclosingScrollView else { return }
            if scroll.hasHorizontalScroller { scroll.hasHorizontalScroller = false }
            let visible = scroll.contentView.bounds.width
            let overflow = table.frame.width - visible
            guard visible > 1, overflow > 0.5 else { return }
            // During a drag the dragged column gives the overflow back. Shrinking all of them makes the columns flicker.
            let dragged = header?.resizedColumn ?? -1
            if table.tableColumns.indices.contains(dragged) {
                let column = table.tableColumns[dragged]
                fitting = true
                defer { fitting = false }
                column.width = max(column.minWidth, column.width - overflow.rounded(.up))
                snapToLeadingEdge(scroll)
                return
            }
            let columns = table.tableColumns.filter { !$0.isHidden }
            let room = columns.map { max(0, $0.width - $0.minWidth) }
            let total = room.reduce(0, +)
            guard total > 0.5 else { return }
            let removal = min(overflow, total)
            fitting = true
            defer { fitting = false }
            for (column, available) in zip(columns, room) where available > 0 {
                let share = (removal * available / total).rounded(.up)
                column.width = max(column.minWidth, column.width - share)
            }
            snapToLeadingEdge(scroll)
        }

        private func snapToLeadingEdge(_ scroll: NSScrollView) {
            if scroll.contentView.bounds.minX != 0 {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }

        private func updateMask() {
            guard let header, let table = header.tableView else { return }
            let visible = table.tableColumns.indices.filter { !table.tableColumns[$0].isHidden }
            let titled = visible.filter { !table.tableColumns[$0].title.isEmpty }
            let dataColumns = titled.count == 4 ? titled : visible
            let cells = dataColumns.map { header.headerRect(ofColumn: $0) }
            guard let first = cells.map(\.minX).min(), let last = cells.map(\.maxX).max() else { return }
            let bounds = header.bounds
            // Mask off the inset style's spacer columns and end caps, with a small clearance.
            let left = max(first + 2, bounds.minX + 12)
            let right = min(last - 2, bounds.maxX - 12)
            guard right > left else { return }
            header.wantsLayer = true
            guard let layer = header.layer, layer.mask == nil || layer.mask === visibleArea else { return }
            // Trim 1 pt at both ends, whichever way the layer flips: macOS 26's scroll edge effect already draws the line under the header.
            let line: CGFloat = 1
            guard layer.bounds.height > 2 * line else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            visibleArea.frame = CGRect(x: layer.bounds.minX + left - bounds.minX, y: layer.bounds.minY + line,
                                       width: right - left, height: layer.bounds.height - 2 * line)
            visibleArea.backgroundColor = NSColor.black.cgColor
            if layer.mask !== visibleArea { layer.mask = visibleArea }
            CATransaction.commit()
        }

        func detach() {
            hiding?.cancel()
            hiding = nil
            edgeFade.remove()
            setResizeCursor(nil)
            // Nothing else shows the table again.
            observedTable?.enclosingScrollView?.isHidden = false
            let center = NotificationCenter.default
            if let header, let cursorArea {
                header.removeTrackingArea(cursorArea)
            }
            cursorArea = nil
            if let header {
                center.removeObserver(self, name: NSView.frameDidChangeNotification, object: header)
                header.postsFrameChangedNotifications = wasPostingFrameChanges
                if let layer = header.layer, layer.mask === visibleArea { layer.mask = nil }
            }
            if let table = observedTable {
                for change in [NSTableView.columnDidResizeNotification, NSTableView.columnDidMoveNotification] {
                    center.removeObserver(self, name: change, object: table)
                }
            }
            if let clip = observedClip {
                center.removeObserver(self, name: NSView.frameDidChangeNotification, object: clip)
            }
            observedClip = nil
            observedTable = nil
            header = nil
        }
    }
}
