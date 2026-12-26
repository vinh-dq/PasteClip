import Foundation

/// What there is to read in a page's source: its title, and the words of its article without menus, footers and scripts.
/// Read here rather than by AppKit, which loads the page's pictures and styles from the network to do it.
struct HTMLText {
    private(set) var title: String?
    private(set) var text = ""
    private(set) var asksPassword = false
    /// The page names a part of its own as the article, and that has a paragraph at least.
    private(set) var hasArticle = false

    /// A line and where it was found.
    private struct Line {
        var words: String
        var main: Bool
        /// The article it's in, counted from 1; 0 for none.
        var article: Int
        /// Nothing in it but links, as in a menu.
        var linked: Bool
    }

    private var lines: [Line] = []
    private var words = "", linked = 0, start = ""
    private var pageTitle = "", socialTitle: String?, summary: String?, json: [String] = []

    init(_ source: String) {
        scan(source)
        endLine()
        title = [socialTitle, pageTitle].compactMap { $0.map(Self.tidy) }.first { !$0.isEmpty }
        text = chosen()
        // Some pages draw their words with a script, and give search engines the whole text beside it.
        if text.count < 400, let body = json.lazy.compactMap(Self.body(inJSON:)).max(by: { $0.count < $1.count }), body.count > text.count { text = body }
        if text.count < 80, let summary, !asksPassword, summary.count > 200 { text = summary }
    }

    // MARK: - Which lines

    private mutating func chosen() -> String {
        func length(_ lines: [Line]) -> Int { lines.reduce(0) { $0 + $1.words.count } }
        let main = lines.filter(\.main)
        var from = length(main) >= 200 ? main : lines
        // One article makes up most of it: what's around it is about other pages.
        let articles = Dictionary(grouping: from.filter { $0.article > 0 }, by: \.article).values.max { length($0) < length($1) } ?? []
        if length(articles) > max(length(from) / 2, 200) {
            from = articles
            hasArticle = true
        }
        // Links one under the other are a menu. One alone is a heading, as in a list of news.
        var told: [Line] = [], run: [Line] = []
        for line in from {
            if line.linked { run.append(line); continue }
            if run.count < 3 { told += run }
            run = []
            told.append(line)
        }
        if run.count < 3 { told += run }
        // A page that is a list of links is told by them.
        if length(told) > max(length(from) / 3, 200) { from = told }
        var all: [String] = []
        for line in from where all.last != line.words { all.append(line.words) }
        // A heading with nothing under it is left from what was dropped.
        while let last = all.last, last.hasPrefix("#") { all.removeLast() }
        return all.joined(separator: "\n")
    }

    private static func body(inJSON source: String) -> String? {
        func find(_ value: Any) -> String? {
            if let list = value as? [Any] { return list.lazy.compactMap(find).first }
            guard let object = value as? [String: Any] else { return nil }
            return object["articleBody"] as? String ?? object["@graph"].flatMap(find)
        }
        return (try? JSONSerialization.jsonObject(with: Data(source.utf8))).flatMap(find).map { decode($0).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    // MARK: - Reading

    /// Never text to read, with everything in them.
    private static let skipped: Set = ["nav", "footer", "aside", "template", "noscript", "svg", "math", "button", "select", "iframe", "object", "canvas", "dialog", "menu", "video", "audio", "head"]
    /// Their contents aren't HTML.
    private static let raw: Set = ["script", "style", "textarea", "title", "xmp"]
    private static let void: Set = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr", "param"]
    /// Often left open: they never hold back what follows.
    private static let loose: Set = ["p", "li", "dt", "dd", "tr", "td", "th", "thead", "tbody", "tfoot", "option", "html", "body"]
    private static let blocks: Set = ["p", "div", "section", "article", "main", "header", "li", "ul", "ol", "dl", "dt", "dd", "table", "tr", "caption", "h1", "h2", "h3", "h4", "h5", "h6",
                                      "blockquote", "pre", "figure", "figcaption", "form", "fieldset", "address", "details", "summary", "body", "hr"]

    private struct Open { let name: String, skips: Bool, main: Bool, article: Int }

    private mutating func scan(_ source: String) {
        let bytes = Array(source.utf8)
        var at = 0, open: [Open] = [], articles = 0, links = 0, cells = 0, inRow = false, isCode = 0
        func isLetter(_ byte: UInt8) -> Bool { byte | 32 >= 97 && byte | 32 <= 122 }
        func string(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        /// The next place of some letters, whatever their case.
        func find(_ letters: String, from: Int) -> Int? {
            let letters = Array(letters.utf8)
            guard bytes.count >= letters.count, from <= bytes.count - letters.count else { return nil }
            return (from...(bytes.count - letters.count)).first { start in
                letters.indices.allSatisfy { i in
                    let byte = bytes[start + i]
                    return (byte >= 65 && byte <= 90 ? byte | 32 : byte) == letters[i]
                }
            }
        }
        while at < bytes.count {
            guard bytes[at] == 60 else {
                let end = bytes[at...].firstIndex(of: 60) ?? bytes.count
                if open.last?.skips != true { add(string(at..<end), linked: links > 0, code: isCode > 0, open.last) }
                at = end
                continue
            }
            if bytes[at...].starts(with: Array("<!--".utf8)) {
                at = find("-->", from: at + 4).map { $0 + 3 } ?? bytes.count
                continue
            }
            let ends = at + 1 < bytes.count && bytes[at + 1] == 47, nameStart = at + (ends ? 2 : 1)
            guard nameStart < bytes.count, isLetter(bytes[nameStart]) else {
                // <!doctype>, <?xml?>, or a sign on its own.
                if nameStart < bytes.count, [33, 63].contains(bytes[nameStart]) { at = bytes[at...].firstIndex(of: 62).map { $0 + 1 } ?? bytes.count } else {
                    if open.last?.skips != true { add("<", linked: links > 0, code: isCode > 0, open.last) }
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
            let skips = open.last?.skips == true

            if ends {
                if !skips {
                    if name == "a" { links = max(links - 1, 0) }
                    if name == "pre" {
                        endLine(open.last, code: true)
                        isCode = max(isCode - 1, 0)
                    }
                    if name == "tr" || name == "table" {
                        endLine(open.last)
                        (inRow, cells) = (false, 0)
                    } else if Self.blocks.contains(name) {
                        if inRow { words += " " } else { endLine(open.last) }
                    }
                }
                if let i = open.lastIndex(where: { $0.name == name }) { open.removeSubrange(i...) }
                continue
            }

            if Self.raw.contains(name) {
                let close = find("</" + name, from: at) ?? bytes.count
                if name == "title", pageTitle.isEmpty, !open.contains(where: { $0.name == "svg" }) { pageTitle = Self.decode(string(at..<close)) }
                if name == "script", rest.range(of: "ld+json", options: .caseInsensitive) != nil, json.count < 10 { json.append(string(at..<close)) }
                at = bytes[close...].firstIndex(of: 62).map { $0 + 1 } ?? bytes.count
                continue
            }
            if name == "meta" { meta(rest) }
            if name == "input", Self.attribute("type", in: rest)?.lowercased() == "password" { asksPassword = true }
            // Everything after it is the page, also when <head> was never closed.
            if name == "body" { open.removeAll { $0.name == "head" } }
            if Self.void.contains(name) {
                guard open.last?.skips != true else { continue }
                if name == "br" || name == "hr" { if inRow { words += " " } else { endLine(open.last) } }
                continue
            }
            if skips {
                if !Self.loose.contains(name) { open.append(Open(name: name, skips: true, main: false, article: 0)) }
                continue
            }
            let role = Self.attribute("role", in: rest)?.lowercased() ?? ""
            let isMain = open.last?.main == true || name == "main" || role == "main"
            if name == "article", open.last?.article ?? 0 == 0 { articles += 1 }
            let article = name == "article" || open.last?.article ?? 0 > 0 ? max(open.last?.article ?? 0, open.last?.article ?? 0 == 0 ? articles : 0) : 0
            let hides = Self.skipped.contains(name) || ["navigation", "banner", "contentinfo", "search", "complementary", "dialog", "menu"].contains(role)
                // A site's own header, not that of an article.
                || name == "header" && !isMain && article == 0
                || Self.attribute("aria-hidden", in: rest) == "true" || Self.has("hidden", in: rest)
                || Self.asksConsent(rest)
                || rest.firstMatch(of: #/(?i)style\s*=\s*["'][^"']*display\s*:\s*none/#) != nil
            if !hides {
                switch name {
                case "td", "th":
                    if cells > 0 { words += " | " }
                    cells += 1
                    inRow = true
                case "tr", "table":
                    endLine(open.last)
                    (inRow, cells) = (false, 0)
                case _ where Self.blocks.contains(name):
                    if inRow { words += " " } else { endLine(open.last) }
                default: break
                }
                if name == "li", !inRow { start = "- " }
                if name.count == 2, name.first == "h", let level = name.last?.wholeNumberValue, (1...6).contains(level), !inRow { start = String(repeating: "#", count: max(level, 2)) + " " }
                if name == "a" { links += 1 }
                if name == "pre" { isCode += 1 }
            } else if Self.loose.contains(name) { continue }
            if !Self.loose.contains(name), !rest.hasSuffix("/") || !["path", "svg", "use"].contains(name) {
                open.append(Open(name: name, skips: hides, main: isMain, article: article))
            }
        }
    }

    private mutating func add(_ part: String, linked isLink: Bool, code: Bool, _ open: Open?) {
        let part = Self.decode(part)
        if code {
            // Line by line as it is.
            let rows = part.components(separatedBy: .newlines)
            for (i, row) in rows.enumerated() {
                words += row
                if i < rows.count - 1 { endLine(open, code: true) }
            }
            return
        }
        words += part
        if isLink { linked += part.count { !$0.isWhitespace } }
    }

    private mutating func endLine(_ open: Open? = nil, code: Bool = false) {
        defer { (words, linked) = ("", 0) }
        var line = code ? words.replacingOccurrences(of: "\u{a0}", with: " ") : Self.tidy(words)
        // Cells that only make room.
        if !code { while line.hasPrefix("| ") { line.removeFirst(2) } }
        guard line.contains(where: { !$0.isWhitespace && $0 != "|" }) else { return }
        let letters = line.count { !$0.isWhitespace }
        lines.append(Line(words: start + line, main: open?.main == true, article: open?.article ?? 0, linked: linked > 0 && linked >= letters * 9 / 10 && !start.hasPrefix("#")))
        start = ""
    }

    private mutating func meta(_ attributes: String) {
        guard let name = (Self.attribute("property", in: attributes) ?? Self.attribute("name", in: attributes))?.lowercased(),
              let content = Self.attribute("content", in: attributes) else { return }
        if name == "og:title", socialTitle == nil { socialTitle = Self.decode(content) }
        if name == "og:description" || name == "description", content.count > summary?.count ?? 0 { summary = Self.decode(content) }
    }

    /// A value, quoted or not; nil when it isn't there.
    static func attribute(_ name: String, in attributes: String) -> String? {
        guard attributes.range(of: name, options: .caseInsensitive) != nil,
              let pattern = try? Regex("(?i)(?:^|[\\s\"'])\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'>]+))", as: (Substring, Substring?, Substring?, Substring?).self),
              let found = attributes.firstMatch(of: pattern) else { return nil }
        return (found.1 ?? found.2 ?? found.3).map(String.init)
    }

    private static func has(_ name: String, in attributes: String) -> Bool {
        attributes.range(of: name) != nil && attributes.replacing(#/"[^"]*"|'[^']*'/#, with: "").split(whereSeparator: { $0.isWhitespace || $0 == "/" }).contains { $0.lowercased() == name }
    }

    /// The box about cookies, there on many pages even when it isn't shown.
    private static func asksConsent(_ attributes: String) -> Bool {
        guard attributes.range(of: "onsent", options: .literal) != nil || attributes.range(of: "ookie", options: .literal) != nil || attributes.range(of: "onetrust", options: .literal) != nil else { return false }
        return ["id", "class"].contains { attribute($0, in: attributes)?.firstMatch(of: #/(?i)(^|\s)(onetrust-|cybotcookiebot|(cookie|consent)[-_]?(banner|consent|notice|popup|modal|dialog|manager))/#) != nil }
    }

    private static func tidy(_ text: String) -> String { text.split(whereSeparator: { $0.isWhitespace || $0 == "\u{200b}" }).joined(separator: " ") }

    // MARK: - &names;

    /// Those from 160 on, in order.
    private static let latin = """
        nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest \
        Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig \
        agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml
        """
    private static let names: [String: String] = {
        var names = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "ndash": "–", "mdash": "—", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "sbquo": "‚", "bdquo": "„",
                     "hellip": "…", "bull": "•", "euro": "€", "trade": "™", "rarr": "→", "larr": "←", "uarr": "↑", "darr": "↓", "thinsp": " ", "ensp": " ", "emsp": " ", "zwj": "", "zwnj": "",
                     "lsaquo": "‹", "rsaquo": "›", "minus": "−", "le": "≤", "ge": "≥", "ne": "≠", "asymp": "≈", "infin": "∞", "check": "✓", "star": "☆", "prime": "′", "Prime": "″", "permil": "‰",
                     "oelig": "œ", "OElig": "Œ", "scaron": "š", "Scaron": "Š", "lbrace": "{", "rbrace": "}", "num": "#", "colon": ":", "comma": ",", "period": ".", "lpar": "(", "rpar": ")"]
        for (i, name) in latin.split(separator: " ").enumerated() { names[String(name)] = String(UnicodeScalar(UInt8(160 + i))) }
        names["shy"] = ""
        return names
    }()

    static func decode(_ text: String) -> String {
        guard text.utf8.contains(38) else { return text }
        return text.replacing(#/&(?:#[xX]([0-9a-fA-F]{1,6})|#([0-9]{1,7})|([A-Za-z][A-Za-z0-9]{1,9}));?/#) { found -> String in
            if let name = found.3 { return names[String(name)] ?? String(found.0) }
            let code = found.1.flatMap { UInt32($0, radix: 16) } ?? found.2.flatMap { UInt32($0) } ?? 0
            // Old pages mean the Windows signs by these numbers.
            if (128..<160).contains(code), let sign = String(data: Data([UInt8(code)]), encoding: .windowsCP1252) { return sign }
            return code == 0 ? "" : UnicodeScalar(code).map { String($0) } ?? ""
        }
    }
}
