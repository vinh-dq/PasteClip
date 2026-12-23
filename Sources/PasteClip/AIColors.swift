import AppKit
import SwiftUI

/// The colours that mean AI, and nothing else: blue, violet, pink and peach running into each other.
/// They mark where AI can be asked; standing still at rest, and moving only while it answers.
/// Translation services, Copy, Paste and everything else keep the app's own colours.
enum AIColors {
    static let symbol = "sparkles"

    static func all(_ scheme: ColorScheme) -> [Color] {
        scheme == .dark
            ? [rgb(0x5AA2FF), rgb(0xA285FF), rgb(0xF47CC6), rgb(0xFFB08F)]
            : [rgb(0x3F8CFF), rgb(0x8A63F6), rgb(0xE65FB4), rgb(0xFF9A7B)]
    }

    /// Along something wide.
    static func line(_ scheme: ColorScheme, opacity: Double = 1) -> LinearGradient {
        let c = all(scheme).map { $0.opacity(opacity) }
        return LinearGradient(stops: [.init(color: c[0], location: 0), .init(color: c[1], location: 0.38),
                                      .init(color: c[2], location: 0.72), .init(color: c[3], location: 1)],
                              startPoint: UnitPoint(x: 0, y: 0.35), endPoint: UnitPoint(x: 1, y: 0.65))
    }

    /// Faintly behind words. Without the peach, which turns brown on grey.
    static func wash(_ scheme: ColorScheme, _ opacity: Double) -> LinearGradient {
        LinearGradient(colors: all(scheme).prefix(3).map { $0.opacity(opacity) }, startPoint: .leading, endPoint: .trailing)
    }

    /// Over something small, such as the symbol: the peach would only look like a stain there.
    static func mark(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(colors: Array(all(scheme).prefix(3)), startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private static func rgb(_ hex: Int) -> Color {
        Color(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

/// ✦ in the colours of AI.
struct AISymbol: View {
    var size: CGFloat = 12
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Image(systemName: AIColors.symbol).font(.system(size: size, weight: .semibold)).foregroundStyle(AIColors.mark(colorScheme))
    }
}

private struct AIRim<S: InsettableShape>: ViewModifier {
    let shape: S
    let width: CGFloat
    /// 0 for none; the light around it, stronger while it's being typed in.
    let glow: Double
    let tint: Double
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background { if tint > 0 { shape.fill(AIColors.wash(colorScheme, tint)) } }
            .overlay(shape.strokeBorder(AIColors.line(colorScheme), lineWidth: width).allowsHitTesting(false))
            .background {
                // Around it only: under a see-through fill it would colour the inside. Its blur has
                // to fit in the panel's padding.
                if glow > 0 {
                    shape.stroke(AIColors.line(colorScheme), lineWidth: 3).blur(radius: 4).opacity(glow)
                        .mask { Rectangle().padding(-12).overlay(shape.blendMode(.destinationOut)).compositingGroup() }
                        .transition(.opacity)
                }
            }
    }
}

extension View {
    /// The edge of a place where AI is asked.
    func aiRim<S: InsettableShape>(_ shape: S, width: CGFloat = 1.5, glow: Double = 0, tint: Double = 0) -> some View {
        modifier(AIRim(shape: shape, width: width, glow: glow, tint: tint))
    }

    /// The edge of a window while AI is at work in it: the colours go round slowly, and fade when it's done.
    func aiWorking(_ working: Bool, cornerRadius: CGFloat) -> some View {
        overlay {
            ZStack { if working { AIWorkingRim(cornerRadius: cornerRadius)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)).transition(.opacity) } }
                .animation(.easeOut(duration: 0.3), value: working)
                .allowsHitTesting(false)
        }
    }
}

/// Turned by Core Animation, outside the app: redrawn by SwiftUI for each frame it took 69% of a
/// processor core for as long as a model was thinking.
private struct AIWorkingRim: NSViewRepresentable {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> RimView { RimView() }

    func updateNSView(_ view: RimView, context: Context) {
        view.cornerRadius = cornerRadius
        let colors = AIColors.all(colorScheme)
        view.sweep.colors = (colors + [colors[2], colors[1], colors[0]]).map { NSColor($0).cgColor }
        view.turns = !reduceMotion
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

        private func turn() {
            sweep.removeAnimation(forKey: "turn")
            guard turns, window != nil else { return }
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
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { space in
            VStack(alignment: .leading, spacing: 10) {
                ForEach([1, 0.82, 0.56], id: \.self) { part in
                    Capsule().fill(AIColors.line(colorScheme, opacity: 0.26)).frame(width: space.size.width * part, height: 9)
                }
            }
        }
        .frame(height: 47)
        .padding(.vertical, 5)
        .accessibilityLabel("Answering")
    }
}
