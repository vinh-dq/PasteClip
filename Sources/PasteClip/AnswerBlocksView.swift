import AppKit
import PasteClipCore
import SwiftUI

/// An answer with its code and tables shown as such. Read into its parts once: the views around it are
/// made again with every letter typed.
struct AnswerWords: View, Equatable {
    let text: String
    /// Marked up by a model, in a chat.
    var markdown = false
    let copy: (String) -> Void

    static func == (a: Self, b: Self) -> Bool { a.text == b.text && a.markdown == b.markdown }

    var body: some View {
        let blocks = AnswerBlock.all(in: text, markdown: markdown)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let words): words_(words)
                case .code(let code, let language):
                    framed(language.isEmpty ? "Code" : language, copies: code) {
                        Text(code).font(.system(size: 12.5, design: .monospaced)).lineSpacing(3).textSelection(.enabled).fixedSize()
                            .padding(.horizontal, 12).padding(.vertical, 9)
                    }
                case .table(let rows):
                    framed("\(rows.count) rows", copies: AnswerBlock.tabbed(rows)) { AnswerTable(rows: rows) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func words_(_ words: String) -> some View {
        Text(markdown ? Self.styled(words) : AttributedString(words)).font(.system(size: 14)).lineSpacing(4.5).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func framed(_ title: String, copies: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                BlockCopyButton { copy(copies) }
            }
            .padding(.leading, 12).padding(.trailing, 3).frame(height: 28)
            Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1)
            ScrollView(.horizontal) { content() }.scrollIndicators(.never)
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// Bold words, names in `ticks` and headings. Nothing else: a lone star or underscore is usually meant.
    static func styled(_ text: String) -> AttributedString {
        var all = AttributedString()
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            if i > 0 { all += AttributedString("\n") }
            if let heading = AnswerBlock.heading(line) {
                var words = AttributedString(AnswerBlock.bare(heading))
                words.font = .system(size: 14, weight: .semibold)
                all += words
                continue
            }
            var rest = Substring(line)
            while let found = rest.firstMatch(of: #/\*\*(\S(?:.*?\S)?)\*\*|`([^`]+)`/#) {
                all += AttributedString(String(rest[..<found.range.lowerBound]))
                var words = AttributedString(String(found.1 ?? found.2 ?? ""))
                words.font = found.1 != nil ? .system(size: 14, weight: .semibold) : .system(size: 13, design: .monospaced)
                all += words
                rest = rest[found.range.upperBound...]
            }
            all += AttributedString(String(rest))
        }
        return all
    }
}

private struct BlockCopyButton: View {
    let copy: () -> Void
    @StateObject private var copied = ViewState(false)

    var body: some View {
        QuietButton(symbol: copied.value ? "checkmark" : "doc.on.doc", help: "Copy") {
            copy()
            copied.value = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied.value = false }
        }
    }
}

private struct AnswerTable: View {
    let rows: [[String]]
    /// More would take seconds to lay out; Copy takes them all.
    private static let most = 60

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(rows.prefix(Self.most).enumerated()), id: \.offset) { r, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            // As wide as its words up to a readable line.
                            Text(AnswerBlock.bare(cell)).font(.system(size: 12.5, weight: r == 0 ? .semibold : .regular)).lineSpacing(2)
                                .textSelection(.enabled).frame(width: cell.count > 32 ? 220 : nil, alignment: .leading)
                                .fixedSize(horizontal: cell.count <= 32, vertical: true)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                        }
                    }
                    if r < min(rows.count, Self.most) - 1 {
                        Rectangle().fill(Color.primary.opacity(r == 0 ? 0.14 : 0.06)).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
            if rows.count > Self.most {
                Text("\(rows.count - Self.most) more rows. Copy takes them all.").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 8)
            }
        }
    }
}
