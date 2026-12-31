import AppKit

/// Formatted text copied from a web page or a chat, as it's read: bold, italic, code, links, lists, quotes, colours. Read here
/// rather than by AppKit, which starts WebKit for it (half a second in which the app stands still) and fetches every picture in
/// it from the network. Pictures become what they stand for: an emoji, or their description. Can be used off the main thread.
public struct HTMLLook {
    private struct Style {
        var bold = false, italic = false, code = false, struck = false, underlined = false, keeps = false, hidden = false
        var link: URL?, colour: NSColor?
        /// Beside ordinary words; headings are larger.
        var size: CGFloat = 1
    }
    private struct Open { let name: String, style: Style }

    private let size: CGFloat, family: String?
    private var out = NSMutableAttributedString()
    /// Its last letters: asked of the text itself, all of it was gone through for each word.
    private var tail = ""
    private var fonts: [String: NSFont] = [:]
    private var open: [Open] = []
    private var lists: [Int?] = []
    private var quotes = 0
    /// A space waits until another word comes: none at the end of a line.
    private var space = false
    private var marker: String?

    /// `family` for a text that is going to be changed and saved, so that other apps know its font; nil for the system's.
    public static func text(from html: String, size: CGFloat, family: String? = nil) -> NSAttributedString {
        var look = HTMLLook(size: size, family: family)
        look.read(html)
        return look.finished()
    }

    private init(size: CGFloat, family: String?) { (self.size, self.family) = (size, family) }

    private var style: Style { open.last?.style ?? Style() }

    // MARK: - Reading

    private static let void: Set = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr", "param"]
    private static let skipped: Set = ["head", "script", "style", "title", "svg", "template", "noscript", "iframe", "object", "video", "audio", "canvas", "select", "button"]
    private static let blocks: Set = ["p", "div", "section", "article", "main", "header", "footer", "ul", "ol", "li", "dl", "dt", "dd", "table", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "figure", "figcaption", "address", "details", "summary"]
    /// Those with room round them.
    private static let apart: Set = ["p", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "blockquote", "table"]

    private mutating func read(_ source: String) {
        let bytes = Array(source.utf8)
        var at = 0
        func string(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        func isLetter(_ byte: UInt8) -> Bool { byte | 32 >= 97 && byte | 32 <= 122 }
        while at < bytes.count {
            guard bytes[at] == 60 else {
                let end = bytes[at...].firstIndex(of: 60) ?? bytes.count
                add(HTMLText.decode(string(at..<end)))
                at = end
                continue
            }
            if at + 3 < bytes.count, bytes[at + 1] == 33, bytes[at + 2] == 45, bytes[at + 3] == 45 {
                var end = at + 4
                while end + 2 < bytes.count, !(bytes[end] == 45 && bytes[end + 1] == 45 && bytes[end + 2] == 62) { end += 1 }
                at = min(end + 3, bytes.count)
                continue
            }
            let closes = at + 1 < bytes.count && bytes[at + 1] == 47, nameStart = at + (closes ? 2 : 1)
            guard nameStart < bytes.count, isLetter(bytes[nameStart]) else {
                if nameStart < bytes.count, [33, 63].contains(bytes[nameStart]) { at = bytes[at...].firstIndex(of: 62).map { $0 + 1 } ?? bytes.count } else {
                    add("<")
                    at += 1
                }
                continue
            }
            // To the > that isn't in a quoted value.
            var end = nameStart, quote: UInt8 = 0
            while end < bytes.count {
                let byte = bytes[end]
                if quote != 0 { if byte == quote { quote = 0 } } else if byte == 62 { break } else if (byte == 34 || byte == 39), bytes[end - 1] == 61 || bytes[end - 1] == 32 { quote = byte }
                end += 1
            }
            let nameEnd = bytes[nameStart..<end].firstIndex { !(isLetter($0) || $0 >= 48 && $0 <= 57 || $0 == 45 || $0 == 58) } ?? end
            let name = string(nameStart..<nameEnd).lowercased()
            let rest = nameEnd < end ? string(nameEnd..<end) : ""
            at = min(end + 1, bytes.count)
            if closes { close(name) } else { begin(name, rest) }
            // What is in these isn't HTML.
            if !closes, ["script", "style", "title"].contains(name) {
                let ending = Array(("</" + name).utf8)
                while at < bytes.count, !(bytes[at] == 60 && at + ending.count <= bytes.count && zip(bytes[at..<at + ending.count], ending).allSatisfy { $0 == $1 || $0 | 32 == $1 }) { at += 1 }
            }
        }
    }

    private mutating func begin(_ name: String, _ attributes: String) {
        // Left open, as they may be: the next one ends the last.
        if ["li", "p", "td", "th", "tr", "dt", "dd"].contains(name), let i = open.lastIndex(where: { $0.name == name }), !open[i...].contains(where: { ["ul", "ol", "table"].contains($0.name) }) { close(name) }
        if style.hidden { if !Self.void.contains(name) { open.append(Open(name: name, style: style)) }; return }
        var new = style
        switch name {
        case "br": return newLine()
        case "hr": return line(apart: true)
        case "img": return picture(attributes)
        case _ where Self.void.contains(name): return
        case "b", "strong", "th": new.bold = true
        case "i", "em", "cite", "dfn", "var": new.italic = true
        case "code", "kbd", "samp", "tt": new.code = true
        case "s", "strike", "del": new.struck = true
        case "u", "ins": new.underlined = true
        case "h1", "h2": (new.bold, new.size) = (true, 1.25)
        case "h3": (new.bold, new.size) = (true, 1.12)
        case "h4", "h5", "h6": new.bold = true
        case "a": new.link = HTMLText.attribute("href", in: attributes).map(HTMLText.decode).flatMap { URL(string: $0) }.flatMap { $0.isSafeLink ? $0 : nil }
        case _ where Self.skipped.contains(name): new.hidden = true
        default: break
        }
        if Self.blocks.contains(name) { line(apart: Self.apart.contains(name) || ["ul", "ol"].contains(name) && lists.isEmpty) }
        switch name {
        case "pre": (new.code, new.keeps) = (true, true)
        case "ul": lists.append(nil)
        case "ol": lists.append(HTMLText.attribute("start", in: attributes).flatMap(Int.init) ?? 1)
        case "li":
            if let last = lists.last, let number = last { (marker, lists[lists.count - 1]) = ("\(number).", number + 1) } else { marker = "•" }
        case "blockquote": quotes += 1
        case "td", "th": if out.length > 0, !tail.hasSuffix("\n") { put("\t", style) }
        default: break
        }
        if let css = HTMLText.attribute("style", in: attributes) { Self.dress(&new, HTMLText.decode(css)) }
        // Slack's breaks between paragraphs are empty spans.
        if attributes.contains("paragraph-break") { line(apart: true) }
        open.append(Open(name: name, style: new))
    }

    private mutating func close(_ name: String) {
        guard let i = open.lastIndex(where: { $0.name == name }) else { if name == "p" { line(apart: true) }; return }
        let wasHidden = style.hidden
        for one in open[i...].reversed() {
            if ["ul", "ol"].contains(one.name), !lists.isEmpty { lists.removeLast() }
            if one.name == "blockquote" { quotes = max(quotes - 1, 0) }
        }
        open.removeSubrange(i...)
        guard !wasHidden, Self.blocks.contains(name) else { return }
        if name == "li" { marker = nil }
        line(apart: Self.apart.contains(name) || ["ul", "ol"].contains(name) && lists.isEmpty)
    }

    private static func dress(_ style: inout Style, _ css: String) {
        for part in css.split(separator: ";") {
            guard let colon = part.firstIndex(of: ":") else { continue }
            let name = part[..<colon].trimmingCharacters(in: .whitespaces).lowercased(), value = part[part.index(after: colon)...].trimmingCharacters(in: .whitespaces).lowercased()
            switch name {
            case "font-weight": style.bold = value.hasPrefix("bold") || (Int(value) ?? 0) >= 600
            case "font-style": style.italic = value == "italic" || value == "oblique"
            case "text-decoration", "text-decoration-line":
                if value.contains("line-through") { style.struck = true }
            case "font-family": if value.contains("mono") || value.contains("menlo") || value.contains("consolas") || value.contains("courier") { style.code = true }
            case "white-space": style.keeps = value.hasPrefix("pre") || value == "break-spaces"
            case "display": if value.hasPrefix("none") { style.hidden = true }
            case "color": style.colour = colour(value)
            default: break
            }
        }
    }

    /// A colour that means something. Black, white and grey are the page's own words, which take those of where they're shown.
    private static func colour(_ value: String) -> NSColor? {
        var parts: [Double] = []
        if value.hasPrefix("#") {
            let hex = value.dropFirst(), long = hex.count == 3 ? hex.map { "\($0)\($0)" }.joined() : String(hex.prefix(6))
            guard long.count == 6, let number = Int(long, radix: 16) else { return nil }
            parts = [number >> 16 & 255, number >> 8 & 255, number & 255].map { Double($0) / 255 }
        } else if value.hasPrefix("rgb") {
            parts = value.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }.split { ", /".contains($0) }.prefix(3).compactMap { Double($0) }.map { $0 / 255 }
        }
        guard parts.count == 3, parts.max()! - parts.min()! > 0.15 else { return nil }
        return NSColor(srgbRed: parts[0], green: parts[1], blue: parts[2], alpha: 1)
    }

    // MARK: - Pictures

    private mutating func picture(_ attributes: String) {
        guard !style.hidden else { return }
        let words = Self.words(forPicture: attributes)
        if !words.isEmpty { add(HTMLText.decode(words)) }
    }

    /// What stands for a picture in the text, from its tag, still as HTML: an emoji, its short name, or nothing for a photo.
    static func words(forPicture tag: String) -> String {
        if let source = HTMLText.attribute("src", in: tag), let emoji = emoji(at: source) { return emoji }
        let words = ["data-stringify-text", "data-stringify-emoji", "alt", "aria-label"].lazy.compactMap { HTMLText.attribute($0, in: tag) }.first { !$0.isEmpty } ?? "", read = HTMLText.decode(words)
        // Of a photo, its description is no part of the text.
        return read.hasPrefix(":") && read.hasSuffix(":") || !read.isEmpty && read.count <= 8 && read.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.value > 0x2000 }) ? words : ""
    }

    /// The emoji an emoji's picture is of, told by its file's name ("…/2705@2x.png", "…/1f1fb-1f1f3.png").
    static func emoji(at address: String) -> String? {
        guard address.range(of: "emoji", options: .caseInsensitive) != nil, let file = address.split(separator: "/").last?.prefix(while: { $0 != "@" && $0 != "." && $0 != "?" }) else { return nil }
        let codes = file.drop { $0 == "u" }.split { $0 == "-" || $0 == "_" }.map { UInt32($0, radix: 16) }
        guard !codes.isEmpty, codes.allSatisfy({ ($0 ?? 0) >= 0x23 }), codes.contains(where: { $0! >= 0x203C }) else { return nil }
        let scalars = codes.compactMap { $0.flatMap(Unicode.Scalar.init) }
        guard scalars.count == codes.count else { return nil }
        var text = String(String.UnicodeScalarView(scalars))
        // Drawn in colour, as it was.
        if scalars.count == 1, !scalars[0].properties.isEmojiPresentation { text += "\u{FE0F}" }
        return text
    }

    // MARK: - Writing

    private mutating func add(_ words: String) {
        let style = style
        guard !style.hidden, !words.isEmpty else { return }
        if style.keeps {
            flush(style)
            let rows = words.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{a0}", with: " ")
            // The line break right after <pre> is none of its own.
            put(tail.hasSuffix("\n") || out.length == 0 ? String(rows.drop { $0 == "\n" }) : rows, style)
            return
        }
        for part in words.split(omittingEmptySubsequences: false, whereSeparator: { " \n\t\r".contains($0) }).enumerated() {
            if part.offset > 0 { space = true }
            guard !part.element.isEmpty else { continue }
            flush(style)
            put(part.element.replacingOccurrences(of: "\u{a0}", with: " "), style)
        }
    }

    /// The space and the list's mark that waited for a word.
    private mutating func flush(_ style: Style) {
        if let mark = marker {
            marker = nil
            put(mark + "\t", Style())
        } else if space, out.length > 0, !tail.hasSuffix("\n"), !tail.hasSuffix("\t") { put(" ", style) }
        space = false
    }

    private mutating func newLine() {
        space = false
        guard !style.hidden else { return }
        put("\n", style)
    }

    /// A line of its own begins, with an empty one before it where there's room between them.
    private mutating func line(apart: Bool) {
        space = false
        guard out.length > 0 else { return }
        if !tail.hasSuffix("\n") { put("\n", Style()) }
        if apart, lists.isEmpty, !tail.hasSuffix("\n\n") { put("\n", Style()) }
    }

    private mutating func put(_ words: String, _ style: Style) {
        guard !words.isEmpty else { return }
        var look: [NSAttributedString.Key: Any] = [.font: font(style), .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph]
        if let colour = style.colour { look[.foregroundColor] = colour }
        if style.struck { look[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if style.underlined { look[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if let link = style.link {
            look[.link] = link
            look[.foregroundColor] = NSColor.linkColor
        }
        out.append(NSAttributedString(string: words, attributes: look))
        tail = String((tail + words.suffix(2)).suffix(2))
    }

    private mutating func font(_ style: Style) -> NSFont {
        let key = "\(style.bold)\(style.italic)\(style.code)\(style.size)"
        if let known = fonts[key] { return known }
        let made = makeFont(style)
        fonts[key] = made
        return made
    }

    private func makeFont(_ style: Style) -> NSFont {
        let points = size * style.size
        var font = style.code ? NSFont.monospacedSystemFont(ofSize: points - 1, weight: style.bold ? .semibold : .regular)
            : family.flatMap { NSFont(name: $0, size: points) } ?? .systemFont(ofSize: points, weight: style.bold ? .semibold : .regular)
        if family != nil, style.bold, !style.code { font = font.with(.bold) }
        return style.italic ? font.with(.italic) : font
    }

    private var paragraph: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3.5
        let inset = CGFloat(quotes) * 14
        style.firstLineHeadIndent = inset
        style.headIndent = inset
        if !lists.isEmpty {
            let depth = CGFloat(lists.count - 1) * 16 + inset
            style.firstLineHeadIndent = depth
            style.headIndent = depth + 18
            style.tabStops = [NSTextTab(textAlignment: .left, location: depth + 18)]
            style.paragraphSpacing = 3
        }
        return style
    }

    private func finished() -> NSAttributedString {
        while out.string.hasSuffix("\n") || out.string.hasSuffix(" ") { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        return out
    }
}

public extension NSFont {
    /// Made without the font manager, which belongs to the main thread.
    func with(_ trait: NSFontDescriptor.SymbolicTraits) -> NSFont {
        NSFont(descriptor: fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(trait)), size: pointSize) ?? self
    }
}

extension URL {
    /// A web page, an e-mail address or a phone number. Copied text can name anything else behind its words: an app, a file,
    /// another app's command.
    public var isSafeLink: Bool { ["http", "https", "mailto", "tel"].contains(scheme?.lowercased() ?? "") }
}
