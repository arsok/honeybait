import AppKit
import QuartzCore
import SwiftUI

/// Masks the table's own layer, so rows fade under the header and at the bottom only as far as they have scrolled.
/// macOS 26 draws no scroll edge effect while a page fades, and the mask still hides rows under the header.
@MainActor final class TableEdgeFade {
    private let hidesLastSeparator: Bool
    private let fade = CAGradientLayer()
    private weak var table: NSTableView?
    private var observers: [NSObjectProtocol] = []

    init(hidesLastSeparator: Bool = false) { self.hidesLastSeparator = hidesLastSeparator }

    func attach(_ table: NSTableView) {
        if self.table !== table {
            remove()
            self.table = table
            watch(table, NSView.frameDidChangeNotification)
            if hidesLastSeparator { watch(table, NSTableView.selectionDidChangeNotification) }
            if let clipView = table.enclosingScrollView?.contentView {
                watch(clipView, NSView.boundsDidChangeNotification)
                watch(clipView, NSView.frameDidChangeNotification)
            }
        }
        update()
    }

    /// Scrolling moves the layer and its mask, so each scroll or new row redraws the fade.
    private func watch(_ view: NSView, _ name: Notification.Name) {
        let observer = NotificationCenter.default.addObserver(forName: name, object: view, queue: .main) { [weak self] _ in
            // queue: .main, so assumeIsolated holds.
            MainActor.assumeIsolated {
                self?.update()
            }
        }
        observers.append(observer)
    }

    func update() {
        guard let table, table.window != nil, let scroll = table.enclosingScrollView else { return }
        let clipView = scroll.contentView
        let insets = clipView.contentInsets
        let visible = table.convert(clipView.bounds, from: clipView)
        guard visible.height > 1 else { return }
        // How far rows have scrolled past the top and the bottom.
        let above = visible.minY + insets.top - table.bounds.minY
        let below = table.bounds.maxY + insets.bottom - visible.maxY
        var line: CGFloat?
        if above > 0, let found = headerLine(of: table, in: scroll),
           found >= visible.minY - 1, found <= visible.minY + insets.top + 80 {
            line = max(found, visible.minY)
        }
        let topDepth: CGFloat = line == nil ? 0 : min(DetailsEdgeFade.Probe.top, above)
        let bottomDepth: CGFloat = min(DetailsEdgeFade.Probe.bottom, max(0, below))
        table.wantsLayer = true
        guard let layer = table.layer, layer.mask == nil || layer.mask === fade else { return }
        let separator = lastSeparator(of: table, in: visible)
        guard line != nil || bottomDepth > 0 || separator != nil else {
            clear(layer)
            return
        }
        // Distances from the top of the visible part.
        let height = visible.height
        let hidden: CGFloat = (line ?? visible.minY) - visible.minY
        let floor: CGFloat = height - insets.bottom
        let stops = Self.stops(height: height, hidden: line == nil ? nil : hidden, topDepth: topDepth,
                               floor: floor, bottomDepth: bottomDepth, separator: separator)
        // Find the layer's top end, whichever way the layer flips.
        let top = table.convertToLayer(NSPoint(x: visible.midX, y: visible.minY))
        let bottom = table.convertToLayer(NSPoint(x: visible.midX, y: visible.maxY))
        let start: CGFloat = top.y > bottom.y ? 1 : 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = table.convertToLayer(visible)
        fade.colors = stops.map { NSColor.black.withAlphaComponent($0.opacity).cgColor }
        fade.locations = stops.map { NSNumber(value: Double($0.location)) }
        fade.startPoint = CGPoint(x: 0.5, y: start)
        fade.endPoint = CGPoint(x: 0.5, y: 1 - start)
        if layer.mask !== fade { layer.mask = fade }
        CATransaction.commit()
    }

    /// The last row's separator has no row below it. A selected row keeps its full highlight.
    private func lastSeparator(of table: NSTableView, in visible: NSRect) -> Range<CGFloat>? {
        let last: Int = table.numberOfRows - 1
        guard hidesLastSeparator, last >= 0, !table.isRowSelected(last) else { return nil }
        let end: CGFloat = table.rect(ofRow: last).maxY - visible.minY
        // The line is 1 pt. The second point allows for rounding.
        let start: CGFloat = end - 2
        guard end > 0, start < visible.height else { return nil }
        return start..<end
    }

    /// Makes a hard step from two stops at one location.
    private static func stops(height: CGFloat, hidden: CGFloat?, topDepth: CGFloat, floor: CGFloat,
                              bottomDepth: CGFloat, separator: Range<CGFloat>?) -> [(location: CGFloat, opacity: CGFloat)] {
        func opacity(_ y: CGFloat) -> CGFloat {
            var value: CGFloat = 1
            if let hidden {
                if y < hidden {
                    value = 0
                } else if topDepth > 0, y < hidden + topDepth {
                    value = (y - hidden) / topDepth
                }
            }
            if y > floor || separator?.contains(y) == true {
                value = 0
            } else if bottomDepth > 0, y > floor - bottomDepth {
                value = min(value, (floor - y) / bottomDepth)
            }
            return max(0, min(1, value))
        }
        var points: [CGFloat] = [0, height, floor, floor - bottomDepth]
        if let hidden { points += [hidden, hidden + topDepth] }
        if let separator { points += [separator.lowerBound, separator.upperBound] }
        let sorted = Set(points.map { min(max($0, 0), height) }).sorted()
        var stops: [(location: CGFloat, opacity: CGFloat)] = []
        for point in sorted {
            let before = opacity(point - 0.01)
            let after = opacity(point + 0.01)
            let location = point / height
            if point > 0 { stops.append((location: location, opacity: before)) }
            if point < height, point == 0 || abs(after - before) > 0.01 {
                stops.append((location: location, opacity: after))
            }
        }
        return stops
    }

    /// Uses the table's header view, or the list's floating section header that the scroll view holds outside the table.
    private func headerLine(of table: NSTableView, in scroll: NSScrollView) -> CGFloat? {
        if let header = table.headerView {
            guard header.window === table.window, !header.isHiddenOrHasHiddenAncestor else { return nil }
            return header.convert(header.bounds, to: table).maxY
        }
        var line: CGFloat?
        for child in scroll.subviews where child !== scroll.contentView {
            for row in floatingRows(in: child) {
                let bottom = row.convert(row.bounds, to: table).maxY
                line = max(line ?? bottom, bottom)
            }
        }
        return line
    }

    private func floatingRows(in view: NSView) -> [NSView] {
        if view.isHidden || view is NSScroller { return [] }
        if view is NSTableRowView { return view.bounds.height > 0 ? [view] : [] }
        return view.subviews.flatMap { floatingRows(in: $0) }
    }

    private func clear(_ layer: CALayer) {
        guard layer.mask === fade else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.mask = nil
        CATransaction.commit()
    }

    func remove() {
        let center = NotificationCenter.default
        for observer in observers { center.removeObserver(observer) }
        observers = []
        if let layer = table?.layer { clear(layer) }
        table = nil
    }
}

/// Finds the Honeypots list's table: the one under the probe without a header view.
struct ListEdgeFade: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.scheduleAttach() }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.edgeFade.remove() }

    final class Probe: NSView {
        let edgeFade = TableEdgeFade()
        private weak var table: NSTableView?
        private var scheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { edgeFade.remove() } else { scheduleAttach() }
        }

        override func layout() {
            super.layout()
            scheduleAttach()
        }

        /// Waits for this layout pass, so the list has made its table.
        func scheduleAttach() {
            guard !scheduled, window != nil else { return }
            scheduled = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.scheduled = false
                guard let table = self.listTable() else { return }
                self.edgeFade.attach(table)
            }
        }

        private func listTable() -> NSTableView? {
            if let table, table.window === window, window != nil { return table }
            guard let root = window?.contentView else { return nil }
            table = headerless(in: root)
            return table
        }

        private func headerless(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView, table.headerView == nil,
               table.convert(table.visibleRect, to: self).intersects(bounds) {
                return table
            }
            for child in view.subviews {
                if let found = headerless(in: child) { return found }
            }
            return nil
        }
    }
}
