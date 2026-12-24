import CoreGraphics
import Foundation
import Vision

/// Text read with its tables kept as tables: a line for each row, a tab between the cells, as
/// spreadsheets take it. Read line by line, the cells of a row with wrapped text run into each other.
extension TextRecognizer {
    /// Nil if there's no text.
    public static func textWithTables(in image: CGImage, languages: [String]) async -> String? {
        async let tables = tables(in: image)
        let lines = await Task.detached { lines(in: image, languages: languages) }.value
        let text = text(of: lines, tables: await tables)
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    /// The cells of the tables, row by row (Vision's boxes, the origin at the bottom left). None before macOS 26.
    private static func tables(in image: CGImage) async -> [[[CGRect]]] {
        guard #available(macOS 26, *), let document = try? await RecognizeDocumentsRequest().perform(on: image).first?.document else { return [] }
        // On a thread with a large stack, as for `layout`.
        return await withCheckedContinuation { done in
            let thread = Thread {
                done.resume(returning: document.tables.map { table in
                    table.rows.enumerated().map { i, row in
                        // One that spans several rows counts in its first.
                        row.filter { $0.rowRange.lowerBound == i }.map { cell in
                            let b = cell.content.boundingRegion.boundingBox
                            return CGRect(origin: b.origin, size: CGSize(width: b.width, height: b.height))
                        }
                    }
                })
            }
            thread.stackSize = 64 << 20
            thread.start()
        }
    }

    private struct CellWord {
        let y, height, x: CGFloat
        let text: String
    }

    static func text(of lines: [Line], tables: [[[CGRect]]]) -> String {
        var rest = lines
        var blocks: [(top: CGFloat, text: String)] = []
        for table in tables where table.count > 1 && (table.map(\.count).max() ?? 0) > 1 {
            // Words rather than lines: one line can run over several cells.
            var cells = table.map { $0.map { _ in [CellWord]() } }
            var left: [Line] = []
            for line in rest {
                let words = line.words.isEmpty ? [Word(text: line.text, minX: line.box.minX, maxX: line.box.maxX)] : line.words
                var isIn = false
                for word in words {
                    let point = CGPoint(x: (word.minX + word.maxX) / 2, y: line.box.midY)
                    guard let (r, c) = nearest(to: point, in: table) else { continue }
                    cells[r][c].append(CellWord(y: line.box.midY, height: line.box.height, x: word.minX, text: word.text))
                    isIn = true
                }
                if !isIn { left.append(line) }
            }
            rest = left
            let rows = cells.map { $0.map(joined).joined(separator: "\t") }.filter { !$0.allSatisfy(\.isWhitespace) }
            guard !rows.isEmpty else { continue }
            blocks.append((table.joined().map(\.maxY).max() ?? 1, rows.joined(separator: "\n")))
        }
        guard !blocks.isEmpty else { return text(of: lines, keepLineBreaks: true) }
        // What's around the tables, where it stands between them.
        var parts: [String] = []
        for block in blocks.sorted(by: { $0.top > $1.top }) {
            let above = rest.filter { $0.box.midY > block.top }
            rest.removeAll { line in above.contains(line) }
            parts += [text(of: above, keepLineBreaks: true), block.text]
        }
        parts.append(text(of: rest, keepLineBreaks: true))
        return parts.map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The cell a word is in. Vision's boxes hug the text, so one just outside still counts.
    private static func nearest(to point: CGPoint, in table: [[CGRect]]) -> (Int, Int)? {
        var best: (Int, Int)?, least: CGFloat = 0.012
        for (r, row) in table.enumerated() {
            for (c, cell) in row.enumerated() where !cell.isEmpty {
                let away = max(cell.minX - point.x, point.x - cell.maxX, cell.minY - point.y, point.y - cell.maxY, 0)
                if away < least { (best, least) = ((r, c), away) }
                if away == 0 { return (r, c) }
            }
        }
        return best
    }

    /// The words of a cell in one line. A code broken at its hyphen ("TC-" over "1310") is whole again.
    private static func joined(_ words: [CellWord]) -> String {
        var lines: [[CellWord]] = []
        for word in words.sorted(by: { $0.y > $1.y }) {
            // A line can come in pieces, one a little higher than the other.
            if let last = lines.last?.last, last.y - word.y < min(last.height, word.height) / 2 { lines[lines.count - 1].append(word) } else { lines.append([word]) }
        }
        return lines.map { $0.sorted { $0.x < $1.x }.map(\.text).joined(separator: " ") }.reduce("") { text, line in
            if text.isEmpty { return line }
            let last = text.split(separator: " ").last ?? ""
            let isBroken = last.count > 1 && (last.hasSuffix("-") || last.hasSuffix("_") || line.hasPrefix("_"))
            return text + (isBroken ? "" : " ") + line
        }
    }
}
