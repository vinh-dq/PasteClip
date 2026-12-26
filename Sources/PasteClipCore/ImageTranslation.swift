import AppKit
import NaturalLanguage

/// A paragraph, label or other run of text in an image, in the image's pixels with the origin at
/// the top left.
public struct TextBlock: Equatable {
    public var text: String
    public var rect: CGRect
    /// Height of one of its lines.
    public var lineHeight: CGFloat
    public var lineCount: Int
    /// How far it's turned clockwise, in radians, about the middle of `rect` (which is then the
    /// box along its lines, not the one it covers on the image: see `bounds`).
    public var angle: CGFloat
    /// Chinese or Japanese written in columns: `lineCount` columns, read from the right,
    /// `lineHeight` wide.
    public var vertical: Bool
    /// What its first line says, when it has several: how large the letters are is measured there.
    var firstLine: String?
    /// From the middle of one of its lines to the next, when it has several.
    var pitch: CGFloat?
    /// How far its first line starts to the right of the others, after a badge, which stays.
    var hang: CGFloat = 0
    /// It comes after a badge, so it can only be longer to the right.
    var followsBadge = false

    /// It without the strip under its badge, to be measured.
    var clear: TextBlock {
        guard hang > 0 else { return self }
        var block = self
        block.rect = CGRect(x: rect.minX + hang, y: rect.minY, width: rect.width - hang, height: rect.height)
        return block
    }

    /// Where its badge is.
    var badge: CGRect? { hang > 0 ? CGRect(x: rect.minX - lineHeight * 0.3, y: rect.minY - lineHeight * 0.3, width: hang + lineHeight * 0.2, height: (pitch ?? lineHeight) + lineHeight * 0.45) : nil }

    public init(text: String, rect: CGRect, lineHeight: CGFloat, lineCount: Int, angle: CGFloat = 0, vertical: Bool = false) {
        self.text = text
        self.rect = rect
        self.lineHeight = lineHeight
        self.lineCount = lineCount
        self.angle = angle
        self.vertical = vertical
    }

    /// The box it covers on the image.
    public var bounds: CGRect {
        guard angle != 0 else { return rect }
        return rect.applying(CGAffineTransform(translationX: rect.midX, y: rect.midY).rotated(by: angle)
            .translatedBy(x: -rect.midX, y: -rect.midY))
    }
}

/// Puts a translation on an image where its text was: the lines Vision found become paragraphs,
/// their letters are taken out (what's behind them stays) and the translation is written in
/// their place, turned or in columns as the original was.
public enum ImageTranslation {
    // MARK: Paragraphs

    /// Lines Vision is less sure of than this are left as they are: what it reads in a logo, a
    /// pattern or a photo's texture.
    static let minimumConfidence: Float = 0.3

    /// Lines joined into the paragraphs they belong to, top to bottom. A line joins the one above
    /// it when it's the same size, starts in line with it, follows closely, and the line above
    /// ran on to its end (a full line that doesn't finish a sentence) and this one carries on (in
    /// lower case); labels, menu items and list entries stay on their own. `regions` (Vision's
    /// paragraphs, list items and table cells, see `TextRecognizer.layout`) settle it where they
    /// cover the lines: lines in different ones stay apart, lines in one join more readily.
    /// Turned lines stay on their own; columns of vertical Chinese or Japanese side by side
    /// become one block, read from the right.
    public static func blocks(from lines: [TextRecognizer.Line], size: CGSize, regions: [CGRect] = []) -> [TextBlock] {
        struct Row {
            var text: String
            var rect: CGRect
            var closeSet: Bool
            var region: Int?
            /// Every region it's in: a list item has its paragraphs inside it.
            var within: Set<Int> = []
            var angle: CGFloat = 0
            var vertical = false
            /// Where it starts with the badge in front of it.
            var lead: CGFloat?
            var start: CGFloat { lead ?? rect.minX }
        }
        func pixels(_ box: CGRect) -> CGRect {
            CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height, width: box.width * size.width, height: box.height * size.height)
        }
        let areas = regions.map(pixels)
        // A photo held a little askew turns every line by the same few degrees, too few to be sure of from one short line.
        let tilt = Self.tilt(of: lines, size: size), long = lines.compactMap { Self.angle(ofLong: $0, size: size) }
        let isStraight = long.count >= 2 && long.filter { abs($0) < 0.02 }.count * 3 >= long.count * 2
        let rows = lines.filter { $0.confidence >= minimumConfidence }.map { line -> Row in
            var row = Row(text: line.text.trimmingCharacters(in: .whitespaces), rect: pixels(line.box), closeSet: line.isHanOrKana)
            // The smallest region it's in: a cell rather than the table around it.
            row.within = Set(areas.indices.filter { areas[$0].contains(CGPoint(x: row.rect.midX, y: row.rect.midY)) })
            row.lead = line.lead.map { $0 * size.width }
            row.region = row.within.sorted()
                .min { areas[$0].width * areas[$0].height < areas[$1].width * areas[$1].height }
            if line.isHanOrKana, row.rect.height > row.rect.width * 1.8, row.text.count >= 2 {
                row.vertical = true
                // Vision reads a column as a line turned a quarter to the left, from the bottom
                // up, and takes the long-vowel mark standing upright in it for an I or a 1. The
                // mark only ever follows kana; a digit after a kanji ("第1章") is a digit.
                if line.quad.count == 4, line.quad[1].y > line.quad[0].y {
                    row.text = String(row.text.reversed())
                }
                var fixed = Array(row.text)
                for i in fixed.indices.dropFirst() where "Il|1".contains(fixed[i]) {
                    if fixed[i - 1].unicodeScalars.allSatisfy({ (0x3041...0x30FF).contains($0.value) }) { fixed[i] = "ー" }
                }
                row.text = String(fixed)
            } else if line.quad.count == 4 {
                let p = line.quad.map { CGPoint(x: $0.x * size.width, y: (1 - $0.y) * size.height) }
                let angle = atan2(p[1].y - p[0].y, p[1].x - p[0].x)
                let width = hypot(p[1].x - p[0].x, p[1].y - p[0].y), height = hypot(p[3].x - p[0].x, p[3].y - p[0].y)
                // A short word's corners come out a pixel or two uneven (the tail of "Billing"),
                // which is an angle but no turn: one end has to be clearly higher than the other.
                let isTilted = tilt.map { abs(angle - $0) < 0.05 || width < height * 4 && abs(angle - $0) < 0.12 } ?? false
                // Among straight lines, a few words that seem a little turned are only read unevenly.
                let isUneven = tilt == nil && isStraight && abs(angle) < 0.12 && width < height * 10
                if isTilted || !isUneven && abs(angle) > 0.05 && abs(sin(angle)) * width > height * 0.3 {
                    let centre = CGPoint(x: p.map(\.x).reduce(0, +) / 4, y: p.map(\.y).reduce(0, +) / 4)
                    row.rect = CGRect(x: centre.x - width / 2, y: centre.y - height / 2, width: width, height: height)
                    row.angle = isTilted ? tilt! : angle
                }
            }
            return row
        }
        .filter { !$0.text.isEmpty }
        // Turned lines are looked at as if the image was turned back: then they are under each other as straight ones are.
        .map { row -> Row in
            var row = row
            if row.angle != 0 { row.rect = Self.turned(row.rect, by: -row.angle) }
            return row
        }
        // Down the page; columns set downwards from right to left, as they're read.
        .sorted {
            guard $0.vertical == $1.vertical else { return $1.vertical }
            return $0.vertical ? ($1.rect.maxX, $0.rect.minY) < ($0.rect.maxX, $1.rect.minY) : ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX)
        }

        /// Vision sometimes ends a paragraph where a sentence ends with its line. The next line is
        /// still of that paragraph when the two are long, set to the same width, and as close as
        /// lines of a paragraph are; a list's entry isn't.
        func wrapsOn(_ last: Row, _ row: Row, after before: Row?) -> Bool {
            guard let a = last.region, let b = row.region, !last.vertical, !row.vertical else { return false }
            let h = last.rect.height, full = max(areas[a].width, areas[b].width)
            // It ends where the others of its column do. One that stops short of them wasn't wrapped, and what is under it is
            // something else: the date of a message.
            let column = rows.filter { abs($0.rect.minX - last.rect.minX) <= h * 1.2 && abs($0.rect.midY - last.rect.midY) <= h * 12 }.map(\.rect.width).max() ?? 0
            guard last.rect.width >= column * 0.8 else { return false }
            // Further apart than the lines before it: a new paragraph.
            if let before, row.rect.minY - last.rect.maxY > max((last.rect.minY - before.rect.maxY) * 1.7, h * 0.3) { return false }
            return last.text.count >= (last.closeSet ? 20 : 45) && last.rect.width >= full * 0.93 && row.rect.width >= full * 0.4
                && last.closeSet == row.closeSet && row.rect.minY - last.rect.maxY < h * 0.75
        }

        /// Whether a Chinese or Japanese line runs on into the next: it goes to the edge its column wraps at, where these break in
        /// the middle of a word or number ("4丁目12-" / "1 アルシュビル5F"), and the next is as close as lines of a paragraph are.
        func runsOver(_ last: Row, _ row: Row) -> Bool {
            // A few digits alone are less tall than the line they belong to.
            let h = row.closeSet ? min(last.rect.height, row.rect.height) : last.rect.height
            guard last.closeSet, last.text.count >= 12, !last.vertical, !row.vertical, last.angle == 0, row.angle == 0, !(last.text.last.map { "。！？!?".contains($0) } ?? true),
                  abs(row.start - last.start) <= h * 1.3 || row.start > last.start && row.start - last.start < h * 1.6,
                  row.rect.maxX <= last.rect.maxX + h * 0.6, row.rect.midY - last.rect.midY < h * 1.62, row.rect.minY > last.rect.midY,
                  max(last.rect.height, row.rect.height) <= h * 1.6 else { return false }
            let column = rows.filter { !$0.vertical && $0.angle == 0 && abs($0.start - last.start) <= h * 1.3 && abs($0.rect.midY - last.rect.midY) <= h * 30 }
            // At least one other line goes as far: one alone may just be the longest.
            let edge = column.map(\.rect.maxX).max() ?? 0
            return last.rect.maxX >= edge - h * 1.7 && column.filter { $0.rect.maxX >= edge - h * 1.7 }.count >= 2
        }

        var groups: [[Row]] = []
        for row in rows {
            let joins: ([Row]) -> Bool = { group in
                guard let last = group.last, abs(row.angle - group[0].angle) < 0.035, (row.angle == 0) == (last.angle == 0), row.vertical == last.vertical, !startsEntry(row.text) else { return false }
                // Two paragraphs of one list item: Vision ends one where the line happens to break, though the sentence goes on.
                let inOneItem = row.region != last.region && !row.within.isDisjoint(with: last.within)
                if let a = row.region, let b = last.region, a != b, !inOneItem, !row.vertical, !runsOver(last, row), !wrapsOn(last, row, after: group.dropLast().last) { return false }
                if row.vertical {
                    // The next column along: as wide, beside the others, overlapping them down the page.
                    let union = group.dropFirst().reduce(group[0].rect) { $0.union($1.rect) }
                    let w = last.rect.width
                    let apart = max(row.rect.minX - union.maxX, union.minX - row.rect.maxX)
                    // Columns of one paragraph may be set wide apart; two paragraphs with columns of their own stay two.
                    let together = row.region != nil && row.region == last.region
                    if !together, let a = row.region, let b = last.region, [a, b].contains(where: { r in rows.filter { $0.vertical && $0.region == r }.count > 1 }) { return false }
                    return max(w, row.rect.width) / max(min(w, row.rect.width), 1) <= 1.4 && apart < w * (together ? 2 : 0.9)
                        && row.rect.minY < union.maxY && row.rect.maxY > union.minY && abs(row.rect.minY - union.minY) < w * 2
                }
                let h = last.rect.height
                let widest = group.map(\.rect.width).max() ?? 0
                let gap = row.rect.minY - last.rect.maxY
                if runsOver(last, row) { return true }
                let sameRegion = row.region != nil && row.region == last.region
                let leftAligned = abs(row.start - last.start) <= h * 1.2
                let centred = sameRegion && !leftAligned && abs(row.rect.midX - last.rect.midX) <= h * 1.2
                // A name over its address: larger, and a little apart.
                if last.closeSet, gap > h * 0.6, max(h, row.rect.height) / max(min(h, row.rect.height), 1) > 1.12 { return false }
                let ranOn = last.rect.width >= max(widest, row.rect.width) * 0.75
                    && last.text.count >= (last.closeSet ? 16 : 20)
                    && !(last.text.last.map { ".!?。！？:：".contains($0) } ?? false)
                // A wrapped sentence goes on in lower case (or after a comma or hyphen); the next
                // entry of a list starts with a capital. Chinese and Japanese have no case to go by.
                let continues = last.closeSet && row.closeSet || row.text.first?.isLowercase == true
                    || last.text.hasSuffix(",") || last.text.hasSuffix("-")
                // Its boxes for the lines of one paragraph differ by half in some fonts.
                let sameSize = max(h, row.rect.height) / max(min(h, row.rect.height), 1) <= (sameRegion ? 1.7 : inOneItem ? 1.2 : ranOn && continues ? 1.7 : 1.35)
                // Vision saying it's one paragraph stands in for either sign, and for both when
                // the lines are centred (a title over two lines); left-aligned short lines in
                // one of its paragraphs may still be a menu.
                // A long line as wide as its paragraph was wrapped there, even when a sentence
                // happens to end with it.
                let wrapped = row.region != nil && last.region != nil && wrapsOn(last, row, after: group.dropLast().last)
                let carriesOn = centred || wrapped || (sameRegion ? ranOn || continues : inOneItem ? ranOn : ranOn && continues)
                return sameSize && (leftAligned || centred || inOneItem && ranOn && abs(row.rect.minX - last.rect.minX) <= h * 2.2) && carriesOn && gap > -h * 0.3 && gap < h * 0.9
            }
            if let i = groups.lastIndex(where: joins) {
                groups[i].append(row)
            } else {
                groups.append([row])
            }
        }
        return inRows(groups.map { group in
            let rect = group.dropFirst().reduce(group[0].rect) { $0.union($1.rect) }
            if group[0].vertical {
                let columns = group.sorted { $0.rect.maxX > $1.rect.maxX }
                return TextBlock(text: columns.map(\.text).joined(), rect: rect,
                                 lineHeight: columns.map(\.rect.width).reduce(0, +) / CGFloat(columns.count),
                                 lineCount: columns.count, vertical: true)
            }
            var text = group[0].text
            for (previous, row) in zip(group, group.dropFirst()) {
                // Chinese and Japanese lines run on without a space.
                text += (previous.closeSet && row.closeSet ? "" : " ") + row.text
            }
            let lineHeight = group.map(\.rect.height).reduce(0, +) / CGFloat(group.count)
            let angle = group.map(\.angle).reduce(0, +) / CGFloat(group.count)
            var block = TextBlock(text: text, rect: angle == 0 ? rect : Self.turned(rect, by: angle), lineHeight: lineHeight, lineCount: group.count, angle: angle)
            if group.count > 1 {
                block.firstLine = group[0].text
                block.followsBadge = group[0].lead != nil
                if group[0].lead != nil, angle == 0 { block.hang = max(group[0].rect.minX - rect.minX, 0) }
                block.pitch = (group[group.count - 1].rect.midY - group[0].rect.midY) / CGFloat(group.count - 1)
            }
            return block
        })
    }

    /// Blocks in the order they're read: single lines side by side, whose tops differ by a pixel or two, go from left to right.
    /// A label and its value are then next to each other, which tells whoever translates them what they are.
    static func inRows(_ blocks: [TextBlock]) -> [TextBlock] {
        var rows: [[TextBlock]] = []
        for block in blocks.sorted(by: { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }) {
            if let first = rows.last?.first, first.lineCount == 1, block.lineCount == 1, !first.vertical, !block.vertical,
               abs(first.rect.midY - block.rect.midY) < min(first.lineHeight, block.lineHeight) * 0.4 {
                rows[rows.count - 1].append(block)
            } else { rows.append([block]) }
        }
        var ordered = rows.flatMap { $0.sorted { $0.rect.minX < $1.rect.minX } }
        // Paragraphs set downwards follow each other from the right.
        let standing = ordered.indices.filter { ordered[$0].vertical }
        for (i, block) in zip(standing, standing.map { ordered[$0] }.sorted { $0.rect.maxX > $1.rect.maxX }) { ordered[i] = block }
        return ordered
    }

    /// How far all the text of an image is turned, when it is, by the same few degrees; nil when it's straight or goes all ways.
    static func tilt(of lines: [TextRecognizer.Line], size: CGSize) -> CGFloat? {
        let angles = lines.compactMap { angle(ofLong: $0, size: size) }.sorted()
        guard angles.count >= 2 else { return nil }
        let middle = angles[angles.count / 2]
        guard abs(middle) > 0.02, abs(middle) < 0.5, angles.filter({ abs($0 - middle) < 0.02 }).count * 4 >= angles.count * 3 else { return nil }
        return middle
    }

    /// How far a line is turned, when it's long enough to tell: the corners of a short one are uneven by themselves.
    private static func angle(ofLong line: TextRecognizer.Line, size: CGSize) -> CGFloat? {
        guard line.quad.count == 4 else { return nil }
        let p = line.quad.map { CGPoint(x: $0.x * size.width, y: (1 - $0.y) * size.height) }
        guard hypot(p[1].x - p[0].x, p[1].y - p[0].y) > hypot(p[3].x - p[0].x, p[3].y - p[0].y) * 5 else { return nil }
        return atan2(p[1].y - p[0].y, p[1].x - p[0].x)
    }

    /// A box whose middle is turned about the image's corner, itself staying upright.
    static func turned(_ rect: CGRect, by angle: CGFloat) -> CGRect {
        let middle = CGPoint(x: rect.midX, y: rect.midY).applying(CGAffineTransform(rotationAngle: angle))
        return CGRect(x: middle.x - rect.width / 2, y: middle.y - rect.height / 2, width: rect.width, height: rect.height)
    }

    /// Whether a line begins an entry of a list or a note of its own, by its mark or number.
    static func startsEntry(_ text: String) -> Bool {
        text.range(of: #"^(?:[•·‣◦▪☐✓✔※→]|[*\-–—]\s|\d{1,2}[.)]\s)"#, options: .regularExpression) != nil
    }

    // MARK: Drawing

    /// Where a block's translation was drawn and the text it took the place of, so the image
    /// can show the original of the part under the pointer. A block left as it was has an
    /// empty translation.
    public struct Spot: Equatable, Sendable {
        /// The original and its translation, in the image's pixels from the top left, before
        /// turning by `angle` about `pivot`.
        public var rect: CGRect
        public var angle: CGFloat
        public var pivot: CGPoint
        public var original: String
        public var translation: String

        /// The box it covers on the image.
        public var bounds: CGRect { angle == 0 ? rect : rect.applying(turn) }

        public func contains(_ point: CGPoint) -> Bool {
            rect.contains(angle == 0 ? point : point.applying(turn.inverted()))
        }

        private var turn: CGAffineTransform {
            CGAffineTransform(translationX: pivot.x, y: pivot.y).rotated(by: angle).translatedBy(x: -pivot.x, y: -pivot.y)
        }
    }

    /// `image` with each block's letters taken out (what's behind them carries on, see
    /// `Pixels.erase`) and its translation written in its place, the same size as the image. A
    /// missing or empty translation leaves its block as it was.
    public static func render(_ image: CGImage, blocks: [TextBlock], translations: [String], language: String? = nil) -> CGImage? {
        rendered(image, blocks: blocks, translations: translations, language: language)?.image
    }

    /// `render`, with where each translation went. `language` is what the translations are in: Chinese characters have
    /// other shapes in Japanese than in Chinese.
    public static func rendered(_ image: CGImage, blocks read: [TextBlock], translations: [String], language: String? = nil) -> (image: CGImage, spots: [Spot])? {
        let width = image.width, height = image.height
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = Pixels(data: data.assumingMemoryBound(to: UInt8.self), width: width, height: height, bytesPerRow: width * 4)
        // Colours are read before anything is drawn over the image.
        // A box as large as the button the text is on would take the button for its letters.
        let originals = read.map { block -> TextBlock in
            guard let rect = pixels.within(block) else { return block }
            var block = block
            block.rect = rect
            block.lineHeight = min(block.lineHeight, rect.height)
            return block
        }
        let backgrounds = originals.map { pixels.background(around: $0.clear) }
        // A turned line set upright, to be measured as the others are.
        let upright = originals.map { $0.angle != 0 && !$0.vertical ? Pixels.upright($0, in: image) : nil }
        // Where the letters really are and how large, from their ink: Vision's boxes run from about the font size for large
        // letters to nearly twice it for small ones, and a few pixels up, down or to the side. Vertical lines go by their boxes.
        let inks = originals.enumerated().map { i, block -> Pixels.Ink? in
            if block.vertical { return nil }
            guard block.angle != 0 else { return pixels.ink(of: block.clear, background: backgrounds[i]) }
            guard let straight = upright[i], var ink = straight.pixels.ink(of: straight.block, background: straight.pixels.background(around: straight.block)) else { return nil }
            let (dx, dy) = (block.rect.minX - straight.block.rect.minX, block.rect.minY - straight.block.rect.minY)
            ink.left += dx; ink.right += dx; ink.baseline += dy
            return ink
        }
        let measured = originals.enumerated().map { i, block -> TextBlock in
            var sized = block
            if block.vertical {
                sized.lineHeight = block.lineHeight * 0.85
            } else if let ink = inks[i] {
                sized.lineHeight = block.angle != 0 ? min(max(ink.size, block.rect.height * 0.45), block.rect.height * 1.1) : min(max(ink.size, block.lineHeight * 0.45), block.lineHeight * 1.2)
                // The box starts where the first letter does.
                // Nothing is in what is cut off, so that may be more than what is added.
                if block.angle == 0, block.hang == 0, (-sized.lineHeight * 0.6..<sized.lineHeight * 1.2).contains(ink.left - block.rect.minX) {
                    let right = block.lineCount == 1 && (-sized.lineHeight * 1.2..<sized.lineHeight * 0.6).contains(ink.right - block.rect.maxX) ? ink.right : block.rect.maxX
                    // A bracket (【) begins in the middle of its square; the lines under it say where the paragraph does.
                    // Right after a badge, what is a little to the left is the badge.
                    let left = block.lineCount > 1 ? min(ink.left, block.rect.minX) : block.followsBadge ? max(ink.left, block.rect.minX) : ink.left
                    if right > left + 2 { sized.rect = CGRect(x: left, y: block.rect.minY, width: right - left, height: block.rect.height) }
                }
            } else if block.angle != 0 {
                sized.lineHeight = block.rect.height * 0.72
            }
            return sized
        }
        // What the letters of a line stand on. Side by side they stand on the same line, whatever a pixel here and there says.
        var baselines = measured.enumerated().map { i, block -> CGFloat in
            let first = block.lineCount > 1 ? block.rect.minY + (block.rect.height - (block.pitch ?? block.rect.height / CGFloat(block.lineCount)) * CGFloat(block.lineCount - 1)) / 2 : block.rect.midY
            let guess = first + block.lineHeight * 0.36
            guard let ink = inks[i], abs(ink.baseline - guess) < block.lineHeight * 0.4 else { return guess }
            return ink.baseline
        }
        let found = baselines
        for i in measured.indices where measured[i].angle == 0 && !measured[i].vertical {
            let row = measured.indices.filter { measured[$0].angle == 0 && !measured[$0].vertical && abs(found[$0] - found[i]) <= max(1.5, min(measured[$0].lineHeight, measured[i].lineHeight) * 0.14) }.map { found[$0] }.sorted()
            baselines[i] = row[row.count / 2]
        }
        var colours = measured.enumerated().map { i, block -> Colours in
            var colours = pixels.colours(around: block.clear)
            if let straight = upright[i] {
                straight.block.lineHeight = block.lineHeight
                // Across its corners there's more of what's around it than of its letters.
                colours = straight.pixels.colours(around: straight.block)
            }
            return colours
        }
        evenOutWeights(of: measured, colours: &colours)
        // Text of one kind is set in one size.
        let kinds = Self.kinds(of: measured, colours: colours)
        var blocks = evenedOut(measured, kinds: kinds)
        // Buttons side by side are of one size, whatever their colours.
        let sizes = blocks.map(\.lineHeight)
        for i in blocks.indices where blocks[i].lineCount == 1 && blocks[i].angle == 0 && !blocks[i].vertical {
            let row = blocks.indices.filter { blocks[$0].lineCount == 1 && blocks[$0].angle == 0 && !blocks[$0].vertical && baselines[$0] == baselines[i] && max(sizes[$0], sizes[i]) < min(sizes[$0], sizes[i]) * 1.2 }.map { sizes[$0] }.sorted()
            blocks[i].lineHeight = row[(row.count - 1) / 2]
        }

        /// Whether a paragraph may run on into the space under its block.
        func isFree(_ space: CGRect, _ block: TextBlock) -> Bool {
            !blocks.contains { $0.text != block.text && $0.bounds.intersects(space) } && pixels.isEmpty(space, background: pixels.background(around: block))
        }
        // Where a line starts is read a few pixels off now and then: those of one column start together.
        let lefts = blocks.map { block -> CGFloat in
            guard block.angle == 0, !block.vertical else { return block.rect.minX }
            let column = blocks.filter { $0.angle == 0 && !$0.vertical && abs($0.rect.minX - block.rect.minX) <= max(2, min(block.lineHeight, $0.lineHeight) * 0.2) }.map(\.rect.minX).sorted()
            return column[column.count / 2]
        }
        func aligned(_ i: Int) -> TextBlock {
            var block = blocks[i]
            block.rect = CGRect(x: lefts[i], y: block.rect.minY, width: block.rect.maxX - lefts[i], height: block.rect.height)
            return block
        }
        func onTwoLines(_ i: Int, _ text: String, room: CGFloat, side: Side, largest: CGFloat = .infinity) -> Placed? {
            placeWrapped(text, over: side == .left ? aligned(i) : blocks[i], baseline: baselines[i], room: room, side: side, hand: Hand(colours[i], language: language), largest: largest) { space in
                !blocks.contains { $0 != blocks[i] && $0.bounds.intersects(space) } && pixels.isEmpty(space, background: colours[i].background)
            }
        }
        let pageLeft = max(blocks.map(\.bounds.minX).min() ?? 0, 0)
        var placed: [Int: Placed] = [:]
        var fits: [Int: (room: CGFloat, tallest: CGFloat, side: Side)] = [:]
        var wrapped: Set<Int> = []
        // Which edge each line keeps, and what is beside it.
        let beside = blocks.map { block -> (previous: Int?, next: Int?, start: CGFloat, edge: CGFloat, button: CGRect?, side: Side) in
            guard block.angle == 0, !block.vertical else { return (nil, nil, 0, CGFloat(width), nil, .left) }
            let background = pixels.background(around: block)
            let row = blocks.indices.filter { blocks[$0] != block && blocks[$0].bounds.minY < block.rect.maxY && blocks[$0].bounds.maxY > block.rect.minY }
            let next = row.filter { blocks[$0].bounds.minX >= block.rect.maxX - 1 }.min { blocks[$0].bounds.minX < blocks[$1].bounds.minX }
            let previous = row.filter { blocks[$0].bounds.maxX <= block.rect.minX + 1 }.max { blocks[$0].bounds.maxX < blocks[$1].bounds.maxX }
            let start = pixels.edge(of: block, background: background, toTheLeft: true), edge = pixels.edge(of: block, background: background), button = pixels.button(around: block)
            let side = block.followsBadge ? .left : Self.side(of: block, among: blocks.filter { $0 != block }, button: button, width: CGFloat(width),
                                 gaps: (block.rect.minX - max(previous.map { blocks[$0].bounds.maxX } ?? 0, start), min(next.map { blocks[$0].bounds.minX } ?? CGFloat(width), edge) - block.rect.maxX))
            return (previous, next, start, edge, button, side)
        }
        for (i, block) in blocks.enumerated() where i < translations.count {
            let text = translations[i].trimmingCharacters(in: .whitespacesAndNewlines)
            // Said the same in both: the original's own letters stay.
            guard !text.isEmpty, text != block.text else { continue }
            let hand = Hand(colours[i], language: language)
            // On a label or a sticker it stays in the middle, and on it.
            let sticker = upright[i].flatMap { $0.pixels.button(around: $0.block) }.map { $0.width - block.lineHeight * 0.6 }
            if block.vertical || block.angle != 0 {
                placed[i] = placeTurned(text, over: block, baseline: baselines[i], hand: hand, sticker: sticker)
                continue
            }
            let others = blocks.filter { $0 != block }
            func overlapsColumn(_ other: TextBlock) -> Bool {
                other.bounds.minX < block.rect.maxX && other.bounds.maxX > block.rect.minX
            }
            // How far right it may run: to the next block on its row, the edge of what it sits
            // on (a button, a box), or the image's edge.
            let (_, _, start, edge, button, side) = beside[i]
            // Where both grow into the space between them (the tabs of a page, each around its middle), each has half of it.
            let next = beside[i].next.map { j in
                side != .right && beside[j].side != .left ? (blocks[j].bounds.minX + block.rect.maxX) / 2 : blocks[j].bounds.minX
            }
            let previous = beside[i].previous.map { j in
                side != .left && beside[j].side != .right ? (blocks[j].bounds.maxX + block.rect.minX) / 2 : blocks[j].bounds.maxX
            }
            let left = max(previous ?? 0, side == .centre ? button?.minX ?? start : start) + block.lineHeight * 0.5
            // A line that runs on keeps as much of a margin as there is on its left.
            let margin = side == .left ? CGFloat(width) - min(pageLeft, block.lineHeight * 2.5) + block.lineHeight * 0.5 : CGFloat(width)
            let right = min(next ?? CGFloat(width), side == .centre ? button?.maxX ?? edge : edge, margin) - block.lineHeight * 0.5
            let room: CGFloat
            switch side {
            case .left: room = max(right - block.rect.minX, block.rect.width)
            case .right: room = max(block.rect.maxX - left, block.rect.width)
            case .centre: room = max(2 * min(block.rect.midX - left, right - block.rect.midX), block.rect.width)
            }
            // How tall a line may be without reaching the lines above and below it: the distance
            // between the middles of neighbouring lines, which is even down a list where
            // Vision's boxes aren't.
            let pitches = others.filter { overlapsColumn($0) && abs($0.bounds.midY - block.rect.midY) > block.lineHeight * 0.5 }
                .map { abs($0.bounds.midY - block.rect.midY) }
            let tallest = max(min(block.lineHeight * 1.6, pitches.min() ?? .greatestFiniteMagnitude), block.lineHeight * 0.9)
            fits[i] = (room, tallest, side)
            // A sentence too long for its line goes on to a second one where there's nothing under it, or a label over two
            // lines in the middle of its cell or bubble, rather than shrinking to a size that's hard to read.
            if block.lineCount == 1, let twoLines = onTwoLines(i, text, room: room, side: side) {
                placed[i] = twoLines
                wrapped.insert(i)
                continue
            }
            placed[i] = place(text, over: side == .left ? aligned(i) : block, baseline: baselines[i], room: room, tallest: tallest, hand: hand, side: side, isFree: isFree)
        }
        // What is of one kind comes out in one size: the smallest any of it needed, as long as that is hardly smaller than the
        // original. One that needs to be smaller still is so by itself, rather than making all the others hard to read.
        for kind in Set(kinds) {
            let ones = placed.keys.filter { kinds[$0] == kind && fits[$0] != nil && !wrapped.contains($0) }
            guard let own = ones.map({ blocks[$0].lineHeight }).max(), let size = ones.compactMap({ placed[$0]?.size }).filter({ $0 >= own * 0.84 }).min() else { continue }
            for i in ones {
                guard let item = placed[i], item.size > size, let fit = fits[i] else { continue }
                placed[i] = place(translations[i].trimmingCharacters(in: .whitespacesAndNewlines), over: fit.side == .left ? aligned(i) : blocks[i], baseline: baselines[i], room: fit.room, tallest: fit.tallest, hand: Hand(colours[i], language: language),
                                  side: fit.side, size: size, isFree: isFree)
            }
            // Those on two lines are no larger than the rest.
            for i in wrapped where kinds[i] == kind {
                guard let item = placed[i], item.size > size, let fit = fits[i],
                      let smaller = onTwoLines(i, translations[i].trimmingCharacters(in: .whitespacesAndNewlines), room: fit.room, side: fit.side, largest: size) else { continue }
                placed[i] = smaller
            }
        }

        // So do the paragraphs of a page set downwards.
        let standing = placed.keys.filter { blocks[$0].vertical && blocks[$0].lineCount > 1 && !isCloseSet(translations[$0]) }
        for i in standing {
            let size = standing.filter { max(blocks[$0].lineHeight, blocks[i].lineHeight) < min(blocks[$0].lineHeight, blocks[i].lineHeight) * 1.2 }.compactMap { placed[$0]?.size }.min()
            if let size, let own = placed[i]?.size, own > size {
                placed[i] = placeTurned(translations[i].trimmingCharacters(in: .whitespacesAndNewlines), over: blocks[i], baseline: baselines[i], hand: Hand(colours[i], language: language), size: size)
            }
        }

        // Every block's letters out first, then every text, so no erasing takes out another's text.
        // Lines that stay keep all of their letters, however close.
        let staying = blocks.compactMap(\.badge) + blocks.indices.filter { placed[$0] == nil && blocks[$0].angle == 0 }.map { blocks[$0].rect.insetBy(dx: 0, dy: blocks[$0].rect.height * 0.08) }
        for i in placed.keys { pixels.erase(blocks[i], as: originals[i].rect, keeping: staying) }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        for item in placed.values { item.draw(ctx) }
        NSGraphicsContext.restoreGraphicsState()
        guard let made = ctx.makeImage() else { return nil }
        // Blocks left as they were (already in the target, a code, a number) get one too, so
        // every text read on the image can be copied from it.
        let spots = blocks.indices.map { i in
            let pad = (dx: -blocks[i].lineHeight * 0.2, dy: -blocks[i].lineHeight * 0.15)
            guard let item = placed[i] else {
                let rect = originals[i].rect
                return Spot(rect: rect.insetBy(dx: pad.dx, dy: pad.dy), angle: originals[i].angle,
                            pivot: CGPoint(x: rect.midX, y: rect.midY), original: originals[i].text, translation: "")
            }
            return Spot(rect: item.area.insetBy(dx: pad.dx, dy: pad.dy), angle: item.angle, pivot: item.pivot,
                        original: originals[i].text, translation: translations[i].trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (made, spots)
    }

    /// Lines of a list or column (one under another, starting at the same place, about the same size), and text of one kind
    /// anywhere on the image, given the same height, the middle of theirs, so their translations come out the same
    /// size: Vision's boxes for lines of one size vary, more so for small letters.
    static func evenedOut(_ blocks: [TextBlock], kinds: [Int]? = nil) -> [TextBlock] {
        let lists = kinds ?? listGroups(blocks)
        return blocks.enumerated().map { i, block in
            guard kinds != nil || block.lineCount == 1, block.angle == 0, !block.vertical else { return block }
            // A long text says more surely how large it is than a word.
            let peers = blocks.indices.filter { lists[$0] == lists[i] && blocks[$0].angle == 0 && !blocks[$0].vertical }
                .flatMap { j in Array(repeating: blocks[j].lineHeight, count: 1 + min(blocks[j].text.count / 12, 6)) }.sorted()
            var evened = block
            evened.lineHeight = peers[peers.count / 2]
            return evened
        }
    }

    /// How heavy letters are is told from a few of them, and comes out differently for lines set alike. One that isn't plainly
    /// bold or plainly regular goes by the others in its row (a table's head), or by those of its colour and size.
    static func evenOutWeights(of blocks: [TextBlock], colours: inout [Colours]) {
        let before = colours
        // A word of a few letters says little by itself.
        func isPlain(_ i: Int) -> Bool { before[i].weight > (blocks[i].text.count < 5 && !isCloseSet(blocks[i].text) ? 1.2 : 0.7) || before[i].weight < 0.12 }
        func average(_ those: [Int]) -> CGFloat { those.reduce(0) { $0 + min(max(before[$1].weight, 0), 1) } / CGFloat(max(those.count, 1)) }
        for i in blocks.indices {
            // Down a column the strokes can't be told as surely, and across several hardly at all.
            if blocks[i].vertical { colours[i].bold = blocks[i].lineCount == 1 && before[i].weight > 0.7; continue }
            let alike = blocks.indices.filter { j in
                !blocks[j].vertical && before[j].isLike(before[i]) && max(blocks[i].lineHeight, blocks[j].lineHeight) / max(min(blocks[i].lineHeight, blocks[j].lineHeight), 1) < 1.12
            }
            let row = alike.filter { blocks[$0].lineCount == 1 && blocks[i].lineCount == 1 && blocks[$0].angle == 0 && blocks[i].angle == 0 && abs(blocks[$0].rect.midY - blocks[i].rect.midY) < blocks[i].lineHeight * 0.4 }
            if row.count >= 3 {
                // The cells of a row are of one weight; at most its first is a heading. So are rows set alike under each other: the
                // prices of a shop.
                let rows = alike.filter { j in
                    blocks[j].lineCount == 1 && blocks[j].angle == 0 && abs(blocks[j].lineHeight - blocks[i].lineHeight) < blocks[i].lineHeight * 0.07
                        && row.contains { abs(blocks[$0].rect.minX - blocks[j].rect.minX) < blocks[i].lineHeight * 0.3 && abs(before[$0].weight - before[j].weight) < 0.6 }
                }
                let all = average(Array(Set(row + rows)))
                if all > 0.4 { colours[i].bold = before[i].weight > -0.1; continue }
                if all < 0.3 { colours[i].bold = before[i].weight > 0.85; continue }
            }
            // The only heavy one among lines that start where it does was read wrongly.
            let list = alike.filter { abs(blocks[$0].rect.minX - blocks[i].rect.minX) < blocks[i].lineHeight * 0.3 }
            if list.count >= 4, before[i].weight < 0.85, list.allSatisfy({ $0 == i || before[$0].weight < 0.4 }) { colours[i].bold = false; continue }
            // Nor are they told apart by a little: a blurred picture reads each of them somewhere between the two.
            let weights = list.map { min(max(before[$0].weight, 0), 1) }
            if list.count >= 3, weights.max()! - weights.min()! < 0.7 { colours[i].bold = average(list) > 0.45; continue }
            guard !isPlain(i) else { colours[i].bold = before[i].weight > 0.4; continue }
            let others = alike.filter { $0 != i }
            // One that is rather regular isn't made bold by headings a little larger.
            let weight = row.count >= 2 ? average(row) : others.isEmpty || before[i].weight < 0.45 ? min(before[i].weight, others.isEmpty ? 1 : 0.45) : (before[i].weight + average(others)) / 2
            colours[i].bold = weight > (others.isEmpty ? Colours.boldFrom : row.count >= 2 ? 0.44 : 0.5)
        }
    }

    /// Which blocks are set alike, by number: the same colour and weight, and about the same size. The messages of a chat, the
    /// points of a slide and the paragraphs of an article are one kind each, wherever they are.
    static func kinds(of blocks: [TextBlock], colours: [Colours]) -> [Int] {
        var kinds = Array(blocks.indices), firsts: [Int] = []
        for i in blocks.indices.sorted(by: { blocks[$0].lineHeight < blocks[$1].lineHeight }) where blocks[i].angle == 0 && !blocks[i].vertical {
            if let first = firsts.last(where: { blocks[i].lineHeight <= blocks[$0].lineHeight * 1.13 && colours[i].bold == colours[$0].bold && colours[i].isLike(colours[$0]) }) {
                kinds[i] = first
            } else { firsts.append(i) }
        }
        return kinds
    }

    /// Which list each block belongs to, by number: single lines one after another down the
    /// image (no more than about two lines apart), starting in the same place, about the same
    /// size. A paragraph, or a line on its own, is a list of one.
    static func listGroups(_ blocks: [TextBlock]) -> [Int] {
        var group = Array(blocks.indices)
        func root(_ i: Int) -> Int { group[i] == i ? i : root(group[i]) }
        let straight = { (i: Int) in blocks[i].lineCount == 1 && blocks[i].angle == 0 && !blocks[i].vertical }
        for i in blocks.indices where straight(i) {
            for j in blocks.indices where j > i && straight(j) {
                let a = blocks[i], b = blocks[j]
                let h = max(a.lineHeight, b.lineHeight)
                guard abs(a.rect.minX - b.rect.minX) <= h, abs(a.rect.midY - b.rect.midY) <= h * 2.2,
                      h / max(min(a.lineHeight, b.lineHeight), 1) <= 1.35 else { continue }
                group[root(j)] = root(i)
            }
        }
        return blocks.indices.map(root)
    }

    /// The edge a line keeps when its translation is longer or shorter.
    enum Side { case left, right, centre }

    /// Which edge a line was set by: its own left edge when a line near it starts there too, the
    /// middle of its button, its right edge when lines near it end there (as labels beside a
    /// form's fields, or values down a list), or the middle it shares with a line near it.
    /// `width` is the image's, `gaps` how much room there is on either side of it.
    static func side(of block: TextBlock, among others: [TextBlock], button: CGRect?, width: CGFloat? = nil, gaps: (left: CGFloat, right: CGFloat)? = nil) -> Side {
        guard block.lineCount == 1 else { return .left }
        let h = block.lineHeight
        // A sentence that fills its bubble is no button's label: the other messages start at the left.
        let button = (isCloseSet(block.text) ? block.rect.width > h * 10.5 : block.text.count > 26) ? nil : button
        // Plainly in the middle of a button, whatever happens to start above it.
        if let button, abs((block.rect.minX - button.minX) - (button.maxX - block.rect.maxX)) <= max(h * 0.25, 4) { return .centre }
        let near = others.filter {
            $0.angle == 0 && !$0.vertical && abs($0.rect.midY - block.rect.midY) < h * 8 && abs($0.rect.midY - block.rect.midY) > h * 0.5
        }
        let slack = h * 0.4
        // Something larger further away that happens to end at the same place says nothing about this one.
        func isOfItsList(_ other: TextBlock) -> Bool {
            max(other.lineHeight, h) <= min(other.lineHeight, h) * 1.3 || abs(other.rect.midY - block.rect.midY) < h * 3
        }
        // Values down the right edge of a list may be equally wide (有効, 標準) and share both edges: nothing is to their right, and
        // a long way to their left is the label.
        let starts = near.filter { abs($0.rect.minX - block.rect.minX) < slack }.count, ends = near.filter { abs($0.rect.maxX - block.rect.maxX) < slack && isOfItsList($0) }.count
        if let gaps, ends > 0, ends >= starts, gaps.right < h * 4, gaps.right < gaps.left * 0.5 { return .right }
        if near.contains(where: { abs($0.rect.minX - block.rect.minX) < slack && abs($0.rect.maxX - block.rect.maxX) > slack }) { return .left }
        if button != nil { return .centre }
        if gaps.map({ $0.left > $0.right * 0.5 }) ?? true, near.contains(where: { abs($0.rect.maxX - block.rect.maxX) < slack && abs($0.rect.minX - block.rect.minX) > h * 0.5 && isOfItsList($0) }) { return .right }
        let sharing = near.filter { abs($0.rect.midX - block.rect.midX) < h * 0.3 && abs($0.rect.midY - block.rect.midY) < h * 4
            && abs($0.rect.minX - block.rect.minX) > h * 0.5 }
        // One line with the same middle may be chance (a title over a table with a cell under it), unless it's the image's own.
        if sharing.count > 1 || !sharing.isEmpty && width.map({ abs(block.rect.midX - $0 / 2) < max($0 * 0.03, h) }) ?? true { return .centre }
        return .left
    }

    /// A translation laid out over its block, ready to draw.
    private struct Placed {
        var size: CGFloat
        /// What the original and the translation cover, before turning by `angle` about `pivot`.
        var area: CGRect
        var angle: CGFloat = 0
        var pivot: CGPoint = .zero
        var draw: (CGContext) -> Void
    }

    /// How a translation is written: its colour, weight, and the shapes its language gives to Chinese characters.
    private struct Hand {
        let colour: CGColor, bold: Bool, language: String?

        init(_ colours: Colours, language: String?) { (colour, bold, self.language) = (colours.text, colours.bold, language) }

        /// The system's font, with the language's own for what it doesn't have. Left to itself macOS takes the first of the
        /// user's languages, which writes Japanese with Chinese shapes, or some of its characters in another weight.
        func font(_ size: CGFloat) -> NSFont {
            let font = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
            let name: String
            switch language.map({ Translator.normalized($0) ?? $0 }) {
            case "ja"?: name = bold ? "HiraginoSans-W6" : "HiraginoSans-W3"
            case let code? where code.hasPrefix("zh-Hant") || code == "zh-TW" || code == "zh-HK": name = bold ? "PingFangTC-Semibold" : "PingFangTC-Regular"
            case let code? where code.hasPrefix("zh"): name = bold ? "PingFangSC-Semibold" : "PingFangSC-Regular"
            case "ko"?: name = bold ? "AppleSDGothicNeo-Bold" : "AppleSDGothicNeo-Regular"
            default: return font
            }
            return NSFont(descriptor: font.fontDescriptor.addingAttributes([.cascadeList: [NSFontDescriptor(name: name, size: size)]]), size: size) ?? font
        }

        private func string(_ text: String, _ size: CGFloat) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [.font: font(size), NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour])
        }

        func line(_ text: String, _ size: CGFloat) -> CTLine { CTLineCreateWithAttributedString(string(text, size)) }

        func width(_ text: String, _ size: CGFloat) -> CGFloat { Self.width(line(text, size)) }

        static func width(_ line: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)) }

        /// How far the lines after the first go in: as far as the words after a bullet.
        func indent(_ text: String, _ size: CGFloat) -> CGFloat {
            guard let first = text.first, "•・●■◆※*–-".contains(first), text.dropFirst().first == " " else { return 0 }
            return CGFloat(CTLineGetTypographicBounds(line(String(text.prefix(2)), size), nil, nil, nil))
        }

        /// `text` over as many lines as it takes in `width`, the first `hang` shorter.
        func wrapped(_ text: String, _ size: CGFloat, in width: CGFloat, hang: CGFloat = 0) -> [CTLine] {
            let indent = indent(text, size)
            let setter = CTTypesetterCreateWithAttributedString(string(text, size)), length = (text as NSString).length
            var lines: [CTLine] = [], start = 0
            while start < length {
                let count = max(CTTypesetterSuggestLineBreak(setter, start, Double(start == 0 ? max(width - hang, size * 3) : width - indent)), 1)
                lines.append(CTTypesetterCreateLine(setter, CFRange(location: start, length: count)))
                start += count
            }
            return lines
        }

        /// Draws a line standing on `baseline`, in a context whose y goes down.
        static func draw(_ line: CTLine, x: CGFloat, baseline: CGFloat, squeeze: CGFloat = 1, in ctx: CGContext) {
            ctx.saveGState()
            ctx.translateBy(x: x, y: baseline)
            ctx.scaleBy(x: squeeze, y: -1)
            ctx.textMatrix = .identity
            ctx.textPosition = .zero
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
    }

    /// Lays out a translation, standing on the line the original stood on (`baseline`, of its first line). A line stays one line, as
    /// large as the original, then smaller (to fit `room` across and `tallest` down), never onto what's around it, and hardly
    /// ever narrower: squeezed letters look wrong beside the others. A paragraph wraps within its own width, its lines as far
    /// apart as the original's; with more lines than that, closer, then on into empty space under it, then smaller.
    private static func place(_ text: String, over block: TextBlock, baseline: CGFloat?, room: CGFloat, tallest: CGFloat,
                              hand: Hand, side: Side = .left, size given: CGFloat? = nil, isFree: (CGRect, TextBlock) -> Bool = { _, _ in false }) -> Placed {
        let text = text.replacingOccurrences(of: "\n", with: " ")
        // `lineHeight` is the font size found from the ink (see `Pixels.ink`).
        var size = given ?? block.lineHeight

        if block.lineCount == 1 {
            let baseline = baseline ?? block.rect.midY + size * 0.36
            if given == nil {
                size = min(size, tallest / 1.2)
                let natural = hand.width(text, size)
                if natural > room { size = max(size * room / natural, min(block.lineHeight * 0.45, 6)) }
            }
            var line = hand.line(text, size), natural = Hand.width(line)
            // Letters aren't quite in step with the size.
            while given == nil, natural > room * 1.005, size > 4 { size *= 0.98; line = hand.line(text, size); natural = Hand.width(line) }
            let squeeze = natural > room ? max(room / natural, 0.94) : 1
            let width = natural * squeeze
            let x: CGFloat
            switch side {
            case .left: x = block.rect.minX
            case .right: x = block.rect.maxX - width
            case .centre: x = block.rect.midX - width / 2
            }
            // Much smaller letters stand in the middle of where the original's were, not at their foot.
            let foot = baseline - max(block.lineHeight * 0.85 - size, 0) * 0.36
            return Placed(size: size, area: block.rect.union(CGRect(x: x, y: foot - size, width: width, height: size * 1.25))) { ctx in
                Hand.draw(line, x: x, baseline: foot, squeeze: squeeze, in: ctx)
            }
        }

        let count = CGFloat(block.lineCount), pitch = block.pitch ?? block.rect.height / count
        size = min(size, pitch / 1.12)
        let first = baseline ?? block.rect.minY + (block.rect.height - pitch * (count - 1)) / 2 + size * 0.36
        var width = block.rect.width
        // The longest word, which mustn't be broken in two: a narrow block (a column of
        // vertical writing, say) shrinks its translation until that fits across.
        // Chinese and Japanese wrap between any two characters: no word to keep whole.
        let longest = isCloseSet(text) ? "" : text.components(separatedBy: .whitespacesAndNewlines).max { $0.count < $1.count } ?? ""
        /// The lines at a size and how far apart they are, when there's room for them.
        func fitted(_ size: CGFloat, runsOn: Bool) -> (lines: [CTLine], pitch: CGFloat)? {
            guard hand.width(longest, size) <= width else { return nil }
            let lines = hand.wrapped(text, size, in: width, hang: block.hang), more = CGFloat(lines.count - 1), tall = pitch * (count - 1)
            if more <= count - 1 { return (lines, pitch) }
            let closer = (tall + size * 0.3) / more
            // Evenly as far apart as they were, if they may run on; closer only when they can't.
            for wanted in [min(pitch, size * 1.8), min(pitch, size * 1.35)] where runsOn {
                let over = more * wanted - tall
                if over <= size * 3.8, isFree(CGRect(x: block.rect.minX, y: block.rect.maxY + size * 0.25, width: width, height: max(over, 1)), block) { return (lines, wanted) }
            }
            return closer >= size * 1.2 ? (lines, closer) : nil
        }
        let smallest = max(block.lineHeight * 0.5, 6)
        var laid = fitted(size, runsOn: true)
        if laid == nil, room > width {
            // A little wider before it's made smaller.
            width = min(room, width * 1.12)
            laid = fitted(size, runsOn: true)
        }
        while laid == nil, size > smallest {
            size = max(size * 0.95, smallest)
            laid = fitted(size, runsOn: size < block.lineHeight * 0.9)
        }
        if laid == nil, room > width {
            width = room
            laid = fitted(size, runsOn: true)
        }
        let made = laid ?? (hand.wrapped(text, size, in: width, hang: block.hang), size * 1.2)
        let frame = CGRect(x: block.rect.minX, y: first - size, width: width, height: made.pitch * CGFloat(made.lines.count - 1) + size * 1.3)
        return Placed(size: size, area: block.rect.union(frame)) { ctx in
            let indent = hand.indent(text, size)
            for (i, line) in made.lines.enumerated() { Hand.draw(line, x: frame.minX + (i > 0 ? indent : block.hang), baseline: first + CGFloat(i) * made.pitch, in: ctx) }
        }
    }

    /// A line's translation over two lines when it would otherwise have to shrink much: the first in the original's place where
    /// the space below is empty, else the two around it where there's room above and below (a table's cell, a chat bubble);
    /// nil when it needn't or can't.
    private static func placeWrapped(_ text: String, over block: TextBlock, baseline: CGFloat, room: CGFloat, side: Side, hand: Hand,
                                     largest: CGFloat = .infinity, isFree: (CGRect) -> Bool) -> Placed? {
        let string = text.replacingOccurrences(of: "\n", with: " ")
        guard string.contains(" ") || isCloseSet(string), hand.width(string, block.lineHeight * 0.85) > room else { return nil }
        let longest = isCloseSet(string) ? "" : string.components(separatedBy: " ").max { $0.count < $1.count } ?? ""
        for share in [1, 0.94, 0.88, 0.82, 0.76, 0.7, 0.64] as [CGFloat] {
            let size = min(block.lineHeight * share, largest)
            var pitch = size * 1.4
            guard hand.width(longest, size) <= room else { continue }
            var lines = hand.wrapped(string, size, in: room)
            guard lines.count == 2 else { continue }
            // Two lines of about the same length rather than a full one and a word.
            var width = room
            while width > room * 0.5 {
                let narrower = hand.wrapped(string, size, in: width * 0.94)
                guard narrower.count == 2, hand.width(longest, size) <= width * 0.94, side != .left || string.count < 30 else { break }
                (lines, width) = (narrower, width * 0.94)
            }
            let widths = lines.map(Hand.width), indent = side == .left ? hand.indent(string, size) : 0, widest = max(widths[0], widths[1] + indent)
            func x(_ width: CGFloat) -> CGFloat {
                switch side {
                case .left: block.rect.minX
                case .right: block.rect.maxX - width
                case .centre: block.rect.midX - width / 2
                }
            }
            func placed(from first: CGFloat) -> Placed {
                Placed(size: size, area: block.rect.union(CGRect(x: x(widest), y: first - size, width: widest, height: pitch + size * 1.3))) { ctx in
                    for (i, line) in lines.enumerated() { Hand.draw(line, x: x(widths[i]) + (i > 0 ? indent : 0), baseline: first + CGFloat(i) * pitch, in: ctx) }
                }
            }
            func space(_ from: CGFloat, _ to: CGFloat) -> CGRect { CGRect(x: x(widest), y: from, width: widest, height: max(to - from, 1)) }
            let under = block.rect.maxY + 1, over = block.rect.minY - 1
            if side == .left, string.count >= 30, isFree(space(under, baseline + pitch + size * 0.4)) { return placed(from: baseline) }
            pitch = size * 1.25
            let first = baseline - pitch / 2
            if isFree(space(min(first - size, over - 1), over)), isFree(space(under, max(first + pitch + size * 0.4, under + 1))) { return placed(from: first) }
        }
        return nil
    }

    /// Lays out the translation of a turned line or of vertical Chinese or Japanese. A turned
    /// line's translation is turned the same way. Vertical text is translated into vertical
    /// text when the translation is Chinese or Japanese; else a single column's translation
    /// runs down it, turned (as on a book's spine), and columns side by side get a paragraph
    /// across their area.
    private static func placeTurned(_ text: String, over block: TextBlock, baseline: CGFloat, hand: Hand, sticker: CGFloat? = nil, size: CGFloat? = nil) -> Placed {
        if block.vertical, isCloseSet(text) { return placeVertical(text, over: block, hand: hand) }
        var frame = block
        if block.vertical {
            if block.lineCount == 1, block.rect.height > block.rect.width * 2.5 {
                let r = block.rect
                frame.rect = CGRect(x: r.midX - r.height / 2, y: r.midY - r.width / 2, width: r.height, height: r.width)
                frame.angle = .pi / 2
            } else {
                frame.lineCount = max(2, Int((block.rect.height / (block.lineHeight * 1.25)).rounded()))
                frame.pitch = nil
                // Into some of the space between it and the next paragraph: words need more room across than characters do.
                frame.rect = block.rect.insetBy(dx: -block.lineHeight * 0.3, dy: 0)
            }
        }
        let laid = place(text, over: frame, baseline: block.vertical ? nil : baseline, room: sticker ?? frame.rect.width * (frame.lineCount == 1 ? 1.15 : 1), tallest: frame.rect.height * 1.1, hand: hand, side: sticker != nil ? .centre : .left, size: size)
        guard frame.angle != 0 else { return laid }
        let centre = CGPoint(x: frame.rect.midX, y: frame.rect.midY)
        return Placed(size: laid.size, area: laid.area.union(frame.rect), angle: frame.angle, pivot: centre) { ctx in
            ctx.saveGState()
            ctx.translateBy(x: centre.x, y: centre.y)
            ctx.rotate(by: frame.angle)
            ctx.translateBy(x: -centre.x, y: -centre.y)
            laid.draw(ctx)
            ctx.restoreGState()
        }
    }

    /// Chinese or Japanese text, written in columns from the right, as large as fits the block.
    private static func placeVertical(_ text: String, over block: TextBlock, hand: Hand) -> Placed {
        // A column takes a little more than its letters' width (the font's line spacing).
        let area = block.rect.insetBy(dx: -block.lineHeight * 0.3, dy: 0)
        func frame(_ size: CGFloat) -> CTFrame {
            let string = NSAttributedString(string: text.replacingOccurrences(of: "\n", with: ""), attributes: [
                .font: hand.font(size), .foregroundColor: NSColor(cgColor: hand.colour) ?? .black,
                .verticalGlyphForm: true,
            ])
            let setter = CTFramesetterCreateWithAttributedString(string)
            let attributes = [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] as CFDictionary
            return CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: area, transform: nil), attributes)
        }
        let length = text.replacingOccurrences(of: "\n", with: "").utf16.count
        var size = block.lineHeight
        var laid = frame(size)
        while CTFrameGetVisibleStringRange(laid).length < length, size > 6 {
            size = max(size * 0.92, 6)
            laid = frame(size)
        }
        let r = block.rect
        return Placed(size: size, area: r) { ctx in
            // Core Text draws with y going up; the image context's y goes down.
            ctx.saveGState()
            ctx.translateBy(x: 0, y: r.minY + r.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textMatrix = .identity
            CTFrameDraw(laid, ctx)
            ctx.restoreGState()
        }
    }

    /// Mostly Chinese or Japanese characters, which can be written in columns.
    static func isCloseSet(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter { $0.properties.isAlphabetic }
        let cjk = letters.filter { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) }
        return !letters.isEmpty && cjk.count * 2 >= letters.count
    }

    struct Colours {
        /// The same colour to the eye.
        func isLike(_ other: Colours) -> Bool {
            guard let a = text.components, let b = other.text.components, a.count >= 3, b.count >= 3 else { return false }
            return sqrt(pow(a[0] - b[0], 2) + pow(a[1] - b[1], 2) + pow(a[2] - b[2], 2)) < 0.22
        }

        var background: CGColor
        var text: CGColor
        /// The letters cover a lot of their area, as bold ones do.
        var bold: Bool
        /// How heavy they are: 0 as regular ones, 1 as bold ones.
        var weight: CGFloat = 0
        static let boldFrom: CGFloat = 0.38
    }

    /// Reads colours from the image's pixels (row 0 at the top).
    struct Pixels {
        /// A turned block drawn upright with a little around it, and where it is there. It keeps its memory as long as it's held.
        final class Upright {
            let pixels: Pixels
            var block: TextBlock
            private let context: CGContext
            init(_ pixels: Pixels, _ block: TextBlock, _ context: CGContext) { (self.pixels, self.block, self.context) = (pixels, block, context) }
        }

        static func upright(_ block: TextBlock, in image: CGImage) -> Upright? {
            let around = max(4, block.rect.height * 2), w = Int(block.rect.width + 2 * around), h = Int(block.rect.height + 2 * around)
            guard w > 0, h > 0, w * h < 20_000_000, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = ctx.data else { return nil }
            ctx.interpolationQuality = .high
            // Here y goes up: the image's middle of the block to the middle, turned back.
            ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
            ctx.rotate(by: block.angle)
            ctx.translateBy(x: -block.rect.midX, y: -(CGFloat(image.height) - block.rect.midY))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            var straight = block
            straight.angle = 0
            straight.rect = CGRect(x: around, y: around, width: block.rect.width, height: block.rect.height)
            return Upright(Pixels(data: data.assumingMemoryBound(to: UInt8.self), width: w, height: h, bytesPerRow: w * 4), straight, ctx)
        }

        /// Where a line's letters are: how large, what they stand on, and where they start and end.
        struct Ink { var size: CGFloat, baseline: CGFloat, left: CGFloat, right: CGFloat }

        func fontSize(of block: TextBlock, background: CGColor) -> CGFloat? { ink(of: block, background: background)?.size }

        /// The ink of a block's first line. Its font size comes from how tall it is and how tall its letters are for their size.
        /// Nil when there's too little ink to tell.
        func ink(of block: TextBlock, background: CGColor) -> Ink? {
            guard let c = background.components, c.count >= 3 else { return nil }
            let r = block.rect
            let line = CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height / CGFloat(block.lineCount))
            let step = max(1, Int(line.width / 300))
            let rows = Array(Int(line.minY)...Int(line.maxY))
            let inked = rows.map { y in
                stride(from: Int(line.minX), through: Int(line.maxX), by: step).contains { x in
                    guard let p = rgb(x, y) else { return false }
                    return sqrt(pow(p.0 - c[0], 2) + pow(p.1 - c[1], 2) + pow(p.2 - c[2], 2)) > 0.35
                }
            }
            // The run of inked rows around the middle, across the small gaps above accents; a
            // wider gap is the space between lines, past which ink belongs to the next line.
            let centre = inked.count / 2
            guard let middle = (0..<inked.count).lazy.flatMap({ [centre - $0, centre + $0] })
                .first(where: { inked.indices.contains($0) && inked[$0] }) else { return nil }
            let gap = max(2, Int(line.height * 0.12))
            var top = middle, bottom = middle
            var i = middle - 1, blank = 0
            while i >= 0, blank <= gap { if inked[i] { top = i; blank = 0 } else { blank += 1 }; i -= 1 }
            i = middle + 1; blank = 0
            while i < inked.count, blank <= gap { if inked[i] { bottom = i; blank = 0 } else { blank += 1 }; i += 1 }
            guard bottom - top >= 3 else { return nil }
            let span = CGFloat(bottom - top + 1)
            // How tall these very letters are for their size. Told by kinds of letters instead, a comma or the dot under ệ made a
            // line a quarter larger than the next. Of several lines without the first one known, about as much text as fills it.
            let text = block.firstLine ?? String(block.text.prefix(block.lineCount == 1 ? block.text.count : max(block.text.count / block.lineCount, 1)))
            let set = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 100)]))
            let bounds = CTLineGetBoundsWithOptions(set, .useGlyphPathBounds), share = bounds.height / 100
            guard share > 0.25 else { return nil }
            // Their soft edges count as ink: measured on text of known sizes, from 13 to 72 px, it came to 8% more each time.
            let size = span / share * 0.92
            // The soft edge is half above and half below.
            let baseline = line.minY + CGFloat(bottom + 1) - span * 0.04 + bounds.minY / 100 * size
            func isInked(_ x: Int) -> Bool {
                (rows[top]...rows[bottom]).contains { y in rgb(x, y).map { Self.apart($0, (c[0], c[1], c[2])) > 0.35 } ?? false }
            }
            let reach = Int(line.height * 0.15), from = Int(r.minX) - reach, to = Int(r.maxX) + reach
            /// The first ink inwards from a little outside the box. Ink that comes in from there and ends about where the box begins is
            /// something beside the line: a badge, the edge of a picture.
            func first(_ columns: [Int]) -> Int? {
                let beside = columns.prefix { isInked($0) }.count
                return (beside > 0 && beside <= reach * 2 ? columns.dropFirst(beside) : columns[...]).first(where: isInked)
            }
            let left = first(Array(from...max(from, Int(r.midX)))), right = first((min(to, Int(r.midX))...to).reversed())
            // Letters start a little inside their own width.
            return Ink(size: size, baseline: baseline, left: CGFloat(left ?? Int(r.minX)) - size * 0.05, right: CGFloat((right ?? Int(r.maxX)) + 1) + size * 0.05)
        }

        /// Where the background stops to the right of a block (its button's or box's edge, the line between two cells, or
        /// something else drawn there), or to the left of it, looking along a few rows through it.
        func edge(of block: TextBlock, background: CGColor, toTheLeft: Bool = false) -> CGFloat {
            let far = toTheLeft ? 0 : width
            guard let c = background.components, c.count >= 3 else { return CGFloat(far) }
            let r = block.rect, step = toTheLeft ? -1 : 1
            let start = toTheLeft ? Int(r.minX - block.lineHeight * 0.3) : Int(r.maxX + block.lineHeight * 0.3)
            var edge = far
            func isBefore(_ x: Int) -> Bool { toTheLeft ? x > edge : x < edge }
            for share in [0.2, 0.5, 0.8] as [CGFloat] {
                let y = Int(r.minY + r.height * share)
                var x = start
                var differing = 0
                while isBefore(x) {
                    if let p = rgb(x, y), Self.apart(p, (c[0], c[1], c[2])) > 0.12 {
                        differing += 1
                        if differing >= 3 { edge = x - 2 * step; break }
                    } else {
                        differing = 0
                    }
                    x += step
                }
            }
            // A hairline between two cells is one pixel wide, and a little darker all the way down.
            let ys = [0, 0.25, 0.5, 0.75, 1].map { Int(r.minY + r.height * $0) }
            var x = start
            while isBefore(x) {
                if ys.allSatisfy({ y in
                    guard let p = rgb(x, y), let before = rgb(x - 3 * step, y) else { return false }
                    return Self.apart(p, before) > 0.05
                }) { return CGFloat(x - step) }
                x += step
            }
            return CGFloat(edge)
        }

        /// Whether there's nothing in `rect`, all of it the background's colour (or shading slowly from it).
        func isEmpty(_ rect: CGRect, background: CGColor) -> Bool {
            guard let c = background.components, c.count >= 3, rect.minX >= 0, rect.minY >= 0,
                  rect.maxX <= CGFloat(width), rect.maxY <= CGFloat(height) else { return false }
            for y in Int(rect.minY)..<max(Int(rect.maxY), Int(rect.minY) + 1) {
                var before: (CGFloat, CGFloat, CGFloat)?
                // The edge of a bubble hardly darker than what it's on.
                if let middle = rgb(Int(rect.midX), y), let above = rgb(Int(rect.midX), y - 2), Self.apart(middle, above) > 0.05 { return false }
                for x in stride(from: Int(rect.minX), to: Int(rect.maxX), by: 2) {
                    guard let p = rgb(x, y) else { return false }
                    if Self.apart(p, (c[0], c[1], c[2])) > 0.25 { return false }
                    if let before, Self.apart(p, before) > 0.05 { return false }
                    before = p
                }
            }
            return true
        }

        private static func apart(_ a: (CGFloat, CGFloat, CGFloat), _ b: (CGFloat, CGFloat, CGFloat)) -> CGFloat {
            sqrt(pow(a.0 - b.0, 2) + pow(a.1 - b.1, 2) + pow(a.2 - b.2, 2))
        }

        /// The button a line is in the middle of, from side to side: its colour changes sharply
        /// (an edge or an outline, not a gradient) as far to the left of the text as to the right.
        func button(around block: TextBlock) -> CGRect? {
            let r = block.rect, y = Int(r.midY), reach = Int(block.lineHeight * 16)
            func distance(from start: Int, by step: Int) -> Int? {
                var before = [rgb(start, y), rgb(start + step, y)]
                for i in 2..<max(reach, 3) {
                    guard let p = rgb(start + step * i, y), let q = before[i % 2] else { return nil }
                    if Self.apart(p, q) > 0.07 { return i }
                    before[i % 2] = p
                }
                return nil
            }
            // Vision's box may cut a letter's edge: start a little outside it.
            let gap = max(2, Int(block.lineHeight * 0.15))
            guard let left = distance(from: Int(r.minX) - gap, by: -1), let right = distance(from: Int(r.maxX) + gap, by: 1),
                  CGFloat(min(left, right)) > block.lineHeight * 0.25,
                  CGFloat(abs(left - right)) <= max(block.lineHeight * 0.45, CGFloat(max(left, right)) * (CGFloat(max(left, right)) > block.lineHeight * 6 ? 0.06 : 0.2)) else { return nil }
            return CGRect(x: r.minX - CGFloat(gap + left), y: r.minY, width: r.width + CGFloat(2 * gap + left + right), height: r.height)
        }

        /// Where the letters of a line are when its box reaches the edges of the filled button they're on; nil for any other line.
        func within(_ block: TextBlock) -> CGRect? {
            guard block.lineCount == 1, block.angle == 0, !block.vertical, block.badge == nil else { return nil }
            let r = block.rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard r.width > 12, r.height > 12, let c = background(around: block).components, c.count >= 3 else { return nil }
            // The colour most of the box has.
            var counts: [Int: (n: Int, x: Int, y: Int)] = [:], all = 0
            for y in stride(from: Int(r.minY), to: Int(r.maxY), by: 2) {
                for x in stride(from: Int(r.minX), to: Int(r.maxX), by: 3) {
                    guard let p = rgb(x, y) else { continue }
                    all += 1
                    let key = Int(p.0 * 15) * 256 + Int(p.1 * 15) * 16 + Int(p.2 * 15)
                    counts[key, default: (0, x, y)].n += 1
                }
            }
            guard let most = counts.values.max(by: { $0.n < $1.n }), most.n * 2 > all, let fill = rgb(most.x, most.y), Self.apart(fill, (c[0], c[1], c[2])) > 0.15 else { return nil }
            // What differs from it and doesn't come in from outside (round corners, the page around the button) are the letters.
            let x0 = Int(r.minX), y0 = Int(r.minY), w = Int(r.width), h = Int(r.height)
            var other = (0..<w * h).map { i in rgb(x0 + i % w, y0 + i / w).map { Self.apart($0, fill) > 0.1 } ?? false }
            var open = other.indices.filter { other[$0] && ($0 % w == 0 || $0 % w == w - 1 || $0 / w == 0 || $0 / w == h - 1) }
            for i in open { other[i] = false }
            while let i = open.popLast() {
                for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                    let x = i % w + dx, y = i / w + dy
                    guard x >= 0, y >= 0, x < w, y < h, other[y * w + x] else { continue }
                    other[y * w + x] = false
                    open.append(y * w + x)
                }
            }
            let letters = other.indices.filter { other[$0] }, columns = letters.map { $0 % w }, rows = letters.map { $0 / w }
            guard let left = columns.min(), let right = columns.max(), let top = rows.min(), let bottom = rows.max(), right - left >= 6, bottom - top >= 6 else { return nil }
            return CGRect(x: x0 + left, y: y0 + top, width: right - left + 1, height: bottom - top + 1)
        }

        /// Takes a block's letters out and fills where they were from the pixels around them, so
        /// a photo, gradient or texture behind the text carries on under the translation (a patch
        /// of one colour over it looked pasted on). The background is a gradient fitted to a ring
        /// just outside the block; letters are what differs from it, a little widened for their
        /// soft edges, and are filled from their edges inwards. On a plain or evenly shaded
        /// background the gradient itself fills them, which leaves no streaks.
        /// `box` is where Vision saw them, which may reach further than where they were measured to be.
        func erase(_ block: TextBlock, as box: CGRect? = nil, keeping others: [CGRect] = []) {
            let pad = max(2, block.lineHeight * 0.2)
            let inner = block.rect.union(box ?? block.rect).insetBy(dx: -pad, dy: -pad)
            let ringWidth: CGFloat = 3
            let ring = inner.insetBy(dx: -ringWidth, dy: -ringWidth)
            let band = ring.insetBy(dx: -block.lineHeight * 0.45, dy: -block.lineHeight * 0.45)
            let turn = CGAffineTransform(translationX: block.rect.midX, y: block.rect.midY).rotated(by: block.angle)
                .translatedBy(x: -block.rect.midX, y: -block.rect.midY)
            let back = turn.inverted()
            let area = band.applying(turn).integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard !area.isNull, area.width > 2, area.height > 2 else { return }
            let others = others.filter { $0.intersects(area) }
            let x0 = Int(area.minX), y0 = Int(area.minY), w = Int(area.width), h = Int(area.height)

            // Where each pixel is: 0 outside, 1 in the ring, 2 in the block, 3 a little further out.
            var zone = [UInt8](repeating: 0, count: w * h)
            var colour = [SIMD3<Double>](repeating: .zero, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    let p = CGPoint(x: CGFloat(x0 + x) + 0.5, y: CGFloat(y0 + y) + 0.5).applying(back)
                    zone[i] = !others.isEmpty && others.contains { $0.contains(CGPoint(x: CGFloat(x0 + x) + 0.5, y: CGFloat(y0 + y) + 0.5)) } ? 0 : inner.contains(p) ? 2 : ring.contains(p) ? 1 : band.contains(p) ? 3 : 0
                    if let c = rgb(x0 + x, y0 + y) { colour[i] = SIMD3(Double(c.0), Double(c.1), Double(c.2)) }
                }
            }

            // The gradient through the ring, fitted again without the quarter that fit worst, twice: the line
            // right above or below may have its letters all along it, and an icon may stand beside it.
            var used = (0..<w * h).filter { zone[$0] == 1 }
            guard used.count >= 6 else { return }
            var plane = (base: SIMD3<Double>.zero, dx: SIMD3<Double>.zero, dy: SIMD3<Double>.zero)
            func predicted(_ i: Int) -> SIMD3<Double> {
                plane.base + plane.dx * Double(i % w - w / 2) + plane.dy * Double(i / w - h / 2)
            }
            func distance(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
                let d = a - b
                return (d * d).sum().squareRoot()
            }
            for pass in 0..<3 {
                plane = Self.fit(used.map { (Double($0 % w - w / 2), Double($0 / w - h / 2), colour[$0]) })
                if pass < 2 {
                    let sorted = used.sorted { distance(colour[$0], predicted($0)) < distance(colour[$1], predicted($1)) }
                    used = Array(sorted.prefix(max(6, sorted.count * 3 / 4)))
                }
            }
            // One plain colour, as most pages have: letters and lines close by don't tilt it.
            let ring1 = (0..<w * h).filter { zone[$0] == 1 }
            func middle(_ of: (SIMD3<Double>) -> Double) -> Double { let all = ring1.map { of(colour[$0]) }.sorted(); return all[all.count / 2] }
            let plain = SIMD3(middle(\.x), middle(\.y), middle(\.z)), like = ring1.filter { distance(colour[$0], plain) < 0.025 }
            if block.angle == 0, like.count * 2 > ring1.count { (plane, used) = ((plain, .zero, .zero), like) }
            let misses = used.map { distance(colour[$0], predicted($0)) }.sorted()
            let noise = misses[misses.count / 2]

            // The letters: what differs from the background, widened by a pixel or two.
            var missing = (0..<w * h).map { zone[$0] == 2 && distance(colour[$0], predicted($0)) > max(0.1, noise * 3) }
            let neighbours = [(-1, 0), (1, 0), (0, -1), (0, 1)]
            // What comes in from further out in one colour is something beside the text (a badge, the edge of its button), not letters.
            // One that ends close by is what the word itself sits on, and goes with it (see below).
            var kept = [Bool](repeating: false, count: w * h)
            if noise < 0.03, block.angle == 0 {
                var seen = kept
                for start in ring1 where !seen[start] && distance(colour[start], predicted(start)) > max(0.1, noise * 3) {
                    var piece = [start], next = 0, goesOn = false
                    seen[start] = true
                    while next < piece.count {
                        let i = piece[next]
                        next += 1
                        for (dx, dy) in neighbours {
                            let x = i % w + dx, y = i / w + dy, j = y * w + x
                            guard x >= 0, y >= 0, x < w, y < h, zone[j] != 0 else { goesOn = true; continue }
                            guard !seen[j], distance(colour[j], predicted(j)) > max(0.1, noise * 3), distance(colour[j], colour[i]) < 0.06 else { continue }
                            seen[j] = true
                            piece.append(j)
                        }
                    }
                    if goesOn { for i in piece { kept[i] = true; missing[i] = false } }
                }
            }
            for _ in 0..<max(1, Int((block.lineHeight * 0.07).rounded())) {
                var grown = missing
                for i in missing.indices where missing[i] {
                    for (dx, dy) in neighbours {
                        let x = i % w + dx, y = i / w + dy
                        if x >= 0, y >= 0, x < w, y < h, zone[y * w + x] == 1 || zone[y * w + x] == 2, !kept[y * w + x] { grown[y * w + x] = true }
                    }
                }
                missing = grown
            }
            // What a word sits on (the shaded box of a piece of code) goes with it whole, when it
            // ends within the band: half of it left behind looked like a stray line.
            var seen = missing
            for start in missing.indices where missing[start] && zone[start] != 3 {
                var piece: [Int] = [], open = [start], ends = true
                while let i = open.popLast() {
                    for (dx, dy) in neighbours {
                        let x = i % w + dx, y = i / w + dy
                        guard x >= 0, y >= 0, x < w, y < h, zone[y * w + x] != 0 else {
                            if zone[i] == 3 { ends = false }
                            continue
                        }
                        let j = y * w + x
                        guard !seen[j], zone[j] != 2, distance(colour[j], predicted(j)) > max(0.05, noise * 3) else { continue }
                        seen[j] = true
                        piece.append(j)
                        open.append(j)
                    }
                }
                if ends { for i in piece { missing[i] = true } }
            }
            let filled = missing.indices.filter { missing[$0] }
            guard !filled.isEmpty else { return }

            if noise < 0.03 {
                for i in filled { colour[i] = predicted(i) }
            } else {
                // From the edges inwards, each pixel the average of those around it already known.
                var left = filled
                while !left.isEmpty {
                    var known: [(Int, SIMD3<Double>)] = []
                    var still: [Int] = []
                    for i in left {
                        var sum = SIMD3<Double>.zero, n = 0.0
                        for dy in -1...1 {
                            for dx in -1...1 where dx != 0 || dy != 0 {
                                let x = i % w + dx, y = i / w + dy
                                guard x >= 0, y >= 0, x < w, y < h, !missing[y * w + x] else { continue }
                                sum += colour[y * w + x]
                                n += 1
                            }
                        }
                        if n > 0 { known.append((i, sum / n)) } else { still.append(i) }
                    }
                    if known.isEmpty {
                        for i in still { colour[i] = predicted(i) }
                        break
                    }
                    for (i, c) in known { colour[i] = c; missing[i] = false }
                    left = still
                }
                // Softened a little, so the fill shows no streaks from the edges.
                for _ in 0..<2 {
                    let before = colour
                    for i in filled {
                        var sum = before[i], n = 1.0
                        for (dx, dy) in neighbours {
                            let x = i % w + dx, y = i / w + dy
                            guard x >= 0, y >= 0, x < w, y < h else { continue }
                            sum += before[y * w + x]
                            n += 1
                        }
                        colour[i] = sum / n
                    }
                }
            }
            for i in filled {
                let p = data + (y0 + i / w) * bytesPerRow + (x0 + i % w) * 4
                let alpha = Double(p[3]) / 255
                let c = colour[i]
                p[0] = UInt8((min(max(c.x, 0), 1) * alpha * 255).rounded())
                p[1] = UInt8((min(max(c.y, 0), 1) * alpha * 255).rounded())
                p[2] = UInt8((min(max(c.z, 0), 1) * alpha * 255).rounded())
            }
        }

        /// The colour `base + dx·x + dy·y` closest to `samples` (least squares), or their average
        /// when they don't spread out enough to tell a slope.
        static func fit(_ samples: [(x: Double, y: Double, colour: SIMD3<Double>)]) -> (base: SIMD3<Double>, dx: SIMD3<Double>, dy: SIMD3<Double>) {
            let n = Double(samples.count)
            var sx = 0.0, sy = 0.0, sxx = 0.0, syy = 0.0, sxy = 0.0
            var sc = SIMD3<Double>.zero, sxc = SIMD3<Double>.zero, syc = SIMD3<Double>.zero
            for s in samples {
                sx += s.x; sy += s.y; sxx += s.x * s.x; syy += s.y * s.y; sxy += s.x * s.y
                sc += s.colour; sxc += s.colour * s.x; syc += s.colour * s.y
            }
            // Cramer's rule on the normal equations.
            func det(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double, _ g: Double, _ h: Double, _ i: Double) -> Double {
                a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
            }
            let d = det(n, sx, sy, sx, sxx, sxy, sy, sxy, syy)
            guard abs(d) > 1e-6 else { return (sc / max(n, 1), .zero, .zero) }
            var base = SIMD3<Double>.zero, dx = SIMD3<Double>.zero, dy = SIMD3<Double>.zero
            for k in 0..<3 {
                base[k] = det(sc[k], sx, sy, sxc[k], sxx, sxy, syc[k], sxy, syy) / d
                dx[k] = det(n, sc[k], sy, sx, sxc[k], sxy, sy, syc[k], syy) / d
                dy[k] = det(n, sx, sc[k], sx, sxx, sxc[k], sy, sxy, syc[k]) / d
            }
            return (base, dx, dy)
        }

        let data: UnsafeMutablePointer<UInt8>
        let width: Int
        let height: Int
        let bytesPerRow: Int

        func rgb(_ x: Int, _ y: Int) -> (CGFloat, CGFloat, CGFloat)? {
            guard x >= 0, y >= 0, x < width, y < height else { return nil }
            let p = data + y * bytesPerRow + x * 4
            let alpha = CGFloat(p[3]) / 255
            guard alpha > 0 else { return (1, 1, 1) }
            return (CGFloat(p[0]) / 255 / alpha, CGFloat(p[1]) / 255 / alpha, CGFloat(p[2]) / 255 / alpha)
        }

        /// The colour around a block: the middle value of a ring just outside it, so stray letters
        /// don't count.
        func background(around block: TextBlock) -> CGColor {
            let c = colours(around: block).background
            return c
        }

        /// The background around a block (the middle value of a ring just outside it, so stray
        /// letters don't count) and its text (what inside differs most from that background).
        func colours(around block: TextBlock) -> Colours {
            let pad = max(2, block.lineHeight * 0.15)
            let ring = block.bounds.insetBy(dx: -pad, dy: -pad)
            var edge: [(CGFloat, CGFloat, CGFloat)] = []
            let step = max(1, Int(max(ring.width, ring.height) / 120))
            for x in stride(from: Int(ring.minX), through: Int(ring.maxX), by: step) {
                if let c = rgb(x, Int(ring.minY)) { edge.append(c) }
                if let c = rgb(x, Int(ring.maxY)) { edge.append(c) }
            }
            for y in stride(from: Int(ring.minY), through: Int(ring.maxY), by: step) {
                if let c = rgb(Int(ring.minX), y) { edge.append(c) }
                if let c = rgb(Int(ring.maxX), y) { edge.append(c) }
            }
            func median(_ values: [CGFloat]) -> CGFloat { values.sorted()[values.count / 2] }
            let background = edge.isEmpty ? (1, 1, 1)
                : (median(edge.map(\.0)), median(edge.map(\.1)), median(edge.map(\.2)))

            var inside: [(colour: (CGFloat, CGFloat, CGFloat), distance: CGFloat)] = []
            let r = block.bounds
            let stepX = max(1, Int(r.width / 60)), stepY = max(1, Int(r.height / 12))
            for y in stride(from: Int(r.minY), to: Int(r.maxY), by: stepY) {
                for x in stride(from: Int(r.minX), to: Int(r.maxX), by: stepX) {
                    guard let c = rgb(x, y) else { continue }
                    let d = sqrt(pow(c.0 - background.0, 2) + pow(c.1 - background.1, 2) + pow(c.2 - background.2, 2))
                    if d > 0.25 { inside.append((c, d)) }
                }
            }
            let text: (CGFloat, CGFloat, CGFloat)
            if inside.isEmpty {
                let light = 0.299 * background.0 + 0.587 * background.1 + 0.114 * background.2 > 0.55
                text = light ? (0.1, 0.1, 0.1) : (1, 1, 1)
            } else {
                // The strongest fifth: the letters' own colour, not their soft edges.
                let strongest = inside.sorted { $0.distance > $1.distance }.prefix(max(1, inside.count / 5))
                let n = CGFloat(strongest.count)
                text = (strongest.map(\.colour.0).reduce(0, +) / n, strongest.map(\.colour.1).reduce(0, +) / n,
                        strongest.map(\.colour.2).reduce(0, +) / n)
            }
            let weight = weight(of: block, background: background, text: text)
            return Colours(background: CGColor(srgbRed: background.0, green: background.1, blue: background.2, alpha: 1),
                           text: CGColor(srgbRed: text.0, green: text.1, blue: text.2, alpha: 1),
                           bold: weight > Colours.boldFrom, weight: weight)
        }

        /// How bold a block's letters are (see `Colours.weight`): how thick their strokes are and how much of their line
        /// they cover, set against the same letters drawn regular and bold. (Fixed limits don't
        /// work: small letters have thick strokes for their size, kanji cover more than kana, and a
        /// browser draws every weight thinner than AppKit does.)
        func weight(of block: TextBlock, background: (CGFloat, CGFloat, CGFloat), text: (CGFloat, CGFloat, CGFloat)) -> CGFloat {
            guard block.lineHeight >= 5, block.lineHeight < 400 else { return 0 }
            let sample = String(block.text.prefix(24))
            func drawn(_ bold: Bool) -> (stroke: CGFloat, ink: CGFloat)? {
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: block.lineHeight, weight: bold ? .bold : .regular), .foregroundColor: NSColor.black]
                let size = (sample as NSString).size(withAttributes: attributes)
                let width = Int(size.width) + 8, height = Int(size.height) + 8
                guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                      let data = ctx.data else { return nil }
                ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                (sample as NSString).draw(at: NSPoint(x: 4, y: 4), withAttributes: attributes)
                NSGraphicsContext.restoreGraphicsState()
                let drawn = Pixels(data: data.assumingMemoryBound(to: UInt8.self), width: width, height: height, bytesPerRow: width * 4)
                let line = TextBlock(text: sample, rect: CGRect(x: 4, y: 4, width: size.width, height: size.height),
                                     lineHeight: block.lineHeight, lineCount: 1)
                return (drawn.strokeWidth(in: line, background: (1, 1, 1)), drawn.ink(in: line, background: (1, 1, 1), text: (0, 0, 0)))
            }
            guard let regular = drawn(false), let bold = drawn(true), bold.ink > regular.ink else { return 0 }
            // 0 where the regular letters are, 1 where the bold ones are.
            func place(_ value: CGFloat, _ from: CGFloat, _ to: CGFloat) -> CGFloat {
                to > from ? min(max((value - from) / (to - from), -1), 1.5) : 0
            }
            let stroke = place(strokeWidth(in: block, background: background), regular.stroke, bold.stroke)
            let ink = place(ink(in: block, background: background, text: text), regular.ink, bold.ink)
            // Bold letters are heavy both ways. One alone misleads: a stroke is two or three whole pixels wide in small letters,
            // and light letters on a dark ground cover more than dark ones on a light one.
            let (less, more) = (min(stroke, ink), min(max(stroke, ink), 1.2))
            return less * 0.7 + more * 0.3
        }

        /// How much of the first line its letters cover, soft edges counting in part.
        func ink(in block: TextBlock, background: (CGFloat, CGFloat, CGFloat), text: (CGFloat, CGFloat, CGFloat)) -> CGFloat {
            let full = Self.apart(text, background)
            guard full > 0.05 else { return 0 }
            let r = block.rect, h = block.lineHeight
            let middle = block.lineCount == 1 ? r.midY : r.minY + h * 0.6
            var sum: CGFloat = 0, count: CGFloat = 0
            let step = max(1, Int(r.width / 600))
            for y in Int(middle - h * 0.4)...Int(middle + h * 0.4) {
                for x in stride(from: Int(r.minX), through: Int(r.maxX), by: step) {
                    guard let p = rgb(x, y) else { continue }
                    sum += min(1, Self.apart(p, background) / full)
                    count += 1
                }
            }
            return count > 0 ? sum / count : 0
        }

        /// How thick the letters' strokes are: the middle length of the runs of letter pixels
        /// across a few rows through the first line.
        func strokeWidth(in block: TextBlock, background: (CGFloat, CGFloat, CGFloat)) -> CGFloat {
            var runs: [Int] = []
            let line = CGRect(x: block.rect.minX, y: block.rect.minY, width: block.rect.width, height: block.lineHeight)
            for share in [0.4, 0.5, 0.6, 0.7] as [CGFloat] {
                let y = Int(line.minY + line.height * share)
                var run = 0
                for x in Int(line.minX)...Int(line.maxX) {
                    if let c = rgb(x, y),
                       sqrt(pow(c.0 - background.0, 2) + pow(c.1 - background.1, 2) + pow(c.2 - background.2, 2)) > 0.35 {
                        run += 1
                    } else if run > 0 {
                        runs.append(run)
                        run = 0
                    }
                }
            }
            guard !runs.isEmpty else { return 0 }
            return CGFloat(runs.sorted()[runs.count / 2])
        }
    }

    // MARK: Languages

    /// The language of a block, one of `allowed` (the languages text is read in, from Settings →
    /// Screenshots), to send it with others in the same language (a service guesses one
    /// language per request) and to leave alone what's already in the target. Nil for a block
    /// with no letters (a number, a price), which stays as it is.
    public static func language(of text: String, allowed: [String]) -> String? {
        guard text.contains(where: \.isLetter), !isAddress(text), !isCode(text) else { return nil }
        let allowed = allowed.isEmpty ? TextRecognizer.defaultLanguages : allowed
        func pick(_ base: String) -> String? { allowed.first { Translator.base(of: $0) == base } }
        let scalars = text.unicodeScalars
        // Kana only appears in Japanese, Hangul only in Korean.
        if scalars.contains(where: { (0x3040...0x30FF).contains($0.value) || (0x31F0...0x31FF).contains($0.value) }),
           let japanese = pick("ja") { return japanese }
        if scalars.contains(where: { (0xAC00...0xD7AF).contains($0.value) || (0x1100...0x11FF).contains($0.value) }),
           let korean = pick("ko") { return korean }
        // Otherwise the likeliest of the allowed languages, however short the text.
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = allowed.map { NLLanguage(rawValue: Translator.base(of: $0) == "zh" ? $0 : Translator.base(of: $0)) }
        recognizer.processString(text)
        guard let found = recognizer.dominantLanguage?.rawValue else { return allowed.first }
        return allowed.first { $0.hasPrefix(found) } ?? allowed.first { Translator.base(of: $0) == Translator.base(of: found) } ?? allowed.first
    }

    /// The language of each block, which a few characters alone don't always tell: 標準 or 設定 is as good Chinese as Japanese.
    /// Among Japanese text it's Japanese, unless it has characters Japanese doesn't.
    public static func languages(of blocks: [TextBlock], allowed: [String]) -> [String?] {
        var found = blocks.map { language(of: $0.text, allowed: allowed) }
        func base(_ i: Int) -> String? { found[i].map { Translator.base(of: $0) } }
        guard let japanese = blocks.indices.first(where: { base($0) == "ja" }).flatMap({ found[$0] }) else { return found }
        func isChinese(_ i: Int) -> Bool {
            // Simplified characters and many traditional ones aren't in the Japanese character set.
            base(i) == "zh" && (blocks[i].text.data(using: .shiftJIS) == nil || blocks[i].text.unicodeScalars.filter { (0x3400...0x9FFF).contains($0.value) }.count > 10)
        }
        let sure = blocks.indices.filter { base($0) == "ja" || isChinese($0) }
        for i in blocks.indices where base(i) == "zh" && !isChinese(i) {
            // In a picture with both, that of the nearest text whose language is plain.
            func distance(_ j: Int) -> CGFloat { hypot(blocks[i].rect.midX - blocks[j].rect.midX, (blocks[i].rect.midY - blocks[j].rect.midY) * 2) }
            if let near = sure.min(by: { distance($0) < distance($1) }), base(near) == "ja" { found[i] = japanese }
        }
        return found
    }

    /// A service's translation as it's written on an image: a label gets a capital where the original had one, or
    /// comes from a language without them, as the labels beside it have ("kết nối" under "Cài đặt chung"), and a bullet the space after it.
    public static func tidied(_ translation: String, of original: String) -> String {
        var text = translation.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = text.first, "•・●■◆※*".contains(first), let next = text.dropFirst().first, next.isLetter {
            text.insert(" ", at: text.index(after: text.startIndex))
        }
        // One that begins with a small letter itself keeps it.
        guard original.first(where: \.isCased)?.isLowercase != true else { return text }
        guard let start = text.firstIndex(where: { $0.isLetter || $0.isNumber }), text[start].isLowercase else { return text }
        // Not a name written its own way (iPhone).
        guard !text[start...].prefix(while: { !$0.isWhitespace }).contains(where: \.isUppercase) else { return text }
        text.replaceSubrange(start...start, with: text[start].uppercased())
        return text
    }

    /// An email address, a link or a file name: one word with an @, ://, www. or a file
    /// extension, which reads the same in every language.
    static func isAddress(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        // A long link with something after it, as in the corner of a browser's window.
        if t.contains(#/^https?:\/\/\S{12,}(\s+\S{1,12})?$/#) { return true }
        guard !t.contains(where: \.isWhitespace) else { return false }
        if t.contains("@") || t.contains("://") || t.lowercased().hasPrefix("www.") { return true }
        // name.ext, as in a list of files.
        return t.range(of: #"^[^.]+\.[A-Za-z0-9]{2,5}$"#, options: .regularExpression) != nil && t.contains(where: \.isLetter)
            && !(t.last.map { ".!?".contains($0) } ?? false)
    }

    /// A code, ID, version, measurement or stray mark ("SKU-48213", "v2.4.1", "#3A7BD5", "12kg",
    /// "x"): what reads the same in every language, or what Vision made of a logo or an icon.
    static func isCode(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        let letters = t.filter(\.isLetter).count
        let marks = t.filter { !$0.isWhitespace }.count
        // One Latin letter on its own; Chinese and Japanese say a word in one character.
        if letters <= 1, t.unicodeScalars.allSatisfy(\.isASCII) { return true }
        // Mostly digits and symbols; but what a price or a date counts in is a word in Chinese and Japanese (4000円, 12月26日).
        if !t.unicodeScalars.contains(where: { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) }), Double(letters) < Double(marks) * 0.3 { return true }
        // One word with digits in it, as many digits and marks as letters. Chinese and Japanese
        // have no spaces, so a whole sentence with a time in it ("毎日8:00～20:00営業") isn't one word.
        guard !t.contains(where: \.isWhitespace), !isCloseSet(t), t.contains(where: \.isNumber) else { return false }
        return letters <= marks - letters
    }

    /// The first language in `priority` that some block isn't already in.
    public static func target(for languages: [String?], priority: [String]) -> String {
        let languages = languages.compactMap { $0 }
        let order = priority.isEmpty ? Translator.defaultTargets : priority
        return order.first { target in languages.contains { Translator.base(of: $0) != Translator.base(of: target) } } ?? order[0]
    }

    /// Whether a block in `language` is already in `target` and stays as it is.
    public static func isAlready(_ language: String, in target: String) -> Bool {
        Translator.base(of: language) == Translator.base(of: target)
    }

    // MARK: Sending the blocks together

    /// The blocks as one text, a line each, so they can be translated in one request.
    public static func joined(_ blocks: [TextBlock]) -> String {
        blocks.map { $0.text.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\n")
    }

    /// A translation of `joined(blocks)` split back into one text per block, or nil if the
    /// service didn't keep one line per block.
    public static func split(_ translation: String, count: Int) -> [String]? {
        let parts = translation.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return parts.count == count ? parts : nil
    }
}
