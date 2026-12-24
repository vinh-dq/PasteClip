import AppKit
import SwiftUI

/// The orange of AI: the edge of a field where it's asked, what sends the question, and ✦. Nothing
/// else: Paste and the question sent wore it for a while too, which was too much colour.
extension NSColor {
    /// For edges, symbols and washes: a little lighter over dark glass.
    static let brand = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? hex(0xF28A62) : hex(0xEB7449) }
    /// Behind white words. Deeper, and the same in both looks, so they can be read.
    static let brandFill = hex(0xE5673A)

    static func hex(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}

extension NSColor {
    /// The one filled button of a surface, usually Paste: charcoal on light, a light grey on dark. It
    /// stands out without a colour: blue, then orange, beside the field for AI was too much, and near black too heavy.
    static let ink = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? hex(0xD2D2D7) : hex(0x4A4A50) }
    /// Words on it.
    static let onInk = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? hex(0x1F1F22) : .white }
}

extension Color {
    static let ink = Color(nsColor: .ink)
    static let onInk = Color(nsColor: .onInk)
    static let brand = Color(nsColor: .brand)
    static let brandFill = Color(nsColor: .brandFill)
}

extension ShapeStyle where Self == Color {
    static var ink: Color { Color.ink }
    static var onInk: Color { Color.onInk }
    static var brand: Color { Color.brand }
    static var brandFill: Color { Color.brandFill }
}
