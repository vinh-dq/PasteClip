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
    /// Small print on a card or in a button. The system's secondary grey came to under 3:1 there, too faint to read.
    static let quiet = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? hex(0xB4B4BC) : hex(0x5E5E66) }
    /// Smaller still and seldom looked at, such as the number key of a button: as light as can be read (4.6:1).
    static let faint = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? hex(0xA0A0A8) : hex(0x74747C) }
    /// Words and symbols right on the shelf's glass, whose grey changes with what is behind it.
    static let onGlass = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? hex(0xD6D6DC) : hex(0x222226) }
}

extension Color {
    static let ink = Color(nsColor: .ink)
    static let onInk = Color(nsColor: .onInk)
    static let quiet = Color(nsColor: .quiet)
    static let faint = Color(nsColor: .faint)
    static let onGlass = Color(nsColor: .onGlass)
    static let brand = Color(nsColor: .brand)
    static let brandFill = Color(nsColor: .brandFill)
}

extension ShapeStyle where Self == Color {
    static var ink: Color { Color.ink }
    static var onInk: Color { Color.onInk }
    static var quiet: Color { Color.quiet }
    static var faint: Color { Color.faint }
    static var onGlass: Color { Color.onGlass }
    static var brand: Color { Color.brand }
    static var brandFill: Color { Color.brandFill }
}
