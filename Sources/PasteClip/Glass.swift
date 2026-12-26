import AppKit
import ImageIO
import QuickLookThumbnailing
import SwiftUI

/// Window background: Liquid Glass on macOS 26 and later, a blurred material before that.
struct GlassBackground: NSViewRepresentable {
    var cornerRadius: CGFloat
    var tint: NSColor?
    /// Clear glass lets more of what's behind the window show through.
    var clear = false

    func makeNSView(context: Context) -> NSView {
        if #available(macOS 26.0, *) {
            let view = NSGlassEffectView()
            view.cornerRadius = cornerRadius
            view.tintColor = tint
            view.style = clear ? .clear : .regular
            return view
        }
        let view = NSVisualEffectView()
        view.material = clear ? .underWindowBackground : .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if #available(macOS 26.0, *), let glass = view as? NSGlassEffectView {
            glass.cornerRadius = cornerRadius
            glass.tintColor = tint
            glass.style = clear ? .clear : .regular
        }
    }
}

extension View {
    /// A capsule of glass behind small controls (search, a group of tools).
    @ViewBuilder
    func glassCapsule() -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(Glass.regular.interactive(), in: Capsule())
        } else {
            background(Capsule().fill(Color.primary.opacity(0.07)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.5))
        }
    }

    /// The one picked among several (a tab, a language): filled with the colour, white on it, as
    /// on every surface. Glass tinted with it came out pale, with dark text, unlike the others.
    @ViewBuilder
    func pickedCapsule(_ picked: Bool, tint: Color = .accentColor) -> some View {
        if picked { foregroundStyle(.white).background(CapsuleFill(prominent: true, tint: tint)) } else { self }
    }

    /// A light edge around a glass panel, for the blurred material before macOS 26. Liquid Glass
    /// draws its own edge, and a second one there reads as a white border.
    @ViewBuilder
    func glassEdge(cornerRadius: CGFloat) -> some View {
        if #available(macOS 26.0, *) {
            self
        } else {
            overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.05)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1))
        }
    }

    /// A circle of glass behind an icon button.
    @ViewBuilder
    func glassCircle() -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(Glass.regular.interactive(), in: Circle())
        } else {
            background(Circle().fill(Color.primary.opacity(0.07)))
        }
    }
}

/// The app's button: a capsule with an optional symbol, a title and the key that does the same.
/// The prominent one is filled with the accent colour, the others with a light fill that
/// brightens on hover. Every surface uses it, so buttons look and behave the same everywhere.
struct CapsuleButton: View {
    var title: String?
    var symbol: String?
    var key: String?
    var prominent = false
    /// Takes the width it's given, as in a row of equal choices.
    var expands = false
    var help: String?
    let action: () -> Void
    @StateObject private var hovering = ViewState(false)
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if symbol == AIColors.symbol { AISymbol(size: 11.5) } else if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .medium)) }
                if let title {
                    Text(title).font(.system(size: 12, weight: prominent ? .semibold : .medium)).lineLimit(1).fixedSize()
                }
                if let key {
                    Text(key).font(.system(size: 10, weight: .semibold, design: .rounded)).opacity(0.55).fixedSize()
                }
            }
            .foregroundStyle(prominent ? Color.onInk : Color.primary)
            .padding(.horizontal, title == nil ? 8 : 11)
            .frame(maxWidth: expands ? .infinity : nil, minHeight: 28, maxHeight: 28)
            .background(CapsuleFill(prominent: prominent, hovering: hovering.value && isEnabled, tint: .ink, glow: .black.opacity(0.18)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .fixedSize(horizontal: !expands, vertical: true)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering.value = inside } }
        .help(help ?? [title, key.map { "(\($0))" }].compactMap { $0 }.joined(separator: " "))
    }
}

/// The fill of a capsule button or chip, lit like the panels: on a light screen a frosted white
/// pill with a faint shadow, on a dark one a soft light fill. A prominent one is `tint` with a glow of it,
/// like a lit key: the accent for what is picked, `Color.ink` for a button.
struct CapsuleFill: View {
    var prominent = false
    var hovering = false
    /// The colour of a prominent one, such as a pinboard's.
    var tint = Color.accentColor
    /// Its shadow, when not a glow of the same colour.
    var glow: Color?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if prominent {
            Capsule().fill(tint.opacity(hovering ? 0.88 : 1))
                .shadow(color: glow ?? tint.opacity(0.35), radius: 4, y: 2)
        } else if colorScheme == .dark {
            Capsule().fill(Color.white.opacity(hovering ? 0.14 : 0.08))
                // A line of light along the top, as on the panels.
                .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.12), .clear], startPoint: .top, endPoint: .center), lineWidth: 1))
        } else {
            Capsule().fill(Color.white.opacity(hovering ? 0.85 : 0.62))
                .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.9), .clear], startPoint: .top, endPoint: .center), lineWidth: 1))
                .shadow(color: Color(red: 0.08, green: 0.08, blue: 0.16).opacity(0.08), radius: 1, y: 1)
        }
    }
}

/// The fill of the shelf's controls: plain, nearly solid white (a light fill on dark) with a hair of shadow.
/// Glass on glass came out grey with a dark outline, and the words on it faint.
struct BarFill: View {
    var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if colorScheme == .dark {
            Capsule().fill(Color.white.opacity(hovering ? 0.2 : 0.13))
        } else {
            Capsule().fill(Color.white.opacity(hovering ? 1 : 0.84))
                .shadow(color: Color(red: 0.08, green: 0.08, blue: 0.16).opacity(0.12), radius: 1.25, y: 1)
        }
    }
}

/// `BarFill` that brightens under the pointer; `plain` shows nothing until then, for symbols used now and then.
struct BarControl: ViewModifier {
    var plain = false
    @StateObject private var hovering = ViewState(false)

    func body(content: Content) -> some View {
        content
            .background { BarFill(hovering: hovering.value && !plain).opacity(plain && !hovering.value ? 0 : 1) }
            .contentShape(Capsule())
            .onHover { hovering.value = $0 }
            .animation(.easeOut(duration: 0.14), value: hovering.value)
    }
}

/// Over the shelf's glass, under what's on it: lighter, so that a dark window behind doesn't turn it
/// grey, and still a little see-through.
struct ShelfTint: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        colorScheme == .dark ? Color(nsColor: .hex(0x1E1E22)).opacity(0.5) : Color(nsColor: .hex(0xF7F7FA)).opacity(0.46)
    }
}

/// A shortcut shown small next to what it does. Words only: in a box it looked like a button in a button.
struct KeyHint: View {
    let keys: String
    var color = Color.quiet

    var body: some View {
        Text(keys)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(color)
    }
}

/// ⌘Z, ⇧⌘Z, ⌘X, ⌘C, ⌘V and ⌘A for the focused text field of a PasteClip panel. PasteClip stays
/// in the background while its panels take keys, so the Edit menu's key equivalents never reach them.
enum EditCommands {
    /// True when the key was one of these and was sent to the field.
    static func perform(_ event: NSEvent) -> Bool {
        let f = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard f == .command || f == [.command, .shift], let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        let action: Selector
        switch (key, f.contains(.shift)) {
        case ("z", false): action = Selector(("undo:"))
        case ("z", true): action = Selector(("redo:"))
        case ("x", false): action = #selector(NSText.cut(_:))
        case ("c", false): action = #selector(NSText.copy(_:))
        case ("v", false): action = #selector(NSText.paste(_:))
        case ("a", false): action = #selector(NSText.selectAll(_:))
        default: return false
        }
        return NSApp.sendAction(action, to: nil, from: nil)
    }
}

/// A scroll view whose scroll bar is always the thin one that shows only while scrolling, even
/// with "Show scroll bars: Always" (or a mouse) set in System Settings, whose bar sits on a white
/// track that looks out of place on glass.
final class OverlayScrollView: NSScrollView {
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }

    /// Fades the text out at the edge it goes on past, so there's more to see without a bar: only
    /// at an edge with something past it, so the first and last lines are never dimmed.
    var fadesEdges = false {
        didSet {
            wantsLayer = true
            contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(updateFade), name: NSView.boundsDidChangeNotification, object: contentView)
            documentView?.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(updateFade), name: NSView.frameDidChangeNotification, object: documentView)
        }
    }
    private let fade = CAGradientLayer()

    override func layout() {
        super.layout()
        updateFade()
    }

    @objc private func updateFade() {
        guard fadesEdges, let layer, let document = documentView, bounds.height > 0 else { return }
        let shown = contentView.bounds, flipped = layer.isGeometryFlipped || isFlipped
        let above = shown.minY > 1, below = document.frame.height - shown.maxY > 1
        let edge = NSNumber(value: min(0.4, 22 / bounds.height)), other = NSNumber(value: 1 - edge.doubleValue)
        let faint = CGColor(gray: 0, alpha: 0.1), full = CGColor(gray: 0, alpha: 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = layer.bounds
        fade.startPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
        fade.endPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
        fade.locations = [0, edge, other, 1]
        fade.colors = [above ? faint : full, full, full, below ? faint : full]
        if layer.mask !== fade { layer.mask = fade }
        CATransaction.commit()
    }

    /// A text view filling a scroll view like this one, laid out as `NSTextView.scrollableTextView()` does.
    static func withTextView() -> (OverlayScrollView, NSTextView) {
        let scroll = OverlayScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = NSTextView(frame: .zero)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        scroll.documentView = view
        return (scroll, view)
    }
}

/// Light checkerboard behind images so transparent areas are visible. Tiled from one small image.
struct Checkerboard: View {
    private static let tile: NSImage = {
        let s: CGFloat = 8
        return NSImage(size: NSSize(width: s * 2, height: s * 2), flipped: false) { _ in
            NSColor.black.withAlphaComponent(0.05).setFill()
            NSRect(x: 0, y: 0, width: s, height: s).fill()
            NSRect(x: s, y: s, width: s, height: s).fill()
            return true
        }
    }()

    /// The same checks on white, for layers with nothing behind them.
    static let opaqueTile: NSImage = {
        let size = tile.size
        return NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            tile.draw(in: rect)
            return true
        }
    }()

    var body: some View {
        Image(nsImage: Self.tile).resizable(resizingMode: .tile)
    }
}

/// Quick Look thumbnails for copied files (images, PDFs, documents), cached for the session.
/// Each path has a slot of its own that its card watches, so a thumbnail arriving redraws that
/// card only, not every card on the shelf.
final class FileThumbnails {
    static let shared = FileThumbnails()

    final class Slot: ObservableObject {
        @Published fileprivate(set) var image: NSImage?
    }

    private var slots: [String: Slot] = [:]
    private var requested = Set<String>()

    func thumbnail(for path: String) -> NSImage? { slots[path]?.image }

    func slot(for path: String) -> Slot {
        if let slot = slots[path] { return slot }
        let slot = Slot()
        slots[path] = slot
        return slot
    }

    private static var sizes: [String: CGSize] = [:]
    private static var icons: [String: NSImage] = [:]

    /// Pixel size from the image file's header, without decoding the image.
    static func pixelSize(of path: String) -> CGSize? {
        if let size = sizes[path] { return size }
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let size = CGSize(width: w, height: h)
        sizes[path] = size
        return size
    }

    /// Decoded pictures take far more memory than their files; the least used go past this.
    private static let downsampled: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 200 << 20
        return cache
    }()

    /// The image file decoded no larger than `maxPixels` on its longer side, and cached. A 5K
    /// screenshot decoded whole for a popup a fifth its size, and blurred, is slow to show.
    static func image(at path: String, maxPixels: Int) -> NSImage? {
        let key = "\(path)|\(maxPixels)" as NSString
        if let cached = downsampled.object(forKey: key) { return cached }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixels]
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        downsampled.setObject(image, forKey: key, cost: cgImage.width * cgImage.height * 4)
        return image
    }

    /// A small copy of a picture already decoded, for its blurred backdrop, rather than decoding
    /// the whole file a second time.
    static func reduced(_ image: NSImage, of path: String, maxPixels: Int) -> NSImage {
        let key = "\(path)|\(maxPixels)" as NSString
        if let cached = downsampled.object(forKey: key) { return cached }
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let factor = min(1, CGFloat(maxPixels) / CGFloat(max(source.width, source.height)))
        let width = max(1, Int(CGFloat(source.width) * factor)), height = max(1, Int(CGFloat(source.height) * factor))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .medium
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let small = context.makeImage() else { return image }
        let made = NSImage(cgImage: small, size: NSSize(width: width, height: height))
        downsampled.setObject(made, forKey: key, cost: width * height * 4)
        return made
    }

    static func icon(for path: String) -> NSImage {
        if let icon = icons[path] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icons[path] = icon
        return icon
    }

    func load(_ path: String, size: CGSize = CGSize(width: 480, height: 380)) {
        guard requested.insert(path).inserted else { return }
        let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: size,
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2,
                                                   representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
            guard let image = rep?.nsImage else { return }
            DispatchQueue.main.async { self?.slot(for: path).image = image }
        }
    }
}

// MARK: - Panels for reading

/// Behind the words of a panel for reading (chat, a card's panel, translation, permissions). Nearly solid:
/// with an eighth of what's behind showing through, a light panel over a dark window came out grey.
struct PanelBacking: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if colorScheme == .dark {
            Color(nsColor: .windowBackgroundColor).opacity(0.9)
        } else {
            // A touch under white, so that what is white on it stands out.
            Color(nsColor: .hex(0xF6F6F8)).opacity(0.96)
        }
    }
}

/// What can be pressed, or is picked, on such a panel: white with a hair of shadow, as the rows of
/// Settings. Grey on grey looked dull. On a dark panel a faint light fill, as before.
struct RaisedFill<S: InsettableShape>: View {
    let shape: S
    var hovering = false
    /// How light it is on a dark panel.
    var dark = 0.07
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if colorScheme == .dark {
            shape.fill(Color.primary.opacity(hovering ? max(0.13, dark) : dark))
        } else {
            shape.fill(Color(white: hovering ? 0.955 : 1))
                .shadow(color: Color(red: 0.08, green: 0.08, blue: 0.16).opacity(0.1), radius: 1.25, y: 1)
                .overlay(shape.strokeBorder(Color.black.opacity(0.06), lineWidth: 0.5))
        }
    }
}

extension Color {
    /// Inside a field to type in, on such a panel.
    static let field = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.06) : .white })
}
