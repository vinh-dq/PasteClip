import Foundation

/// Words of an answer that look the same: bold, a name in `ticks`, a link… Read here once for the window, for what is
/// copied, and for tables, so that none of them shows a sign another has understood.
public struct AnswerSpan: Equatable {
    public var text: String
    public var isBold = false, isItalic = false, isStruck = false, isCode = false
    /// Where it leads: only to a web page or an e-mail address, never a file or a script a model names.
    public var address: String?

    public init(_ text: String) { self.text = text }

    /// Whether it's more than its words when pasted. An address standing as itself isn't: every app makes a link of it.
    var isMarked: Bool { isBold || isItalic || isStruck || isCode || address != nil && address != text }

    /// An address standing by itself is only of the signs an address has: Japanese goes on after it without a space.
    ///
    /// The spans of one line. A sign that isn't plainly meant as one stays: "2 * 3", "*.txt", snake_case.
    public static func all(in line: String) -> [AnswerSpan] {
        // Most lines have none.
        guard line.contains(where: { "*`~[".contains($0) }) || line.contains("://") else { return line.isEmpty ? [] : [AnswerSpan(line)] }
        var all: [AnswerSpan] = [], rest = Substring(line), before: Character?
        func add(_ span: AnswerSpan) {
            guard !span.text.isEmpty else { return }
            if let last = all.last, last.like(span), last.address == nil { all[all.count - 1].text += span.text } else { all.append(span) }
        }
        while let found = rest.firstMatch(of: signs) {
            let lead = rest[..<found.range.lowerBound]
            add(AnswerSpan(String(lead)))
            before = lead.last ?? before
            let after = rest[found.range.upperBound...].first
            var end = found.range.upperBound
            if let name = found.output.code {
                var span = AnswerSpan(String(name))
                span.isCode = true
                add(span)
            } else if let words = found.output.words, let target = found.output.target {
                if isSafe(target) {
                    for var span in Self.all(in: String(words)) {
                        span.address = String(target)
                        add(span)
                    }
                } else { add(AnswerSpan(String(found.output.0))) }
            } else if let words = found.output.both {
                Self.all(in: String(words)).forEach { add($0.with { $0.isBold = true; $0.isItalic = true }) }
            } else if let words = found.output.bold {
                Self.all(in: String(words)).forEach { add($0.with { $0.isBold = true }) }
            } else if let words = found.output.struck {
                Self.all(in: String(words)).forEach { add($0.with { $0.isStruck = true }) }
            } else if let words = found.output.italic {
                if before.map(isPartOfWord) != true, after.map(isPartOfWord) != true {
                    Self.all(in: String(words)).forEach { add($0.with { $0.isItalic = true }) }
                } else {
                    end = rest.index(after: found.range.lowerBound)
                    add(AnswerSpan("*"))
                }
            } else {
                let address = trimmed(found.output.0)
                end = address.endIndex
                var span = AnswerSpan(String(address))
                span.address = span.text
                add(span)
            }
            before = rest[..<end].last
            rest = rest[end...]
        }
        add(AnswerSpan(String(rest)))
        return all
    }

    nonisolated(unsafe) private static let signs = #/
        `(?<code>[^`\n]+)`
        | !?\[(?<words>[^\[\]\n]+)\]\(\s*(?<target>(?:[^\s()]|\([^\s()]*\))+)(?:\s+"[^"]*")?\s*\)
        | \*\*\*(?<both>[^\s*](?:[^*\n]*[^\s*])?)\*\*\*
        | \*\*(?<bold>\S(?:.*?\S)?)\*\*
        | ~~(?<struck>\S(?:.*?\S)?)~~
        | \*(?<italic>[\p{L}\p{N}"“(](?:[^*\n]*[^\s*])?)\*
        | https?://[A-Za-z0-9\-._~:/?\#@!$&'()+,;=%]+
        /#

    private func like(_ other: AnswerSpan) -> Bool {
        isBold == other.isBold && isItalic == other.isItalic && isStruck == other.isStruck && isCode == other.isCode && address == other.address
    }

    private func with(_ change: (inout AnswerSpan) -> Void) -> AnswerSpan {
        var span = self
        change(&span)
        return span
    }

    private static func isPartOfWord(_ sign: Character) -> Bool { sign.isLetter || sign.isNumber || sign == "*" }

    private static func isSafe(_ address: Substring) -> Bool {
        guard let url = URL(string: String(address)) else { return false }
        switch url.scheme?.lowercased() {
        case "http", "https": return url.host()?.isEmpty == false
        case "mailto": return true
        default: return false
        }
    }

    /// Without the full stop of the sentence it ends, or the bracket it stands in.
    private static func trimmed(_ address: Substring) -> Substring {
        var address = address
        while let last = address.last, ".,;:!?'’»…".contains(last) || last == ")" && address.count(where: { $0 == ")" }) > address.count(where: { $0 == "(" }) { address.removeLast() }
        return address
    }
}
