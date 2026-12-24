import AppKit
import SwiftUI

/// An interrupted spring keeps its velocity.
enum LiquidMotion {
    static let liftOnSpring = Spring(mass: 1.36, stiffness: 568, damping: 39.7)
    static let liftOffSpring = Spring(mass: 2.0, stiffness: 460, damping: 21.8)
    static let liftOn = Animation.interpolatingSpring(liftOnSpring)
    static let liftOff = Animation.interpolatingSpring(liftOffSpring)
    static let pressedSizeIncrease: CGFloat = 4
    static let lens = Animation.spring(response: 0.444, dampingFraction: 0.74)
    static let surface = Animation.smooth(duration: 0.34)
    static let quick = Animation.smooth(duration: 0.22)
    static let drop = Animation.spring(response: 0.42, dampingFraction: 0.7)
    static let text = Animation.smooth(duration: 0.35)
    /// fadeIn waits for fadeOut, so the two sentences never overlap.
    static let fadeOut = Animation.easeIn(duration: 0.14)
    static let fadeIn = Animation.smooth(duration: 0.36).delay(0.14)
    static let handoff = Animation.smooth(duration: 0.5)
    static let counter = Animation.spring(duration: 0.4, bounce: 0)
    static let mark = Animation.spring(duration: 0.45, bounce: 0)
    static let markScale: CGFloat = 0.2
    static let turn = Animation.spring(response: 0.42, dampingFraction: 0.72)
    static let turnDegrees: Double = 90
}
@MainActor func withoutAnimation(_ change: () -> Void) {
    var transaction = Transaction(animation: nil)
    transaction.disablesAnimations = true
    withTransaction(transaction, change)
}

/// Replaces the label as one piece, so kerning and weight stay intact in every frame.
struct LiquidText<Value: Hashable>: ViewModifier {
    let value: Value
    var alignment: Alignment = .center
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        ZStack(alignment: alignment) {
            content
                .id(value)
                .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace))
        }
        .animation(LiquidMotion.text, value: value)
    }
}

struct LiquidFadeThrough<Value: Hashable>: ViewModifier {
    let value: Value
    var alignment: Alignment = .leading
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let drift: CGFloat = reduceMotion ? 0 : 3
        return ZStack(alignment: alignment) {
            content
                .id(value)
                .transition(.asymmetric(
                    insertion: AnyTransition.opacity.combined(with: .offset(y: drift)).animation(LiquidMotion.fadeIn),
                    removal: AnyTransition.opacity.combined(with: .offset(y: -drift)).animation(LiquidMotion.fadeOut)))
        }
        .animation(LiquidMotion.fadeIn, value: value)
    }
}

/// Trigger is Sendable: the keyframe closures capture its type in their own isolation (Swift 6.2 SendableMetatypes).
struct LiquidLift<Trigger: Equatable & Sendable>: ViewModifier {
    let trigger: Trigger
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var size = CGSize(width: 88, height: 28)

    func body(content: Content) -> some View {
        let lifted = 1 + Double(LiquidMotion.pressedSizeIncrease) / Double(max(size.width, size.height, 1))
        let lifts = !reduceMotion
        return content
            .onGeometryChange(for: CGSize.self) { proxy in proxy.size } action: { size = $0 }
            .keyframeAnimator(initialValue: 1.0, trigger: trigger) { view, scale in
                view.scaleEffect(lifts ? scale : 1)
            } keyframes: { _ in
                KeyframeTrack(\.self) {
                    SpringKeyframe(lifted, duration: 0.12, spring: LiquidMotion.liftOnSpring)
                    SpringKeyframe(1.0, duration: 0.7, spring: LiquidMotion.liftOffSpring)
                }
            }
    }
}

struct LiquidSymbol<Value: Hashable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        ZStack {
            content
                .id(value)
                .transition(reduceMotion ? AnyTransition.opacity
                                         : AnyTransition.scale(scale: LiquidMotion.markScale).combined(with: .opacity))
        }
        .animation(LiquidMotion.mark, value: value)
    }
}

/// A removed glyph leaves with the transition it last rendered, so the caller sets the direction one update before `value`.
/// A nil value keeps the place empty, so a glyph can turn in on appear.
struct TurningSymbol<Value: Hashable>: ViewModifier {
    let value: Value?
    let clockwise: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let quarter = clockwise ? LiquidMotion.turnDegrees : -LiquidMotion.turnDegrees
        let turn = AnyTransition.asymmetric(
            insertion: .modifier(active: SymbolTurn(degrees: -quarter, scale: 0.5, opacity: 0),
                                 identity: SymbolTurn(degrees: 0, scale: 1, opacity: 1)),
            removal: .modifier(active: SymbolTurn(degrees: quarter, scale: 0.5, opacity: 0),
                               identity: SymbolTurn(degrees: 0, scale: 1, opacity: 1)))
        return ZStack {
            content.hidden()
            if let value {
                content
                    .id(value)
                    .transition(reduceMotion ? AnyTransition.opacity : turn)
            }
        }
        .animation(reduceMotion ? LiquidMotion.quick : LiquidMotion.turn, value: value)
    }
}

private struct SymbolTurn: ViewModifier {
    let degrees: Double
    let scale: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(degrees))
            .scaleEffect(scale)
            .opacity(opacity)
    }
}

struct Shake<Trigger: Equatable & Sendable>: ViewModifier {
    let trigger: Trigger
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let amplitude: CGFloat = reduceMotion ? 0 : 1
        return content.keyframeAnimator(initialValue: CGFloat(0), trigger: trigger) { view, offset in
            view.offset(x: offset * amplitude)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(-7, duration: 0.07)
                CubicKeyframe(6, duration: 0.09)
                CubicKeyframe(-4, duration: 0.08)
                CubicKeyframe(2, duration: 0.08)
                SpringKeyframe(0, duration: 0.3, spring: Spring(duration: 0.3, bounce: 0))
            }
        }
    }
}

struct CounterText: View {
    let count: Int
    let singular: String
    let plural: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let unit = count == 1 ? singular : plural
        let digits: ContentTransition = reduceMotion ? .opacity : .numericText(value: Double(count))
        HStack(spacing: 0) {
            Text(verbatim: String(count))
                .monospacedDigit()
                .contentTransition(digits)
            Text(verbatim: " " + unit)
                .liquidText(unit, alignment: .leading)
        }
        .animation(LiquidMotion.counter, value: count)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(count) \(unit)"))
    }
}

struct LiquidSwitch: View {
    let title: String
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) { EmptyView() }
            .buttonStyle(SwitchStyle(isOn: isOn))
            .accessibilityRepresentation {
                Toggle(title, isOn: Binding(get: { isOn }, set: { if $0 != isOn { toggle() } }))
            }
    }

    private struct SwitchStyle: ButtonStyle {
        let isOn: Bool
        func makeBody(configuration: Configuration) -> some View {
            SwitchBody(isOn: isOn, pressed: configuration.isPressed)
        }
    }

    private struct SwitchBody: View {
        let isOn: Bool
        let pressed: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        var body: some View {
            let lifted = pressed && enabled
            let thumb = CGSize(width: lifted ? 40 : 26, height: lifted ? 24 : 16)
            let center: CGFloat = 15 + (isOn ? 14 : 0)
            ZStack(alignment: .topLeading) {
                Capsule(style: .continuous)
                    .fill(isOn ? HoneyAppearance.accent : Color.primary.opacity(hovering && enabled ? 0.24 : 0.18))
                    .opacity(enabled ? 1 : 0.5)
                    .frame(width: 44, height: 20)
                    .offset(y: 2)
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(enabled ? 1 : 0.6))
                    .shadow(color: .black.opacity(lifted ? 0.22 : 0.12), radius: lifted ? 2 : 0.5, y: lifted ? 1 : 0.5)
                    .frame(width: thumb.width, height: thumb.height)
                    .offset(x: center - thumb.width / 2, y: 12 - thumb.height / 2)
            }
            .frame(width: 44, height: 24, alignment: .topLeading)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .spring(response: 0.47, dampingFraction: 0.7), value: isOn)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: lifted)
            .onHover { hovering = $0 }
        }
    }
}

extension View {
    func liquidText<Value: Hashable>(_ value: Value, alignment: Alignment = .center) -> some View {
        modifier(LiquidText(value: value, alignment: alignment))
    }
    func liquidFadeThrough<Value: Hashable>(_ value: Value, alignment: Alignment = .leading) -> some View {
        modifier(LiquidFadeThrough(value: value, alignment: alignment))
    }
    func liquidLift<Trigger: Equatable & Sendable>(_ trigger: Trigger) -> some View {
        modifier(LiquidLift(trigger: trigger))
    }
    func liquidSymbol<Value: Hashable>(_ value: Value) -> some View {
        modifier(LiquidSymbol(value: value))
    }
    func turningSymbol<Value: Hashable>(_ value: Value?, clockwise: Bool) -> some View {
        modifier(TurningSymbol(value: value, clockwise: clockwise))
    }
    func shake<Trigger: Equatable & Sendable>(_ trigger: Trigger) -> some View {
        modifier(Shake(trigger: trigger))
    }
}

/// Uses a scroll view only when the content is too tall, so showing the page never flashes an overlay scroller.
struct CenteredPage<Content: View>: View {
    var horizontalPadding: CGFloat = 24
    var verticalPadding: CGFloat = 24
    @ViewBuilder let content: Content
    @State private var natural: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let fits = natural <= geometry.size.height + 0.5
            ScrollView(.vertical) {
                content
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, verticalPadding)
                    .onGeometryChange(for: CGFloat.self) { proxy in proxy.size.height } action: { natural = $0 }
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .center)
            }
            .scrollIndicators(fits ? .never : .automatic, axes: .vertical)
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .scrollDisabled(fits)
        }
    }
}

extension SectionName {
    var order: Int { SectionName.allCases.firstIndex(of: self) ?? 0 }
}

struct LensFlex: Equatable {
    var x: Double = 1
    var y: Double = 1
}

struct LensMove: Equatable {
    var serial = 0
    var forward = true
}

/// Replaces the native segmented control, whose separators flicker on hover.
struct LiquidNavigation: View {
    let selection: SectionName
    let sections: [SectionName]
    let title: (SectionName) -> String
    let select: (SectionName) -> Void
    @Namespace private var lensSpace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var move = LensMove()
    @State private var hovered: SectionName?

    var body: some View {
        // The bar grows with the workspace hand-off and shrinks at once, as the workspace does.
        let grows: Bool = sections.count == SectionName.allCases.count
        return HStack(spacing: 2) {
            ForEach(sections) { section in
                segment(section)
                    .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace))
            }
        }
        .padding(3)
        .background { lens }
        .animation(reduceMotion ? LiquidMotion.quick : LiquidMotion.lens, value: selection)
        .animation(grows && !reduceMotion ? LiquidMotion.handoff : nil, value: sections)
        .onChange(of: selection) { old, new in
            move = LensMove(serial: move.serial &+ 1, forward: new.order >= old.order)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Navigate")
        .accessibilityIdentifier("honeybait.navigation")
    }

    private var lens: some View {
        // Locals, so the animator's closures never capture the view.
        let anchor: UnitPoint = move.forward ? .trailing : .leading
        let flexes = !reduceMotion
        return LensDroplet(solid: reduceTransparency)
            .keyframeAnimator(initialValue: LensFlex(), trigger: move) { content, flex in
                content.scaleEffect(x: flexes ? flex.x : 1, y: flexes ? flex.y : 1, anchor: anchor)
            } keyframes: { _ in
                // Stretch while speeding up, squash while slowing down, then settle on a spring.
                KeyframeTrack(\.x) {
                    SpringKeyframe(1.10, duration: 0.13, spring: .snappy)
                    SpringKeyframe(0.95, duration: 0.15, spring: .snappy)
                    SpringKeyframe(1.0, duration: 0.36, spring: Spring(response: 0.444, dampingRatio: 0.56))
                }
                KeyframeTrack(\.y) {
                    SpringKeyframe(0.91, duration: 0.13, spring: .snappy)
                    SpringKeyframe(1.04, duration: 0.15, spring: .snappy)
                    SpringKeyframe(1.0, duration: 0.36, spring: Spring(response: 0.444, dampingRatio: 0.56))
                }
            }
            .matchedGeometryEffect(id: selection, in: lensSpace, isSource: false)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func segment(_ section: SectionName) -> some View {
        let selected = section == selection
        let hover = hovered == section && !selected
        let label: String = title(section)
        return Button { select(section) } label: {
            Text(label)
                .font(.body.weight(.medium))
                .liquidText(label)
                .foregroundStyle(Color.primary.opacity(selected || hover ? 1 : 0.74))
                .padding(.horizontal, 14)
                .frame(height: 28)
                .contentShape(Capsule())
                .background {
                    Capsule().fill(Color.primary.opacity(hover ? 0.08 : 0))
                        .animation(.easeOut(duration: hover ? 0.12 : 0.22), value: hover)
                }
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = section } else if hovered == section { hovered = nil }
        }
        .matchedGeometryEffect(id: section, in: lensSpace)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("honeybait.destination.\(section.rawValue)")
    }
}

private struct LensDroplet: View {
    let solid: Bool

    var body: some View {
        let shape = Capsule()
        if solid {
            shape.fill(HoneyAppearance.prominentSolid)
        } else {
            shape
                .fill(LinearGradient(colors: [Color.white.opacity(0.24), Color.white.opacity(0.09)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay { shape.fill(HoneyAppearance.accent.opacity(0.16)) }
                .overlay {
                    shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.5), Color.white.opacity(0.08)],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
                }
                .shadow(color: Color.black.opacity(0.25), radius: 3, x: 0, y: 1)
        }
    }
}

struct IconHover: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// -1...1 across the icon each way.
    @State private var lean: CGSize = .zero
    @State private var over = false
    @State private var size: CGSize = .zero
    /// Degrees, at the icon's edge.
    static let maxLean: Double = 12
    static let lift: CGFloat = 1.06
    static let follow = Animation.spring(response: 0.45, dampingFraction: 0.75)

    func body(content: Content) -> some View {
        let moves = !reduceMotion
        let tiltX: Double = moves ? Double(-lean.height) * Self.maxLean : 0
        let tiltY: Double = moves ? Double(lean.width) * Self.maxLean : 0
        return content
            .rotation3DEffect(.degrees(tiltX), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
            .rotation3DEffect(.degrees(tiltY), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
            .scaleEffect(moves && over ? Self.lift : 1)
            .animation(Self.follow, value: lean)
            .animation(Self.follow, value: over)
            // Hover uses the resting square, because the icon moves under the pointer.
            .contentShape(Rectangle())
            .onGeometryChange(for: CGSize.self) { proxy in proxy.size } action: { size = $0 }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let location):
                    over = true
                    guard size.width > 0, size.height > 0 else { return }
                    let x = min(max(location.x / size.width * 2 - 1, -1), 1)
                    let y = min(max(location.y / size.height * 2 - 1, -1), 1)
                    lean = CGSize(width: x, height: y)
                case .ended:
                    over = false
                    lean = .zero
                }
            }
    }
}

struct IconWobble: ViewModifier {
    let trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let moves = !reduceMotion
        return content
            .keyframeAnimator(initialValue: 0.0, trigger: trigger) { view, angle in
                view.rotationEffect(.degrees(moves ? angle : 0))
            } keyframes: { _ in
                KeyframeTrack(\.self) {
                    SpringKeyframe(0, duration: 1.1, spring: Spring(response: 0.42, dampingRatio: 0.32), startVelocity: 150)
                }
            }
            .keyframeAnimator(initialValue: 1.0, trigger: trigger) { view, scale in
                view.scaleEffect(moves ? scale : 1)
            } keyframes: { _ in
                KeyframeTrack(\.self) {
                    SpringKeyframe(1.08, duration: 0.12, spring: LiquidMotion.liftOnSpring)
                    SpringKeyframe(1.0, duration: 0.7, spring: LiquidMotion.liftOffSpring)
                }
            }
    }
}
