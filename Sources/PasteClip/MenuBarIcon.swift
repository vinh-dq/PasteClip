import AppKit

/// The menu bar icon: the wire of the app icon (`scripts/make-icon.swift`), a paper clip that is also a P,
/// drawn as a template so macOS colours it for a light or dark menu bar.
enum MenuBarIcon {
    static let image = make(paused: false)
    /// Fainter, with the two bars of a pause: seen at a glance, also without opening anything.
    static let paused = make(paused: true)

    private static func make(paused: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.move(to: CGPoint(x: 4.5, y: 1.9))
            ctx.addArc(center: CGPoint(x: 9, y: 11.6), radius: 4.5, startAngle: .pi, endAngle: 0, clockwise: true)
            ctx.addArc(center: CGPoint(x: 11.25, y: 8.4), radius: 2.25, startAngle: 0, endAngle: .pi, clockwise: true)
            ctx.addLine(to: CGPoint(x: 9, y: 11.3))
            ctx.setLineWidth(1.7)
            ctx.setLineCap(.round)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: paused ? 0.42 : 1))
            ctx.strokePath()
            guard paused else { return true }
            for x in [13.0, 16.4] {
                ctx.move(to: CGPoint(x: x, y: 1.7))
                ctx.addLine(to: CGPoint(x: x, y: 4.9))
            }
            ctx.setLineWidth(1.9)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
            ctx.strokePath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = paused ? "PasteClip, saving is paused" : "PasteClip"
        return image
    }
}
