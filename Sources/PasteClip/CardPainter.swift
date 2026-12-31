import AppKit
import Combine
import PasteClipCore
import SwiftUI
import UniformTypeIdentifiers

/// All that is drawn on a card, gathered on the main thread; painting it needs nothing else and is done away from it.
struct CardLook: @unchecked Sendable {
    enum Content {
        case words(String, found: [NSRange], isCode: Bool)
        case link(title: String, hasTitle: Bool, host: String, icon: CGImage?)
        case picture(CGImage?, own: CGSize)
        case files([CGImage?], title: String, names: String)
        case colour(String)
    }

    struct Palette: @unchecked Sendable { let card: NSColor, words: NSColor, quiet: NSColor, edge: NSColor, shadow: NSColor, faint: NSColor }

    var size = CGSize.zero, scale: CGFloat = 2, dark = false
    var icon: CGImage?, title = "", time = ""
    /// Small symbols after the name (on the paste stack) and before the time (something was made of it).
    var stack: CGImage?, mark: CGImage?, lock: CGImage?
    var fill: NSColor?, wash: NSColor?, board: NSColor?
    var content = Content.words("", found: [], isCode: false)
    let palette: Palette
    /// The screen's own colours: otherwise each picture is converted to them on the main thread, as it comes in sight.
    var space: CGColorSpace?

    /// Room around the card for its shadow to fade out in.
    static let room: CGFloat = 12
    private static let corner = ClipCard.cornerRadius, labelHeight: CGFloat = 28, inset: CGFloat = 10

    // MARK: - Painting

    /// The card with its shadow, larger than itself by `room` on each side.
    func painted() -> CGImage? {
        let whole = CGSize(width: size.width + 2 * Self.room, height: size.height + 2 * Self.room)
        return CardArt.image(whole, scale: scale, space: space) { context in
            let card = CGRect(origin: CGPoint(x: Self.room, y: Self.room), size: size)
            let shape = RoundedRectangle(cornerRadius: Self.corner, style: .continuous).path(in: card).cgPath
            context.saveGState()
            // In pixels, and downward: a shadow doesn't follow the flipped page.
            context.setShadow(offset: CGSize(width: 0, height: -3 * scale), blur: 8 * scale, color: palette.shadow.cgColor)
            context.addPath(shape); context.setFillColor((fill ?? palette.card).cgColor); context.fillPath()
            context.restoreGState()
            context.saveGState()
            context.addPath(shape); context.clip()
            if let wash, let gradient = CGGradient(colorsSpace: nil, colors: [wash.cgColor, wash.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 0.6]) {
                context.drawLinearGradient(gradient, start: card.origin, end: CGPoint(x: card.minX, y: card.maxY), options: [])
            }
            label(in: CGRect(x: card.minX + Self.inset, y: card.minY, width: card.width - 2 * Self.inset, height: Self.labelHeight), context)
            let below = CGRect(x: card.minX, y: card.minY + Self.labelHeight, width: card.width, height: card.height - Self.labelHeight)
            inside(below, context)
            context.restoreGState()
            // Of a pinboard's clip its colour, to tell it apart at a glance.
            let line = board == nil ? 0.5 : 1.25
            context.addPath(RoundedRectangle(cornerRadius: Self.corner - line / 2, style: .continuous).path(in: card.insetBy(dx: line / 2, dy: line / 2)).cgPath)
            context.setStrokeColor((board?.withAlphaComponent(0.8) ?? palette.edge).cgColor); context.setLineWidth(line); context.strokePath()
        }
    }

    private var isLight: Bool { fill.map { 0.299 * $0.redComponent + 0.587 * $0.greenComponent + 0.114 * $0.blueComponent > 0.6 } ?? true }
    private var words: NSColor { fill == nil ? palette.words : isLight ? .black.withAlphaComponent(0.85) : .white }
    private var smallPrint: NSColor { fill == nil ? palette.quiet : words.withAlphaComponent(0.8) }

    private func label(in row: CGRect, _ context: CGContext) {
        CardArt.draw(icon, in: CGRect(x: row.minX, y: row.midY - 8, width: 16, height: 16), context)
        let when = NSAttributedString(string: time, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), .foregroundColor: smallPrint]), whenSize = when.size()
        var right = row.maxX - whenSize.width
        when.draw(at: CGPoint(x: right, y: row.midY - whenSize.height / 2))
        right -= 6
        if let mark {
            let width = CGFloat(mark.width) / scale, height = CGFloat(mark.height) / scale
            CardArt.draw(mark, in: CGRect(x: right - width, y: row.midY - height / 2, width: width, height: height), context)
            right -= width + 4
        }
        let left = row.minX + 22, name = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: words, .paragraphStyle: Self.oneLine])
        let nameSize = name.size(), room = right - left - (stack == nil ? 0 : 14) - (lock == nil ? 0 : 13), width = min(ceil(nameSize.width), room)
        guard width > 0 else { return }
        name.draw(with: CGRect(x: left, y: row.midY - nameSize.height / 2, width: width, height: nameSize.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        var next = left + width + 4
        for symbol in [lock, stack].compactMap({ $0 }) {
            let size = CGSize(width: CGFloat(symbol.width) / scale, height: CGFloat(symbol.height) / scale)
            CardArt.draw(symbol, in: CGRect(x: next, y: row.midY - size.height / 2, width: size.width, height: size.height), context)
            next += size.width + 4
        }
    }

    private static let oneLine: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    /// Up to so many lines, the last one cut short with an ellipsis. Returns how high they are.
    @discardableResult
    private func lines(_ text: NSMutableAttributedString, font: NSFont, spacing: CGFloat, most: Int, in place: CGRect) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = spacing
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        let line = ceil(font.ascender - font.descender + font.leading), limit = min(CGFloat(most) * (line + spacing) + 6, place.height)
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        let height = min(ceil(text.boundingRect(with: CGSize(width: place.width, height: limit), options: options).height), limit)
        text.draw(with: CGRect(x: place.minX, y: place.minY, width: place.width, height: limit), options: options)
        return height
    }

    private func inside(_ place: CGRect, _ context: CGContext) {
        let room = CGRect(x: place.minX + Self.inset, y: place.minY, width: place.width - 2 * Self.inset, height: place.height - 8)
        switch content {
        case .words(let text, let found, let isCode):
            let font = isCode ? NSFont.monospacedSystemFont(ofSize: 10, weight: .regular) : .systemFont(ofSize: 11)
            let all = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: words])
            for range in found where NSMaxRange(range) <= all.length { all.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(dark ? 0.38 : 0.5), range: range) }
            lines(all, font: font, spacing: 1, most: 7, in: room)
        case .link(let title, let hasTitle, let host, let icon):
            let font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
            let height = lines(NSMutableAttributedString(string: title, attributes: [.font: font, .foregroundColor: words]), font: font, spacing: 1, most: hasTitle ? 3 : 4, in: CGRect(x: room.minX, y: room.minY, width: room.width, height: room.height - 20))
            let row = room.minY + height + 3
            CardArt.draw(icon, in: CGRect(x: room.minX, y: row + 1, width: 13, height: 13), context)
            NSAttributedString(string: host, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: palette.quiet, .paragraphStyle: Self.oneLine]).draw(with: CGRect(x: room.minX + 18, y: row, width: room.width - 18, height: 15), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        case .picture(let image, let own): picture(image, own: own, in: place, context)
        case .files(let images, let title, let names): files(images, title: title, names: names, in: room, context)
        case .colour(let hex):
            let font = NSFont.systemFont(ofSize: 17, weight: .semibold), text = NSAttributedString(string: hex, attributes: [.font: font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 17) } ?? font, .foregroundColor: words])
            text.draw(at: CGPoint(x: room.minX, y: room.maxY - text.size().height))
        }
    }

    /// Up to the card's edges, a little cut where it's nearly of the card's shape. An upright one stands there whole, as it was taken:
    /// filling the card with its top, nobody knew it again. Of one far longer or wider its start, with its size and which way it goes on.
    private func picture(_ image: CGImage?, own: CGSize, in place: CGRect, _ context: CGContext) {
        context.setFillColor(palette.words.withAlphaComponent(0.04).cgColor); context.fill(place)
        if let image, own.width > 0, own.height > 0 {
            let ratio = own.width / own.height
            var size: CGSize, atTop = false, stands = false, way: String?
            if own.width <= place.width, own.height <= place.height { size = own } else if ratio > 2.3 {
                let height = max(place.width / ratio, place.height * 0.6)
                size = CGSize(width: height * ratio, height: height)
                if size.width > place.width + 2 { way = "→" }
            } else if ratio < 1.3 {
                stands = true
                // Thinner than this it would be a line.
                let height = place.height - 14, width = max(height * ratio, 28)
                size = CGSize(width: width, height: width / ratio)
                if size.height > height + 2 { (atTop, way) = (true, "↓") }
            } else { size = CGSize(width: max(place.width, place.height * ratio), height: max(place.width / ratio, place.height)) }
            let spot = CGRect(x: way == "→" ? place.minX : place.midX - size.width / 2, y: atTop ? place.minY + 7 : place.midY - size.height / 2, width: size.width, height: size.height)
            let seen = stands ? CGRect(x: spot.minX, y: place.minY + 7, width: spot.width, height: place.height - 14).intersection(spot) : place
            let shape = CGPath(roundedRect: seen, cornerWidth: stands ? 4 : 0, cornerHeight: stands ? 4 : 0, transform: nil)
            context.saveGState(); context.addPath(shape); context.clip()
            CardArt.draw(image, in: spot, context)
            context.restoreGState()
            if stands { context.addPath(shape); context.setStrokeColor(palette.words.withAlphaComponent(0.16).cgColor); context.setLineWidth(0.5); context.strokePath() }
            if let way {
                let text = NSAttributedString(string: "\(Int(own.width)) × \(Int(own.height)) \(way)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold), .foregroundColor: NSColor.white]), size = text.size()
                let pill = CGRect(x: place.minX + 7, y: place.maxY - 24, width: size.width + 14, height: 17)
                context.addPath(CGPath(roundedRect: pill, cornerWidth: 8.5, cornerHeight: 8.5, transform: nil)); context.setFillColor(NSColor.black.withAlphaComponent(0.58).cgColor); context.fillPath()
                text.draw(at: CGPoint(x: pill.minX + 7, y: pill.midY - size.height / 2))
            }
        }
        context.setFillColor(palette.words.withAlphaComponent(0.08).cgColor); context.fill(CGRect(x: place.minX, y: place.minY, width: place.width, height: 0.5))
    }

    /// Several, as a small pile fanned out, so that they are never taken for one.
    private func files(_ images: [CGImage?], title: String, names: String, in room: CGRect, _ context: CGContext) {
        var left = room.minX
        if images.count == 1 {
            CardArt.draw(fitting: images[0], in: CGRect(x: left, y: room.midY - 23, width: 40, height: 46), context)
            left += 52
        } else {
            for n in images.indices.reversed() {
                let two = images.count == 2, center = CGPoint(x: left + 37 + CGFloat(n) * 13 - (two ? 6.5 : 13), y: room.midY + (n == 1 && !two ? -1 : 1)), tile = CGRect(x: -19, y: -22, width: 38, height: 44)
                let shape = CGPath(roundedRect: tile, cornerWidth: 7, cornerHeight: 7, transform: nil)
                context.saveGState()
                context.translateBy(x: center.x, y: center.y); context.rotate(by: (CGFloat(n) * 8 - (two ? 4 : 8)) * .pi / 180)
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: -scale), blur: 3 * scale, color: NSColor.black.withAlphaComponent(0.16).cgColor)
                context.addPath(shape); context.setFillColor(palette.faint.cgColor); context.fillPath()
                context.restoreGState()
                context.saveGState(); context.addPath(shape); context.clip()
                CardArt.draw(filling: images[n], in: tile, context)
                context.restoreGState()
                context.addPath(shape); context.setStrokeColor(palette.words.withAlphaComponent(0.16).cgColor); context.setLineWidth(0.5); context.strokePath()
                context.restoreGState()
            }
            left += 86
        }
        let width = room.maxX - left, big = NSFont.systemFont(ofSize: images.count == 1 ? 12 : 13, weight: images.count == 1 ? .medium : .semibold)
        let name = NSMutableAttributedString(string: title, attributes: [.font: big, .foregroundColor: words]), small = NSMutableAttributedString(string: names, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: palette.quiet])
        let line = ceil(big.ascender - big.descender), one = min(ceil(name.boundingRect(with: CGSize(width: width, height: 200), options: .usesLineFragmentOrigin).height), line * 3), two = names.isEmpty ? 0 : min(ceil(small.boundingRect(with: CGSize(width: width, height: 200), options: .usesLineFragmentOrigin).height), 28)
        let top = room.midY - (one + two + 2) / 2
        lines(name, font: big, spacing: 0, most: 3, in: CGRect(x: left, y: top, width: width, height: 60))
        if two > 0 { lines(small, font: .systemFont(ofSize: 11), spacing: 0, most: 2, in: CGRect(x: left, y: top + one + 2, width: width, height: 32)) }
    }

    // MARK: - Gathering

    /// Main thread. What isn't there yet (a thumbnail, a page's title) is left out; the card is painted again once it is.
    static func of(_ item: ClipItem, store: ClipStore, board: Pinboard?, inStack: Bool, previews: Bool, isMarked: Bool, searched: String, size: CGSize, scale: CGFloat, dark: Bool) -> CardLook {
        var look = CardLook(palette: CardArt.palette(dark: dark))
        (look.size, look.scale, look.dark) = (size, scale, dark)
        look.icon = CardArt.icon(of: item, scale: scale)
        look.title = item.title ?? item.secret ?? item.sourceName ?? item.kind.label
        look.time = item.timeLeft.map { "\($0) left" } ?? item.date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
        if item.secret != nil { look.lock = CardArt.symbol("lock.fill", 8.5, .regular, look.palette.quiet, dark: dark, scale: scale) }
        if inStack { look.stack = CardArt.symbol("square.stack.3d.up.fill", 8.5, .regular, look.palette.quiet, dark: dark, scale: scale) }
        if isMarked { look.mark = CardArt.symbol(AIColors.symbol, 10, .semibold, NSColor(AIColors.accent), dark: dark, scale: scale) }
        if let board { look.board = NSColor(board.color).usingColorSpace(.sRGB) }
        if item.kind == .color, let c = RGBA(hex: item.text ?? "") { look.fill = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a) } else if let tint = board?.color ?? AppTint.wash(for: item) {
            look.wash = NSColor(tint).usingColorSpace(.sRGB)?.withAlphaComponent(dark ? 0.17 : 0.12)
        }
        switch item.kind {
        case .text, .link where item.secret != nil: // a link with a password in it is shown as text
            let (words, found) = CardWords.of(item.shownText ?? "", searched: searched)
            look.content = .words(words, found: found.map { NSRange($0, in: words) }, isCode: item.secret != nil || FrameText.looksLikeCode(item.text ?? ""))
        case .color: look.content = .colour((item.text ?? "").uppercased())
        case .link:
            let link = item.text ?? "", preview = previews ? LinkPreviews.shared.preview(for: link) : nil
            look.content = .link(title: preview?.title ?? link, hasTitle: preview?.title != nil, host: URL(string: link)?.host?.replacingOccurrences(of: "www.", with: "") ?? "",
                                 icon: preview?.icon.flatMap { $0.cgImage(forProposedRect: nil, context: nil, hints: nil) } ?? CardArt.symbol("globe", 11, .regular, look.palette.quiet, dark: dark, scale: scale))
        case .image, .file:
            if let path = picturePath(of: item, store: store) {
                look.content = .picture(FileThumbnails.shared.thumbnail(for: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil), own: FileThumbnails.pixelSize(of: path) ?? .zero)
            } else {
                let paths = item.filePaths ?? [], several = paths.count > 1
                look.content = .files(paths.prefix(3).map { FileThumbnails.shared.thumbnail(for: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) ?? CardArt.fileIcon($0) },
                                      title: several ? "\(paths.count) \(paths.allSatisfy { UTType(filenameExtension: ($0 as NSString).pathExtension)?.conforms(to: .image) == true } ? "pictures" : "files")" : paths.first.map { ($0 as NSString).lastPathComponent } ?? "",
                                      names: several ? paths.prefix(4).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") : "")
            }
        }
        return look
    }

    private static func picturePath(of item: ClipItem, store: ClipStore) -> String? {
        if item.kind == .image { return store.imageURL(for: item)?.path }
        guard let paths = item.filePaths, paths.count == 1, FileThumbnails.pixelSize(of: paths[0]) != nil else { return nil }
        return paths[0]
    }

    /// What a card waits for: asked for here, told by the publishers.
    static func awaited(_ item: ClipItem, store: ClipStore, previews: Bool) -> [ObservableObjectPublisher] {
        switch item.kind {
        case .link where item.secret == nil:
            guard previews, let link = item.text else { return [] }
            LinkPreviews.shared.load(link)
            return LinkPreviews.shared.preview(for: link) == nil ? [LinkPreviews.shared.slot(for: link).objectWillChange] : []
        case .image, .file:
            let paths = item.kind == .image ? [store.imageURL(for: item)?.path].compactMap { $0 } : Array((item.filePaths ?? []).prefix(3))
            return paths.filter { FileThumbnails.shared.thumbnail(for: $0) == nil }.map {
                FileThumbnails.shared.load($0)
                return FileThumbnails.shared.slot(for: $0).objectWillChange
            }
        default: return []
        }
    }
}

/// Small pictures the cards share, each made once, and drawing them on a flipped page.
enum CardArt {
    static func image(_ size: CGSize, scale: CGFloat, space: CGColorSpace? = nil, _ draw: (CGContext) -> Void) -> CGImage? {
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: scale, y: -scale)
        context.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        draw(context)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    static func draw(_ image: CGImage?, in place: CGRect, _ context: CGContext) {
        guard let image else { return }
        context.saveGState()
        context.translateBy(x: place.minX, y: place.maxY); context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: place.size))
        context.restoreGState()
    }
    static func draw(fitting image: CGImage?, in place: CGRect, _ context: CGContext) { scaled(image, in: place, context, min) }
    static func draw(filling image: CGImage?, in place: CGRect, _ context: CGContext) { scaled(image, in: place, context, max) }
    private static func scaled(_ image: CGImage?, in place: CGRect, _ context: CGContext, _ choose: (CGFloat, CGFloat) -> CGFloat) {
        guard let image else { return }
        let factor = choose(place.width / CGFloat(image.width), place.height / CGFloat(image.height)), size = CGSize(width: CGFloat(image.width) * factor, height: CGFloat(image.height) * factor)
        draw(image, in: CGRect(x: place.midX - size.width / 2, y: place.midY - size.height / 2, width: size.width, height: size.height), context)
    }

    // Main thread from here on.
    private static var kept: [String: CGImage] = [:]
    private static func once(_ key: String, _ make: () -> CGImage?) -> CGImage? {
        if let known = kept[key] { return known }
        let made = make()
        kept[key] = made
        return made
    }

    static func symbol(_ name: String, _ points: CGFloat, _ weight: NSFont.Weight, _ color: NSColor, dark: Bool, scale: CGFloat) -> CGImage? {
        once("symbol|\(name)|\(points)|\(dark)|\(scale)") {
            resolved(dark) {
                guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: points, weight: weight).applying(.init(paletteColors: [color.usingColorSpace(.sRGB) ?? color]))) else { return nil }
                return Self.image(image.size, scale: scale) { _ in image.draw(in: CGRect(origin: .zero, size: image.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
            }
        }
    }

    /// The icon of the app a clip came from, or what kind it is.
    static func icon(of item: ClipItem, scale: CGFloat) -> CGImage? {
        let several = (item.filePaths?.count ?? 0) > 1, side = CGSize(width: 16, height: 16), app = AppTint.icon(for: item)
        return once("icon|\(app == nil ? "\(item.kind.rawValue)|\(several)|\(item.isImage)|\(item.sourceBundleID ?? "")" : item.sourceBundleID ?? "")|\(scale)") {
            image(side, scale: scale) { context in
                let all = CGRect(origin: .zero, size: side)
                if let app { return app.draw(in: all, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue]) }
                context.setFillColor(NSColor(AppTint.color(for: item)).cgColor); context.fillEllipse(in: all.insetBy(dx: 0.5, dy: 0.5))
                let name = several ? "doc.on.doc" : item.isImage ? ClipKind.image.symbol : item.kind.symbol
                if let mark = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 7.7, weight: .semibold).applying(.init(paletteColors: [.white]))) {
                    mark.draw(in: CGRect(x: 8 - mark.size.width / 2, y: 8 - mark.size.height / 2, width: mark.size.width, height: mark.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
            }
        }
    }

    static func fileIcon(_ path: String) -> CGImage? {
        var place = CGRect(x: 0, y: 0, width: 96, height: 96)
        return FileThumbnails.icon(for: path).cgImage(forProposedRect: &place, context: nil, hints: nil)
    }

    private static func resolved<T>(_ dark: Bool, _ body: () -> T) -> T {
        var made: T!
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance { made = body() }
        return made
    }

    private static func makePalette(_ dark: Bool) -> CardLook.Palette {
        resolved(dark) {
            func fixed(_ color: NSColor) -> NSColor { color.usingColorSpace(.sRGB) ?? color }
            let shade = NSColor(Color.shade)
            return CardLook.Palette(card: dark ? .hex(0x2A2A2F) : .white, words: fixed(.labelColor), quiet: fixed(.quiet), edge: dark ? NSColor.white.withAlphaComponent(0.09) : fixed(shade).withAlphaComponent(0.11),
                                    shadow: dark ? NSColor.black.withAlphaComponent(0.3) : fixed(shade).withAlphaComponent(0.14), faint: fixed(.windowBackgroundColor))
        }
    }
    private static let palettes = (light: makePalette(false), dark: makePalette(true))
    static func palette(dark: Bool) -> CardLook.Palette { dark ? palettes.dark : palettes.light }

    /// A SwiftUI view as a picture, for what is small and seldom drawn.
    @MainActor static func snapshot(_ key: String, scale: CGFloat, _ view: some View) -> CGImage? {
        once("view|\(key)|\(scale)") {
            let renderer = ImageRenderer(content: view)
            renderer.scale = scale
            return renderer.cgImage
        }
    }
}

extension ClipItem {
    /// How long a clip with a secret still stays, for its card; nil for one that goes with the others.
    var timeLeft: String? {
        guard let goesAt, !isKept else { return nil }
        let minutes = max(1, Int((goesAt.timeIntervalSinceNow / 60).rounded(.up)))
        return minutes < 60 ? "\(minutes) min" : minutes <= 90 ? "1 hour" : "\(Int((Double(minutes) / 60).rounded())) hours"
    }
}
