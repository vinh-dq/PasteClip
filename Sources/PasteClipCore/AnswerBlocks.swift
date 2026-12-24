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
                i += 1
                // One still being written has no end yet.
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") { code.append(lines[i]); i += 1 }
                i += 1
                // Some models put a table in a box meant for code.
                let filled = code.filter { !$0.allSatisfy(\.isWhitespace) }
                if filled.count > 1, filled[0].contains("|"), isRule(filled[1]), filled.allSatisfy({ $0.contains("|") }) {
                    blocks.append(.table(even(([filled[0]] + filled.dropFirst(2)).map(cells))))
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
            case .text(let text): text.components(separatedBy: "\n").map { bare(heading($0) ?? $0) }.joined(separator: "\n")
            case .code(let code, _): code
            case .table(let rows): tabbed(rows)
            }
        }.joined(separator: "\n\n")
    }

    public static func tabbed(_ rows: [[String]]) -> String { rows.map { $0.map(bare).joined(separator: "\t") }.joined(separator: "\n") }

    /// The words of a heading line; nil if it's none.
    public static func heading(_ line: String) -> String? { line.firstMatch(of: #/^#{1,6}\s+(.+)$/#).map { String($0.1) } }

    /// Without ** around bold words and ` around names.
    public static func bare(_ text: String) -> String {
        text.replacing(#/\*\*(\S(?:.*?\S)?)\*\*/#) { $0.1 }.replacing(#/`([^`\n]+)`/#) { $0.1 }
    }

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
