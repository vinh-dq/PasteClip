import AppKit
import Combine
import SwiftUI

/// How AI is marked: orange (`Color.brand`) as an edge with a faint glow, and ✦. The four colours it had
/// before (blue, violet, pink and peach) were found gaudy. It marks where AI can be asked; standing still at
/// rest, and moving only while it answers, and where it's asked from: once as the shelf opens, and under
/// the pointer. Nothing else wears such an edge.
enum AIColors {
    static let symbol = "sparkles"

    static let accent = Color.brand
    /// Inside a box with such an edge: a warm white, or a warm grey on a dark panel. The orange itself laid thin over it came out muddy.
    static let warm = Color(nsColor: NSColor(name: nil) { NSColor.hex($0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0x352F31 : 0xFFFAF7) })
    private static let pale = Color(nsColor: NSColor(name: nil) { NSColor.hex($0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? light.dark : light.light) })
    private static let base = (light: 0xEB7449, dark: 0xF28A62), light = (light: 0xFFA585, dark: 0xFFBFA6)

    /// Along an edge, to a lighter side of it. Never to a deeper one: brown running into pale read as copper.
    static let edge = LinearGradient(colors: [accent, pale], startPoint: UnitPoint(x: 0, y: 0.3), endPoint: UnitPoint(x: 1, y: 0.7))

    /// The same shades, a little fuller, as one smooth wave for an edge that flows: enough steps of a cosine that
    /// neither its fullest nor its palest place shows as a line.
    static func wave(_ scheme: ColorScheme) -> [CGColor] {
        let deep = NSColor.hex(scheme == .dark ? 0xF58A60 : 0xEE6A38), pale = NSColor.hex(scheme == .dark ? 0xFFC9B3 : 0xFFAB8A)
        return (0..<24).map { deep.blended(withFraction: (1 - cos(CGFloat($0) / 24 * 2 * .pi)) / 2, of: pale)!.cgColor }
    }

    /// Lighter shades of it, for the edge that goes round: in a single one it would
    /// stand still. Ends as it begins, so there's no seam.
    static func sweep(_ scheme: ColorScheme) -> [CGColor] {
        let full = scheme == .dark ? base.dark : base.light, pale = scheme == .dark ? light.dark : light.light
        return [full, pale, full, pale, full].map { NSColor.hex($0).cgColor }
    }

}

/// ✦ in the colour of AI.
struct AISymbol: View {
    var size: CGFloat = 12

    var body: some View {
        Image(systemName: AIColors.symbol).font(.system(size: size, weight: .semibold)).foregroundStyle(AIColors.accent)
    }
}

/// ✦ that hops a little: once each time `opened` sends, and as the pointer comes onto the button.
struct AITwinkle: View {
    var size: CGFloat = 12
    let hovering: Bool
    let opened: CurrentValueSubject<Bool, Never>
    @StateObject private var times = ViewState(0)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        AISymbol(size: size)
            // Not a symbol effect: that draws the star anew for every frame, and each time held up the main thread (about 50 ms
            // of the shelf's opening) until the frame before was on screen. This only moves it.
            .keyframeAnimator(initialValue: 0.0, trigger: times.value) { star, up in
                star.scaleEffect(1 + 0.2 * up).offset(y: -1.5 * up)
            } keyframes: { _ in
                KeyframeTrack { CubicKeyframe(1, duration: 0.16); SpringKeyframe(0, duration: 0.42, spring: .bouncy) }
            }
            .onReceive(opened) { if $0 { twinkle() } }
            .onChange(of: hovering) { _, inside in if inside { twinkle() } }
    }

    private func twinkle() { if !reduceMotion { times.value += 1 } }
}

private struct AIRim<S: InsettableShape>: ViewModifier {
    let shape: S
    let width: CGFloat
    /// 0 for none; the light around it, stronger while it's being typed in.
    let glow: Double
    let tint: Double

    func body(content: Content) -> some View {
        content
            .background { if tint > 0 { shape.fill(AIColors.accent.opacity(tint)) } }
            .overlay(shape.strokeBorder(AIColors.edge, lineWidth: width).allowsHitTesting(false))
            .background {
                // Around it only: under a see-through fill it would colour the inside. Its blur has
                // to fit in the panel's padding.
                if glow > 0 {
                    shape.stroke(AIColors.accent, lineWidth: 3).blur(radius: 4).opacity(glow)
                        .mask { Rectangle().padding(-12).overlay(shape.blendMode(.destinationOut)).compositingGroup() }
                        .transition(.opacity)
                }
            }
    }
}

extension View {
    /// The edge of a place where AI is asked.
    func aiRim<S: InsettableShape>(_ shape: S, width: CGFloat = 1.05, glow: Double = 0, tint: Double = 0) -> some View {
        modifier(AIRim(shape: shape, width: width, glow: glow, tint: tint))
    }

    /// The edge of a capsule, a sharp line whose shades flow round it: once each time `opened` sends, and for as long
    /// as the pointer is on it. In place of the still edge of `aiRim`. No glow: over grey glass it turned to a muddy pink.
    func aiFlow(opened: CurrentValueSubject<Bool, Never>) -> some View { modifier(AIFlow(opened: opened)) }

    /// The edge of a window while AI is at work in it: its shades go round slowly, and fade when it's done.
    func aiWorking(_ working: Bool, cornerRadius: CGFloat) -> some View {
        // Always there, and faded by itself: an animation of SwiftUI's also stretched it to the new size of a
        // panel that grew as the answer came, a little behind the panel.
        overlay {
            AIWorkingRim(working: working, cornerRadius: cornerRadius)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .transaction { $0.animation = nil }
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private struct AIFlow: ViewModifier {
    let opened: CurrentValueSubject<Bool, Never>
    @StateObject private var hovering = ViewState(false)

    func body(content: Content) -> some View {
        content
            .overlay { AIFlowingEdge(hovering: hovering.value, opened: opened).allowsHitTesting(false).accessibilityHidden(true) }
            .onHover { hovering.value = $0 }
    }
}

/// The edge itself flows, deep to pale and back without a beginning or an end. A light running over an
/// edge that stood still had a head and a tail, and looked like a worm crawling. Moved by Core
/// Animation, and by nothing at all while it rests.
private struct AIFlowingEdge: NSViewRepresentable {
    let hovering: Bool
    let opened: CurrentValueSubject<Bool, Never>
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> FlowView {
        let view = FlowView()
        view.listener = opened.sink { [weak view] in if $0 { view?.goRound() } }
        return view
    }

    func updateNSView(_ view: FlowView, context: Context) {
        view.color(AIColors.wave(colorScheme))
        view.still = reduceMotion
        view.flows = hovering && !reduceMotion
    }

    /// The upper half moves right and the lower half left, by the same wave, twice as long as the
    /// view is wide: one pale place on the whole way round, not one on each side. A wave is the same read
    /// from either side, so the halves always meet in one colour.
    final class FlowView: NSView {
        private let upper = CAGradientLayer(), lower = CAGradientLayer()
        private let halves = [CALayer(), CALayer()]
        private static let width: CGFloat = 1.25
        private let line: CAShapeLayer = {
            let line = CAShapeLayer()
            line.fillColor = nil
            line.strokeColor = CGColor(gray: 0, alpha: 1)
            line.lineWidth = width
            return line
        }()
        private var wave: CGFloat = 0
        /// Seconds for once around while it flows.
        private static let round = 3.2
        /// Asked to go round before it had a place and a size, as on the very first opening.
        private var waits = false
        var listener: AnyCancellable?
        var still = false
        var flows = false { didSet { if flows != oldValue { flows ? flow() : settle() } } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            layer = CALayer()
            wantsLayer = true
            for (half, colors) in zip(halves, [upper, lower]) {
                colors.startPoint = CGPoint(x: 0, y: 0.5)
                colors.endPoint = CGPoint(x: 1, y: 0.5)
                half.masksToBounds = true
                half.addSublayer(colors)
                layer?.addSublayer(half)
            }
            layer?.mask = line
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// One wave, repeated for as far as a half moves to either side (two waves, and its own width), and the first step again to end the last of them.
        func color(_ wave: [CGColor]) {
            let all = (0..<6).flatMap { _ in wave } + wave.prefix(1)
            quietly { for colors in [upper, lower] { colors.colors = all } }
        }

        override func layout() {
            super.layout()
            let around = bounds, middle = bounds.midY
            quietly {
                halves[0].frame = CGRect(x: around.minX, y: middle, width: around.width, height: around.maxY - middle)
                halves[1].frame = CGRect(x: around.minX, y: around.minY, width: around.width, height: middle - around.minY)
                for (half, colors) in zip(halves, [upper, lower]) {
                    colors.frame = CGRect(x: -6 * bounds.width, y: 0, width: 12 * bounds.width, height: half.bounds.height)
                }
                line.frame = bounds
                line.path = Capsule(style: .continuous).path(in: bounds.insetBy(dx: Self.width / 2, dy: Self.width / 2)).cgPath
            }
            guard 2 * bounds.width != wave else { return }
            wave = 2 * bounds.width
            if flows { flow() } else if waits { goRound() }
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            line.contentsScale = window?.backingScaleFactor ?? 2
        }

        // An animation is dropped when its layer leaves the window.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if flows { flow() } else if waits { goRound() }
        }

        /// How far into a wave it is now.
        private var place: CGFloat {
            guard wave > 0, let moved = upper.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat else { return 0 }
            return moved.truncatingRemainder(dividingBy: wave)
        }

        /// Once around, setting off and coming to rest gently where it was.
        func goRound() {
            waits = window == nil || wave == 0
            guard !waits, !still, !flows else { return }
            move(from: 0, by: wave, for: 2.6, timing: CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1))
        }

        private func flow() {
            guard window != nil, wave > 0 else { return }
            move(from: place, by: wave, for: Self.round, timing: CAMediaTimingFunction(name: .linear), forever: true)
        }

        /// On to the end of the wave, slowing down: stopped at once, the colours would jump.
        private func settle() {
            guard window != nil, wave > 0 else { return }
            let from = place, left = wave - from, atSpeed = Self.round * left / wave
            let seconds = min(max(0.4, atSpeed * 1.6), 2.4)
            // Sets off as fast as it was going.
            let slope = min(seconds / max(atSpeed, 0.01), 3)
            move(from: from, by: left, for: seconds, timing: CAMediaTimingFunction(controlPoints: 0.3, Float(0.3 * slope), 0.5, 1))
        }

        private func move(from start: CGFloat, by way: CGFloat, for seconds: Double, timing: CAMediaTimingFunction, forever: Bool = false) {
            for (colors, side) in [(upper, 1.0), (lower, -1.0)] {
                let move = CABasicAnimation(keyPath: "transform.translation.x")
                move.fromValue = start * side
                move.toValue = (start + way) * side
                move.duration = seconds
                move.repeatCount = forever ? .infinity : 1
                move.timingFunction = timing
                colors.add(move, forKey: "flow")
            }
        }

        private func quietly(_ change: () -> Void) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            change()
            CATransaction.commit()
        }
    }
}

/// Turned by Core Animation, outside the app: redrawn by SwiftUI for each frame it took 69% of a
/// processor core for as long as a model was thinking.
private struct AIWorkingRim: NSViewRepresentable {
    let working: Bool
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> RimView { RimView() }

    func updateNSView(_ view: RimView, context: Context) {
        view.cornerRadius = cornerRadius
        view.sweep.colors = AIColors.sweep(colorScheme)
        view.turns = !reduceMotion
        view.working = working
    }

    final class RimView: NSView {
        let sweep = CAGradientLayer()
        /// The line on the edge, then ever wider and fainter ones: a soft light inside it. Outside
        /// there's no room in the window for it to fade.
        private let lines: [CAShapeLayer] = [2.0, 3.5, 5, 6.5, 8, 10, 12, 14].map { width in
            let line = CAShapeLayer()
            line.fillColor = nil
            line.strokeColor = CGColor(gray: 0, alpha: width == 2 ? 1 : 0.055)
            // Half of it falls outside the edge, where it's cut off.
            line.lineWidth = width * 2
            return line
        }
        var cornerRadius: CGFloat = 0 { didSet { if cornerRadius != oldValue { needsLayout = true } } }
        var turns = false { didSet { if turns != oldValue { turn() } } }
        var working = false { didSet { if working != oldValue { fade() } } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            let root = CALayer(), mask = CALayer()
            layer = root
            wantsLayer = true
            sweep.type = .conic
            sweep.startPoint = CGPoint(x: 0.5, y: 0.5)
            sweep.endPoint = CGPoint(x: 0.5, y: 0)
            root.addSublayer(sweep)
            lines.forEach(mask.addSublayer)
            root.mask = mask
            root.masksToBounds = true
            sweep.opacity = 0
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Large enough to cover the view at every angle.
            let side = hypot(bounds.width, bounds.height)
            sweep.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            sweep.position = CGPoint(x: bounds.midX, y: bounds.midY)
            layer?.mask?.frame = bounds
            let edge = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: bounds).cgPath
            for line in lines { line.path = edge }
            CATransaction.commit()
        }

        // An animation is dropped when its layer leaves the window.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            turn()
        }

        private func fade() {
            if working { turn() }
            let change = CABasicAnimation(keyPath: "opacity")
            change.fromValue = sweep.presentation()?.opacity ?? sweep.opacity
            change.toValue = working ? 1 : 0
            change.duration = 0.25
            change.timingFunction = CAMediaTimingFunction(name: .easeOut)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Unseen, it doesn't turn either.
            CATransaction.setCompletionBlock { [weak self] in if let self, !self.working { self.sweep.removeAnimation(forKey: "turn") } }
            sweep.opacity = working ? 1 : 0
            sweep.add(change, forKey: "fade")
            CATransaction.commit()
        }

        private func turn() {
            sweep.removeAnimation(forKey: "turn")
            guard turns, working, window != nil else { return }
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -2 * Double.pi
            spin.duration = 3.2
            spin.repeatCount = .infinity
            spin.isRemovedOnCompletion = false
            sweep.add(spin, forKey: "turn")
        }
    }
}

/// Where the words of an answer will be, until the first ones come.
struct AIWaiting: View {
    var body: some View {
        GeometryReader { space in
            VStack(alignment: .leading, spacing: 10) {
                ForEach([1, 0.82, 0.56], id: \.self) { part in
                    Capsule().fill(AIColors.accent.opacity(0.26)).frame(width: space.size.width * part, height: 9)
                }
            }
        }
        .frame(height: 47)
        .padding(.vertical, 5)
        .accessibilityLabel("Answering")
    }
}
