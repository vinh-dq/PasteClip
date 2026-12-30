import AppKit
import PasteClipCore
import SwiftUI

/// An answer as it's laid out: headings, points, code and tables shown as such. Read into its parts once: the views
/// around it are made again with every letter typed.
struct AnswerWords: View, Equatable {
    let text: String
    /// Laid out by a model. Otherwise a text to paste, shown as it is.
    var markdown = false
    /// How much larger than standard its words are.
    var scale = 1.0
    /// Said about a text rather than being it.
    var quiet = false
    /// How wide it will be, where that is known: a window as tall as its words is measured before it's laid out.
    var room: CGFloat = 0
    let copy: (AnswerCopy) -> Void
    /// The room for a table.
    @StateObject private var width = ViewState(CGFloat(0))

    static func == (a: Self, b: Self) -> Bool { a.text == b.text && a.markdown == b.markdown && a.scale == b.scale && a.quiet == b.quiet }

    var body: some View {
        let blocks = AnswerBlock.all(in: text, markdown: markdown)
        VStack(alignment: .leading, spacing: 12 * scale) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let words):
                    // About 80 letters to a line at most: across a wide window the eye lost its line. Tables and code take the room there is.
                    LaidOutText(text: words, markdown: markdown, scale: scale, quiet: quiet).frame(maxWidth: 600 * scale, alignment: .leading)
                case .code(let code, let language):
                    framed(language.isEmpty ? "Code" : language, copies: AnswerCopy(code: code)) {
                        Text(code).font(.system(size: 12.5 * scale, design: .monospaced)).lineSpacing(3 * scale).textSelection(.enabled).fixedSize()
                            .padding(.horizontal, 12).padding(.vertical, 9)
                    }
                case .table(let rows):
                    framed("Table", copies: AnswerCopy(table: rows)) { AnswerTable(rows: rows, scale: scale, room: width.value > 0 ? width.value : room) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if abs($0 - width.value) > 0.5 { width.value = $0 } }
    }

    private func framed(_ title: String, copies: AnswerCopy, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.quiet)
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

/// Words picked in an answer, for a question about them.
final class PickedWords: ObservableObject {
    struct Pick: Equatable {
        let words: String
        /// In the window, from its top left.
        let place: CGRect
    }
    @Published private(set) var pick: Pick?
    /// The text they're in.
    private weak var view: NSView?

    fileprivate func set(_ pick: Pick?, in view: NSView) {
        // One text losing its selection says nothing about another's.
        guard pick != nil || self.view === view else { return }
        self.view = pick == nil ? nil : view
        if self.pick != pick { self.pick = pick }
    }

    /// Where its buttons are, in the window from its top left; set by their view.
    var bar = CGRect.zero

    /// Scrolled, or another window is in use: the buttons go, and what is selected stays so.
    func clear() { if pick != nil { pick = nil } }

    /// Done with: nothing stays selected either, or grey words would be left behind.
    func drop() {
        clear()
        if let words = view as? NSTextView, words.selectedRange().length > 0 { words.setSelectedRange(NSRange(location: words.selectedRange().location, length: 0)) }
        view = nil
    }

    /// A press anywhere else ends it, as everywhere on the Mac. The text itself sees to a press on it, which may extend what is
    /// selected or drag it away.
    func pressed(_ event: NSEvent) {
        guard let view, let root = view.window?.contentView, event.window === view.window, event.modifierFlags.isDisjoint(with: [.shift, .control]) else { return }
        let place = root.convert(event.locationInWindow, from: nil)
        if pick != nil, bar.contains(CGPoint(x: place.x, y: root.isFlipped ? place.y : root.bounds.height - place.y)) { return }
        if view.isUnder(event) { return }
        drop()
    }
}

extension NSView {
    /// Whether the pointer is on this view and not on something lying over it.
    func isUnder(_ event: NSEvent) -> Bool {
        guard let root = window?.contentView, let hit = root.hitTest(root.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow) else { return false }
        return hit === self || hit.isDescendant(of: self)
    }
}

private struct PickedWordsKey: EnvironmentKey { static let defaultValue: PickedWords? = nil }
extension EnvironmentValues {
    var pickedWords: PickedWords? {
        get { self[PickedWordsKey.self] }
        set { self[PickedWordsKey.self] = newValue }
    }
}

/// Headings, paragraphs and points, in one text that can be selected across all of them. AppKit's, as SwiftUI's has
/// neither lines that hang under their first word nor room between paragraphs: a long answer was one grey block.
private struct LaidOutText: NSViewRepresentable {
    let text: String
    let markdown: Bool
    let scale: Double
    let quiet: Bool
    @Environment(\.pickedWords) private var picked

    func makeNSView(context: Context) -> WordsView { WordsView.make() }

    func updateNSView(_ view: WordsView, context: Context) {
        view.picked = picked
        let key = "\(markdown) \(scale) \(quiet) \(text)"
        guard view.key != key else { return }
        view.key = key
        view.show(markdown ? Self.laidOut(text, scale: scale, quiet: quiet) : Self.asItIs(text, scale: scale))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WordsView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width < 10_000 else { return nil }
        return CGSize(width: width, height: nsView.height(at: width))
    }

    private static func asItIs(_ text: String, scale: Double) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4.5 * scale
        return NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14 * scale), .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
    }

    private static func laidOut(_ text: String, scale: Double, quiet: Bool) -> NSAttributedString {
        // Empty lines are room between paragraphs, which each kind of line has of its own.
        let lines = AnswerLine.all(in: text).filter { $0 != .empty }
        let all = NSMutableAttributedString(), color = quiet ? NSColor.labelColor.withAlphaComponent(0.8) : .labelColor
        for (i, line) in lines.enumerated() {
            let style = NSMutableParagraphStyle(), next = lines.indices.contains(i + 1) ? lines[i + 1] : nil
            style.lineSpacing = 3 * scale
            let start = all.length
            switch line {
            case .heading(let words):
                style.paragraphSpacingBefore = i == 0 ? 0 : 8 * scale
                style.paragraphSpacing = 5 * scale
                all.append(inline(words, size: 15 * scale, weight: .semibold, color: color))
            case .point(let mark, let depth, let words):
                let isBullet = mark == "-" || mark == "•"
                let inset = Double(depth) * 17 * scale, hang = inset + (mark.last == "." ? 23 : isBullet ? 15 : 21) * scale
                style.firstLineHeadIndent = inset
                style.headIndent = hang
                style.tabStops = [NSTextTab(textAlignment: .left, location: hang)]
                if case .point = next { style.paragraphSpacing = 6 * scale } else { style.paragraphSpacing = 10 * scale }
                all.append(NSAttributedString(string: (isBullet ? "•" : mark) + "\t", attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 14 * scale, weight: isBullet ? .bold : .medium), .foregroundColor: NSColor.secondaryLabelColor]))
                all.append(inline(words, size: 14 * scale, weight: .regular, color: color))
            case .words(let words):
                style.paragraphSpacing = 9 * scale
                all.append(inline(words, size: 14 * scale, weight: .regular, color: color))
            case .empty: break
            }
            if next == nil { style.paragraphSpacing = 0 } else { all.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 14 * scale)])) }
            all.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: all.length - start))
        }
        return all
    }

    private static func inline(_ line: String, size: Double, weight: NSFont.Weight, color: NSColor) -> NSAttributedString {
        let all = NSMutableAttributedString()
        for span in AnswerSpan.all(in: line) {
            let weight = span.isBold ? .semibold : weight
            var font = span.isCode ? NSFont.monospacedSystemFont(ofSize: size * 13 / 14, weight: weight) : .systemFont(ofSize: size, weight: weight)
            if span.isItalic { font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic)), size: font.pointSize) ?? font }
            var look: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            if span.isStruck { look[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let address = span.address, let url = URL(string: address) {
                look[.link] = url
                // Where it really leads, whatever its words say.
                look[.toolTip] = address
            }
            all.append(NSAttributedString(string: span.text, attributes: look))
        }
        return all
    }

    final class WordsView: NSTextView {
        var key = ""
        weak var picked: PickedWords?
        /// Measures at widths SwiftUI only tries, without disturbing what's on screen.
        private let ruler = NSLayoutManager(), ruled = NSTextContainer()
        private var measured: [CGFloat: CGFloat] = [:]

        static func make() -> WordsView {
            let storage = NSTextStorage(), layout = NSLayoutManager(), container = NSTextContainer()
            storage.addLayoutManager(layout)
            layout.addTextContainer(container)
            let view = WordsView(frame: .zero, textContainer: container)
            storage.addLayoutManager(view.ruler)
            view.ruler.addTextContainer(view.ruled)
            for box in [container, view.ruled] { box.lineFragmentPadding = 0 }
            container.widthTracksTextView = true
            view.textContainerInset = .zero
            view.isEditable = false
            view.isSelectable = true
            // In the colour of the words around it: blue belongs to nothing else here.
            view.linkTextAttributes = [.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: NSColor.secondaryLabelColor, .cursor: NSCursor.pointingHand]
            view.drawsBackground = false
            view.isVerticallyResizable = false
            view.isHorizontallyResizable = false
            view.setContentHuggingPriority(.defaultLow, for: .horizontal)
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return view
        }

        func show(_ words: NSAttributedString) {
            // Written on, what is selected stays so.
            let selected = selectedRange()
            textStorage?.setAttributedString(words)
            if selected.length > 0, NSMaxRange(selected) <= words.length { setSelectedRange(selected) }
            measured = [:]
            invalidateIntrinsicContentSize()
        }

        func height(at width: CGFloat) -> CGFloat {
            if let known = measured[width] { return known }
            ruled.size = CGSize(width: width, height: .greatestFiniteMagnitude)
            ruler.ensureLayout(for: ruled)
            let height = ceil(ruler.usedRect(for: ruled).height)
            measured[width] = height
            return height
        }

        // The tab after a bullet is only how it's drawn here.
        private var selectedWords: String {
            (string as NSString).substring(with: selectedRange()).replacing(#/(?m)^(•|☐|☑|\d+\.)\t/#) { $0.1 + " " }
        }

        // It hears of the pointer under buttons lying over it as well, and made it the one for text there.
        override func mouseMoved(with event: NSEvent) { if isUnder(event) { super.mouseMoved(with: event) } else { NSCursor.arrow.set() } }
        override func cursorUpdate(with event: NSEvent) { if isUnder(event) { super.cursorUpdate(with: event) } else { NSCursor.arrow.set() } }
        override func mouseEntered(with event: NSEvent) { if isUnder(event) { super.mouseEntered(with: event) } }

        // Told once the mouse is let go: under a selection still growing the buttons would run along.
        override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
            super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
            // While SwiftUI is drawing, nothing it draws from may change.
            DispatchQueue.main.async { [weak self] in self?.tell(stillSelecting) }
        }

        private func tell(_ stillSelecting: Bool) {
            guard let picked else { return }
            let words = selectedRange().length > 0 ? selectedWords.trimmingCharacters(in: .whitespacesAndNewlines) : ""
            guard !stillSelecting, !words.isEmpty, let layoutManager, let textContainer, let root = window?.contentView else { return picked.set(nil, in: self) }
            let glyphs = layoutManager.glyphRange(forCharacterRange: selectedRange(), actualCharacterRange: nil)
            var place = root.convert(layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer), from: self)
            if !root.isFlipped { place.origin.y = root.bounds.height - place.maxY }
            picked.set(PickedWords.Pick(words: words, place: place), in: self)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window == nil else { return }
            DispatchQueue.main.async { [self] in picked?.set(nil, in: self) }
        }

        override func copy(_ sender: Any?) {
            guard selectedRange().length > 0 else { return }
            let words = selectedWords
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(words, forType: .string)
        }

        // Two answers with something selected in each look as if both would be copied.
        override func resignFirstResponder() -> Bool {
            setSelectedRange(NSRange(location: selectedRange().location, length: 0))
            return super.resignFirstResponder()
        }

        // The answer scrolls, not this.
        override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
    }
}

private struct AnswerTable: View {
    let rows: [[String]]
    let scale: Double
    let room: CGFloat
    /// More would take seconds to lay out; Copy takes them all.
    private static let most = 60
    private static let padding = 12.0

    private var columns: [Double] {
        let shown = rows.prefix(Self.most), font = NSFont.systemFont(ofSize: 12.5 * scale, weight: .semibold)
        func width(_ words: String) -> Double { ceil((words as NSString).size(withAttributes: [.font: font]).width) + 2 * Self.padding + 2 }
        let count = rows.first?.count ?? 0
        var ideal = [Double](repeating: 0, count: count), least = ideal
        for row in shown {
            for (i, cell) in row.enumerated() {
                let cell = AnswerBlock.shown(cell)
                ideal[i] = max(ideal[i], min(width(cell), 420 * scale))
                // No word is broken, unless it's as long as a link.
                let longest = cell.components(separatedBy: .whitespacesAndNewlines).max { $0.count < $1.count } ?? ""
                least[i] = max(least[i], min(width(longest), 150 * scale))
            }
        }
        return AnswerBlock.columns(ideal: ideal, least: least, room: Double(room))
    }

    private static func words(_ cell: String, size: Double, weight: Font.Weight) -> AttributedString {
        AnswerSpan.all(in: cell).reduce(into: AttributedString()) { all, span in
            var words = AttributedString(span.text), font = Font.system(size: size, weight: span.isBold ? .semibold : weight, design: span.isCode ? .monospaced : .default)
            if span.isItalic { font = font.italic() }
            words.font = font
            if span.isStruck { words.strikethroughStyle = .single }
            if let address = span.address, let url = URL(string: address) {
                words.link = url
                words.underlineStyle = .single
            }
            all += words
        }
    }

    var body: some View {
        let widths = columns, all = widths.reduce(0, +)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.prefix(Self.most).enumerated()), id: \.offset) { r, row in
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(row.enumerated()), id: \.offset) { i, cell in
                        Text(Self.words(cell, size: 12.5 * scale, weight: r == 0 ? .semibold : i == 0 ? .medium : .regular)).tint(.primary)
                            .help(AnswerSpan.all(in: cell).compactMap(\.address).reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }.joined(separator: "\n")).lineSpacing(2 * scale)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, Self.padding).padding(.vertical, 7 * scale)
                            .frame(width: widths[i], alignment: .leading)
                    }
                }
                if r < min(rows.count, Self.most) - 1 {
                    Rectangle().fill(Color.primary.opacity(r == 0 ? 0.14 : 0.06)).frame(width: all, height: 1)
                }
            }
            if rows.count > Self.most {
                Text("\(rows.count - Self.most) more rows. Copy takes them all.").font(.system(size: 11.5)).foregroundStyle(.quiet)
                    .padding(.horizontal, 12).padding(.vertical, 8)
            }
        }
    }
}
