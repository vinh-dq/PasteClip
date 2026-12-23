import CoreGraphics
import Foundation

/// A window that was on screen when a screenshot was started, for picking one with the pointer.
/// Frames are as Quartz gives them: points from the top left of the main screen.
public struct ScreenWindow: Equatable, Sendable {
    public let id: CGWindowID
    public let owner: String
    /// 0 for an ordinary window; popups, menus and floating panels are above it.
    public let layer: Int
    public let frame: CGRect
    /// The part of it that shows, once that's known (see `WindowShape`).
    public var shape: WindowShape?

    public init(id: CGWindowID, owner: String, layer: Int, frame: CGRect, shape: WindowShape? = nil) {
        self.id = id
        self.owner = owner
        self.layer = layer
        self.frame = frame
        self.shape = shape
    }

    /// What a picture of it should hold: the window without the see-through room some popups
    /// keep around themselves for their shadow.
    public var visibleFrame: CGRect {
        shape.map { $0.box.offsetBy(dx: frame.minX, dy: frame.minY).intersection(frame) } ?? frame
    }

    /// Whether something of it shows at `point`; through its see-through parts the pointer
    /// means what's behind.
    public func shows(at point: CGPoint) -> Bool {
        guard frame.contains(point) else { return false }
        return shape?.shows(at: CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)) ?? true
    }

    /// The windows that can be picked, front to back, from `CGWindowListCopyWindowInfo`: ordinary
    /// windows, and the popups, menus and panels over them. Left out are small or invisible ones,
    /// the menu bar and what sits in it, and anything above ordinary windows that covers a whole
    /// screen (the Dock's window, an app's invisible overlay). PasteClip's own (`own`, its
    /// process) count when they're in `ownShown`, which leaves out its glows.
    public static func pickable(from list: [[String: Any]], own: Int32, ownShown: Set<CGWindowID>, screens: [CGRect]) -> [ScreenWindow] {
        list.compactMap { info in
            guard let layer = info[kCGWindowLayer as String] as? Int, layer >= 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  info[kCGWindowAlpha as String] as? Double ?? 1 > 0.05,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            if info[kCGWindowOwnerPID as String] as? Int32 == own, !ownShown.contains(id) { return nil }
            // A menu of one item is only some 30 points high.
            let least: CGFloat = layer == 0 ? 40 : 24
            guard frame.width > least, frame.height > least else { return nil }
            if layer > 0 {
                if screens.contains(where: { frame.insetBy(dx: -1, dy: -1).contains($0) }) { return nil }
                // The menu bar and its items: at the very top, no taller than the bar (38 with a notch).
                if screens.contains(where: { abs(frame.minY - $0.minY) < 2 && frame.height <= 40 }) { return nil }
            }
            return ScreenWindow(id: id, owner: info[kCGWindowOwnerName as String] as? String ?? "Window", layer: layer, frame: frame)
        }
    }
}

/// Which parts of a window show, read from a picture of it on its own.
public struct WindowShape: Equatable, Sendable {
    /// The box around everything that shows, in points from the window's top left.
    public let box: CGRect
    private let cells: [Bool]
    private let columns: Int
    /// Points across a cell.
    private static let cell = 8

    /// `image` is the window alone, one pixel a point. Nil when nothing of it shows. Faint parts
    /// (a shadow the window draws itself) don't count.
    public init?(_ image: CGImage) {
        let width = image.width, height = image.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let columns = (width + Self.cell - 1) / Self.cell
        var cells = [Bool](repeating: false, count: columns * ((height + Self.cell - 1) / Self.cell))
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in 0..<width where data[(y * width + x) * 4 + 3] > 90 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = y
                cells[y / Self.cell * columns + x / Self.cell] = true
            }
        }
        guard maxX >= 0 else { return nil }
        box = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        self.cells = cells
        self.columns = columns
    }

    func shows(at point: CGPoint) -> Bool {
        guard box.contains(point) else { return false }
        let i = Int(point.y) / Self.cell * columns + Int(point.x) / Self.cell
        return cells.indices.contains(i) && cells[i]
    }
}
