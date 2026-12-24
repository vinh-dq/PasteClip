import AppKit
import SwiftUI

/// The orange of AI: its marks, and what is pressed or focused on a surface where AI is asked (the chat
/// window, a card's panel, the translation panel), as blue beside it clashed. Everywhere else the accent
/// is the system's: orange all over was too much.
extension NSColor {
    /// For edges, symbols and washes: a little lighter over dark glass.
    static let brand = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? hex(0xF28A62) : hex(0xEB7449) }
    /// Behind white words. Deeper, and the same in both looks, so they can be read.
    static let brandFill = hex(0xE5673A)

    static func hex(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}

extension Color {
    static let brand = Color(nsColor: .brand)
    static let brandFill = Color(nsColor: .brandFill)
}

extension ShapeStyle where Self == Color {
    static var brand: Color { Color.brand }
    static var brandFill: Color { Color.brandFill }
}
