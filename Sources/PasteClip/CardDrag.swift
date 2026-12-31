import AppKit
import UniformTypeIdentifiers
import PasteClipCore

/// Dragging cards out of the shelf, one clip or several picked together. This is a native AppKit
/// drag rather than SwiftUI's `onDrag`, which snapshots the whole card (glass, shadows) and
/// registers its content up front: that made starting a drag slow and the drag itself choppy, and
/// a single file would not drag out at all.
///
/// - A file goes as a reference to the original: nothing is read or copied, its name is kept and
///   a 5 GB file costs the same as a small one (the receiving app does the copying).
/// - A picture clip, which has no file of its own, is a file *promise*, written off the main
///   thread, under a readable name, only where it is dropped.
/// - Text is read only when it is dropped.
/// - A file that several picked clips share goes once.
/// - The drag picture is small and made up front (the card's thumbnail or file icon), so the
///   system only moves a flat image.
/// - A single clip also carries its id, so it can still be dropped on a pinboard tab and moved
///   within a pinboard. Once the pointer is well away from the shelf it fades out, so nothing
///   of it is left under the drag.
///
/// One local event monitor serves the shelf; nothing is added to the cards themselves.
final class CardDragMonitor: NSObject, NSDraggingSource {
    static let shared = CardDragMonitor()

    /// The clips to drag if the pointer went down on a card; nil leaves the event alone.
    var provider: (() -> [ClipItem]?)?
    var store: ClipStore?
    var shelfWindow: () -> NSWindow? = { nil }
    /// The shelf itself, whose window is taller.
    var shelfFrame: () -> NSRect = { .zero }
    var didBegin: ([ClipItem]) -> Void = { _ in }
    var didEnd: () -> Void = {}
    var didLeaveShelf: () -> Void = {}

    /// Says what a drop does (the shelf knows where the card is).
    let hint = DragHint()
    /// The one clip being dragged, which tabs take; nil for several.
    private(set) var dragged: ClipItem?

    private var monitor: Any?
    private var armed: NSPoint?
    private var left = false
    /// Kept until the next drag: the system asks them for the file only when it is dropped.
    private var promises: [PictureFilePromise] = []

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            self?.handle(event) ?? event
        }
    }

    // MARK: - Starting

    private func handle(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .leftMouseDown:
            armed = nil
            guard let window = event.window, window === shelfWindow(), !Self.isOverText(event, in: window),
                  provider?() != nil else { return event }
            armed = event.locationInWindow
        case .leftMouseDragged:
            guard let start = armed else { return event }
            let now = event.locationInWindow
            guard hypot(now.x - start.x, now.y - start.y) >= 4 else { return event }
            armed = nil
            // Swallowed, so nothing else reacts to a drag that has become a drag of clips.
            if beginDrag(with: event) { return nil }
        default:
            armed = nil
        }
        return event
    }

    /// A press on a text field (renaming a card, the search) selects text; it is not a drag.
    private static func isOverText(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard let content = window.contentView else { return false }
        var view = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
        while let current = view {
            if current is NSText || current is NSTextField { return true }
            view = current.superview
        }
        return false
    }

    private func beginDrag(with event: NSEvent) -> Bool {
        guard let clips = provider?(), !clips.isEmpty, let store, let view = event.window?.contentView else { return false }
        promises = []
        left = false
        let at = view.convert(event.locationInWindow, from: nil)
        let single = clips.count == 1
        var seen = Set<String>()
        var dragItems: [NSDraggingItem] = []
        for clip in clips {
            for (writer, makePicture) in writers(for: clip, withID: single, store: store, seen: &seen) {
                let item = NSDraggingItem(pasteboardWriter: writer)
                let n = dragItems.count
                // Only the first few get a picture, stacked a little apart; the system adds the
                // count. Making a picture for every clip of a big selection would delay the drag.
                if n < 5, let picture = makePicture() {
                    let size = picture.size
                    item.setDraggingFrame(NSRect(x: at.x - size.width / 2 + CGFloat(n) * 6,
                                                 y: at.y - size.height / 2 - CGFloat(n) * 6,
                                                 width: size.width, height: size.height), contents: picture)
                } else {
                    item.setDraggingFrame(NSRect(x: at.x, y: at.y, width: 1, height: 1), contents: nil)
                }
                dragItems.append(item)
            }
        }
        guard !dragItems.isEmpty else { return false }
        dragged = single ? clips[0] : nil
        didBegin(clips)
        let session = view.beginDraggingSession(with: dragItems, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        return true
    }

    // MARK: - What goes on the pasteboard

    private typealias Entry = (writer: NSPasteboardWriting, picture: () -> NSImage?)

    private func writers(for clip: ClipItem, withID: Bool, store: ClipStore, seen: inout Set<String>) -> [Entry] {
        let id = withID ? clip.id : nil
        switch clip.kind {
        case .file:
            // The same file copied again and again sits in several clips; it goes once.
            let paths = (clip.filePaths ?? []).filter { seen.insert($0).inserted }
            return paths.enumerated().map { n, path in
                (ClipIDWriter(URL(fileURLWithPath: path) as NSURL, id: n == 0 ? id : nil), { Self.picture(ofFile: path) })
            }
        case .image:
            guard let source = store.imageURL(for: clip), seen.insert(source.path).inserted else { return [] }
            let promise = PictureFilePromise(source: source, name: PictureFilePromise.fileName(for: clip))
            promises.append(promise)
            let provider = PictureProvider(fileType: UTType.png.identifier, delegate: promise)
            provider.clipID = id
            return [(provider, { Self.thumbnail(at: source.path) })]
        case .text, .link, .color:
            return [(TextWriter(clip: clip, store: store, id: id), { Self.picture(ofText: clip.shownText ?? "") })]
        }
    }

    // MARK: - The picture dragged

    private static func thumbnail(at path: String) -> NSImage? {
        FileThumbnails.image(at: path, maxPixels: 240).map { fitted($0, side: 120) }
    }

    /// The card's thumbnail if it has one, else the file's icon.
    private static func picture(ofFile path: String) -> NSImage {
        if let thumb = FileThumbnails.shared.thumbnail(for: path) { return fitted(thumb, side: 120) }
        return fitted(FileThumbnails.icon(for: path), side: 64)
    }

    private static func fitted(_ image: NSImage, side: CGFloat) -> NSImage {
        let scale = min(side / max(image.size.width, 1), side / max(image.size.height, 1), 1)
        let size = NSSize(width: max(image.size.width * scale, 1), height: max(image.size.height * scale, 1))
        return NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect)
            return true
        }
    }

    /// A small card with the first lines of the text.
    private static func picture(ofText text: String) -> NSImage {
        let size = NSSize(width: 200, height: 64)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11),
                                                         .foregroundColor: NSColor.labelColor,
                                                         .paragraphStyle: paragraph]
        let lines = String(text.prefix(400)).split(separator: "\n", omittingEmptySubsequences: true).prefix(3)
        let shown = lines.joined(separator: "\n")
        return NSImage(size: size, flipped: true) { rect in
            let card = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
            NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
            card.fill()
            NSColor.separatorColor.setStroke()
            card.lineWidth = 1
            card.stroke()
            (shown as NSString).draw(in: rect.insetBy(dx: 10, dy: 8), withAttributes: attributes)
            return true
        }
    }

    // MARK: - NSDraggingSource

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Outside, only a copy: the files stay where they are, never moved by a drop.
        context == .withinApplication ? [.copy, .move] : .copy
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        hint.follow(screenPoint)
        guard !left, shelfWindow() != nil else { return }
        if !shelfFrame().insetBy(dx: -60, dy: -60).contains(screenPoint) {
            left = true
            didLeaveShelf()
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragged = nil
        hint.show(nil)
        didEnd()
    }
}

/// Adds the clip's id to what a pasteboard writer gives, so a drop on a pinboard tab or another
/// card of the pinboard knows which clip it is. Only PasteClip understands it.
final class ClipIDWriter: NSObject, NSPasteboardWriting {
    static let idType = NSPasteboard.PasteboardType(ClipDrag.type.identifier)

    private let base: NSPasteboardWriting
    private let id: UUID?

    init(_ base: NSPasteboardWriting, id: UUID?) {
        self.base = base
        self.id = id
    }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        base.writableTypes(for: pasteboard) + (id == nil ? [] : [Self.idType])
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == Self.idType { return id.map { Data($0.uuidString.utf8) } }
        return base.pasteboardPropertyList(forType: type)
    }

    func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == Self.idType ? [] : (base.writingOptions?(forType: type, pasteboard: pasteboard) ?? [])
    }
}

/// A text clip: its text, and its formatting for apps that take it, each read only when asked for.
final class TextWriter: NSObject, NSPasteboardWriting {
    private let clip: ClipItem
    private let store: ClipStore
    private let id: UUID?

    init(clip: ClipItem, store: ClipStore, id: UUID?) {
        self.clip = clip
        self.store = store
        self.id = id
    }

    private var richTypes: [NSPasteboard.PasteboardType] {
        clip.richType == "rtf" ? [.rtf, .html] : clip.richType == "html" ? [.html] : []
    }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [.string] + richTypes + (id == nil ? [] : [ClipIDWriter.idType])
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        switch type {
        case .string: return clip.text ?? ""
        case ClipIDWriter.idType: return id.map { Data($0.uuidString.utf8) }
        default: return store.richRepresentations(for: clip)[type]
        }
    }
}

/// A picture clip as a file promise that also carries the clip's id.
final class PictureProvider: NSFilePromiseProvider {
    var clipID: UUID?

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + (clipID == nil ? [] : [ClipIDWriter.idType])
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == ClipIDWriter.idType { return clipID.map { Data($0.uuidString.utf8) } }
        return super.pasteboardPropertyList(forType: type)
    }
}

/// Writes a picture clip's file where it is dropped, named like the screenshots macOS makes.
final class PictureFilePromise: NSObject, NSFilePromiseProviderDelegate {
    private let source: URL
    private let name: String
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    init(source: URL, name: String) {
        self.source = source
        self.name = name
    }

    static func fileName(for clip: ClipItem) -> String {
        let base: String
        if let title = clip.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            base = title
        } else {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            base = "Image " + formatter.string(from: clip.date)
        }
        let safe = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        return safe + ".png"
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { name }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        do {
            try? FileManager.default.removeItem(at: url)
            guard let picture = Vault.shared.read(source) else { throw CocoaError(.fileReadCorruptFile) }
            try picture.write(to: url)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }

    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { queue }
}
