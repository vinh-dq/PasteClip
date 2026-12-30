import Foundation

/// The parts of an answer that are read differently: words, code, and tables.
public enum AnswerBlock: Equatable {
    case text(String)
    case code(String, language: String)
    /// Rows of the same length, the first usually the headings.
    case table([[String]])

    /// `markdown` is for answers of a chat, where a model marks code and tables. Text made from a clip is
    /// shown as it is, as its own signs belong to it; only rows with tabs are a table there too.
    public static func all(in answer: String, markdown: Bool) -> [AnswerBlock] {
        let lines = answer.components(separatedBy: "\n")
        var blocks: [AnswerBlock] = [], words: [String] = [], i = 0
        func endWords() {
            let text = words.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !text.isEmpty { blocks.append(.text(text)) }
            words = []
        }
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if markdown, line.hasPrefix("```") {
                endWords()
                var code: [String] = []
                // In a list the code is as far in as its marks, which isn't part of it.
                let inset = lines[i].prefix { $0 == " " }.count
                i += 1
                // One still being written has no end yet.
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") { code.append(String(lines[i].dropFirst(min(inset, lines[i].prefix { $0 == " " }.count)))); i += 1 }
                i += 1
                // Some models put a table in a box meant for code.
                let filled = code.filter { !$0.allSatisfy(\.isWhitespace) }
                if filled.count > 1, filled[0].contains("|"), isRule(filled[1]), filled.allSatisfy({ $0.contains("|") }) {
                    blocks.append(.table(even(([filled[0]] + filled.dropFirst(2)).map(cells))))
                    continue
                }
                // Or their whole answer.
                let kind = line.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
                if ["", "markdown", "md"].contains(kind), !filled.isEmpty, i <= lines.count, filled.allSatisfy(AnswerLine.isLaidOut) {
                    words += code
                    continue
                }
                blocks.append(.code(code.joined(separator: "\n"), language: line.dropFirst(3).trimmingCharacters(in: .whitespaces)))
                continue
            }
            if markdown, line.contains("|"), i + 1 < lines.count, isRule(lines[i + 1]) {
                endWords()
                var rows = [cells(line)]
                i += 2
                while i < lines.count, lines[i].contains("|") { rows.append(cells(lines[i])); i += 1 }
                blocks.append(.table(even(rows)))
                continue
            }
            // Drawn with signs, as some models do whatever they are told.
            if markdown, isDrawnRule(line), i + 1 < lines.count, lines[i + 1].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                endWords()
                var rows: [[String]] = []
                while i < lines.count {
                    let line = lines[i].trimmingCharacters(in: .whitespaces)
                    if line.hasPrefix("|") { if !isRule(line) { rows.append(cells(line)) } } else if !isDrawnRule(line) { break }
                    i += 1
                }
                blocks.append(.table(even(rows)))
                continue
            }
            var end = i
            while end < lines.count, lines[end].contains("\t") { end += 1 }
            if end - i > 1 {
                endWords()
                blocks.append(.table(even(lines[i..<end].map { $0.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespaces) } })))
                i = end
                continue
            }
            words.append(lines[i])
            i += 1
        }
        endWords()
        return blocks
    }

    /// An answer of a chat as it's pasted: without the signs that only say how it looks. Tables have
    /// tabs, which spreadsheets take.
    public static func plain(_ answer: String) -> String {
        all(in: answer, markdown: true).map { block in
            switch block {
            case .text(let text): AnswerLine.all(in: text).map(\.plain).joined(separator: "\n")
            case .code(let code, _): code
            case .table(let rows): tabbed(rows)
            }
        }.joined(separator: "\n\n")
    }

    public static func tabbed(_ rows: [[String]]) -> String { rows.map { $0.map(bare).joined(separator: "\t") }.joined(separator: "\n") }

    /// The words of a heading line; nil if it's none.
    public static func heading(_ line: String) -> String? { !line.hasPrefix("#") ? nil : line.firstMatch(of: #/^#{1,6}\s+(.+)$/#).map { String($0.1) } }

    /// As it's pasted: without the signs around bold words and names, and with the address of a link after its words.
    public static func bare(_ text: String) -> String {
        // Its words can be of several looks, and the address is told once.
        var links: [(words: String, address: String?)] = []
        for span in AnswerSpan.all(in: text) {
            if span.address != nil, let last = links.last, last.address == span.address { links[links.count - 1].words += span.text } else { links.append((span.text, span.address)) }
        }
        return links.map { words, address in
            guard let address, address != words, address != "https://" + words, address != "mailto:" + words else { return words }
            return "\(words) (\(address))"
        }.joined()
    }

    /// As it's read in the window, where a link is only its words.
    public static func shown(_ text: String) -> String { AnswerSpan.all(in: text).map(\.text).joined() }

    /// The line under a table's head. Cell by cell: one pattern for all of it takes forever on a long line of
    /// dashes that isn't one, as `psql` draws them.
    static func isRule(_ line: String) -> Bool {
        var cells = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        if cells.count > 1, cells.first == "" { cells.removeFirst() }
        if cells.count > 1, cells.last == "" { cells.removeLast() }
        return cells.allSatisfy { cell in
            let dashes = cell.drop { $0 == ":" }.prefix { $0 == "-" }.count, colons = cell.count - dashes
            return dashes >= 2 && colons == (cell.hasPrefix(":") ? 1 : 0) + (cell.hasSuffix(":") ? 1 : 0)
        }
    }

    /// “+-----+-----+”
    private static func isDrawnRule(_ line: String) -> Bool {
        line.count > 3 && line.hasPrefix("+") && line.hasSuffix("+") && line.contains("--") && line.allSatisfy { "+-".contains($0) }
    }

    private static func cells(_ line: String) -> [String] {
        var line = line.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\|", with: "\u{1}")
        if line.hasPrefix("|") { line.removeFirst() }
        if line.hasSuffix("|") { line.removeLast() }
        return line.components(separatedBy: "|").map {
            $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{1}", with: "|").replacing(#/<br\s*/?>/#, with: " ")
        }
    }

    private static func even(_ rows: [[String]]) -> [[String]] {
        let width = rows.map(\.count).max() ?? 0
        return rows.map { $0 + Array(repeating: "", count: width - $0.count) }
    }
}

/// A line of an answer laid out by a model.
public enum AnswerLine: Equatable {
    case words(String)
    case heading(String)
    /// A point of a list: its mark as written (- or •, a number, ☐), and how deep it is in lists within lists.
    case point(mark: String, depth: Int, String)
    case empty

    public static func all(in text: String) -> [AnswerLine] { text.components(separatedBy: "\n").compactMap(read) }

    /// Nil for a line that only draws a rule.
    static func read(_ line: String) -> AnswerLine? {
        let words = line.drop { $0 == " " || $0 == "\t" }
        guard !words.isEmpty else { return .empty }
        if words.count > 2, words.allSatisfy({ $0 == "-" }) || words.allSatisfy({ $0 == "*" }) || words.allSatisfy({ $0 == "_" }) { return nil }
        if let heading = AnswerBlock.heading(String(words)) { return .heading(heading) }
        let depth = min(line.prefix(line.count - words.count).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2, 2)
        if let mark = words.first, "-*•◦–☐☑".contains(mark), words.dropFirst().first?.isWhitespace == true {
            var rest = words.dropFirst().drop(while: \.isWhitespace), sign = "-*".contains(mark) ? "-" : "•"
            if "☐☑".contains(mark) { sign = String(mark) }
            // A task as Markdown writes it, or a box after the bullet.
            for (box, drawn) in [("[ ] ", "☐"), ("[x] ", "☑"), ("[X] ", "☑"), ("☐ ", "☐"), ("☑ ", "☑")] where rest.hasPrefix(box) {
                rest = rest.dropFirst(box.count)
                sign = drawn
            }
            return .point(mark: sign, depth: depth, String(rest))
        }
        let digits = words.prefix(3).prefix(while: \.isNumber), after = words.dropFirst(digits.count)
        if !digits.isEmpty, let sign = after.first, sign == "." || sign == ")", after.dropFirst().first?.isWhitespace == true {
            return .point(mark: digits + ".", depth: depth, String(after.dropFirst().drop(while: \.isWhitespace)))
        }
        if words.hasPrefix("> ") { return .words(String(words.dropFirst(2))) }
        return .words(line)
    }

    /// A heading or a bullet: nothing code would be made of alone.
    static func isLaidOut(_ line: String) -> Bool {
        switch read(line) {
        case .heading: true
        case .point(let mark, _, _): "-•☐☑".contains(mark)
        default: false
        }
    }

    /// As it's pasted.
    var plain: String {
        switch self {
        case .words(let words): AnswerBlock.bare(words)
        case .heading(let words): AnswerBlock.bare(words)
        case .point(let mark, let depth, let words): String(repeating: "  ", count: depth) + mark + " " + AnswerBlock.bare(words)
        case .empty: ""
        }
    }
}

extension AnswerBlock {
    /// Without a single bullet that only says again what is before it, as Apple's model likes to end a short answer;
    /// one with nothing before it is no list.
    static func withoutLoneBullet(_ answer: String) -> String {
        let lines = AnswerLine.all(in: answer).filter { $0 != .empty }
        guard case .point(let mark, _, let last)? = lines.last, mark == "-", lines.count < 3 else { return answer }
        guard lines.count == 2, case .words(let first) = lines[0] else { return lines.count == 1 ? last : answer }
        func words(_ text: String) -> Set<String> { Set(bare(text).lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)) }
        let said = words(first), again = words(last)
        return Double(again.intersection(said).count) >= 0.7 * Double(again.count) ? first : answer
    }

    /// Whether a text has signs of its own that would be taken for layout, such as code or a Markdown file.
    public static func hasSigns(_ text: String) -> Bool {
        text.contains("**") || text.contains("```") || text.firstMatch(of: #/(?m)^\s*(#{1,6}\s|\|.*\|)/#) != nil
    }

    /// Whether a model gave `text` a layout of its own: a table, headings, a list, bold words, links or code that `original`, which
    /// it was made from, doesn't have. Signs that were there already belong to the text.
    public static func isLaidOut(_ text: String, from original: String) -> Bool { isLaidOut(text, besides: signs(in: original)) }

    /// The same for one still being written, with the `signs` of what it's made from, which stay the same.
    public static func isLaidOut(_ text: String, besides own: Set<String>) -> Bool { !signs(in: text).isSubset(of: own) }

    /// The kinds of layout a text has signs of.
    public static func signs(in text: String) -> Set<String> {
        var kinds: Set<String> = []
        if text.contains("**") { kinds.insert("bold") }
        if text.contains("`") { kinds.insert("code") }
        if text.contains("~~") { kinds.insert("struck") }
        if text.contains("](http") { kinds.insert("link") }
        // One line alone may only begin with a number or a dash.
        if AnswerLine.all(in: text).count(where: { if case .point = $0 { true } else { false } }) > 1 { kinds.insert("list") }
        for line in text.components(separatedBy: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if heading(line) != nil { kinds.insert("heading") }
            if line.contains("|") && isRule(line) || isDrawnRule(line) { kinds.insert("table") }
        }
        return kinds
    }

    /// How wide the columns of a table are in `room`. Each has what it needs (`ideal`) when that fits, and what is left over
    /// is shared; else all give way, but none below `least`, so a table wraps its words rather than run out of sight.
    public static func columns(ideal: [Double], least: [Double], room: Double) -> [Double] {
        let all = ideal.reduce(0, +), needed = least.reduce(0, +)
        guard all > 0 else { return ideal }
        if all <= room { return ideal.map { $0 * room / all } }
        guard needed < room else { return least }
        return zip(ideal, least).map { $1 + ($0 - $1) * (room - needed) / (all - needed) }
    }
}

/// An answer as it leaves the window: its words, and for apps that take it, its headings, lists, bold words and
/// tables. No fonts or sizes: it takes those of where it's pasted.
public struct AnswerCopy: Equatable, Sendable {
    public let plain: String
    /// Nil for a text without anything to keep.
    public let html: String?

    /// `markdown` as for `AnswerBlock.all`: a text to paste is only its words.
    public init(_ answer: String, markdown: Bool) {
        plain = markdown ? AnswerBlock.plain(answer) : answer
        guard markdown else { html = nil; return }
        let blocks = AnswerBlock.all(in: answer, markdown: true)
        let isPlain = blocks.allSatisfy { block in
            guard case .text(let text) = block else { return false }
            return !text.components(separatedBy: "\n").contains { AnswerSpan.all(in: $0).contains(where: \.isMarked) } && AnswerLine.all(in: text).allSatisfy { line in
                switch line { case .words, .empty: true; default: false }
            }
        }
        html = isPlain ? nil : Self.page(blocks.map(Self.html).joined(separator: "\n"))
    }

    public init(table rows: [[String]]) {
        plain = AnswerBlock.tabbed(rows)
        html = Self.page(Self.html(.table(rows)))
    }

    /// Code goes as it is: an editor would take the page's marks for part of it.
    public init(code: String) { (plain, html) = (code, nil) }

    private static func page(_ body: String) -> String { "<meta charset=\"utf-8\">\n" + body }

    private static func escaped(_ text: some StringProtocol) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func inline(_ line: String) -> String {
        AnswerSpan.all(in: line).map { span in
            var all = escaped(span.text)
            if span.isCode { all = "<code>\(all)</code>" }
            if span.isStruck { all = "<s>\(all)</s>" }
            if span.isItalic { all = "<i>\(all)</i>" }
            if span.isBold { all = "<b>\(all)</b>" }
            if let address = span.address { all = "<a href=\"\(escaped(address).replacingOccurrences(of: "\"", with: "&quot;"))\">\(all)</a>" }
            return all
        }.joined()
    }

    private static func html(_ block: AnswerBlock) -> String {
        switch block {
        case .code(let code, _): return "<pre><code>\(escaped(code))</code></pre>"
        case .table(let rows):
            let lines = rows.enumerated().map { r, row in
                "<tr>" + row.map { r == 0 ? "<th align=\"left\">\(inline($0))</th>" : "<td>\(inline($0))</td>" }.joined() + "</tr>"
            }
            return "<table border=\"1\" cellpadding=\"6\" style=\"border-collapse:collapse\">" + lines.joined() + "</table>"
        case .text(let text): return html(AnswerLine.all(in: text).filter { $0 != .empty })
        }
    }

    private static func html(_ lines: [AnswerLine]) -> String {
        var all = "", open: [String] = []
        // A list within a list belongs to the point before it, whose end waits until then.
        func close(to depth: Int) { while open.count > depth { all += "</li></\(open.removeLast())>" } }
        for line in lines {
            switch line {
            case .point(let mark, let depth, let words) where !"☐☑".contains(mark):
                let kind = mark.last == "." ? "ol" : "ul"
                close(to: depth + 1)
                if open.count == depth + 1, open.last != kind { close(to: depth) }
                if open.count == depth + 1 { all += "</li>" }
                while open.count < depth + 1 {
                    let start = Int(mark.dropLast()) ?? 1
                    all += kind == "ol" && start > 1 ? "<ol start=\"\(start)\">" : "<\(kind)>"
                    open.append(kind)
                    // Deeper by two at once: the level between has a point without words.
                    if open.count < depth + 1 { all += "<li>" }
                }
                all += "<li>\(inline(words))"
            case .point(let mark, _, let words): close(to: 0); all += "<p>\(mark) \(inline(words))</p>"
            case .heading(let words): close(to: 0); all += "<h3>\(inline(words))</h3>"
            case .words(let words): close(to: 0); all += "<p>\(inline(words))</p>"
            case .empty: break
            }
        }
        close(to: 0)
        return all
    }
}
