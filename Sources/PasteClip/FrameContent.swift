import AppKit
import Combine
import PasteClipCore
import QuickLookUI
import SwiftUI

// What the shelf's frame shows of a clip: its words, its picture, its files.

/// A clip's words, however long, to read and select. AppKit's, which can lay out only what is in sight: all of a text of
/// 1.7 million letters took half a second, this way 28 ms.
struct FrameText: NSViewRepresentable {
    let text: NSAttributedString
    var inset = NSSize(width: 0, height: 2)
    /// Told whether there's more than fits.
    var overflows: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> NSScrollView {
        let (scroll, view) = OverlayScrollView.withTextView()
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainer?.lineFragmentPadding = 4
        view.layoutManager?.allowsNonContiguousLayout = true
        scroll.drawsBackground = false
        scroll.fadesEdges = true
        // Its faded edge says that it goes on; a scroll bar flashed each time the frame changed its size.
        scroll.hasVerticalScroller = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let scroll = scroll as? OverlayScrollView, let view = scroll.documentView as? NSTextView else { return }
        scroll.overflows = overflows
        let wasAtTop = scroll.contentView.bounds.minY < 12
        if view.textContainerInset != inset {
            view.textContainerInset = inset
            if wasAtTop { view.scroll(.zero) }
        }
        // The same object: nothing changed, and setting it lays it all out again.
        guard context.coordinator.shown !== text else { return }
        // Its start was shown before all of it: what was read stays where it is.
        let isOther = context.coordinator.shown.map { !text.string.hasPrefix($0.string.prefix(200)) } ?? true
        context.coordinator.shown = text
        view.textStorage?.setAttributedString(text)
        if isOther || wasAtTop { view.scroll(.zero) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var shown: NSAttributedString? }

    // MARK: Its look

    /// Small in the small frame: most clips are seen whole there, without making it larger.
    static let small: CGFloat = 12, large: CGFloat = 14
    /// Of the clip and its answer beside each other: the same on both sides.
    static let beside: CGFloat = 13
    static func lineSpacing(_ size: CGFloat) -> CGFloat { size < 13 ? 2 : 3 }

    /// A clip as it's read, with its formatting once `FormattedTexts` has it.
    static func words(of item: ClipItem, store: ClipStore, size: CGFloat, settled: Bool) -> NSAttributedString {
        if let formatted = FormattedTexts.shared.text(of: item, size: size) { return formatted }
        // Not there, or no longer: it comes in a moment.
        FormattedTexts.shared.prepare(item, store: store)
        var text = item.text ?? ""
        // Passed by on the way to another clip: its start is all that is seen.
        if !settled, text.utf8.count > 20_000 { text = String(text.prefix(4000)) }
        return plain(text, size: size, isCode: looksLikeCode(text))
    }

    private static let plainCache: NSCache<NSString, NSAttributedString> = {
        let cache = NSCache<NSString, NSAttributedString>()
        cache.countLimit = 24
        return cache
    }()
    private static let counts = NSCache<NSString, NSNumber>()

    /// How many letters a clip has. Counting a million of them takes 15 ms, so once for each text.
    static func length(of item: ClipItem) -> Int {
        let text = item.text ?? "", key = "\(item.id)|\(text.utf8.count)" as NSString
        if let known = counts.object(forKey: key) { return known.intValue }
        let count = text.count
        counts.setObject(NSNumber(value: count), forKey: key)
        return count
    }

    static func plain(_ text: String, size: CGFloat, isCode: Bool = false) -> NSAttributedString {
        let key = "\(size)|\(isCode)|\(text)" as NSString
        if let cached = plainCache.object(forKey: key) { return cached }
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing(size)
        let made = NSAttributedString(string: text, attributes: [.font: isCode ? .monospacedSystemFont(ofSize: size - 1, weight: .regular) : NSFont.systemFont(ofSize: size),
                                                                 .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
        plainCache.setObject(made, forKey: key)
        return made
    }

    /// Text that reads as code: indented lines, or braces and semicolons ending them.
    static func looksLikeCode(_ text: String) -> Bool {
        let lines = text.prefix(400).split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count >= 2 else { return false }
        let codeish = lines.filter { $0.hasPrefix("    ") || $0.hasPrefix("\t") || $0.hasSuffix("{") || $0.hasSuffix(";") || $0.hasSuffix("}") }
        return codeish.count * 2 >= lines.count
    }

    /// An edited clip may keep its file name, so the text counts too.
    static func richKey(_ item: ClipItem) -> NSString? {
        (item.pasteboardFile ?? item.richFile).map { "\($0)|\(item.contentKey.hashValue)" as NSString }
    }

    private static let richCache = NSCache<NSString, NSAttributedString>()
    
    /// The clip's formatted text, read and parsed once: parsing HTML is slow.
    static func rich(of item: ClipItem, store: ClipStore) -> NSAttributedString? {
        guard let key = richKey(item) else { return nil }
        if let cached = richCache.object(forKey: key) { return cached }
        guard let formatted = store.formattedText(for: item) else { return nil }
        let text = readable(formatted)
        richCache.setObject(text, forKey: key)
        return text
    }

    /// Formatted text as it reads on the sheet: text copied from a dark app (an editor, a chat)
    /// keeps its own black or white text and background, which shows as dark bars or vanishes on
    /// a light sheet. Backgrounds go, and black, white and grey text takes the sheet's text colour;
    /// bold, italics, links and coloured text stay.
    private static func readable(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        let all = NSRange(location: 0, length: result.length)
        text.enumerateAttribute(.backgroundColor, in: all) { value, range, _ in
            if let value { result.addAttribute(.originalBackground, value: value, range: range) }
        }
        result.removeAttribute(.backgroundColor, range: all)
        result.enumerateAttribute(.foregroundColor, in: all) { value, range, _ in
            guard let color = (value as? NSColor)?.usingColorSpace(.sRGB) else { return }
            let r = color.redComponent, g = color.greenComponent, b = color.blueComponent
            if max(r, g, b) - min(r, g, b) < 0.08 {
                result.addAttribute(.foregroundColor, value: NSColor.textColor, range: range)
                result.addAttribute(.originalForeground, value: color, range: range)
            }
        }
        return result
    }

    /// Edited text with the colours `readable` set aside put back, so saving an edit doesn't lose
    /// a highlight or grey text. A colour given while editing wins.
    static func withOriginalColours(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        let all = NSRange(location: 0, length: result.length)
        text.enumerateAttributes(in: all) { attributes, range, _ in
            if let background = attributes[.originalBackground], attributes[.backgroundColor] == nil {
                result.addAttribute(.backgroundColor, value: background, range: range)
            }
            if let foreground = attributes[.originalForeground], attributes[.foregroundColor] as? NSColor == .textColor {
                result.addAttribute(.foregroundColor, value: foreground, range: range)
            }
        }
        result.removeAttribute(.originalBackground, range: all)
        result.removeAttribute(.originalForeground, range: all)
        return result
    }
}

/// Formatted clips as they're read, made ready away from the main thread: the chosen one and those beside it, so that walking
/// on finds them there. Until then a clip shows as plain text, in the same font and size, so nothing jumps.
final class FormattedTexts {
    static let shared = FormattedTexts()
    /// The clip whose text is ready.
    let arrived = PassthroughSubject<UUID, Never>()
    private let queue = DispatchQueue(label: "PasteClip.formatted", qos: .userInitiated)
    /// Kept by hand: a system cache lets go of what it likes when memory is short, also of the clip on screen.
    private var ready: [NSString: NSAttributedString] = [:]
    private var order: [NSString] = []

    private func keep(_ text: NSAttributedString, for key: NSString) {
        if ready.updateValue(text, forKey: key) == nil { order.append(key) }
        if order.count > 90 { ready[order.removeFirst()] = nil }
    }

    func forgetAll() { (ready, order) = ([:], []) }

    private var underWay = Set<NSString>()

    private static func key(_ item: ClipItem, _ size: CGFloat) -> NSString? { FrameText.richKey(item).map { "\($0)|\(size)" as NSString } }

    /// Nil also when the formatting lacks much of the clip's words.
    func text(of item: ClipItem, size: CGFloat) -> NSAttributedString? {
        guard item.hasFormatting, let key = Self.key(item, size), let text = ready[key], text.length > 0 else { return nil }
        return text
    }

    func prepare(_ item: ClipItem, store: ClipStore) {
        let sizes = [FrameText.small, FrameText.beside, FrameText.large], keys = sizes.compactMap { Self.key(item, $0) }
        guard item.kind == .text, let small = keys.first, keys.contains(where: { ready[$0] == nil }), !underWay.contains(small), let read = store.reading(of: item) else { return }
        underWay.insert(small)
        let plain = item.text ?? "", id = item.id
        queue.async {
            let text = read(FrameText.small)
            let made = sizes.map { size in text.flatMap { Self.asRead($0, size: size, plain: plain) } ?? NSAttributedString() }
            DispatchQueue.main.async {
                self.underWay.remove(small)
                for (key, text) in zip(keys, made) { self.keep(text, for: key) }
                self.arrived.send(id)
            }
        }
    }

    /// In the frame's own font and size: bold, italics, code, links, colours and the headings' larger size stay, while the
    /// typeface, backgrounds, pictures and line heights of where it was copied don't.
    static func asRead(_ text: NSAttributedString, size: CGFloat, plain: String) -> NSAttributedString? {
        let result = NSMutableAttributedString(attributedString: text), all = NSRange(location: 0, length: text.length)
        var sizes: [CGFloat: Int] = [:]
        text.enumerateAttribute(.font, in: all) { value, range, _ in sizes[(value as? NSFont)?.pointSize ?? 12, default: 0] += range.length }
        let usual = max(sizes.max { $0.value < $1.value }?.key ?? 12, 1)
        result.beginEditing()
        for key in [NSAttributedString.Key.backgroundColor, .shadow, .kern, .expansion, .strokeWidth, .strokeColor, .baselineOffset, .cursor, .toolTip] { result.removeAttribute(key, range: all) }
        text.enumerateAttributes(in: all) { attributes, range, _ in
            let font = attributes[.font] as? NSFont, traits = font?.fontDescriptor.symbolicTraits ?? []
            let points = size * min(max((font?.pointSize ?? usual) / usual, 0.85), 1.4)
            var own = traits.contains(.monoSpace) ? NSFont.monospacedSystemFont(ofSize: points - 1, weight: traits.contains(.bold) ? .semibold : .regular) : .systemFont(ofSize: points, weight: traits.contains(.bold) ? .semibold : .regular)
            if traits.contains(.italic) { own = own.with(.italic) }
            result.addAttribute(.font, value: own, range: range)
            let isLink = attributes[.link] != nil || attributes[.slackMention] != nil
            result.addAttribute(.foregroundColor, value: isLink ? NSColor.linkColor : colour(attributes[.foregroundColor] as? NSColor), range: range)
            let paragraph = (attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            paragraph.lineSpacing = FrameText.lineSpacing(size)
            (paragraph.lineHeightMultiple, paragraph.minimumLineHeight, paragraph.maximumLineHeight, paragraph.tailIndent) = (0, 0, 0, 0)
            paragraph.paragraphSpacing = min(max(paragraph.paragraphSpacing, 0), 8)
            paragraph.paragraphSpacingBefore = min(max(paragraph.paragraphSpacingBefore, 0), 8)
            paragraph.headIndent = min(max(paragraph.headIndent, 0), 90)
            paragraph.firstLineHeadIndent = min(max(paragraph.firstLineHeadIndent, 0), 90)
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.textBlocks = []
            result.addAttribute(.paragraphStyle, value: paragraph, range: range)
        }
        text.enumerateAttribute(.attachment, in: all, options: .reverse) { value, range, _ in if value != nil { result.deleteCharacters(in: range) } }
        result.endEditing()
        func letters(_ words: String) -> Int { words.unicodeScalars.reduce(0) { $0 + ($1.properties.isWhitespace ? 0 : 1) } }
        return letters(result.string) * 10 < letters(plain) * 6 ? nil : result
    }

    /// Black, white and grey are the page's own words and take the frame's colour. Others stay, as dark or as light as it takes to be read here.
    private static func colour(_ value: NSColor?) -> NSColor {
        guard let own = value?.usingColorSpace(.sRGB) else { return .labelColor }
        let r = own.redComponent, g = own.greenComponent, b = own.blueComponent
        guard max(r, g, b) - min(r, g, b) >= 0.12 else { return .labelColor }
        let light = 0.299 * r + 0.587 * g + 0.114 * b
        return NSColor(name: nil) { look in
            if look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua { return light < 0.55 ? own.blended(withFraction: (0.55 - light) / (1 - light), of: .white) ?? own : own }
            return light > 0.5 ? own.blended(withFraction: 1 - 0.5 / light, of: .black) ?? own : own
        }
    }
}

/// Editable formatted text. Styles and links are kept, and pasting into it keeps formatting too.
struct RichTextEditor: NSViewRepresentable {
    let text: NSAttributedString
    let onChange: (NSAttributedString) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let (scroll, view) = OverlayScrollView.withTextView()
        view.isEditable = true
        view.isRichText = true
        view.allowsUndo = true
        view.isAutomaticLinkDetectionEnabled = false
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 12, height: 14)
        view.textStorage?.setAttributedString(text)
        view.delegate = context.coordinator
        scroll.drawsBackground = false
        (view as? CoveredTextView)?.takesCursor = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.onChange = onChange
    }

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var onChange: (NSAttributedString) -> Void

        init(onChange: @escaping (NSAttributedString) -> Void) { self.onChange = onChange }

        /// Typing next to a mention or emoji shouldn't become part of it.
        func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            if view.typingAttributes[.slackMention] != nil { view.typingAttributes[.foregroundColor] = NSColor.textColor }
            for key in [NSAttributedString.Key.slackMention, .slackEmbed, .slackLine] { view.typingAttributes[key] = nil }
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            onChange(NSAttributedString(attributedString: view.attributedString()))
        }
    }
}

/// Quick Look preview of a file.
struct QuickLookView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.autostarts = true
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != url { view.previewItem = url as NSURL }
    }
}

/// A picture in the frame: whole, or as wide as the frame for one far taller than wide. In the large frame it's pinched to any
/// size and dragged about.
struct FramePicture: NSViewRepresentable {
    enum Fit { case whole, width }
    let image: CGImage
    /// Whose picture it is: another one starts at its own beginning.
    let path: String
    /// Its own size, however small a copy of it is drawn.
    let pixels: CGSize
    let fit: Fit
    /// It can be dragged and pinched; else a press on it does `clicked` only.
    var moves = false
    /// A place to point out, in the picture's pixels from its top left.
    var pointed: CGRect?
    let zoom: FrameZoom
    /// Beside what was made of it, where it has less room and a size of its own.
    var beside = false
    var clicked: () -> Void = {}
    fileprivate var place: String { beside ? path + "|beside" : path }

    func makeNSView(context: Context) -> PictureScroll { PictureScroll() }
    func updateNSView(_ view: PictureScroll, context: Context) { view.show(self) }

    /// One of a page scrolled through, or a long chat: whole, it would be a thin line. A low one can be read whole.
    static func isTall(_ size: CGSize) -> Bool { size.height > size.width * 2.2 && size.height > 900 }

    final class PictureScroll: NSScrollView {
        private let picture = PictureView()
        private var shown: FramePicture?
        private var laidFor = CGSize.zero

        init() {
            super.init(frame: .zero)
            contentView = CenteringClip()
            contentView.drawsBackground = false
            drawsBackground = false
            hasVerticalScroller = false
            hasHorizontalScroller = false
            horizontalScrollElasticity = .none
            documentView = picture
            // Fingers and wheels are taken by the shelf, over all of the frame: `ShelfController.zooms`.
            allowsMagnification = false
            wantsLayer = true
            layer?.cornerRadius = 10
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = true
        }
        required init?(coder: NSCoder) { fatalError() }

        private var points: CGSize {
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            return CGSize(width: max((shown?.pixels.width ?? 1) / scale, 1), height: max((shown?.pixels.height ?? 1) / scale, 1))
        }

        func show(_ new: FramePicture) {
            let old = shown
            shown = new
            if old?.image !== new.image { picture.set(new.image) }
            picture.clicked = { [weak self] in self?.click($0) }
            picture.moves = new.moves
            new.zoom.picture = self
            if old == nil || old?.path != new.path || old?.fit != new.fit || old?.pixels != new.pixels || old?.moves != new.moves { laidFor = .zero; needsLayout = true }
            if old?.pointed != new.pointed || laidFor == .zero { point(new.pointed) }
        }

        override func layout() {
            super.layout()
            guard let shown, bounds.width > 1, bounds.height > 1, laidFor != bounds.size else { return }
            stopMoving()
            laidFor = bounds.size
            hold = nil
            let size = points, zoom = shown.zoom
            zoom.begin(shown.moves ? shown.place : "")
            placing = true
            picture.frame = CGRect(origin: .zero, size: size)
            // A small one grows with the frame too, though not to a blur.
            let whole = min(bounds.width / size.width, bounds.height / size.height, shown.moves ? 3 : 1.5), wide = min(bounds.width / size.width, shown.moves ? 2 : 1.5)
            fitting = shown.fit == .whole ? whole : wide
            minMagnification = min(whole, fitting, 1)
            maxMagnification = max(6, fitting * 3)
            let factor = min(max(zoom.scale ?? fitting, minMagnification), maxMagnification)
            magnification = factor
            let room = CGSize(width: bounds.width / factor, height: bounds.height / factor)
            // Where it was looked at; else its start for one that is read, its middle for a whole one.
            var start = CGPoint(x: (size.width - room.width) / 2, y: size.height < room.height ? (size.height - room.height) / 2 : 0)
            if zoom.scale != nil { start = CGPoint(x: zoom.middle.x * size.width - room.width / 2, y: zoom.middle.y * size.height - room.height / 2) }
            contentView.scroll(to: contentView.constrainBoundsRect(CGRect(origin: start, size: room)).origin)
            reflectScrolledClipView(contentView)
            placing = false
            zoomed()
            point(shown.pointed)
        }

        // MARK: Looking closer

        /// As large as it is when nobody has zoomed.
        private var fitting: CGFloat = 1
        private var placing = false
        /// How far the picture in the small frame has been pinched open.
        private var opened: CGFloat = 0

        private var fits: Bool { abs(magnification / fitting - 1) < 0.015 }
        private func isInside(_ point: CGPoint) -> CGPoint { CGPoint(x: min(max(point.x, 0), picture.frame.width), y: min(max(point.y, 0), picture.frame.height)) }

        /// What follows from the size it's at.
        private func zoomed() {
            let size = picture.frame.size, seen = contentView.bounds.size
            verticalScrollElasticity = size.height > seen.height + 1 ? .allowed : .none
            horizontalScrollElasticity = size.width > seen.width + 1 ? .allowed : .none
            picture.corner = 10 / magnification
            picture.thin(1.5 / magnification)
            remember()
            if let shown, shown.moves { shown.zoom.tell(fits: fits, percent: Int((magnification * 100).rounded()), path: shown.path) }
        }

        private func remember() {
            guard !placing, let shown, shown.moves, picture.frame.width > 0 else { return }
            let seen = contentView.bounds
            shown.zoom.scale = fits ? nil : magnification
            shown.zoom.middle = CGPoint(x: seen.midX / picture.frame.width, y: seen.midY / picture.frame.height)
        }

        override func reflectScrolledClipView(_ clip: NSClipView) {
            super.reflectScrolledClipView(clip)
            // Dragged or scrolled: something else is under the fingers now.
            if !placing { hold = nil }
            remember()
        }

        /// `held`, a point of the picture, comes to be at `spot` of this view, or as near as the picture's edges let it.
        private func set(_ factor: CGFloat, held: CGPoint, at spot: CGPoint) {
            placing = true
            magnification = min(max(factor, minMagnification), maxMagnification)
            let room = CGSize(width: bounds.width / magnification, height: bounds.height / magnification)
            let start = CGPoint(x: held.x - spot.x / magnification, y: held.y - spot.y / magnification)
            contentView.scroll(to: contentView.constrainBoundsRect(CGRect(origin: start, size: room)).origin)
            reflectScrolledClipView(contentView)
            placing = false
            zoomed()
        }

        /// From the window to this view, measured from its top left as the picture is.
        private func place(_ spot: CGPoint) -> CGPoint {
            let here = convert(spot, from: nil)
            return CGPoint(x: here.x - bounds.minX, y: isFlipped ? here.y - bounds.minY : bounds.maxY - here.y)
        }
        /// What fingers took hold of. While a picture is lower than its place it stays in the middle, away from them; it comes back under them
        /// once there's enough of it.
        private var hold: (picture: CGPoint, spot: CGPoint, last: CFTimeInterval)?

        private func stopMoving() {
            beat?.invalidate()
            beat = nil
            goal = nil
        }

        /// Where it's on its way to, a little nearer with every frame the screen draws: however roughly a wheel turns, it glides.
        private var goal: (factor: CGFloat, held: CGPoint, spot: CGPoint)?
        private var beat: CADisplayLink?, lastBeat: CFTimeInterval = 0

        private func glide(to factor: CGFloat, held: CGPoint, at spot: CGPoint) {
            let factor = min(max(factor, minMagnification), maxMagnification)
            guard abs(factor / magnification - 1) > 0.001 else { return stopMoving() }
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let screen = window?.screen ?? NSScreen.main else { return set(factor, held: held, at: spot) }
            goal = (factor, held, spot)
            guard beat == nil else { return }
            lastBeat = CACurrentMediaTime()
            let beat = screen.displayLink(target: self, selector: #selector(nearer))
            beat.add(to: .main, forMode: .common)
            self.beat = beat
        }

        @objc private func nearer() {
            guard let goal, window != nil else { return stopMoving() }
            let now = CACurrentMediaTime(), left = goal.factor / magnification
            let part = 1 - exp(-min(now - lastBeat, 0.05) / 0.05)
            lastBeat = now
            if abs(left - 1) < 0.004 {
                set(goal.factor, held: goal.held, at: goal.spot)
                stopMoving()
            } else { set(magnification * pow(left, part), held: goal.held, at: goal.spot) }
        }

        private func go(to factor: CGFloat, around spot: CGPoint? = nil) {
            stopMoving()
            hold = nil
            let spot = spot.map(place) ?? CGPoint(x: bounds.width / 2, y: bounds.height / 2)
            glide(to: factor, held: isInside(CGPoint(x: contentView.bounds.minX + spot.x / magnification, y: contentView.bounds.minY + spot.y / magnification)), at: spot)
        }

        func toFit() { go(to: fitting) }
        func toActual() { go(to: 1) }
        /// Pressed again while still on the way, it goes on from where that was to end.
        func step(closer: Bool) { go(to: (goal?.factor ?? magnification) * (closer ? 1.4 : 1 / 1.4)) }

        /// In the small frame a press makes it large. There, one looks closer at the place pressed, and another one goes back.
        private func click(_ event: NSEvent) {
            guard let shown else { return }
            guard shown.moves else { return shown.clicked() }
            guard event.clickCount == 1 else { return }
            closer(at: event.locationInWindow)
        }

        private func closer(at spot: CGPoint) {
            if fits { go(to: fitting < 0.72 ? 1 : fitting * 2, around: spot) } else { toFit() }
        }

        /// Two fingers on the trackpad: pinching, or a tap with both. `spot` is in the window.
        func pinch(_ event: NSEvent, at spot: CGPoint) {
            if event.type == .smartMagnify { return tapped(at: spot) }
            pinch(by: event.magnification, begins: event.phase.contains(.began), at: spot)
        }

        func tapped(at spot: CGPoint) {
            guard let shown else { return }
            if shown.moves { closer(at: spot) } else { shown.clicked() }
        }

        func pinch(by much: CGFloat, begins: Bool, at spot: CGPoint) {
            guard opens(by: much, begins: begins) else { return }
            stopMoving()
            let held = take(spot)
            set(magnification * (1 + much), held: held, at: place(spot))
        }

        /// ⌘ and a wheel, or two fingers moved along. A slowly turned wheel tells of a tenth of a line or less, which nobody would see: each notch
        /// does something. Mice with many fine steps, and apps that smooth a wheel, send as many events as they like.
        func wheel(by delta: CGFloat, precise: Bool, at spot: CGPoint) {
            guard delta != 0 else { return }
            let now = CACurrentMediaTime(), rests = now - lastWheel > 0.06
            lastWheel = now
            let much = precise ? delta * 0.01 : (rests ? max(abs(delta), 1) : abs(delta)) * (delta < 0 ? -0.13 : 0.13)
            let turn = min(max(much, -0.4), 0.4)
            guard opens(by: turn, begins: rests) else { return }
            let from = goal?.factor ?? magnification
            glide(to: from * exp(turn), held: take(spot), at: place(spot))
        }
        private var lastWheel: CFTimeInterval = 0

        /// Zoomed in the small frame, that is made large, and the same fingers go on there. True when it's large.
        private func opens(by much: CGFloat, begins: Bool) -> Bool {
            guard let shown else { return false }
            if shown.moves { return true }
            opened = begins ? much : opened + much
            if opened > 0.05 { opened = 0; shown.clicked() }
            return false
        }

        /// The point of the picture under the fingers, the same one for as long as they stay there.
        private func take(_ spot: CGPoint) -> CGPoint {
            let now = CACurrentMediaTime()
            var new = hold ?? (.zero, .zero, 0)
            if now - new.last > 0.4 || hypot(new.spot.x - spot.x, new.spot.y - spot.y) > 3 { new = (isInside(picture.convert(spot, from: nil)), spot, now) }
            new.last = now
            hold = new
            return new.picture
        }

        private func point(_ place: CGRect?) {
            let size = points, pixels = shown?.pixels ?? .zero
            guard let place, pixels.width > 0 else { return picture.point(nil, width: 0) }
            let factor = size.width / pixels.width, spot = place.applying(.init(scaleX: factor, y: factor)).insetBy(dx: -4, dy: -3)
            picture.point(spot, width: 1.5 / magnification)
            if !contentView.bounds.contains(spot) {
                NSAnimationContext.runAnimationGroup { $0.duration = 0.18; picture.animator().scrollToVisible(spot.insetBy(dx: 0, dy: -30)) }
            }
        }

        /// What it can't scroll itself goes on to whatever it's in.
        override func scrollWheel(with event: NSEvent) {
            // With ⌘ it doesn't come here: `ShelfController.zooms`.
            stopMoving()
            hold = nil
            let room = contentView.documentVisibleRect.size, size = picture.frame.size
            if size.height <= room.height + 1, size.width <= room.width + 1 { nextResponder?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
        }
    }

    /// Keeps what is smaller than its place in the middle of it.
    private final class CenteringClip: NSClipView {
        override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
            var rect = super.constrainBoundsRect(proposed)
            guard let document = documentView?.frame else { return rect }
            if rect.width > document.width { rect.origin.x = (document.width - rect.width) / 2 }
            if rect.height > document.height { rect.origin.y = (document.height - rect.height) / 2 }
            return rect
        }
    }

    private final class PictureView: NSView {
        var clicked: (NSEvent) -> Void = { _ in }
        var moves = false { didSet { if moves != oldValue { window?.invalidateCursorRects(for: self) } } }
        var corner: CGFloat = 0 { didSet { CATransaction.begin(); CATransaction.setDisableActions(true); image.cornerRadius = corner; CATransaction.commit() } }
        private let image = CALayer(), spot = CAShapeLayer()
        private var start: (mouse: NSPoint, origin: NSPoint)?, moved = false
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            image.minificationFilter = .trilinear
            image.contentsGravity = .resize
            image.masksToBounds = true
            image.cornerCurve = .continuous
            spot.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.2).cgColor
            spot.strokeColor = NSColor.controlAccentColor.cgColor
            layer?.addSublayer(image)
            layer?.addSublayer(spot)
        }
        required init?(coder: NSCoder) { fatalError() }

        func set(_ new: CGImage) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            image.contents = new
            CATransaction.commit()
        }

        /// As thin on screen at every size.
        func thin(_ width: CGFloat) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            spot.lineWidth = width
            CATransaction.commit()
        }

        func point(_ rect: CGRect?, width: CGFloat) {
            spot.opacity = rect == nil ? 0 : 1
            guard let rect else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            spot.lineWidth = width
            spot.path = CGPath(roundedRect: rect, cornerWidth: min(4, rect.height / 2), cornerHeight: min(4, rect.height / 2), transform: nil)
            CATransaction.commit()
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            image.frame = bounds
            spot.frame = bounds
            CATransaction.commit()
        }

        override func mouseDown(with event: NSEvent) {
            start = (event.locationInWindow, enclosingScrollView?.contentView.bounds.origin ?? .zero)
            moved = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start, let scroll = enclosingScrollView else { return }
            let x = event.locationInWindow.x - start.mouse.x, y = event.locationInWindow.y - start.mouse.y
            if abs(x) + abs(y) > 4 { moved = true }
            guard moves, moved else { return }
            let to = NSRect(origin: NSPoint(x: start.origin.x - x / scroll.magnification, y: start.origin.y + y / scroll.magnification), size: scroll.contentView.bounds.size)
            scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(to).origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        override func mouseUp(with event: NSEvent) {
            if start != nil, !moved { clicked(event) }
            start = nil
        }
    }
}

/// Decodes pictures away from the main thread; what was asked for last is what's shown.
final class PictureLoader: ObservableObject {
    @Published private(set) var image: CGImage?
    private var wanted = ""
    private var work: DispatchWorkItem?

    /// How many pixels its longer side needs to look sharp in the frame.
    static func most(_ size: CGSize, enlarged: Bool, actual: Bool) -> Int {
        let longer = max(size.width, size.height)
        // Past this a picture doesn't fit what the graphics card takes in one piece.
        let limit: CGFloat = 12_000
        if actual { return Int(min(longer, limit)) }
        guard FramePicture.isTall(size) else { return Int(min(longer, enlarged ? 1500 : 900)) }
        return Int(min(longer, limit, (enlarged ? 1200 : 850) * size.height / size.width))
    }

    func load(_ path: String, most: Int) {
        let key = "\(path)|\(most)"
        guard key != wanted else { return }
        // Of another file, the last one goes; of the same, it stays until the sharper one is there.
        if !wanted.hasPrefix(path + "|") { image = nil }
        wanted = key
        // Passed by on the way to another one, it isn't begun.
        work?.cancel()
        let work = DispatchWorkItem { [weak self] in
            let made = FileThumbnails.image(at: path, maxPixels: most)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            DispatchQueue.main.async { if let self, self.wanted == key { self.image = made } }
        }
        self.work = work
        DispatchQueue.global(qos: .userInitiated).async(execute: work)
    }
}

/// The picture of a file, sharp enough for its place.
struct LoadedPicture: View {
    let path: String
    let enlarged: Bool
    @ObservedObject var zoom: FrameZoom
    var beside = false
    var pointed: CGRect?
    /// Shown in place of the file's own: its translation.
    var other: CGImage?
    var clicked: () -> Void = {}
    @StateObject private var loader = PictureLoader()

    private var size: CGSize { FileThumbnails.pixelSize(of: path) ?? CGSize(width: 1, height: 1) }
    private var most: Int { PictureLoader.most(size, enlarged: enlarged, actual: enlarged && zoom.sharp == path) }

    var body: some View {
        ZStack {
            // Its thumbnail is there from the card, until the sharp one is.
            let image = other ?? loader.image ?? FileThumbnails.shared.thumbnail(for: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            if let image {
                FramePicture(image: image, path: path, pixels: size, fit: FramePicture.isTall(size) ? .width : .whole, moves: enlarged, pointed: pointed, zoom: zoom, beside: beside, clicked: clicked)
            } else { Color.clear }
        }
        .onAppear { loader.load(path, most: most) }
        .onChange(of: "\(path)|\(most)") { loader.load(path, most: most) }
        // Looked at for a moment, all its pixels are made ready, so that zooming doesn't wait for them.
        .task(id: "\(path)|\(enlarged)") {
            guard enlarged, size.width * size.height < 24_000_000 else { return }
            try? await Task.sleep(for: .seconds(0.35))
            if !Task.isCancelled { zoom.sharpen(path) }
        }
    }
}

/// The files of a clip that holds several, as a row of thumbnails; the one looked at is ringed. ⌥← and ⌥→ move along it.
struct FileStrip: View {
    let paths: [String]
    let selected: Int
    let side: CGFloat
    let pick: (Int) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: side > 40 ? 10 : 7) {
                    ForEach(Array(paths.enumerated()), id: \.offset) { n, path in StripTile(path: path, on: n == selected, side: side) { pick(n) }.id(n) }
                }
                .padding(3)
            }
            .scrollIndicators(.never)
            .onChange(of: selected) { _, n in withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(n) } }
        }
        .frame(height: side + 6)
    }
}

private struct StripTile: View {
    let path: String
    let on: Bool
    let side: CGFloat
    let action: () -> Void
    @StateObject private var hovering = ViewState(false)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: side / 4.6, style: .continuous)
        Button(action: action) {
            Watching(FileThumbnails.shared.slot(for: path)) { slot in
                ZStack {
                    Color(nsColor: .windowBackgroundColor)
                    if let image = slot.image { Image(nsImage: image).resizable().scaledToFill() } else {
                        Image(nsImage: FileThumbnails.icon(for: path)).resizable().scaledToFit().padding(side / 6)
                    }
                }
            }
            .frame(width: side, height: side).clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            .overlay(shape.inset(by: -1.5).strokeBorder(Color.accentColor, lineWidth: on ? 2 : 0))
            .opacity(on || hovering.value ? 1 : 0.72)
            .contentShape(shape)
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering.value = inside } }
        .onAppear { FileThumbnails.shared.load(path) }
        .help((path as NSString).lastPathComponent)
    }
}

private extension NSAttributedString.Key {
    /// Colours taken off for reading in the frame, kept to put back when an edit is saved.
    static let originalBackground = NSAttributedString.Key("PasteClip.originalBackground")
    static let originalForeground = NSAttributedString.Key("PasteClip.originalForeground")
}
