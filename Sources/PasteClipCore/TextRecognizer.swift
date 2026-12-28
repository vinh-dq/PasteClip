import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Vision

/// Finds text in images with Vision, on the device.
///
/// Vision reads with the model of the first language it's given: with Vietnamese first it skips
/// Japanese, with Japanese first it drops Vietnamese accents. So each writing system gets its own
/// pass, the passes run side by side, and each line is taken from the pass that reads its writing.
public enum TextRecognizer {
    /// Raised when reading improves, so text kept from an earlier version is read again.
    public static let version = 2

    public static let defaultLanguages = ["en-US", "vi-VT", "ja-JP", "zh-Hans"]

    /// Languages Vision can read, in its own order.
    public static let supportedLanguages: [String] = {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return (try? request.supportedRecognitionLanguages()) ?? defaultLanguages
    }()

    /// "Vietnamese", "Chinese, Simplified", …
    public static func name(of language: String) -> String {
        let parts = language.split(separator: "-")
        // Drop the region ("vi-VT" → "vi") but keep a script ("zh-Hans").
        let id = parts.count > 1 && parts[1].count == 4 ? parts.prefix(2).joined(separator: "-") : String(parts[0])
        return Locale(identifier: "en").localizedString(forIdentifier: id) ?? language
    }

    public static func recognize(imageAt url: URL, languages: [String], keepLineBreaks: Bool = true,
                                 waitedFor: Bool = false, completion: @escaping (String?) -> Void) {
        (waitedFor ? wanted : inTurn).async {
            let text = CGImageSourceCreateWithURL(url as CFURL, nil)
                .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                .flatMap { recognize($0, languages: languages, keepLineBreaks: keepLineBreaks) }
            DispatchQueue.main.async { completion(text) }
        }
    }

    /// One picture after another. All at once, dozens of them took every thread the app has for its other work, and until macOS had
    /// its reader ready (a minute after an update) no card got its picture.
    private static let inTurn = DispatchQueue(label: "PasteClip.reading", qos: .utility)
    /// For one somebody is waiting for, which doesn't stand in that line.
    private static let wanted = DispatchQueue(label: "PasteClip.reading.wanted", qos: .userInitiated)

    /// Reads a small image of text in the background, so the models for `languages` are ready
    /// before text is first read for real: the first run after each install takes most of a
    /// minute while macOS prepares them for the app. Later runs take a moment.
    public static func prepare(languages: [String]) {
        DispatchQueue.global(qos: .utility).async {
            prepareLock.withLock {
                guard let image = sampleImage() else { return }
                _ = lines(in: image, languages: languages)
                // The page layout has a model of its own, which translating an image waits for:
                // preparing it took 44 s the first time after an install.
                let done = DispatchSemaphore(value: 0)
                Task.detached(priority: .utility) {
                    _ = await layout(in: image, languages: languages)
                    done.signal()
                }
                done.wait()
            }
        }
    }

    /// One preparation at a time: two preparing the same models at once can leave them broken.
    private static let prepareLock = NSLock()

    /// A line of Latin, Japanese, Chinese and Korean text, so each writing system's model loads.
    private static func sampleImage() -> CGImage? {
        let width = 900, height = 80
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 36, nil)
        let text = NSAttributedString(string: "Hello world こんにちは 你好 안녕하세요",
                                      attributes: [kCTFontAttributeName as NSAttributedString.Key: font,
                                                   kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(gray: 0, alpha: 1)])
        context.textPosition = CGPoint(x: 16, y: 26)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        return context.makeImage()
    }

    /// Reads an image in a process of its own, for when reading here fails: once macOS's text
    /// recognition breaks in a process (an "e5rt" error from the Neural Engine runtime), it stays
    /// broken there until the process ends, while a new one reads fine. The app sets it; nil, as
    /// in that other process, reading just fails.
    nonisolated(unsafe) public static var readElsewhere: ((CGImage, [String]) -> [Line]?)?

    /// The text in `image`, or nil if there is none. Blocks while Vision runs, so call it off the main thread.
    public static func recognize(_ image: CGImage, languages: [String], keepLineBreaks: Bool = true) -> String? {
        let text = Self.text(of: lines(in: image, languages: languages), keepLineBreaks: keepLineBreaks)
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    /// Every line of text in `image` and where it is. Blocks while Vision runs, so call it off the main thread.
    public static func lines(in image: CGImage, languages: [String]) -> [Line] {
        // A menu bar app with no window open gets napped by macOS. Preparing the models (most of
        // a minute the first time) then ran so slowly it failed, and kept failing until PasteClip
        // was restarted; holding off naps while reading keeps it at full speed.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "Reading text in an image")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let supported = Set(supportedLanguages)
        var groups: [[String]] = []
        for language in languages where supported.contains(language) {
            if let i = groups.firstIndex(where: { Script(of: $0[0]) == Script(of: language) }) {
                groups[i].append(language)
            } else {
                groups.append([language])
            }
        }
        if groups.isEmpty { groups = [defaultLanguages] }

        var passes = [[Line]](repeating: [], count: groups.count)
        var failed = false
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: groups.count) { i in
            let script = Script(of: groups[i][0])
            var observations: [VNRecognizedTextObservation]?
            do {
                observations = try perform(.accurate, languages: groups[i], on: image)
            } catch {
                lock.withLock { failed = true }
            }
            let lines = (observations ?? []).flatMap { observation -> [Line] in
                guard let candidate = observation.topCandidates(1).first else { return [] }
                var line = Line(text: candidate.string, box: observation.boundingBox, script: script,
                                quad: [observation.topLeft, observation.topRight, observation.bottomRight, observation.bottomLeft],
                                confidence: candidate.confidence, words: words(of: candidate, script: script))
                if script == .latin { line.tidyLatin() }
                return script == .hanAndKana ? columns(of: line, candidate, in: image) : [line]
            }
            lock.withLock { passes[i] = lines }
        }
        // Part of the text unread would be translated as if it were all of it: read it elsewhere,
        // or not at all. (macOS's fast model still reads Latin writing then, but badly, and
        // nothing else, so it isn't used.)
        if failed, let read = readElsewhere?(image, languages) {
            failureLock.withLock { lastRunFailed = false }
            return read
        }
        failureLock.withLock { lastRunFailed = failed }
        return failed ? [] : merge(passes)
    }

    /// Where the paragraphs, list items and table cells of `image` are (Vision's boxes, the origin
    /// at the bottom left), as macOS 26's document reader lays the page out: lines in different
    /// ones are never one paragraph, which keeps columns and cells apart. Empty before macOS 26
    /// or when it can't tell.
    /// Told which `languages` to look for: left to find out by itself, it loads its models for other writing as soon as a pattern in
    /// a photo looks like some, which took 48 s the first time after each install and held up all reading meanwhile.
    public static func layout(in image: CGImage, languages: [String]) async -> [CGRect] {
        guard #available(macOS 26, *) else { return [] }
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.automaticallyDetectLanguage = false
        request.textRecognitionOptions.recognitionLanguages = (languages.isEmpty ? defaultLanguages : languages).map { Locale.Language(identifier: $0) }
        guard let document = try? await request.perform(on: image).first?.document else { return [] }
        // Vision works out these parts on reading them, recursing deeply on a busy page, more
        // than a task's small stack holds (it crashed there): they're read on a thread with a
        // large one. A list item or a table cell counts as one region, without looking inside.
        return await withCheckedContinuation { done in
            let thread = Thread {
                func box(_ region: NormalizedRegion) -> CGRect {
                    let b = region.boundingBox
                    return CGRect(origin: b.origin, size: CGSize(width: b.width, height: b.height))
                }
                var found = document.paragraphs.map { box($0.boundingRegion) }
                for list in document.lists {
                    for item in list.items { found.append(box(item.content.boundingRegion)) }
                }
                for table in document.tables {
                    for row in table.rows {
                        for cell in row { found.append(box(cell.content.boundingRegion)) }
                    }
                }
                done.resume(returning: found)
            }
            thread.stackSize = 64 << 20
            thread.start()
        }
    }

    /// `layout`, or nothing when it takes longer than `limit` (macOS preparing its model): the
    /// paragraphs are then told from the lines alone, rather than the image waiting for it.
    public static func layout(in image: CGImage, languages: [String], within limit: Duration) async -> [CGRect] {
        await withCheckedContinuation { done in
            let once = Once(done)
            Task.detached(priority: .userInitiated) { once.resume(await layout(in: image, languages: languages)) }
            Task.detached {
                try? await Task.sleep(for: limit)
                once.resume([])
            }
        }
    }

    /// Answers a continuation with whichever result comes first.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<[CGRect], Never>?
        init(_ continuation: CheckedContinuation<[CGRect], Never>) { self.continuation = continuation }

        func resume(_ value: [CGRect]) {
            let waiting = lock.withLock { () -> CheckedContinuation<[CGRect], Never>? in
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(returning: value)
        }
    }

    private static func perform(_ level: VNRequestTextRecognitionLevel, languages: [String],
                                on image: CGImage) throws -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.recognitionLanguages = languages
        // Correction swaps letters for dictionary words ("userID" → "userlD"), which breaks
        // code, links and IDs, and made no difference to Vietnamese, Japanese or Chinese.
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return request.results ?? []
    }

    private static let failureLock = NSLock()
    nonisolated(unsafe) private static var lastRunFailed = false

    /// Whether macOS couldn't run text recognition the last time it was asked to, so "no text"
    /// may only mean it isn't working. Restarting the Mac fixes that.
    public static var isFailing: Bool { failureLock.withLock { lastRunFailed } }

    /// What to say when no text came back: there was none, or recognition isn't working.
    public static var nothingFoundMessage: String {
        isFailing ? "Couldn't read the text: macOS text recognition isn't working right now. Restarting PasteClip usually fixes it."
            : "No text found in the image"
    }

    /// `image` drawn `factor` times larger, unless that would be more than 24 megapixels.
    /// Text from a screen that isn't Retina reads better at twice the size.
    public static func upscaled(_ image: CGImage, by factor: Int) -> CGImage {
        let width = image.width * factor, height = image.height * factor
        guard factor > 1, width * height <= 24_000_000,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    /// The lines of a picture and the parts it's laid out in, read at the size each reads best at.
    public static func page(_ image: CGImage, languages: [String]) async -> (lines: [Line], regions: [CGRect]) {
        async let layout = layout(in: image, languages: languages, within: .seconds(3))
        let isSmall = max(image.width, image.height) < 1200
        let lines = lines(in: isSmall ? upscaled(image, by: 2) : image, languages: languages)
        let regions = await layout
        return (lines.map { withoutButton(withoutBadge($0, in: image), in: image) } + columns(in: image, regions: regions, besides: lines, languages: languages), regions)
    }

    /// A line without the badge or icon in front of it: a letter in a filled box (P for parking) or a magnifying glass, read as the
    /// first letter of what follows ("Pガスト", "Qブランド"). It isn't part of the words, and stays on the picture as it is.
    static func withoutBadge(_ line: Line, in image: CGImage) -> Line {
        let text = Array(line.text), width = CGFloat(image.width), height = CGFloat(image.height)
        guard line.isHanOrKana, text.count >= 3, text[0].isASCII, text[0].isLetter || text[0].isNumber else { return line }
        let rest = String(text[1...]).drop { $0 == " " }
        guard rest.first?.unicodeScalars.allSatisfy({ (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) }) == true else { return line }
        let box = CGRect(x: line.box.minX * width, y: (1 - line.box.maxY) * height, width: line.box.width * width, height: line.box.height * height)
            .insetBy(dx: -4, dy: 0).intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
        let part = CGRect(x: box.minX, y: box.minY, width: min(box.width, box.height * 3), height: box.height)
        guard box.height >= 10, let cut = image.cropping(to: part), let ink = ink(of: cut) else { return line }
        let w = cut.width, h = cut.height
        let filled = (0..<w).map { x in (0..<h).reduce(0) { $0 + (ink[$1 * w + x] ? 1 : 0) } }
        guard let start = filled.firstIndex(where: { $0 > 0 }), let end = filled[start...].firstIndex(where: { $0 == 0 }),
              let next = filled[end...].firstIndex(where: { $0 > 0 }) else { return line }
        let size = CGFloat(end - start), tall = CGFloat(h), gap = CGFloat(next - end)
        guard size > tall * 0.4, size < tall * 1.7 else { return line }
        // Three quarters of a box are filled, the letter in it being another colour; an icon stands further off than letters do.
        let share = CGFloat(filled[start..<end].reduce(0, +)) / (size * CGFloat(max(filled[start..<end].max() ?? 1, 1)))
        guard share > 0.72 && gap > tall * 0.1 || gap > tall * 0.35 && "QOCo0".contains(text[0]) else { return line }
        var line = line
        let left = (part.minX + CGFloat(next) - 1) / width
        line.text = String(rest)
        line.lead = (part.minX + CGFloat(start)) / width
        line.box = CGRect(x: left, y: line.box.minY, width: line.box.maxX - left, height: line.box.height)
        if line.quad.count == 4 { line.quad[0].x = left; line.quad[3].x = left }
        line.words = []
        return line
    }

    /// A line without the button after it: “−” in a circle beside a number of articles (数量：), read as a dash or the character for one.
    static func withoutButton(_ line: Line, in image: CGImage) -> Line {
        let text = Array(line.text), width = CGFloat(image.width), height = CGFloat(image.height)
        guard line.isHanOrKana, text.count >= 3, "一ー-−–—+＋".contains(text[text.count - 1]), let before = text.dropLast().last(where: { $0 != " " }), "：:".contains(before) else { return line }
        let box = CGRect(x: line.box.minX * width, y: (1 - line.box.maxY) * height, width: line.box.width * width, height: line.box.height * height)
            .intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
        guard box.height >= 10, let cut = image.cropping(to: box), let ink = ink(of: cut) else { return line }
        let w = cut.width, h = cut.height
        let filled = (0..<w).map { x in (0..<h).contains { ink[$0 * w + x] } }
        // The last thing on the line, and where the text before it ends.
        guard let end = filled.lastIndex(of: true), let gap = filled[..<end].lastIndex(of: false), let last = filled[..<gap].lastIndex(of: true), end - gap > h / 3 else { return line }
        var line = line
        let right = (box.minX + CGFloat(last) + 1) / width
        line.text = String(text.dropLast()).trimmingCharacters(in: .whitespaces)
        line.box.size.width = right - line.box.minX
        if line.quad.count == 4 { line.quad[1].x = right; line.quad[2].x = right }
        line.words = []
        return line
    }

    private static func shrunk(_ image: CGImage, by factor: CGFloat) -> CGImage {
        let width = Int(CGFloat(image.width) * factor), height = Int(CGFloat(image.height) * factor)
        guard factor < 1, width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    /// Columns of Japanese and Chinese set downwards that the first reading missed: the layout shows a part with no text read in
    /// it, whose ink stands in columns. Vision loses them in an enlarged picture, or among others, and finds them one at a time.
    static func columns(in image: CGImage, regions: [CGRect], besides lines: [Line], languages: [String]) -> [Line] {
        let asian = languages.filter { $0.hasPrefix("ja") || $0.hasPrefix("zh") }
        let width = CGFloat(image.width), height = CGFloat(image.height)
        guard !asian.isEmpty else { return [] }
        var boxes: [CGRect] = []
        for region in regions where region.height * height > 60 && !lines.contains(where: { region.contains(CGPoint(x: $0.box.midX, y: $0.box.midY)) }) {
            let box = CGRect(x: region.minX * width, y: (1 - region.maxY) * height, width: region.width * width, height: region.height * height)
                .insetBy(dx: -4, dy: -4).intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
            guard let part = image.cropping(to: box) else { continue }
            // Side by side regions can overlap by a column.
            for column in standing(in: part).map({ $0.offsetBy(dx: box.minX, dy: box.minY) }) where !boxes.contains(where: { $0.minX < column.midX && $0.maxX > column.midX && $0.intersects(column) }) {
                boxes.append(column)
            }
        }
        boxes = Array(boxes.prefix(40))
        // A column longer than about 200 pixels is often not seen at all, whatever its size: it's read in pieces of about nine
        // characters, with each character about 16 pixels wide, where Vision is at its best (measured).
        let pieces = boxes.indices.flatMap { i in Self.pieces(of: boxes[i], in: image).map { (i, $0) } }
        var texts = [Line?](repeating: nil, count: pieces.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: pieces.count) { k in
            let piece = pieces[k].1
            guard let part = image.cropping(to: piece.insetBy(dx: -4, dy: -2).intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral) else { return }
            var best: Line?
            for size in [16, 13, 20, 10] as [CGFloat] {
                let read = Self.lines(in: shrunk(part, by: size / piece.width), languages: asian).filter(\.isHanOrKana)
                    .max { $0.text.count < $1.text.count }
                if let read, read.text.count > best?.text.count ?? 0 { best = read }
                // About as many characters as there's room for: else another size may see more.
                if CGFloat(best?.text.count ?? 0) >= (piece.height / piece.width * 0.8).rounded(.down) { break }
            }
            lock.withLock { texts[k] = best }
        }
        return boxes.indices.compactMap { i in
            let read = pieces.indices.filter { pieces[$0].0 == i }.compactMap { texts[$0] }
            guard var line = read.first else { return nil }
            line.text = read.map(\.downwards).joined()
            guard line.text.count >= 2 else { return nil }
            line.box = CGRect(x: boxes[i].minX / width, y: 1 - boxes[i].maxY / height, width: boxes[i].width / width, height: boxes[i].height / height)
            (line.quad, line.words) = ([], [])
            line.confidence = read.map(\.confidence).min() ?? 0
            return line
        }
    }

    /// A column cut between characters into pieces of about nine.
    static func pieces(of column: CGRect, in image: CGImage) -> [CGRect] {
        let count = Int((column.height / (column.width * 9.5)).rounded(.up))
        guard count > 1, let part = image.cropping(to: column) else { return [column] }
        let inked = inkedRows(in: part)
        var cuts = [0]
        for k in 1..<count {
            let aim = inked.count * k / count, reach = Int(column.width * 1.2)
            // The middle of the widest gap near where it should be.
            var gaps: [ClosedRange<Int>] = []
            for y in max(cuts.last! + 1, aim - reach)...min(inked.count - 1, aim + reach) where !inked[y] {
                if let last = gaps.last, last.upperBound == y - 1 { gaps[gaps.count - 1] = last.lowerBound...y } else { gaps.append(y...y) }
            }
            guard let gap = gaps.max(by: { $0.count < $1.count }) else { continue }
            cuts.append((gap.lowerBound + gap.upperBound) / 2)
        }
        cuts.append(inked.count)
        return zip(cuts, cuts.dropFirst()).map { CGRect(x: column.minX, y: column.minY + CGFloat($0), width: column.width, height: CGFloat($1 - $0)) }
    }

    /// The columns of writing in a part of a picture, from its ink: runs of inked pixel columns, tall and about equally wide.
    static func standing(in image: CGImage) -> [CGRect] {
        let width = image.width, height = image.height
        guard let ink = ink(of: image) else { return [] }
        func isInk(_ x: Int, _ y: Int) -> Bool { ink[y * width + x] }
        var runs: [ClosedRange<Int>] = []
        for x in 0..<width where (0..<height).contains(where: { isInk(x, $0) }) {
            if let last = runs.last, x - last.upperBound <= 2 { runs[runs.count - 1] = last.lowerBound...x } else { runs.append(x...x) }
        }
        let widths = runs.map(\.count).filter { $0 >= 6 }.sorted()
        guard let usual = widths.last.map({ _ in widths[widths.count / 2] }), height > usual * 3 else { return [] }
        return runs.filter { CGFloat($0.count) > CGFloat(usual) * 0.6 && CGFloat($0.count) < CGFloat(usual) * 1.8 }.compactMap { run in
            let rows = (0..<height).filter { y in run.contains { isInk($0, y) } }
            guard let top = rows.first, let bottom = rows.last, bottom - top > run.count * 3 / 2 else { return nil }
            return CGRect(x: run.lowerBound, y: top, width: run.count, height: bottom - top + 1)
        }
    }

    private static func inkedRows(in image: CGImage) -> [Bool] {
        guard let ink = ink(of: image) else { return [] }
        return (0..<image.height).map { y in ink[y * image.width..<(y + 1) * image.width].contains(true) }
    }

    /// Which pixels of a part of a picture differ from the shade most of it has, row by row from the top.
    private static func ink(of image: CGImage) -> [Bool]? {
        let width = image.width, height = image.height
        guard width > 4, height > 4, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                                             bitmapInfo: CGImageAlphaInfo.none.rawValue), let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height)
        var counts = [Int](repeating: 0, count: 256)
        for p in pixels { counts[Int(p)] += 1 }
        let ground = counts.indices.max { counts[$0] < counts[$1] }!
        return pixels.map { abs(Int($0) - ground) > 70 }
    }

    // MARK: - Merging passes

    /// A line of text and where it is, in Vision's coordinates (0…1, origin at the bottom left).
    public struct Line: Equatable, Codable {
        public var text: String
        public var box: CGRect
        var script: Script
        /// Its corners as Vision gives them (top left, top right, bottom right, bottom left of the
        /// text, the origin at the bottom left), which show how far it's turned; empty when unknown.
        public var quad: [CGPoint] = []
        /// How sure Vision is of the reading, 0–1.
        public var confidence: Float = 1

        /// Where a badge in front of it begins, across the picture (0…1): the lines after it start there.
        public var lead: CGFloat?

        /// Where the line's pieces sit along it: words for Latin writing, runs of the pass's own
        /// writing for the others. Lets a mixed line be put together piece by piece.
        var words: [Word] = []

        /// What the Latin model gets wrong in a way that can be told: a Cyrillic or Greek letter
        /// standing in for a Latin one inside a word ("Мã"), and a pipe stuck to the word after it.
        mutating func tidyLatin() {
            text = Self.tidied(text)
            for i in words.indices { words[i].text = Self.tidied(words[i].text) }
        }

        static func tidied(_ text: String) -> String {
            var result = text
            let foreign = result.filter { c in c.unicodeScalars.contains { Script.cyrillic.contains($0) || (0x0370...0x03FF).contains($0.value) } }
            if !foreign.isEmpty {
                if foreign.allSatisfy({ lookalikes[$0] != nil }) {
                    // Every such letter has a Latin twin ("ТР.НСМ." for "TP.HCM."): it's Latin text.
                    result = String(result.map { lookalikes[$0] ?? $0 })
                } else {
                    result = result.split(separator: " ", omittingEmptySubsequences: false).map { token in
                        let token = String(token)
                        guard token.unicodeScalars.contains(where: { Script.latin.contains($0) && $0.properties.isAlphabetic }) else { return token }
                        return String(token.map { lookalikes[$0] ?? $0 })
                    }.joined(separator: " ")
                }
            }
            if result.contains("|") {
                result = result.replacingOccurrences(of: "(^|\\s)\\|(?=[\\p{L}\\p{N}])", with: "$1| ", options: .regularExpression)
            }
            return result
        }

        private static let lookalikes: [Character: Character] = Dictionary(
            zip("АВЕКМНОРСТХаеорсухіјѕΑΒΕΖΗΙΚΜΝΟΡΤΥΧαο", "ABEKMHOPCTXaeopcyxijsABEZHIKMNOPTYXao").map { ($0, $1) }, uniquingKeysWith: { first, _ in first })

        /// Chinese or Japanese, which is written without spaces between words.
        public var isHanOrKana: Bool { script == .hanAndKana }

        /// A column's text from the top: Vision reads one as a line turned a quarter to the left, from the bottom up.
        var downwards: String { quad.count == 4 && quad[1].y > quad[0].y && box.height > box.width ? String(text.reversed()) : text }
    }

    struct Word: Equatable, Codable {
        var text: String
        var minX: CGFloat
        var maxX: CGFloat
        var midX: CGFloat { (minX + maxX) / 2 }
    }

    /// A line cut where there are wide gaps in it: the tabs of a page or the cells of a table, which Vision reads as one line when
    /// Japanese or Chinese, written without spaces. A character beside a gap is given all of it as its width, whether the gap is before
    /// or after it, which the ink tells.
    private static func columns(of line: Line, _ candidate: VNRecognizedText, in image: CGImage) -> [Line] {
        let text = candidate.string
        guard text.count >= 4, line.box.width > line.box.height else { return [line] }
        // Of a long line Vision doesn't know where every character is: it gives those an empty box in the corner.
        let boxes = text.indices.map { i in (try? candidate.boundingBox(for: i..<text.index(after: i))?.boundingBox).flatMap { $0.width > 0 ? $0 : nil } }
        let width = CGFloat(image.width), height = CGFloat(image.height)
        func inked(_ from: CGFloat, _ to: CGFloat) -> [CGFloat] {
            let strip = CGRect(x: from * width, y: (1 - line.box.maxY) * height, width: (to - from) * width, height: line.box.height * height).integral
            guard strip.width > 0, let cut = image.cropping(to: strip), let ink = ink(of: cut) else { return [] }
            let rows = cut.height / 5..<max(cut.height * 4 / 5, cut.height / 5 + 1)
            return (0..<cut.width).filter { x in rows.contains { ink[$0 * cut.width + x] } }.map { (strip.minX + CGFloat($0)) / width }
        }
        let cuts = gaps(in: Array(text), at: boxes.map { $0.map { ($0.minX, $0.maxX) } }, inked: inked)
        guard !cuts.isEmpty else { return [line] }
        let places = Array(text.indices)
        var parts: [Line] = [], start = 0
        for end in cuts.map(\.after) + [text.count - 1] {
            let range = places[start]..<text.index(after: places[end])
            let known = (start...end).compactMap { boxes[$0] }
            let right = cuts.first { $0.after == end }?.right, last = parts.last?.box.maxX ?? line.box.minX
            start = end + 1
            var pieces = [(range: range, left: known.map(\.minX).min() ?? 0, right: right ?? known.map(\.maxX).max() ?? 0)]
            if known.isEmpty {
                // Then it's what is written between the parts before and after it.
                let next = boxes[start...].compactMap { $0 }.first?.minX ?? line.box.maxX, margin = line.box.height * height / width * 0.3
                let ink = inked(last + margin, next - margin)
                guard let first = ink.first, let end = ink.last, end > first else { continue }
                pieces = [(range, first, end)]
                // Several labels, when as many pieces of ink stand well apart as there are words.
                let words = text[range].split(separator: " "), apart = zip(ink, ink.dropFirst()).filter { $1 - $0 > line.box.height * height / width }
                if words.count > 1, apart.count == words.count - 1 {
                    pieces = words.indices.map { (words[$0].startIndex..<words[$0].endIndex, $0 == 0 ? first : apart[$0 - 1].1, $0 == words.count - 1 ? end : apart[$0].0) }
                }
            }
            for (range, left, far) in pieces {
                var part = line
                part.text = String(text[range]).trimmingCharacters(in: .whitespaces)
                part.box = CGRect(x: left, y: line.box.minY, width: max(far - left, 0.0001), height: line.box.height)
                if line.quad.count == 4 {
                    // Along the line's own slope.
                    func along(_ a: CGPoint, _ b: CGPoint, _ x: CGFloat) -> CGPoint { CGPoint(x: x, y: a.y + (b.y - a.y) * (b.x > a.x ? (x - a.x) / (b.x - a.x) : 0)) }
                    part.quad = [along(line.quad[0], line.quad[1], part.box.minX), along(line.quad[0], line.quad[1], part.box.maxX), along(line.quad[3], line.quad[2], part.box.maxX), along(line.quad[3], line.quad[2], part.box.minX)]
                }
                part.words = runs(of: line.script, in: String(text[range])).compactMap { run in
                    let sub = String(text[range]), from = text.index(range.lowerBound, offsetBy: sub.distance(from: sub.startIndex, to: run.lowerBound)), to = text.index(from, offsetBy: sub.distance(from: run.lowerBound, to: run.upperBound))
                    guard let box = try? candidate.boundingBox(for: from..<to)?.boundingBox else { return nil }
                    return Word(text: String(sub[run]), minX: box.minX, maxX: min(box.maxX, part.box.maxX))
                }
                if !part.text.isEmpty { parts.append(part) }
            }
        }
        // Single characters far apart are a logo's lettering, not a row of labels.
        return parts.filter { $0.text.count == 1 }.count > 1 ? [line] : parts
    }

    /// After which characters a line has a gap of more than a character and a half, and where the character itself ends. `inked`
    /// says where between two places there is ink.
    static func gaps(in text: [Character], at places: [(CGFloat, CGFloat)?], inked: (CGFloat, CGFloat) -> [CGFloat]) -> [(after: Int, right: CGFloat)] {
        func isWide(_ i: Int) -> Bool { text[i].unicodeScalars.allSatisfy(Script.hanAndKana.contains) }
        let wide = text.indices.compactMap { i in isWide(i) ? places[i].map { $0.1 - $0.0 } : nil }.sorted()
        guard wide.count >= 3 else { return [] }
        let usual = wide[(wide.count - 1) / 2]
        var found: [(after: Int, right: CGFloat)] = []
        for i in text.indices {
            guard let place = places[i], !text[i].isWhitespace, place.1 - place.0 > usual * 1.9 else { continue }
            let ink = inked(place.0, place.1)
            guard let first = ink.first, let last = ink.last else { continue }
            if place.1 - last > usual * 1.2, i < text.count - 1 { found.append((i, last)) }
            if first - place.0 > usual * 1.2, i > 0, let before = places[..<i].last(where: { $0 != nil }) ?? nil, found.last?.after != i - 1 { found.append((i - 1, before.1)) }
        }
        return found.sorted { $0.after < $1.after }
    }

    /// The pieces of `candidate` with their horizontal extent: space-separated words for Latin
    /// writing, otherwise the runs of `script`'s own characters (a Japanese phrase in the middle
    /// of a Vietnamese sentence), with the punctuation stuck to them: full-width marks, a bracket
    /// opening or closing them, a letter or two between their characters ("会議室Aで").
    private static func words(of candidate: VNRecognizedText, script: Script) -> [Word] {
        let text = candidate.string
        let ranges = script == .latin ? latinWords(in: text) : runs(of: script, in: text)
        return ranges.compactMap { range in
            guard let box = try? candidate.boundingBox(for: range)?.boundingBox else { return nil }
            return Word(text: String(text[range]), minX: box.minX, maxX: box.maxX)
        }
    }

    private static func latinWords(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start: String.Index?
        for i in text.indices {
            if text[i].isWhitespace {
                if let s = start { ranges.append(s..<i); start = nil }
            } else if start == nil { start = i }
        }
        if let s = start { ranges.append(s..<text.endIndex) }
        return ranges
    }

    private static func isFullWidthMark(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x3000...0x303F).contains(v) || (0xFF01...0xFF65).contains(v)
    }

    private static func isOpening(_ scalar: Unicode.Scalar) -> Bool {
        [0xFF08, 0xFF3B, 0xFF5B, 0xFF5F, 0x3008, 0x300A, 0x300C, 0x300E, 0x3010, 0x3014, 0x201C, 0x2018].contains(scalar.value)
    }

    private static func isOpeningOrSeparator(_ scalar: Unicode.Scalar) -> Bool {
        isOpening(scalar) || scalar.value == 0xFF5C || scalar.value == 0xFF0F
    }

    static func runs(of script: Script, in text: String) -> [Range<String.Index>] {
        let chars = Array(text.indices)
        func scalar(_ k: Int) -> Unicode.Scalar { text.unicodeScalars[chars[k]] }
        func isOwn(_ k: Int) -> Bool { script.contains(scalar(k)) }
        func isMark(_ k: Int) -> Bool { isFullWidthMark(scalar(k)) }
        func isAlnum(_ k: Int) -> Bool { scalar(k).isASCII && (scalar(k).properties.isAlphabetic || (0x30...0x39).contains(scalar(k).value)) }
        var ranges: [Range<String.Index>] = []
        var k = 0
        while k < chars.count {
            guard isOwn(k) else { k += 1; continue }
            var first = k, last = k
            var cursor = k + 1
            while cursor < chars.count {
                if isOwn(cursor) || isMark(cursor) { last = cursor; cursor += 1; continue }
                // One or two letters or digits with this writing straight after them.
                var gap = cursor
                while gap < chars.count, isAlnum(gap), gap - cursor < 2 { gap += 1 }
                if gap > cursor, gap < chars.count, isOwn(gap) || isMark(gap) { last = gap; cursor = gap + 1; continue }
                break
            }
            // Marks that open or separate stay with what follows, not with the run; an opening
            // bracket straight before it, and closing marks straight after it, belong to it.
            while last > k, !isOwn(last), isOpeningOrSeparator(scalar(last)) { last -= 1 }
            while first > 0, isFullWidthMark(scalar(first - 1)) || "([{".unicodeScalars.contains(scalar(first - 1)),
                  isOpening(scalar(first - 1)) || "([{".unicodeScalars.contains(scalar(first - 1)) { first -= 1 }
            while last + 1 < chars.count, ")]}.,!?;:".unicodeScalars.contains(scalar(last + 1)) { last += 1 }
            let end = last + 1 < chars.count ? chars[last + 1] : text.endIndex
            ranges.append(chars[first]..<end)
            k = last + 1
        }
        return ranges
    }

    /// The writing systems Vision reads with separate models.
    enum Script: String, Hashable, Codable {
        case latin, hanAndKana, hangul, cyrillic, thai, arabic, devanagari

        init(of language: String) {
            switch Locale.Language(identifier: language).maximalIdentifier.split(separator: "-").dropFirst().first {
            case "Hans", "Hant", "Jpan": self = .hanAndKana
            case "Kore": self = .hangul
            case "Cyrl": self = .cyrillic
            case "Thai": self = .thai
            case "Arab": self = .arabic
            case "Deva": self = .devanagari
            default: self = .latin
            }
        }

        func contains(_ scalar: Unicode.Scalar) -> Bool {
            let v = scalar.value
            switch self {
            case .latin: return v < 0x0370 || (0x1E00...0x1EFF).contains(v)
            case .hanAndKana:
                return (0x3040...0x30FF).contains(v) || (0x31F0...0x31FF).contains(v) || (0x3400...0x4DBF).contains(v)
                    || (0x4E00...0x9FFF).contains(v) || (0xF900...0xFAFF).contains(v) || (0xFF66...0xFF9D).contains(v)
                    || (0x20000...0x3FFFF).contains(v)
            case .hangul: return (0x1100...0x11FF).contains(v) || (0x3130...0x318F).contains(v) || (0xAC00...0xD7AF).contains(v)
            case .cyrillic: return (0x0400...0x052F).contains(v)
            case .thai: return (0x0E00...0x0E7F).contains(v)
            case .arabic:
                return (0x0600...0x06FF).contains(v) || (0x0750...0x077F).contains(v)
                    || (0xFB50...0xFDFF).contains(v) || (0xFE70...0xFEFF).contains(v)
            case .devanagari: return (0x0900...0x097F).contains(v)
            }
        }

        /// How much of `text` (ignoring spaces) is in this writing system.
        func share(of text: String) -> Double {
            let scalars = text.unicodeScalars.filter { !$0.properties.isWhitespace }
            guard !scalars.isEmpty else { return 0 }
            return Double(scalars.filter(contains).count) / Double(scalars.count)
        }
    }

    /// Lines from the Latin pass, with lines another pass read in its own writing put in their place.
    static func merge(_ passes: [[Line]]) -> [Line] {
        guard let baseIndex = passes.indices.first(where: { passes[$0].first?.script == .latin }) ?? passes.indices.first
        else { return [] }
        var result = passes[baseIndex]
        for (i, pass) in passes.enumerated() where i != baseIndex {
            result = result.flatMap { parted($0, beside: pass) }
            for line in pass where line.script != .latin {
                let share = line.script.share(of: line.text)
                guard share > 0 else { continue }
                let overlapping = result.indices.filter { overlaps(result[$0].box, line.box) && (isTurned(result[$0]) == isTurned(line) || result[$0].script != .latin) }
                // A line another pass read in its own writing stays unless this pass reads more of it.
                if overlapping.contains(where: { result[$0].script != .latin && result[$0].script.share(of: result[$0].text) >= share }) {
                    continue
                }
                var merged = line
                let latinLines = overlapping.filter { result[$0].script == .latin }.map { result[$0] }
                if !needsLatinPass(line, latinLines) {
                    // Everything Latin in it is plain letters and digits, which this pass reads as
                    // well, and in their place: the Latin pass garbles the characters around them
                    // and loses digits there ("500g前後 2杯" came out "50 前後 杯").
                    merged.text = line.text
                } else if let mixed = combining(latinLines, with: line) {
                    merged.text = mixed.text
                    merged.words = mixed.words
                } else {
                    merged.words = []
                    merged.text = restoringAccents(in: line.text, from: latinLines.map(\.text).joined(separator: " "))
                }
                // As far as both see it, but not over what this pass read beside it: the next tab of a menu.
                if needsLatinPass(line, latinLines) || line.script != .hanAndKana {
                    let whole = overlapping.reduce(line.box) { $0.union(result[$1].box) }
                    let beside = pass.filter { $0.box != line.box && overlaps($0.box, whole) && !overlaps($0.box, line.box) }
                    let left = beside.map(\.box.maxX).filter { $0 <= line.box.minX }.max() ?? whole.minX, right = beside.map(\.box.minX).filter { $0 >= line.box.maxX }.min() ?? whole.maxX
                    merged.box = CGRect(x: max(left, whole.minX), y: whole.minY, width: min(right, whole.maxX) - max(left, whole.minX), height: whole.height)
                }
                // The corners stay this pass's own: which way the line runs (bottom up for a
                // column of vertical writing) is what they tell.
                for j in overlapping.reversed() { result.remove(at: j) }
                result.append(merged)
            }
        }
        return result
    }

    /// Whether a line runs at a slant, such as a ribbon across the corner of a page: its box covers much that isn't its own.
    private static func isTurned(_ line: Line) -> Bool {
        guard line.quad.count == 4, line.quad[1].x > line.quad[0].x else { return false }
        return abs(line.quad[1].y - line.quad[0].y) > line.box.height * 0.35
    }

    /// A line of the Latin pass that runs over several lines of another one, a part for each of them.
    private static func parted(_ line: Line, beside others: [Line]) -> [Line] {
        guard line.script == .latin, !line.words.isEmpty, !isTurned(line) else { return [line] }
        let beside = others.filter { $0.script != .latin && overlaps($0.box, line.box) && !isTurned($0) }
        guard beside.count > 1 else { return [line] }
        func distance(_ word: Word, _ other: Line) -> CGFloat { max(other.box.minX - word.midX, word.midX - other.box.maxX, 0) }
        return beside.indices.compactMap { i in
            let words = line.words.filter { word in beside.indices.min { distance(word, beside[$0]) < distance(word, beside[$1]) } == i }
            guard let left = words.map(\.minX).min(), let right = words.map(\.maxX).max() else { return nil }
            var part = line
            (part.words, part.text, part.quad) = (words, words.map(\.text).joined(separator: " "), [])
            part.box = CGRect(x: left, y: line.box.minY, width: right - left, height: line.box.height)
            return part
        }
    }

    /// What the Latin pass makes of characters it doesn't know: digits and letters in one ("3999F7" for 3999円), letters of other
    /// writing ("4,03ЗГІ"), odd signs ("Áù฿}").
    private static func isGarbled(_ word: String) -> Bool {
        word.contains { c in
            c.isLetter && !c.unicodeScalars.allSatisfy(Script.latin.contains) || !c.isLetter && !c.isNumber && !".,-–—/()[]'’\"“”&:;%!?+#@*_=|°$€£¥•·~<>".contains(c)
        } || word.range(of: #"\d[\p{Lu}\]}]+\d?|[)\]}]\p{L}|\p{L}[\]}]\)"#, options: .regularExpression) != nil && word.filter(\.isNumber).count > word.filter(\.isLetter).count
    }

    /// Whether the Latin pass has something `line` (read by a Chinese or Japanese pass) lacks: a
    /// word with accents outside that writing's own runs, or a word of letters `line` doesn't have.
    static func needsLatinPass(_ line: Line, _ latin: [Line]) -> Bool {
        guard line.script == .hanAndKana, !line.words.isEmpty else { return true }
        let own = folded(line.text)
        return latin.flatMap(\.words).contains { word in
            guard !line.words.contains(where: { word.midX > $0.minX - 0.001 && word.midX < $0.maxX + 0.001 }) else { return false }
            let letters = word.text.filter(\.isLetter)
            guard letters.count >= 2, !isGarbled(word.text) else { return false }
            return letters.contains { !$0.isASCII } || !own.contains(folded(letters))
        }
    }

    /// A line mixing writing systems, put together: the Latin pass reads the Latin words (with their
    /// accents) and garbles the Japanese between them, the other pass reads that Japanese but
    /// strips accents. So the words the Latin pass read stay, except where they sit over a run the
    /// other pass read; the runs take their place, in order along the line. nil when there is no
    /// position to go by.
    static func combining(_ latin: [Line], with other: Line) -> (text: String, words: [Word])? {
        let runs = other.words
        guard !runs.isEmpty, !latin.isEmpty, latin.allSatisfy({ !$0.words.isEmpty }) else { return nil }
        let slack: CGFloat = 0.001
        let all = latin.flatMap(\.words).sorted { $0.minX < $1.minX }
        func covers(_ run: Word, _ word: Word) -> Bool { word.midX > run.minX - slack && word.midX < run.maxX + slack }
        var pieces = all.filter { word in !runs.contains { covers($0, word) } }
        for run in runs {
            var run = run
            let dropped = all.filter { covers(run, $0) }
            // The Japanese pass writes brackets and slashes full-width beside Latin words.
            var converted = ""
            for c in run.text {
                switch c {
                case "（": converted += converted.isEmpty || converted.last == " " ? "(" : " ("
                case "［": converted += converted.isEmpty || converted.last == " " ? "[" : " ["
                case "）": converted += ")"
                case "］": converted += "]"
                case "｜": converted += "|"
                case "／": converted += "/"
                default: converted.append(c)
                }
            }
            run.text = converted
            // What the Latin pass read as part of the garbled stretch: a separator before the
            // run, and a closing quote or full stop after it.
            if let lead = dropped.first?.text.first, "-–—|/".contains(lead), !run.text.hasPrefix(String(lead)) {
                pieces.append(Word(text: String(lead), minX: run.minX - slack, maxX: run.minX - slack))
            }
            if let last = dropped.last?.text {
                let tail = String(last.reversed().prefix { ".,!?\"”".contains($0) }.reversed())
                let own = String(run.text.reversed().prefix { ".,!?\"”！？。，：；".contains($0) }.reversed())
                let ownHalf = own.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? own
                if tail.count > ownHalf.count, tail.hasPrefix(ownHalf) { run.text += String(tail.dropFirst(ownHalf.count)) }
            }
            // A mark the run already ends with ("！") isn't repeated by the Latin pass's "!" after it.
            if let end = run.text.last, "！？。、，：；".contains(end) {
                let half = Character(String(end).applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? "")
                for i in pieces.indices where pieces[i].minX >= run.minX && pieces[i].minX < run.maxX + 0.03 {
                    pieces[i].text = String(pieces[i].text.drop { $0 == half })
                }
                pieces.removeAll { $0.text.isEmpty }
            }
            pieces.append(run)
        }
        // A closing quote, bracket or mark stands against the word before it.
        let ordered = pieces.sorted { $0.midX < $1.midX }
        var result = ""
        for piece in ordered {
            let closing = !piece.text.isEmpty && piece.text.allSatisfy { ")]}\"”'.,!?;:".contains($0) }
            if !result.isEmpty, !closing { result += " " }
            result += piece.text
        }
        return (result, ordered)
    }

    /// Lines top to bottom, left to right along a row.
    static func readingRows(of lines: [Line]) -> [[Line]] {
        var rows: [[Line]] = []
        for line in lines.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let last = rows.last?.last, abs(last.box.midY - line.box.midY) < min(last.box.height, line.box.height) / 2 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.map { $0.sorted { $0.box.minX < $1.box.minX } }
    }

    /// Same row and touching: at least half of the shorter line's height overlaps.
    private static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let vertical = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        let horizontal = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        return vertical >= min(a.height, b.height) / 2 && horizontal > 0
    }

    /// Other passes read Latin words without accents ("Nguyen"); takes them back from the Latin pass ("Nguyễn").
    static func restoringAccents(in text: String, from latin: String) -> String {
        var candidates = latin.split(separator: " ").map(String.init)
        return text.split(separator: " ", omittingEmptySubsequences: false).map { word -> String in
            let word = String(word)
            let key = folded(word)
            guard !key.isEmpty, let i = candidates.firstIndex(where: { folded($0) == key }) else { return word }
            let match = candidates[i]
            candidates.removeFirst(i + 1)
            return match
        }.joined(separator: " ")
    }

    private static func folded(_ word: String) -> String {
        word.replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "D")
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
    }

    // MARK: - Reading order

    /// Lines top to bottom, left to right on a row. Without line breaks, lines join into paragraphs
    /// that end where there is a gap above the next line.
    static func text(of lines: [Line], keepLineBreaks: Bool) -> String {
        var rows: [[Line]] = []
        for line in lines.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let last = rows.last?.last, abs(last.box.midY - line.box.midY) < min(last.box.height, line.box.height) / 2 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        var result = ""
        var previous: CGRect?
        for row in rows {
            let row = row.sorted { $0.box.minX < $1.box.minX }
            let text = row.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            let box = row.dropFirst().reduce(row[0].box) { $0.union($1.box) }
            if let previous {
                if keepLineBreaks || previous.minY - box.maxY > min(previous.height, box.height) * 0.8 {
                    result += "\n"
                } else if let end = result.unicodeScalars.last, let start = text.unicodeScalars.first,
                          !(Script.hanAndKana.contains(end) && Script.hanAndKana.contains(start)) {
                    result += " "
                }
            }
            result += text
            previous = box
        }
        return result
    }
}
