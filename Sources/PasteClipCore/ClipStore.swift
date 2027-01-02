import AppKit
import Combine
import UniformTypeIdentifiers

/// Watches the pasteboard and keeps a persisted history of clips, the user's pinboards
/// and the paste stack. Clips are always ordered newest first.
public final class ClipStore: ObservableObject {
    @Published public private(set) var items: [ClipItem] = []
    @Published public private(set) var pinboards: [Pinboard] = []
    /// While set, nothing new is kept: until then, or `.distantFuture` for until the user resumes.
    @Published public private(set) var pausedUntil: Date? {
        // What was copied meanwhile isn't caught up on, not even a copy made just before saving goes on.
        didSet { lastChangeCount = pasteboard.changeCount }
    }
    /// What the user chose: 0 for until they resume; nil when it isn't known any more.
    public private(set) var pauseMinutes: Int?
    public var paused: Bool { pausedUntil != nil }
    /// Minutes until saving goes on by itself; nil if it doesn't.
    public var pauseLeft: Int? {
        pausedUntil.flatMap { $0 == .distantFuture ? nil : max(1, Int(($0.timeIntervalSinceNow / 60).rounded(.up))) }
    }
    /// A copy by another app was let go by, as saving is paused.
    public var onSkipped: () -> Void = {}

    public func pause(minutes: Int = 0) {
        pauseMinutes = minutes
        pausedUntil = minutes > 0 ? Date().addingTimeInterval(Double(minutes) * 60) : .distantFuture
    }

    /// Goes on with a pause from before the app was quit, unless its time is up.
    public func pause(until end: Date?) {
        guard let end, end > Date() else { return }
        pauseMinutes = end == .distantFuture ? 0 : nil
        pausedUntil = end
    }

    public func resume() { pausedUntil = nil }

    /// Clips waiting to be pasted in order, oldest first. Local to this Mac.
    @Published public private(set) var stack: [UUID] = []
    /// While on, every new clip is also added to the end of the stack. Turning it off empties the stack.
    @Published public var stackMode = false {
        didSet { if !stackMode { stack.removeAll() } }
    }

    public var historyLimit = 500 { didSet { limitsChanged() } }
    /// The user cleared the history: what quotes the clips goes too.
    public var onCleared: () -> Void = {}
    /// 0 for no limit.
    public var retentionMinutes = 0 { didSet { limitsChanged() } }
    /// Cover keys and passwords in what is copied, and delete those clips early.
    public var hidesSecrets = true {
        didSet {
            guard !hidesSecrets, items.contains(where: { $0.secret != nil }) else { return }
            for i in items.indices { (items[i].secret, items[i].goesAt) = (nil, nil) }
            save()
        }
    }
    /// How long such a clip stays; 0 for as long as the others.
    public var secretMinutes = 10
    /// The user chose another length: it counts from now, but a clip they keep is kept.
    public func restartSecrets() {
        guard items.contains(where: { $0.goesAt != nil }) else { return }
        for i in items.indices where items[i].goesAt != nil { items[i].goesAt = secretEnd }
        save()
    }
    /// While true no clip goes for its age: what is on screen isn't taken away under the user's eyes.
    public var holdsStill: () -> Bool = { false }
    /// Copies made while one of these apps is frontmost are not recorded.
    public var excludedBundleIDs: Set<String> = []
    /// Skip clips that password managers mark as concealed.
    public var skipConcealed = true
    /// Skip clips that apps mark as transient or auto-generated.
    public var skipTransient = true
    /// Look for text in image clips with Vision.
    public var recognizesText = true
    /// Languages to look for in images, most likely first.
    public var recognitionLanguages = TextRecognizer.defaultLanguages
    /// While true, clipboard changes are let go by, as when PasteClip copies the selection in
    /// another app to read it and then puts the clipboard back.
    public var captureSuspended = false {
        didSet { if !captureSuspended { lastChangeCount = pasteboard.changeCount } }
    }

    /// Called after a clip is captured from the pasteboard.
    public var onCapture: ((ClipItem) -> Void)?

    public let directory: URL
    private let pasteboard: NSPasteboard
    private var lastChangeCount: Int
    private var timer: Timer?
    private let imageDir: URL
    private let richDir: URL
    /// Files of clips deleted a moment ago, for Undo. Emptied at launch, should the app have crashed.
    private let deletedDir: URL
    /// What was deleted in the last minutes, the latest last.
    private var deletions: [Deletion] = []
    /// How long a deleted clip can be brought back; its files are really gone after that.
    static let undoTime: TimeInterval = 300

    private struct Deletion {
        let id = UUID()
        let items: [ClipItem]
        /// Where they were in the stack.
        let stacked: [(Int, UUID)]
    }
    /// Whole pictures: a 5K screenshot is 59 MB decoded, so only the last few stay.
    private let imageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 200 << 20
        return cache
    }()
    private let ioQueue = DispatchQueue(label: "PasteClip.ClipStore.io", qos: .utility)
    /// Latest state waiting to be written. Only touched on ioQueue.
    private var unsaved: ([ClipItem], [Pinboard])?

    public static let usualFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PasteClip", isDirectory: true)

    /// - Parameters:
    ///   - directory: Where history is stored. Defaults to `~/Library/Application Support/PasteClip`.
    ///   - pasteboard: The pasteboard to watch. Tests pass a private named pasteboard.
    public init(directory: URL? = nil, pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        self.directory = directory ?? Self.usualFolder
        imageDir = self.directory.appendingPathComponent("images", isDirectory: true)
        richDir = self.directory.appendingPathComponent("rich", isDirectory: true)
        deletedDir = self.directory.appendingPathComponent("deleted", isDirectory: true)
        try? FileManager.default.removeItem(at: deletedDir)
        // Closed to the Mac's other accounts, also if the folder above it weren't.
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: self.directory.path)
        try? FileManager.default.createDirectory(at: imageDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: richDir, withIntermediateDirectories: true)
        lastChangeCount = pasteboard.changeCount
        load()
    }

    public func start() {
        sealWhatIsLeft()
        Self.removeOutside(all: true)
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.poll()
        }
        timer?.tolerance = 0.1
    }

    /// What has been here long enough goes, also when nothing new is copied.
    func tidyNow() {
        nextTidy = Date().addingTimeInterval(5)
        if applyLimits() { save() }
        tidyOutside()
    }

    // For tests: time goes by.
    func endPause() { pausedUntil = .distantPast }
    func endSecrets() { for i in items.indices where items[i].goesAt != nil { items[i].goesAt = .distantPast } }
    func age(by seconds: TimeInterval) { for i in items.indices { items[i].date -= seconds } }

    // MARK: - Capture

    public func poll() {
        if let end = pausedUntil, end <= Date() { resume() }
        if Date() >= nextTidy { tidyNow() }
        guard pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount
        guard !captureSuspended else { return }
        guard !paused else { return onSkipped() }

        let types = pasteboard.types ?? []
        guard !shouldSkip(types) else { return }

        let front = NSWorkspace.shared.frontmostApplication
        // An app without an identifier isn't PasteClip run without one (as in tests).
        if let own = Bundle.main.bundleIdentifier, front?.bundleIdentifier == own { return }
        if let id = front?.bundleIdentifier, excludedBundleIDs.contains(id) { return }

        guard let captured = capture(types: types) else {
            retryCapture(changeCount: lastChangeCount, attempt: 1, front: front)
            return
        }
        deliver(captured, front: front)
    }

    /// Respect password managers and other apps that mark data as private or temporary
    /// (https://nspasteboard.org).
    private func shouldSkip(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        let marks = Set(types.map(\.rawValue))
        if skipConcealed, marks.contains("org.nspasteboard.ConcealedType") { return true }
        return skipTransient && !marks.isDisjoint(with: ["org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"])
    }

    /// Apps announce a copy before its data is ready (a browser fetching an image from a blob can
    /// take seconds), and a read that came too early gave nothing and lost the copy. So look
    /// again for a few seconds, re-reading the types each time, as long as nothing newer was
    /// copied. What never turns up is noted in `captureLog`.
    private func retryCapture(changeCount: Int, attempt: Int, front: NSRunningApplication?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryInterval) { [weak self] in
            guard let self, self.pasteboard.changeCount == changeCount, !self.paused, !self.captureSuspended else { return }
            let types = self.pasteboard.types ?? []
            guard !self.shouldSkip(types) else { return }
            if let captured = self.capture(types: types) {
                self.deliver(captured, front: front)
            } else if attempt < Self.retryAttempts {
                self.retryCapture(changeCount: changeCount, attempt: attempt + 1, front: front)
            } else {
                self.logFailure(types: types, front: front, reason: "nothing readable after \(attempt) tries")
            }
        }
    }

    nonisolated(unsafe) static var retryInterval = 0.3
    private static let retryAttempts = 16

    private func deliver(_ captured: Captured, front: NSRunningApplication?) {
        switch captured {
        case .clip(let item):
            store(item, front: front)
        case .picture(let data):
            // Decoding and encoding a big picture is slow, so it is done off the main thread.
            let types = pasteboard.types ?? []
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let png = Self.pngData(fromImageData: data)
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard let png, let item = self.imageItem(png) else {
                        return self.logFailure(types: types, front: front, reason: "image of \(data.count) bytes could not be converted")
                    }
                    self.store(item, front: front)
                }
            }
        }
    }

    private func store(_ item: ClipItem, front: NSRunningApplication?) {
        var item = item
        item.sourceBundleID = front?.bundleIdentifier
        item.sourceName = front?.localizedName
        let stored = insert(item, isCopied: true)
        onCapture?(stored)
    }

    /// A new image clip holding `png`, or nil if it can't be written.
    private func imageItem(_ png: Data) -> ClipItem? {
        var item = ClipItem(kind: .image)
        let name = "\(item.id.uuidString).png"
        guard (try? Vault.shared.write(png, to: imageDir.appendingPathComponent(name))) != nil else { return nil }
        item.imageFile = name
        return item
    }

    /// Any picture format, as PNG.
    static func pngData(fromImageData data: Data) -> Data? {
        if let rep = NSBitmapImageRep(data: data), let png = rep.representation(using: .png, properties: [:]) { return png }
        return NSImage(data: data)?.pngData
    }

    /// The first picture on the pasteboard that isn't a PNG: TIFF, then JPEG, HEIC, GIF, WebP, PDF
    /// or whatever else the system knows as an image.
    private func otherImageData(in types: [NSPasteboard.PasteboardType]) -> Data? {
        let pictures = types.filter { type in
            guard type != .png, let ut = UTType(type.rawValue) else { return false }
            return ut.conforms(to: .image) || ut.conforms(to: .pdf)
        }
        for type in pictures.sorted(by: { $0 == .tiff && $1 != .tiff }) {
            if let data = pasteboard.data(forType: type), !data.isEmpty { return data }
        }
        return nil
    }

    // MARK: - Capture log

    /// Where copies that couldn't be kept are noted: when, which app, and each pasteboard type
    /// with its size. Never the content. It stays on this Mac, for finding out why a copy was missed.
    public var captureLog: URL { directory.appendingPathComponent("capture-failures.log") }

    private func logFailure(types: [NSPasteboard.PasteboardType], front: NSRunningApplication?, reason: String) {
        let sizes = (pasteboard.pasteboardItems ?? []).flatMap { item in
            item.types.map { "\($0.rawValue)=\(item.data(forType: $0)?.count ?? -1)" }
        }
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(front?.bundleIdentifier ?? "?") \(reason): \(sizes.isEmpty ? types.map(\.rawValue) : sizes)\n"
        let url = captureLog
        ioQueue.async {
            let old = (try? Data(contentsOf: url)) ?? Data()
            // Keep the file small: when it grows past 64 KB the older half goes.
            let kept = old.count > 65_536 ? old.suffix(old.count / 2) : old[...]
            try? (Data(kept) + Data(line.utf8)).write(to: url)
        }
    }

    private enum Captured { case clip(ClipItem), picture(Data) }

    private func capture(types: [NSPasteboard.PasteboardType]) -> Captured? {
        if types.contains(.fileURL),
           let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            return .clip(ClipItem(kind: .file, filePaths: urls.map(\.path)))
        }
        if let string = pasteboard.string(forType: .string), !Self.isBlank(string) {
            return .clip(textItem(string, rich: richData(in: types)))
        }
        // A PNG is kept as it came. Decoding a large screenshot and encoding it again froze the
        // app for a moment on every copy, so other formats are converted off the main thread.
        if let png = pasteboard.data(forType: .png).flatMap({ Self.isPNG($0) ? $0 : nil }) {
            return imageItem(png).map { .clip($0) }
        }
        if let data = otherImageData(in: types) { return .picture(data) }
        // Some apps copy only formatted text, with no plain version alongside.
        if let rich = richData(in: types), let string = Self.attributedString(from: rich.0, type: rich.1)?.string,
           !Self.isBlank(string.replacingOccurrences(of: "\u{FFFC}", with: "")) {
            return .clip(textItem(string, rich: rich))
        }
        return nil
    }

    private static func isBlank(_ string: String) -> Bool {
        string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A text clip, keeping its formatting. Links keep theirs too: a linked URL can carry a
    /// different label or style in the app it came from.
    private func textItem(_ string: String, rich: (Data, String)?) -> ClipItem {
        var item = ClipItem(kind: ClipKind.detect(string), text: string)
        let contents = item.kind == .color ? nil : pasteboardContents()
        var rich = rich
        // Slack's own formatting, also kept as RTF so other apps get the bold and links.
        if rich == nil, let contents, let text = SlackFormatting.attributedString(from: contents),
           let rtf = Self.rtf(of: SlackFormatting.portable(text)) {
            rich = (rtf, "rtf")
        }
        if item.kind != .color, let (data, type) = rich {
            let name = "\(item.id.uuidString).\(type)"
            if (try? Vault.shared.write(data, to: richDir.appendingPathComponent(name))) != nil {
                item.richFile = name
                item.richType = type
            }
        }
        if let contents { item.pasteboardFile = write(contents, name: "\(item.id.uuidString).pasteboard") }
        return item
    }

    private func write(_ contents: [[String: Data]], name: String) -> String? {
        guard let data = try? PropertyListSerialization.data(fromPropertyList: contents, format: .binary, options: 0),
              (try? Vault.shared.write(data, to: richDir.appendingPathComponent(name))) != nil else { return nil }
        return name
    }

    /// The clip's text with its formatting, for showing and editing. Slack's own formatting comes
    /// first, as only it has mentions.
    public func formattedText(for item: ClipItem) -> NSAttributedString? {
        if let contents = pasteboardContents(for: item), let text = SlackFormatting.attributedString(from: contents) {
            return text
        }
        guard let (data, type) = richData(for: item) else { return nil }
        if type == "html", let text = Self.toEdit(Self.htmlSource(data)), text.length > 0 { return text }
        return Self.attributedString(from: data, type: type)
    }

    /// Plain text, RTF and HTML under their own and their legacy names: `text` and `richFile`
    /// already hold those.
    private static let plainTypes: Set<String> = [
        "public.utf8-plain-text", "public.utf16-plain-text", "public.utf16-external-plain-text",
        "public.plain-text", "public.text", "com.apple.traditional-mac-plain-text", "NSStringPboardType",
        "public.rtf", "NeXT Rich Text Format v1.0 pasteboard type", "public.html", "Apple HTML pasteboard type",
    ]
    private static let maxPasteboardBytes = 20 << 20

    /// Every type on the pasteboard, item by item, when there's more to it than plain text,
    /// RTF and HTML: apps such as Slack, VS Code and Office keep their formatting in types of
    /// their own and read only those back. Markers like "concealed" are left out, and so is
    /// anything too large.
    private func pasteboardContents() -> [[String: Data]]? {
        guard let items = pasteboard.pasteboardItems, !items.isEmpty else { return nil }
        let types = items.flatMap { $0.types.map(\.rawValue) }
        // `dyn.` types are aliases the system makes up for old type names.
        let extra = types.contains { !Self.plainTypes.contains($0) && !$0.hasPrefix("dyn.") && !$0.hasPrefix("org.nspasteboard.") }
        guard items.count > 1 || extra else { return nil }
        var total = 0
        let contents = items.map { item in
            var entry: [String: Data] = [:]
            for type in item.types where !type.rawValue.hasPrefix("org.nspasteboard.") {
                guard let data = item.data(forType: type), total + data.count <= Self.maxPasteboardBytes else { continue }
                total += data.count
                entry[type.rawValue] = data
            }
            return entry
        }
        return contents.contains { !$0.isEmpty } ? contents : nil
    }

    /// What `pasteboardFile` holds.
    func pasteboardContents(for item: ClipItem) -> [[String: Data]]? {
        guard let name = item.pasteboardFile,
              let data = Vault.shared.read(richDir.appendingPathComponent(name)) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Data]]
    }

    /// The copied formatting, as RTF or HTML. RTFD (Notes, Pages, TextEdit with pictures) is kept
    /// as RTF: its text formatting and links survive, its pictures don't.
    private func richData(in types: [NSPasteboard.PasteboardType]) -> (Data, String)? {
        if types.contains(.rtf), let data = pasteboard.data(forType: .rtf) { return (data, "rtf") }
        if types.contains(.rtfd), let data = pasteboard.data(forType: .rtfd),
           let text = NSAttributedString(rtfd: data, documentAttributes: nil),
           let rtf = Self.rtf(of: text) {
            return (rtf, "rtf")
        }
        if types.contains(.html), let data = pasteboard.data(forType: .html) { return (data, "html") }
        return nil
    }

    /// Reads formatted text stored as `rtf` or `html`, without a picture fetched for it. In a font other apps know, as it may be
    /// changed and saved.
    public static func attributedString(from data: Data, type: String) -> NSAttributedString? {
        guard type != "rtf" else { return NSAttributedString(rtf: data, documentAttributes: nil) }
        return HTMLLook.text(from: htmlSource(data), size: 13, family: "Helvetica")
    }

    /// A copied page or message to be changed and saved: AppKit's reader keeps all of it, such as highlights, grey words and tables.
    /// Whatever it would fetch is taken out first, and an emoji's picture becomes the emoji.
    private static func toEdit(_ html: String) -> NSAttributedString? {
        var kept = html
        if let pictures = try? NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: .caseInsensitive) {
            for found in pictures.matches(in: kept, range: NSRange(kept.startIndex..., in: kept)).reversed() {
                if let place = Range(found.range, in: kept) { kept.replaceSubrange(place, with: HTMLLook.words(forPicture: String(kept[place]))) }
            }
        }
        for fetched in [#"(?s)<(script|svg|object|video|audio|iframe)\b.*?</\1\s*>"#, #"<(link|iframe|object|embed|video|audio|source|script|base|input|meta\s[^>]*refresh)\b[^>]*>"#, #"url\([^)]*\)"#, #"@import[^;<]*;?"#, #"\sbackground\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#] {
            kept = kept.replacingOccurrences(of: fetched, with: "", options: [.regularExpression, .caseInsensitive])
        }
        // Where the page says nothing: a font other apps know, not the reader's own Times.
        return NSAttributedString(html: Data(("<style>body{font-family:Helvetica;font-size:13px}</style>" + kept).utf8), options: [.characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil)
    }

    private static func htmlSource(_ data: Data) -> String {
        // Some apps write UTF-16.
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16) { return text }
        if data.count > 3, data[data.startIndex + 1] == 0, let text = String(data: data, encoding: .utf16LittleEndian) { return text }
        return String(decoding: data, as: UTF8.self)
    }

    /// The formatting to read, off the main thread: a clip's file, and what to make of it.
    public func reading(of item: ClipItem) -> (@Sendable (CGFloat) -> NSAttributedString?)? {
        guard item.hasFormatting else { return nil }
        let slack = item.pasteboardFile.map(richDir.appendingPathComponent(_:)), url = richURL(for: item), type = item.richType
        return { size in
            if let slack, let data = Vault.shared.read(slack), let contents = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Data]],
               let text = SlackFormatting.attributedString(from: contents) { return text }
            guard let url, let data = Vault.shared.read(url) else { return nil }
            return type == "rtf" ? NSAttributedString(rtf: data, documentAttributes: nil) : HTMLLook.text(from: Self.htmlSource(data), size: size)
        }
    }

    static func rtf(of text: NSAttributedString) -> Data? {
        text.rtf(from: NSRange(location: 0, length: text.length), documentAttributes: [:])
    }

    /// Adds a clip at the top. A clip with the same content is moved up instead, keeping its
    /// id, title, pin and pinboard. Returns the clip as stored.
    @discardableResult
    func insert(_ item: ClipItem, isCopied: Bool = false) -> ClipItem {
        var item = item
        // Changed on a copy and put back at once: whoever watches `items` must never see a clip
        // that's only moving as gone (the preview would jump to the one beside it).
        var changed = items
        if item.kind != .image,
           let i = changed.firstIndex(where: { $0.kind == item.kind && $0.contentKey == item.contentKey }) {
            var existing = changed.remove(at: i)
            existing.date = item.date
            existing.sourceBundleID = item.sourceBundleID ?? existing.sourceBundleID
            existing.sourceName = item.sourceName ?? existing.sourceName
            // A copy with formatting replaces the old formatting; a plain copy of the same text keeps it.
            if item.hasFormatting {
                deleteFormatting(of: existing)
                existing.richFile = item.richFile
                existing.richType = item.richType
                existing.pasteboardFile = item.pasteboardFile
            }
            item = existing
        }
        judge(&item, isCopied: isCopied)
        changed.insert(item, at: 0)
        items = changed
        if stackMode {
            stack.removeAll { $0 == item.id }
            stack.append(item.id)
        }
        applyLimits()
        save()
        if item.kind == .image, item.ocrText == nil { recognizeText(in: item) }
        return item
    }

    /// Reads the text in an image clip or a copied image file now, whatever the setting, keeps it
    /// with the clip (so it can be searched and is ready next time) and hands it over. A clip that
    /// already has its text gets it straight back.
    public func readText(in item: ClipItem, completion: @escaping (String?) -> Void) {
        if let text = item.ocrText { return completion(text) }
        guard item.isImage, let url = pictureURL(for: item) else { return completion(nil) }
        TextRecognizer.recognize(imageAt: url, languages: recognitionLanguages, waitedFor: true) { [weak self] text in
            if let self, let text, let i = self.index(of: item.id) {
                self.items[i].ocrText = text
                self.items[i].ocrVersion = TextRecognizer.version
                self.save()
            }
            completion(text)
        }
    }

    private func recognizeText(in item: ClipItem) {
        guard recognizesText, let url = imageURL(for: item) else { return }
        TextRecognizer.recognize(imageAt: url, languages: recognitionLanguages) { [weak self] text in
            guard let self, let text, let i = self.index(of: item.id) else { return }
            self.items[i].ocrText = text
                self.items[i].ocrVersion = TextRecognizer.version
            self.save()
        }
    }

    private func limitsChanged() {
        if applyLimits() { save() }
    }

    /// Drops unkept clips beyond the history limit or older than the retention period. True if any were.
    @discardableResult
    private func applyLimits() -> Bool {
        let cutoff = retentionMinutes > 0 ? Date().addingTimeInterval(-Double(retentionMinutes) * 60) : nil, now = Date(), stays = holdsStill(), waiting = Set(stack)
        var count = 0
        var removed: [ClipItem] = []
        let kept = items.filter { item in
            // What waits on the paste stack is still to be pasted.
            if item.isKept || waiting.contains(item.id) { return true }
            count += 1
            let isOver = item.goesAt.map { $0 <= now } == true
            if count > historyLimit || !stays && (isOver || cutoff.map { item.date < $0 } == true) {
                removed.append(item)
                return false
            }
            return true
        }
        // Every assignment redraws the shelf's row, so only when there's something gone.
        guard !removed.isEmpty else { return false }
        items = kept
        removed.forEach(deleteFiles)
        let ids = Set(removed.map(\.id))
        stack.removeAll { ids.contains($0) }
        return true
    }

    // MARK: - Clip actions

    public func item(withID id: UUID) -> ClipItem? {
        items.first { $0.id == id }
    }

    private func index(of id: UUID) -> Int? {
        items.firstIndex { $0.id == id }
    }

    /// Puts the clip back on the pasteboard without re-recording it, and moves it to the top.
    public func copyToPasteboard(_ item: ClipItem, plainText: Bool = false) {
        put(item, plainText: plainText)
        guard let i = index(of: item.id) else { return }
        var changed = items
        var moved = changed.remove(at: i)
        moved.date = Date()
        if moved.goesAt != nil { moved.goesAt = secretEnd }
        changed.insert(moved, at: 0)
        items = changed
        save()
    }

    private func put(_ item: ClipItem, plainText: Bool) {
        pasteboard.clearContents()
        switch item.kind {
        case .text, .link, .color:
            if !plainText, let contents = pasteboardContents(for: item) {
                // Exactly what the source app copied, plus HTML for browsers if it had only RTF.
                let extra = richRepresentations(for: item)
                let entries = contents.enumerated().map { n, entry in
                    let pasteboardItem = NSPasteboardItem()
                    for (type, data) in entry { pasteboardItem.setData(data, forType: .init(type)) }
                    if n == 0 {
                        if entry[NSPasteboard.PasteboardType.string.rawValue] == nil {
                            pasteboardItem.setString(item.text ?? "", forType: .string)
                        }
                        for (type, data) in extra where entry[type.rawValue] == nil { pasteboardItem.setData(data, forType: type) }
                    }
                    return pasteboardItem
                }
                pasteboard.writeObjects(entries)
            } else {
                pasteboard.setString(item.text ?? "", forType: .string)
                if !plainText {
                    for (type, data) in richRepresentations(for: item) { pasteboard.setData(data, forType: type) }
                }
            }
        case .image:
            if plainText, let text = item.ocrText {
                pasteboard.setString(text, forType: .string)
            } else if let png = imageURL(for: item).flatMap(Vault.shared.read) {
                pasteboard.writeObjects([Self.pictureEntry(png)])
            }
        case .file:
            if plainText {
                pasteboard.setString(item.contentKey, forType: .string)
            } else {
                pasteboard.writeObjects((item.filePaths ?? []).map { URL(fileURLWithPath: $0) as NSURL })
            }
        }
        lastChangeCount = pasteboard.changeCount
    }

    /// Several clips as pasted into an app: pictures and files that follow each other go together, in one
    /// ⌘V, and so do texts; only a mix of both takes several, each part in its place.
    public static func pasteSteps(_ items: [ClipItem], plainText: Bool = false) -> [[ClipItem]] {
        var steps: [[ClipItem]] = [], wasWords: Bool?
        for item in items {
            // Plain text turns a picture into the text in it, and a file into its path.
            let words = item.isTextual || (plainText && (item.kind == .file || item.ocrText != nil))
            if words == wasWords { steps[steps.count - 1].append(item) } else { steps.append([item]) }
            wasWords = words
        }
        return steps
    }

    /// Puts one of `pasteSteps` on the pasteboard. The clips stay where they are in the history.
    public func putOnPasteboard(_ step: [ClipItem], plainText: Bool = false) {
        if step.count == 1 { put(step[0], plainText: plainText) } else { put(step, plainText: plainText) }
    }

    /// Puts several clips on the pasteboard to paste together, in the order given. Text goes as
    /// one text, a line apart (plain: their formatting doesn't join up); pictures and files go together
    /// as files, the way Finder copies them; a mix with text goes as one pasteboard item per clip. Plain text also turns images into the text
    /// found in them and files into their paths. The clips move to the top, keeping their order.
    public func copyToPasteboard(_ items: [ClipItem], plainText: Bool = false) {
        guard items.count > 1 else {
            if let item = items.first { copyToPasteboard(item, plainText: plainText) }
            return
        }
        put(items, plainText: plainText)
        let now = Date()
        var changed = self.items
        for (n, item) in items.enumerated().reversed() {
            guard let i = changed.firstIndex(where: { $0.id == item.id }) else { continue }
            var moved = changed.remove(at: i)
            // A moment apart, so sorting by date keeps them in this order.
            moved.date = now.addingTimeInterval(-Double(n) / 1000)
            if moved.goesAt != nil { moved.goesAt = secretEnd }
            changed.insert(moved, at: 0)
        }
        self.items = changed
        save()
    }

    private func put(_ items: [ClipItem], plainText: Bool) {
        pasteboard.clearContents()
        let texts = items.map { item -> String? in
            switch item.kind {
            case .text, .link, .color: return item.text
            case .image: return plainText ? item.ocrText : nil
            case .file: return plainText ? item.contentKey : nil
            }
        }
        // The same file copied again and again sits in several clips; it is pasted once.
        var seenFiles = Set<String>()
        if texts.allSatisfy({ $0 == nil }) {
            // Nothing but the files: chats then take them all from one ⌘V, while with a picture beside
            // its file some (Orca) take that one and leave the rest.
            let paths = items.flatMap { $0.kind == .image ? [outside($0)?.path].compactMap { $0 } : $0.filePaths ?? [] }
            pasteboard.writeObjects(paths.filter { seenFiles.insert($0).inserted }.map { URL(fileURLWithPath: $0) as NSURL })
        } else if texts.allSatisfy({ $0 != nil }) {
            pasteboard.setString(texts.compactMap { $0 }.joined(separator: "\n"), forType: .string)
        } else {
            // One pasteboard item per picture and per file (a clip can hold several files). Pictures
            // carry their file as well as the PNG: Finder, Slack and Mail take several files at
            // once but read only the first bare image.
            pasteboard.writeObjects(items.flatMap { item -> [NSPasteboardItem] in
                switch item.kind {
                case .text, .link, .color:
                    let entry = NSPasteboardItem()
                    entry.setString(item.text ?? "", forType: .string)
                    return [entry]
                case .image:
                    let entry = NSPasteboardItem()
                    if let url = outside(item) { entry.setString(url.absoluteString, forType: .fileURL) }
                    if let png = imageURL(for: item).flatMap(Vault.shared.read) { entry.setData(png, forType: .png) }
                    return entry.types.isEmpty ? [] : [entry]
                case .file:
                    return (item.filePaths ?? []).filter { seenFiles.insert($0).inserted }.map { path in
                        let entry = NSPasteboardItem()
                        entry.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
                        return entry
                    }
                }
            })
        }
        lastChangeCount = pasteboard.changeCount
    }

    /// A picture for the pasteboard: its PNG as it is on disk, and a TIFF made only if an app asks
    /// for one. Making the TIFF every time held up pasting a large screenshot.
    private static func pictureEntry(_ png: Data) -> NSPasteboardItem {
        let entry = NSPasteboardItem()
        entry.setData(png, forType: .png)
        entry.setDataProvider(TIFFProvider(png), forTypes: [.tiff])
        return entry
    }

    private final class TIFFProvider: NSObject, NSPasteboardItemDataProvider {
        private let png: Data
        init(_ png: Data) { self.png = png }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            if let tiff = NSImage(data: png)?.tiffRepresentation { item.setData(tiff, forType: type) }
        }
    }

    /// Puts text on the clipboard without adding it to history.
    public func copyWithoutSaving(_ text: String, html: String? = nil) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if let html { pasteboard.setString(html, forType: .html) }
        lastChangeCount = pasteboard.changeCount
    }

    /// A picture, the same way.
    public func copyWithoutSaving(picture png: Data) {
        pasteboard.clearContents()
        pasteboard.writeObjects([Self.pictureEntry(png)])
        lastChangeCount = pasteboard.changeCount
    }

    /// Copies what was read or made here, such as the text of a screenshot or a translation, and keeps it as a clip,
    /// except while saving is paused.
    public func copyMade(_ text: String, source: String, html: String? = nil) {
        if !paused, let item = addText(text, source: source, html: html) { copyToPasteboard(item) } else { copyWithoutSaving(text, html: html) }
    }

    /// Adds a text clip typed by the user, or read from the screen.
    @discardableResult
    public func addText(_ text: String, title: String? = nil, source: String = "PasteClip", html: String? = nil) -> ClipItem? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var item = ClipItem(kind: ClipKind.detect(text), text: text, sourceBundleID: Bundle.main.bundleIdentifier,
                            sourceName: source)
        item.title = title
        if let html, item.kind == .text {
            let name = "\(item.id.uuidString).html"
            if (try? Vault.shared.write(Data(html.utf8), to: richDir.appendingPathComponent(name))) != nil { (item.richFile, item.richType) = (name, "html") }
        }
        return insert(item)
    }

    /// Adds an image clip made in PasteClip, such as an edited copy of another image.
    @discardableResult
    /// `base` and `spotlights` are for an image saved with Spotlight marks (see `ClipItem.spotlightBase`).
    public func addImage(_ png: Data, title: String? = nil, source: String = "PasteClip", screenFrame: CGRect? = nil,
                         base: Data? = nil, spotlights: [CGRect]? = nil) -> ClipItem? {
        var item = ClipItem(kind: .image, sourceBundleID: Bundle.main.bundleIdentifier, sourceName: source)
        item.screenFrame = screenFrame
        let name = "\(item.id.uuidString).png"
        guard (try? Vault.shared.write(png, to: imageDir.appendingPathComponent(name))) != nil else { return nil }
        item.imageFile = name
        if let base, let spotlights, !spotlights.isEmpty {
            let baseName = "\(item.id.uuidString)-base.png"
            if (try? Vault.shared.write(base, to: imageDir.appendingPathComponent(baseName))) != nil {
                item.spotlightBase = baseName
                item.spotlights = spotlights
            }
        }
        item.title = title
        return insert(item)
    }

    public func setTitle(_ item: ClipItem, _ title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        update(item.id) {
            $0.title = t.isEmpty ? nil : t
            if !t.isEmpty { $0.goesAt = nil }
        }
    }

    /// Replaces the text of a text, link or colour clip. Formatting is dropped and the kind re-detected.
    public func updateText(_ item: ClipItem, _ text: String) {
        guard item.isTextual, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let current = self.item(withID: item.id), current.text != text else { return }
        deleteFormatting(of: current)
        update(item.id) {
            $0.text = text
            $0.kind = ClipKind.detect(text)
            $0.richFile = nil
            $0.richType = nil
            $0.pasteboardFile = nil
            judge(&$0)
        }
    }

    /// Replaces the text of a clip with formatted text, saved as RTF so styles and links are kept.
    public func updateText(_ item: ClipItem, _ text: NSAttributedString) {
        guard item.isTextual, !Self.isBlank(text.string), let current = self.item(withID: item.id) else { return }
        guard let data = Self.rtf(of: SlackFormatting.portable(text)) else { return updateText(item, text.string) }
        // New names for every edit, so views that cache the formatting by file see the change.
        let stem = "\(item.id.uuidString)-\(UUID().uuidString.prefix(8))"
        guard (try? Vault.shared.write(data, to: richDir.appendingPathComponent("\(stem).rtf"))) != nil else { return }
        // Slack's formatting is rewritten with the new text; other apps' own formats still hold
        // the old text, so they go.
        let appFormats = pasteboardContents(for: current)
            .flatMap { SlackFormatting.contents($0, replacingTextWith: text) }
            .flatMap { write($0, name: "\(stem).pasteboard") }
        deleteFormatting(of: current)
        update(item.id) {
            $0.text = text.string
            $0.kind = ClipKind.detect(text.string)
            $0.richFile = "\(stem).rtf"
            $0.richType = "rtf"
            $0.pasteboardFile = appFormats
            judge(&$0)
        }
    }

    public func delete(_ item: ClipItem) {
        delete([item])
    }

    /// Deletes several clips at once, saving once.
    public func delete(_ items: [ClipItem]) {
        let ids = Set(items.map(\.id))
        let current = self.items.filter { ids.contains($0.id) }
        guard !current.isEmpty else { return }
        current.forEach(deleteFiles(of:))
        self.items.removeAll { ids.contains($0.id) }
        stack.removeAll { ids.contains($0) }
        save()
    }

    /// Deletes clips the user chose, which `undoDelete` brings back for a few minutes.
    public func deleteForNow(_ items: [ClipItem]) {
        let ids = Set(items.map(\.id))
        let current = self.items.filter { ids.contains($0.id) }
        guard !current.isEmpty else { return }
        try? FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
        for url in current.flatMap(files(of:)) {
            try? FileManager.default.moveItem(at: url, to: deletedDir.appendingPathComponent(url.lastPathComponent))
        }
        let deletion = Deletion(items: current, stacked: stack.enumerated().filter { ids.contains($0.element) }.map { ($0.offset, $0.element) })
        deletions.append(deletion)
        delete(current)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.undoTime) { [weak self] in
            guard let self, let i = self.deletions.firstIndex(where: { $0.id == deletion.id }) else { return }
            self.forget(self.deletions.remove(at: i))
        }
    }

    public var canUndoDelete: Bool { !deletions.isEmpty }

    /// Brings back what was deleted last, where it was, with its title, pinboard and formatting.
    @discardableResult
    public func undoDelete() -> [ClipItem] {
        guard let deletion = deletions.popLast() else { return [] }
        var changed = items
        var stack = stack
        for (index, id) in deletion.stacked where stackMode { stack.insert(id, at: min(index, stack.count)) }
        var restored: [ClipItem] = []
        for var item in deletion.items {
            // Copied again meanwhile: one clip, in its new place, with what the old one had.
            let again = item.kind == .image ? nil : changed.firstIndex { $0.kind == item.kind && $0.contentKey == item.contentKey }
            if let again, changed[again].isKept || changed[again].title != nil {
                stack.removeAll { $0 == item.id }
                restored.append(changed[again])
                continue
            }
            for url in files(of: item) {
                try? FileManager.default.moveItem(at: deletedDir.appendingPathComponent(url.lastPathComponent), to: url)
            }
            if let board = item.pinboardID, pinboard(withID: board) == nil { item.pinboardID = nil }
            if let again {
                let newer = changed[again]
                item.date = newer.date
                deleteFiles(of: newer)
                changed[again] = item
                stack = stack.contains(item.id) ? stack.filter { $0 != newer.id } : stack.map { $0 == newer.id ? item.id : $0 }
            } else {
                changed.insert(item, at: changed.firstIndex { $0.date <= item.date } ?? changed.count)
            }
            restored.append(item)
        }
        forget(deletion)
        items = changed
        self.stack = stack
        save()
        for item in restored where item.kind == .image && item.ocrText == nil { recognizeText(in: item) }
        return restored
    }

    /// Its files that weren't put back go for good.
    private func forget(_ deletion: Deletion) {
        for url in deletion.items.flatMap(files(of:)) {
            try? FileManager.default.removeItem(at: deletedDir.appendingPathComponent(url.lastPathComponent))
        }
    }

    private func forgetDeletions() {
        deletions.removeAll()
        try? FileManager.default.removeItem(at: deletedDir)
    }

    public func clearHistory() {
        forgetDeletions()
        let removed = items.filter { !$0.isKept }
        removed.forEach(deleteFiles)
        items.removeAll { !$0.isKept }
        stack.removeAll { id in removed.contains { $0.id == id } }
        save()
        onCleared()
    }

    private func update(_ id: UUID, _ change: (inout ClipItem) -> Void) {
        guard let i = index(of: id) else { return }
        change(&items[i])
        save()
    }

    // MARK: - Secrets

    private var secretEnd: Date? { secretMinutes > 0 ? Date().addingTimeInterval(Double(secretMinutes) * 60) : nil }

    /// Looks for keys and passwords in a clip just copied or changed. One the user keeps, or said has none, stays so. Only what was
    /// copied elsewhere goes early: what the user wrote here, or gave a name, is meant to stay.
    private func judge(_ item: inout ClipItem, isCopied: Bool = false) {
        guard item.isTextual, item.kind != .color, hidesSecrets, item.isNoSecret != true, let text = item.text, let found = Secrets.find(in: text) else { return (item.secret, item.goesAt) = (nil, nil) }
        let isKeptOn = item.secret != nil && item.goesAt == nil
        item.secret = found.name
        item.goesAt = isKeptOn || !isCopied || item.title != nil || text.utf16.count > Secrets.shortEnough ? nil : secretEnd
    }

    /// It stays as long as other clips; still covered.
    public func keepSecret(_ item: ClipItem) { update(item.id) { $0.goesAt = nil } }

    /// Nothing in it needs covering.
    public func isNoSecret(_ item: ClipItem) { update(item.id) { ($0.secret, $0.goesAt, $0.isNoSecret) = (nil, nil, true) } }

    /// How many clips a shorter time or a smaller number would delete at once.
    public func losing(limit: Int, minutes: Int) -> Int {
        let cutoff = Date().addingTimeInterval(-Double(minutes) * 60), others = items.filter { !$0.isKept && !stack.contains($0.id) }
        return others.enumerated().filter { $0.offset >= limit || minutes > 0 && $0.element.date < cutoff }.count
    }

    // MARK: - Pinboards

    @discardableResult
    public func createPinboard(name: String, colorIndex: Int) -> Pinboard {
        var board = Pinboard(name: name, colorIndex: colorIndex)
        // Once the user has ordered the pinboards, new ones go at the end.
        if let last = pinboards.compactMap(\.order).max() { board.order = last + 1 }
        pinboards.append(board)
        save()
        return board
    }

    public func updatePinboard(_ board: Pinboard) {
        guard let i = pinboards.firstIndex(where: { $0.id == board.id }) else { return }
        pinboards[i] = board
        save()
    }

    /// Deletes the pinboard. Its clips stay in history.
    public func deletePinboard(_ board: Pinboard) {
        pinboards.removeAll { $0.id == board.id }
        for i in items.indices where items[i].pinboardID == board.id { items[i].pinboardID = nil }
        save()
    }

    /// Moves the pinboard to `index` among the pinboards.
    public func movePinboard(_ id: UUID, to index: Int) {
        guard let from = pinboards.firstIndex(where: { $0.id == id }) else { return }
        let board = pinboards.remove(at: from)
        pinboards.insert(board, at: min(max(index, 0), pinboards.count))
        for i in pinboards.indices { pinboards[i].order = Double(i) }
        save()
    }

    /// Moves a clip onto a pinboard, at the front, or off any pinboard when `board` is nil.
    public func setPinboard(_ item: ClipItem, _ board: Pinboard?) {
        guard item.pinboardID != board?.id else { return }
        let front = board.map { b in items.filter { $0.pinboardID == b.id }.map(\.boardKey).min() ?? 0 }
        update(item.id) {
            $0.pinboardID = board?.id
            $0.boardOrder = front.map { $0 - 1 }
        }
    }

    /// Moves a clip on its pinboard to where `target` is, shifting the clips in between.
    public func moveClip(_ id: UUID, to target: UUID) {
        guard id != target, let board = item(withID: id)?.pinboardID,
              item(withID: target)?.pinboardID == board else { return }
        var ordered = items.enumerated().filter { $0.element.pinboardID == board }
            .sorted { ($0.element.boardKey, $0.offset) < ($1.element.boardKey, $1.offset) }
            .map(\.element.id)
        guard let from = ordered.firstIndex(of: id), let to = ordered.firstIndex(of: target) else { return }
        ordered.remove(at: from)
        ordered.insert(id, at: to)
        // Renumber from the current front, so clips added later still go before these.
        let base = items.filter { $0.pinboardID == board }.map(\.boardKey).min() ?? 0
        let position = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($1, base + Double($0)) })
        for i in items.indices {
            if let p = position[items[i].id] { items[i].boardOrder = p }
        }
        save()
    }

    // MARK: - Paste stack

    public var stackItems: [ClipItem] {
        stack.compactMap(item(withID:))
    }

    public func addToStack(_ item: ClipItem) {
        stack.removeAll { $0 == item.id }
        stack.append(item.id)
    }

    public func removeFromStack(_ item: ClipItem) {
        stack.removeAll { $0 == item.id }
    }

    /// Takes the next clip off the stack.
    public func popStack() -> ClipItem? {
        while !stack.isEmpty {
            if let item = item(withID: stack.removeFirst()) { return item }
        }
        return nil
    }

    // MARK: - Pictures for other apps

    /// Other apps take several pictures as files and can't read ours, so those are written out for them, and removed once
    /// something else has been on the clipboard for a while: a chat may still be sending them.
    private static let outsideFolder = FileManager.default.temporaryDirectory.appendingPathComponent("PasteClip-pictures", isDirectory: true)
    private static let outsideTime: TimeInterval = 600
    private var wroteOutside: Date?
    private var nextTidy = Date.distantPast

    private func outside(_ item: ClipItem) -> URL? {
        guard let name = item.imageFile, let source = imageURL(for: item) else { return pictureURL(for: item) }
        let url = Self.outsideFolder.appendingPathComponent(name)
        guard let png = Vault.shared.read(source) else { return nil }
        try? FileManager.default.createDirectory(at: Self.outsideFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard (try? png.write(to: url, options: .atomic)) != nil else { return nil }
        wroteOutside = Date()
        return url
    }

    private func tidyOutside() {
        guard let wroteOutside, Date().timeIntervalSince(wroteOutside) > Self.outsideTime else { return }
        // Still what ⌘V would paste.
        let onClipboard = pasteboard.pasteboardItems?.contains { $0.string(forType: .fileURL)?.contains("PasteClip-pictures/") == true } ?? false
        if onClipboard { return self.wroteOutside = Date() }
        Self.removeOutside(all: false)
        self.wroteOutside = nil
    }

    private static func removeOutside(all: Bool) {
        let old = Date().addingTimeInterval(-outsideTime)
        for url in (try? FileManager.default.contentsOfDirectory(at: outsideFolder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let made = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if all || made < old { try? FileManager.default.removeItem(at: url) }
        }
    }

    // MARK: - Files

    public func image(for item: ClipItem) -> NSImage? {
        guard let name = item.imageFile else { return nil }
        if let cached = imageCache.object(forKey: name as NSString) { return cached }
        guard let image = Vault.shared.read(imageDir.appendingPathComponent(name)).flatMap(NSImage.init(data:)) else { return nil }
        let pixels = image.representations.map { $0.pixelsWide * $0.pixelsHigh }.max() ?? 0
        imageCache.setObject(image, forKey: name as NSString, cost: pixels * 4)
        return image
    }

    /// The picture to edit: without the dimming of Spotlight marks when it has them.
    public func editableURL(for item: ClipItem) -> URL? {
        item.spotlightBase.map { imageDir.appendingPathComponent($0) } ?? pictureURL(for: item)
    }

    public func imageURL(for item: ClipItem) -> URL? {
        item.imageFile.map { imageDir.appendingPathComponent($0) }
    }

    /// Where the picture of an image clip or a copied image file is.
    public func pictureURL(for item: ClipItem) -> URL? {
        imageURL(for: item) ?? item.copiedImagePath.map { URL(fileURLWithPath: $0) }
    }

    public func richURL(for item: ClipItem) -> URL? {
        item.richFile.map { richDir.appendingPathComponent($0) }
    }

    /// The formatted text and its type (`rtf` or `html`), if the clip has any.
    public func richData(for item: ClipItem) -> (Data, String)? {
        guard let url = richURL(for: item), let type = item.richType,
              let data = Vault.shared.read(url) else { return nil }
        return (data, type)
    }

    /// The clip's formatting for the pasteboard. RTF is offered as HTML too, since browsers read
    /// only HTML; converting is quick. HTML is left as it is: most apps read it, and turning it
    /// into RTF goes through WebKit, which can take a second and would hold up the paste.
    public func richRepresentations(for item: ClipItem) -> [NSPasteboard.PasteboardType: Data] {
        guard let (data, type) = richData(for: item) else { return [:] }
        guard type == "rtf" else { return [.html: data] }
        let html = NSAttributedString(rtf: data, documentAttributes: nil).flatMap { text in
            try? text.data(from: NSRange(location: 0, length: text.length),
                           documentAttributes: [.documentType: NSAttributedString.DocumentType.html])
        }
        return [.rtf: data, .html: html].compactMapValues { $0 }
    }

    /// Every file kept for a clip.
    private func files(of item: ClipItem) -> [URL] {
        [item.imageFile, item.spotlightBase].compactMap { $0 }.map(imageDir.appendingPathComponent(_:))
            + [richURL(for: item), item.pasteboardFile.map(richDir.appendingPathComponent(_:))].compactMap { $0 }
    }

    private func deleteFiles(of item: ClipItem) {
        if let name = item.imageFile {
            try? FileManager.default.removeItem(at: imageDir.appendingPathComponent(name))
            imageCache.removeObject(forKey: name as NSString)
        }
        if let name = item.spotlightBase { try? FileManager.default.removeItem(at: imageDir.appendingPathComponent(name)) }
        deleteFormatting(of: item)
    }

    private func deleteFormatting(of item: ClipItem) {
        if let url = richURL(for: item) { try? FileManager.default.removeItem(at: url) }
        if let name = item.pasteboardFile { try? FileManager.default.removeItem(at: richDir.appendingPathComponent(name)) }
    }

    public func pinboard(withID id: UUID) -> Pinboard? {
        pinboards.first { $0.id == id }
    }

    // MARK: - Persistence

    private var historyURL: URL { directory.appendingPathComponent("history.json") }
    private var pinboardsURL: URL { directory.appendingPathComponent("pinboards.json") }

    private func load() {
        items = Self.read(ClipItem.self, from: historyURL).sorted { $0.date > $1.date }
        // Text an older reader got wrong (mixed writings) is dropped, so it's read again on use.
        for i in items.indices where items[i].ocrText != nil && items[i].ocrVersion != TextRecognizer.version {
            items[i].ocrText = nil
        }
        pinboards = Self.read(Pinboard.self, from: pinboardsURL)
        // From before they were sealed, or another Mac's, which `read` has put aside.
        let lists = [historyURL, pinboardsURL].compactMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
        isFromAnotherMac = lists.contains { Vault.shared.open($0) == nil }
        if isFromAnotherMac || lists.contains(where: { !Vault.isSealed($0) }) { save() }
    }

    /// What was here can't be opened on this Mac. It's kept beside the new files, as `.bak`.
    public private(set) var isFromAnotherMac = false

    /// Pictures and formatting from before they were sealed, and lists put aside then. Slow with many: in the background, a
    /// file at a time, and what is left goes on at the next launch.
    private func sealWhatIsLeft() {
        let folders = [imageDir, richDir], directory = directory
        DispatchQueue.global(qos: .utility).async {
            // By their kind: what macOS writes there for a moment, while a file is being saved, isn't touched.
            folders.forEach { Vault.shared.sealFiles(in: $0) { ["png", "rtf", "html", "pasteboard"].contains($0.pathExtension) } }
            Vault.shared.sealFiles(in: directory) { $0.pathExtension == "bak" || $0.lastPathComponent.contains("-unreadable-") }
        }
    }

    /// The entries of a saved list, read one by one: one that can't be read is left out instead
    /// of losing the whole list (the next save would then write an empty one over it). When
    /// anything can't be read, the file is first kept beside it as `<name>.<date>.bak`.
    static func read<T: Decodable>(_ type: T.Type, from url: URL) -> [T] {
        guard let file = try? Data(contentsOf: url) else { return [] }
        let entries = Vault.shared.open(file).flatMap { try? JSONDecoder().decode([Lenient<T>].self, from: $0) }
        let values = entries?.compactMap(\.value) ?? []
        if values.count != entries?.count {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            try? FileManager.default.copyItem(at: url, to: url.appendingPathExtension("\(stamp).bak"))
        }
        return values
    }

    /// An entry that's nil when it can't be read, so the others still are.
    private struct Lenient<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    /// Saves soon, off the main thread. Saves made close together are written once.
    private func save() {
        let snapshot = (items, pinboards)
        ioQueue.async { self.unsaved = snapshot }
        ioQueue.asyncAfter(deadline: .now() + 0.4) { self.writeUnsaved() }
    }

    /// Writes any pending changes now. Call before quitting: what was deleted can't be brought back after it.
    public func flush() {
        forgetDeletions()
        ioQueue.sync { writeUnsaved() }
    }

    // Runs on ioQueue.
    private func writeUnsaved() {
        guard let (items, pinboards) = unsaved else { return }
        do {
            try Vault.shared.write(JSONEncoder().encode(items), to: historyURL)
            try Vault.shared.write(JSONEncoder().encode(pinboards), to: pinboardsURL)
            unsaved = nil
        } catch {
            // Kept, to be written by the next save or at quit.
            NSLog("PasteClip: history not saved: %@", error.localizedDescription)
        }
    }
}

extension ClipStore {
    /// Starts with the PNG signature.
    static func isPNG(_ data: Data) -> Bool {
        data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }
}

extension NSImage {
    public var pngData: Data? {
        guard let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
