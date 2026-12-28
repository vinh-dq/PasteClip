import Foundation

/// The words of a clip on its small card: its start without the empty lines, or, searched for, the place where it was found.
public enum CardWords {
    /// The words, and what of them was searched for.
    public static func of(_ text: String, searched: String = "", limit: Int = 600) -> (words: String, found: [Range<String.Index>]) {
        // Searching a very long text for each card would be felt; past this its start is shown.
        let start = String(text.prefix(searched.isEmpty ? limit * 3 : 60_000)), terms = searched.split(whereSeparator: \.isWhitespace).map(String.init)
        var cut = start.startIndex
        if let first = terms.compactMap({ range(of: $0, in: start, from: start.startIndex)?.lowerBound }).min(), start.distance(from: start.startIndex, to: first) > 110 {
            // From a word a little before it.
            let back = start.index(first, offsetBy: -50)
            cut = start[back..<first].firstIndex(where: \.isWhitespace).map { start.index(after: $0) } ?? back
        }
        let lines = start[cut...].prefix(limit * 3).split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
        let words = (cut > start.startIndex ? "…" : "") + String(lines.joined(separator: "\n").prefix(limit))
        var found: [Range<String.Index>] = []
        for term in terms {
            var from = words.startIndex
            while found.count < 40, let next = range(of: term, in: words, from: from), !next.isEmpty { found.append(next); from = next.upperBound }
        }
        return (words, found)
    }

    /// As the search finds it: without regard to accents, also that of đ.
    private static func range(of term: String, in text: String, from: String.Index) -> Range<String.Index>? {
        func plain(_ words: String) -> String { words.replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "D") }
        let place = NSRange(from..<text.endIndex, in: text), found = (plain(text) as NSString).range(of: plain(term), options: [.caseInsensitive, .diacriticInsensitive], range: place)
        return found.location == NSNotFound ? nil : Range(found, in: text)
    }
}
