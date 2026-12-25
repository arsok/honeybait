import SwiftUI
import AppKit
import HoneybaitCore

/// A fixed-height band, so the content moves by the same offset for every message and window width.
struct UnexpectedAccessWarning: View {
    let event: Activity
    let waiting: Int
    let review: () -> Void
    let dismiss: () -> Void
    let dismissAll: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    static let bandHeight: CGFloat = 64

    private var title: String { AlertWording.title(event.category) }
    private var waitingHelp: String? {
        if waiting > 0 { return "\(waiting) more waiting" }
        return nil
    }
    private var spokenTitle: String {
        if waiting > 0 { return "\(title), \(waiting) more waiting" }
        return title
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let settled = shown || reduceMotion
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(.red)
                .frame(width: 24, alignment: .center)
                .overlay { ToolTipRegion(text: waitingHelp) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                // The stacked cards show the waiting count. VoiceOver and the tooltip say it.
                Text(title).font(.body.weight(.medium))
                    .accessibilityLabel(spokenTitle)
                Text(AlertWording.callout(event))
                    .font(.callout).foregroundStyle(HoneyAppearance.secondaryInk)
                    .lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                // On the left, so Dismiss stays under the pointer when more alerts arrive.
                if waiting > 0 {
                    Button("Dismiss All", action: dismissAll)
                        .modifier(GlassActionStyle())
                        .transition(.scale(scale: 0.6, anchor: .trailing).combined(with: .opacity))
                        .accessibilityIdentifier("honeybait.dismissAll")
                }
                Button("Dismiss", action: dismiss)
                    .modifier(GlassActionStyle())
                Button("View Event", action: review)
                    .modifier(GlassActionStyle(prominent: true))
            }
            .controlSize(.regular)
            .fixedSize()
            .animation(reduceMotion ? nil : LiquidMotion.drop, value: waiting > 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
        .background { shape.fill(HoneyAppearance.calloutFill) }
        .overlay { shape.strokeBorder(HoneyAppearance.calloutEdge, lineWidth: 1).allowsHitTesting(false) }
        .background(alignment: .top) { waitingStack(shape) }
        // Offset only: glass under a fading or scaling parent turns milky and blurs its labels.
        .offset(y: settled ? 0 : -6)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(height: Self.bandHeight)
        .onAppear {
            if reduceMotion { shown = true }
            else { withAnimation(LiquidMotion.drop) { shown = true } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("honeybait.unexpectedAccessWarning")
    }

    /// Draws only the parts below the card, because its fill is translucent.
    private func waitingStack(_ shape: RoundedRectangle) -> some View {
        let depth = min(waiting, 2)
        return ZStack(alignment: .top) {
            ForEach(0..<2, id: \.self) { level in
                let shown = level < depth
                let lip = CGFloat(level + 1) * 3
                shape.fill(HoneyAppearance.calloutFill)
                    .overlay { shape.strokeBorder(HoneyAppearance.calloutEdge, lineWidth: 1) }
                    .frame(height: 48)
                    .padding(.horizontal, CGFloat(level + 1) * 10)
                    .offset(y: shown ? lip : 0)
                    .opacity(shown ? 1 : 0)
                    .frame(height: 54, alignment: .top)
                    .mask(alignment: .top) {
                        VStack(spacing: 0) {
                            Color.clear.frame(height: 48 + CGFloat(level) * 3)
                            Rectangle()
                        }
                    }
                    .zIndex(Double(-level))
            }
        }
        .frame(height: 54, alignment: .top)
        .animation(reduceMotion ? nil : LiquidMotion.drop, value: depth)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
