import CoreGraphics

/// Where a small panel goes beside the text it's about, so that it covers neither the text nor the middle of the
/// screen. Coordinates grow upwards, as AppKit's.
public enum PanelPlace {
    static let gap: CGFloat = 10

    /// The lower left corner of a panel of `size`: under the text, over it, or at its side, whichever has room in `room`
    /// first; nil when the text fills it. `text` may reach out of sight.
    public static func beside(_ text: CGRect, size: CGSize, in room: CGRect) -> CGPoint? {
        let seen = text.intersection(room)
        guard !seen.isNull else { return nil }
        let x = min(max(seen.minX, room.minX), room.maxX - size.width)
        let y = min(max(seen.maxY - size.height, room.minY), room.maxY - size.height)
        if seen.minY - gap - size.height >= room.minY { return CGPoint(x: x, y: seen.minY - gap - size.height) }
        if seen.maxY + gap + size.height <= room.maxY { return CGPoint(x: x, y: seen.maxY + gap) }
        if seen.maxX + gap + size.width <= room.maxX { return CGPoint(x: seen.maxX + gap, y: y) }
        if seen.minX - gap - size.width >= room.minX { return CGPoint(x: seen.minX - gap - size.width, y: y) }
        return nil
    }

    /// For a text that fills the screen: a line at the bottom, as every other message, and a card in the lower right corner.
    public static func apart(size: CGSize, in room: CGRect) -> CGPoint {
        size.height < 60 ? CGPoint(x: room.midX - size.width / 2, y: room.minY + 24) : CGPoint(x: room.maxX - size.width - 8, y: room.minY + 8)
    }
}
