import Foundation
import NaturalLanguage

/// A text taken apart for translating: each paragraph, list entry or line on its own, with the
/// line breaks between them kept aside, so what comes back is laid out as the original was.
///
/// Text copied from a PDF, an e-mail or a terminal has line breaks in the middle of its sentences.
/// Translated as they come, the pieces make no sense on their own (Apple's service takes each line
/// as a sentence), so lines that were only wrapped are joined first.
public struct TextSegments: Equatable {
    public struct Segment: Equatable {
        /// The marker of a list entry and any indent, which stay as they are ("  - ", "1. ").
        public var lead: String
        /// What there is to translate; empty for a blank line.
        public var text: String
    }

    public let segments: [Segment]

    public init(_ text: String) {
        var made: [Segment] = []
        // The longest line of each block (lines without a blank one between them): a line much
        // shorter than that ended because it was over, not because it was full.
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var longest = [Int](repeating: 0, count: lines.count)
        var start = 0
        for i in 0...lines.count where i == lines.count || Self.isBlank(lines[i]) {
            let most = lines[start..<i].map(\.count).max() ?? 0
            for k in start..<i { longest[k] = most }
            start = min(i + 1, lines.count)
        }
        for (i, line) in lines.enumerated() {
            let lead = Self.lead(of: line)
            let body = String(line.dropFirst(lead.count)).trimmingCharacters(in: .whitespaces)
            if i > 0, !body.isEmpty, let last = made.last, Self.isWrapped(lines[i - 1], before: line, longest: longest[i - 1]) {
                let joint = ImageTranslation.isCloseSet(lines[i - 1]) && ImageTranslation.isCloseSet(body) || last.text.hasSuffix("-") ? "" : " "
                made[made.count - 1].text += joint + body
            } else {
                made.append(Segment(lead: body.isEmpty ? "" : lead, text: body))
            }
        }
        segments = made
    }

    /// The text with its wrapped lines joined.
    public var text: String { joined(segments.map(\.text)) }

    /// `translations`, one for each segment, laid out as the original.
    public func joined(_ translations: [String]) -> String {
        zip(segments, translations).map { $0.lead + $1 }.joined(separator: "\n")
    }

    /// The language of each segment, to translate each from its own: one of `allowed`, or `main`
    /// (the text's) where a line is too short to tell. Nil for one without anything to translate
    /// (blank, a link, a code, a number).
    public func languages(main: String, allowed: [String]) -> [String?] {
        var known = [main]
        for language in allowed where !known.contains(where: { Translator.base(of: $0) == Translator.base(of: language) }) { known.append(language) }
        let mainIsLatin = TextRecognizer.Script(of: main) == .latin
        return segments.map { segment in
            guard !segment.text.isEmpty, let found = ImageTranslation.language(of: segment.text, allowed: known) else { return nil }
            // A few plain letters could be any language written with them.
            let letters = segment.text.filter(\.isLetter)
            if letters.count < 12, letters.allSatisfy(\.isASCII) {
                return mainIsLatin ? main : known.first { Translator.base(of: $0) == "en" } ?? found
            }
            return found
        }
    }

    // MARK: Lines

    private static func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }

    /// Indent, quote marks and the marker of a list entry at the start of a line.
    static func lead(of line: String) -> String {
        let pattern = #"^\s*(?:>\s*)*(?:(?:[-*+•·‣◦▪–—☐☑✓✔]|\d{1,3}[.)]|[a-zA-Z][.)]|#{1,6}|\[[ xX]\])\s+)*"#
        return line.range(of: pattern, options: .regularExpression).map { String(line[$0]) } ?? ""
    }

    /// Whether `line` was only broken for its width, and `next` goes on with its sentence.
    private static func isWrapped(_ line: String, before next: String, longest: Int) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        let lead = lead(of: next), body = next.dropFirst(lead.count)
        // A list entry, a quote or a heading starts something new; an indent alone may not.
        guard let last = line.last, let first = body.first, lead.allSatisfy(\.isWhitespace) else { return false }
        if ".!?:;。！？：；…{}()<>=|`".contains(last) && last != ")" { return false }
        if ImageTranslation.isCloseSet(line) {
            return line.count >= 20 && Double(line.count) >= Double(longest) * 0.85 && ImageTranslation.isCloseSet(String(body))
        }
        guard line.count >= 40, Double(line.count) >= Double(longest) * 0.7 else { return false }
        return first.isLowercase || (last == "," && first.isLetter)
    }
}
