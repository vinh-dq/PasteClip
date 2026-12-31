import AppKit
import PasteClipCore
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

    /// The one picked among several (a tab, a page of Settings): charcoal, as on every surface.
    @ViewBuilder
    func pickedCapsule(_ picked: Bool) -> some View {
        if picked { foregroundStyle(.onInk).background(CapsuleFill(prominent: true)) } else { self }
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
            .background(CapsuleFill(prominent: prominent, hovering: hovering.value && isEnabled))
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

/// The fill of a capsule button or chip, flat: on a light screen a frosted white
/// pill with a faint shadow, on a dark one a soft light fill. A prominent one is `tint`: the accent for what is picked, `Color.ink` for a button.
struct CapsuleFill: View {
    var prominent = false
    var hovering = false
    /// The colour of a prominent one, such as a pinboard's.
    var tint = Color.ink
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if prominent {
            FlatFill(shape: Capsule(), tint: tint, hovering: hovering)
        } else if colorScheme == .dark {
            Capsule().fill(Color.white.opacity(hovering ? 0.14 : 0.08))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5))
        } else {
            Capsule().fill(Color.white.opacity(hovering ? 0.85 : 0.62))
                .overlay(Capsule().strokeBorder(Color.shade.opacity(0.09), lineWidth: 0.5))
                .shadow(color: Color.shade.opacity(0.08), radius: 1, y: 1)
        }
    }
}

/// A filled button: one flat colour, raised by a soft shadow only. A gradient and a line of light along its top made it
/// look blown up like a bubble, the buttons of long ago.
struct FlatFill<S: InsettableShape>: View {
    let shape: S
    /// Charcoal, or the colour of what is picked, such as a pinboard's.
    var tint = Color.ink
    var hovering = false

    var body: some View {
        shape.fill(tint)
            .overlay(shape.fill(.white.opacity(hovering ? 0.12 : 0)))
            .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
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
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5))
        } else {
            Capsule().fill(Color.white.opacity(hovering ? 1 : 0.92))
                .shadow(color: Color.shade.opacity(0.12), radius: 1.25, y: 1)
                .overlay(Capsule().strokeBorder(Color.shade.opacity(0.09), lineWidth: 0.5))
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
        if colorScheme == .dark {
            Color(nsColor: .hex(0x1E1E22)).opacity(0.5)
        } else {
            LinearGradient(colors: [Color(nsColor: .hex(0xFCFCFF)).opacity(0.56), Color(nsColor: .hex(0xF5F4FA)).opacity(0.46)], startPoint: .top, endPoint: .bottom)
        }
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
    /// Told, when it changes, whether there's more than fits.
    var overflows: ((Bool) -> Void)?
    private var didOverflow: Bool?

    override func layout() {
        super.layout()
        updateFade()
    }

    @objc private func updateFade() {
        guard fadesEdges, let layer, let document = documentView, bounds.height > 0 else { return }
        let shown = contentView.bounds, flipped = layer.isGeometryFlipped || isFlipped
        let above = shown.minY > 1, below = document.frame.height - shown.maxY > 1
        let edge = NSNumber(value: min(0.4, 22 / bounds.height)), other = NSNumber(value: 1 - edge.doubleValue)
        let more = document.frame.height > bounds.height + 6
        if more != didOverflow {
            didOverflow = more
            DispatchQueue.main.async { [weak self] in if let self, let more = self.didOverflow { self.overflows?(more) } }
        }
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
        let view = CoveredTextView(frame: .zero)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        scroll.documentView = view
        return (scroll, view)
    }
}

/// Text that something may lie over (a list, a button): there the pointer is an arrow. A text view hears of the pointer under
/// them as well, and made it the one for text.
final class CoveredTextView: NSTextView {
    /// Takes the cursor, at its end, as soon as it's in a window.
    var takesCursor = false
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard takesCursor, window != nil else { return }
        takesCursor = false
        // Once SwiftUI is done putting it up, which may still move the keys elsewhere.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
            self.setSelectedRange(NSRange(location: self.string.utf16.count, length: 0))
        }
    }

    /// The link itself stays in the clip, to be pasted as it was copied; it just isn't opened from here.
    override func clicked(onLink link: Any, at index: Int) {
        guard (link as? URL ?? (link as? String).flatMap(URL.init(string:)))?.isSafeLink == true else { return NSSound.beep() }
        super.clicked(onLink: link, at: index)
    }

    override func mouseMoved(with event: NSEvent) { if isUnder(event) { super.mouseMoved(with: event) } else { NSCursor.arrow.set() } }
    override func cursorUpdate(with event: NSEvent) { if isUnder(event) { super.cursorUpdate(with: event) } else { NSCursor.arrow.set() } }
    override func mouseEntered(with event: NSEvent) { if isUnder(event) { super.mouseEntered(with: event) } }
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

    /// Nil for what isn't a picture, so that it isn't looked into again.
    private static var sizes: [String: CGSize?] = [:]
    private static var icons: [String: NSImage] = [:]

    /// Pixel size from the image file's header, without decoding the image.
    static func pixelSize(of path: String) -> CGSize? {
        if let size = sizes[path] { return size }
        if let size = Vault.shared.pngSize(at: URL(fileURLWithPath: path)) {
            sizes[path] = size
            return size
        }
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            if FileManager.default.fileExists(atPath: path) { sizes[path] = .some(nil) }
            return nil
        }
        // A photo taken with the phone upright is kept lying down, with a note to turn it.
        let turned = (props[kCGImagePropertyOrientation] as? Int).map { (5...8).contains($0) } ?? false
        let size = turned ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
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
        guard let source = Vault.shared.picture(at: URL(fileURLWithPath: path)),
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

    /// Pictures are decoded here, a few at a time. Quick Look, a service of its own, answered late or not at all when a whole shelf
    /// of them was asked for, and those cards stayed empty.
    private static let decoding: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()

    /// How many pixels the longer side needs for a card to show it, or its start if it's far longer or wider, sharp.
    private static func cardPixels(_ own: CGSize) -> Int {
        let factor = min(1, own.width > own.height * 2.3 ? max(560 / own.width, 170 / own.height) : max(560 / own.width, 270 / own.height))
        return max(1, Int(min(max(own.width, own.height) * factor, 6000).rounded(.up)))
    }

    func load(_ path: String) {
        guard requested.insert(path).inserted else { return }
        guard let own = Self.pixelSize(of: path), own.width > 0, own.height > 0 else { return look(at: path, again: true) }
        Self.decoding.addOperation {
            let image = Self.image(at: path, maxPixels: Self.cardPixels(own))
            DispatchQueue.main.async { if let image { self.slot(for: path).image = image } else { self.look(at: path, again: true) } }
        }
    }

    /// What isn't a picture is drawn by Quick Look. Asked once more when that fails, and again the next time its card is in sight.
    private func look(at path: String, again: Bool) {
        let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: 480, height: 380), scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
            let image = rep?.nsImage
            DispatchQueue.main.async {
                guard let self else { return }
                if let image { self.slot(for: path).image = image } else if again { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.look(at: path, again: false) } } else { self.requested.remove(path) }
            }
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
            LinearGradient(colors: [Color(nsColor: .hex(0x323139)), Color(nsColor: .hex(0x232229))], startPoint: .top, endPoint: .bottom).opacity(0.95)
        } else {
            // A touch under white, so that what is white on it stands out, and lighter at the top, where the light is.
            LinearGradient(colors: [Color(nsColor: .hex(0xFAFAFC)), Color(nsColor: .hex(0xF3F3F8))], startPoint: .top, endPoint: .bottom).opacity(0.97)
        }
    }
}

/// What can be pressed, or is picked, on such a panel: white with a hair of shadow, as the rows of
/// Settings. Grey on grey looked dull. On a dark panel a faint light fill, as before.
struct RaisedFill<S: InsettableShape>: View {
    let shape: S
    var hovering = false
    /// How light it is on a dark panel.
    var dark = 0.09
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if colorScheme == .dark {
            shape.fill(Color.white.opacity(light)).overlay(shape.strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5))
        } else {
            shape.fill(Color(white: hovering ? 0.955 : 1))
                // One close and one soft: a single one was either a smudge or a hard line.
                .shadow(color: Color.shade.opacity(0.06), radius: 0.5, y: 0.5)
                .shadow(color: Color.shade.opacity(0.07), radius: 2, y: 1)
                .overlay(shape.strokeBorder(Color.shade.opacity(0.1), lineWidth: 0.5))
        }
    }

    private var light: Double { hovering ? max(0.15, dark + 0.05) : dark }
}

/// What gives way a little under a press.
struct PressedStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

extension View {
    /// What an empty field asks for. The field's own keeps the system's grey, too faint to read (1.6:1), whatever
    /// colour it's given.
    func prompt(_ words: String, showing: Bool, alignment: Alignment = .leading) -> some View {
        overlay(alignment: alignment) {
            // Over several lines where there's room for them, though the empty field is one line high.
            if showing { Text(words).lineLimit(alignment == .leading ? 1 : nil).fixedSize(horizontal: false, vertical: true).foregroundStyle(.faint).allowsHitTesting(false).accessibilityHidden(true) }
        }
        .accessibilityLabel(words)
    }
}

extension Color {
    /// Shadows and hairlines on a light panel: grey with a breath of violet. Pure black looked dirty on it.
    static let shade = Color(red: 0.12, green: 0.09, blue: 0.27)
    /// Inside a field to type in, on such a panel.
    static let field = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.06) : .white })
}
