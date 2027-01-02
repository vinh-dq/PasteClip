import AppKit
import PasteClipCore
import SwiftUI

/// Copies the text in a part of the screen. The area is picked with the system's own selection
/// (as with ⇧⌘4: drag an area, Space for a window, Esc to cancel), then read with Vision.
final class ScreenTextCapture {
    private let store: ClipStore
    private let settings: AppSettings
    private let toast = Toast()
    private var running = false
    /// Called after the text is on the clipboard.
    var onCopied: (() -> Void)?
    /// Shows a translation of the text, when that's turned on.
    var onTranslate: ((String) -> Void)?

    init(store: ClipStore, settings: AppSettings) {
        self.store = store
        self.settings = settings
    }

    static var hasAccess: Bool { CGPreflightScreenCaptureAccess() }

    func start() {
        guard !running else { return }
        guard Self.hasAccess else { return PermissionCard.shared.askForScreen() }
        running = true
        Self.pickArea { [weak self] file in
            guard let file else { self?.running = false; return }
            self?.recognize(file)
        }
    }

    /// Lets the user pick an area or a window with the system's selection, and hands over the
    /// PNG it was saved to, or nil if the selection was cancelled.
    static func pickArea(_ done: @escaping (URL?) -> Void) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("PasteClip-\(UUID().uuidString).png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -i: pick an area or window, -x: no shutter sound, -o: no window shadow.
        process.arguments = ["-i", "-x", "-o", file.path]
        process.terminationHandler = { _ in
            DispatchQueue.main.async { done(FileManager.default.fileExists(atPath: file.path) ? file : nil) }
        }
        do {
            try process.run()
        } catch {
            NSSound.beep()
            done(nil)
        }
    }

    /// Reads the text in an image file as if it were the area picked on screen (removing the file).
    func read(_ file: URL) {
        running = true
        recognize(file)
    }

    /// Copies the text in a picture that was just taken; the picture stays. Translating it is a choice of its own there.
    func copyText(inPictureAt file: URL) {
        guard !running else { return }
        running = true
        recognize(file, isOwn: false)
    }

    /// `isOwn` for a file made only to be read, which goes then.
    private func recognize(_ file: URL, isOwn: Bool = true) {
        // No file means the selection was cancelled.
        guard let source = Vault.shared.picture(at: file),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            if isOwn { try? FileManager.default.removeItem(at: file) }
            running = false
            return
        }
        // 144 dpi from a Retina screen, 72 from one that isn't.
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let dpi = properties?[kCGImagePropertyDPIWidth] as? Double ?? 144
        let languages = settings.textLanguages
        let keepLineBreaks = settings.keepLineBreaks
        // Reading is usually quick; when it isn't, say that it's happening.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.running else { return }
            self.toast.sharingType = self.settings.hideDuringScreenSharing ? .none : .readOnly
            self.toast.show("Reading text…", symbol: "text.viewfinder", stays: true)
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let text = TextRecognizer.recognize(dpi < 100 ? TextRecognizer.upscaled(image, by: 2) : image,
                                                languages: languages, keepLineBreaks: keepLineBreaks)
            if isOwn { try? FileManager.default.removeItem(at: file) }
            DispatchQueue.main.async { self?.finish(text, translates: isOwn) }
        }
    }

    private func finish(_ text: String?, translates: Bool) {
        running = false
        toast.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            toast.show(TextRecognizer.isFailing ? TextRecognizer.nothingFoundMessage : "No text found", symbol: "text.viewfinder")
            return
        }
        store.copyMade(text, source: "Screen Text")
        onCopied?()
        if translates, settings.translationEnabled, settings.translateScreenText, let onTranslate {
            // The translation panel says the rest; "Reading text…" mustn't stay behind.
            toast.hide()
            return onTranslate(text)
        }
        let lines = text.split(separator: "\n").count
        toast.show((lines > 1 ? "Copied \(lines) lines of text" : "Copied text") + (store.paused ? ", not saved" : ""), symbol: "checkmark.circle.fill",
                   preview: text)
    }
}

/// Takes a screenshot with PasteClip's own picker (an area, a scrolling region or a window; Space
/// moves between them) and keeps it as an image clip, copied to the clipboard.
final class ScreenshotCapture {
    private let store: ClipStore
    private let settings: AppSettings
    private let toast = Toast()
    private let picker = ScreenPicker()
    private var running = false
    /// Called instead while saving is paused: copied, but no clip, with where on screen it goes.
    var onUnsaved: ((CGImage, NSRect?) -> Void)?
    /// Called with the new clip once it's saved and copied.
    var onCaptured: ((ClipItem) -> Void)?

    init(store: ClipStore, settings: AppSettings) {
        self.store = store
        self.settings = settings
        if settings.pickerPlace.count == 2 { picker.switchPlace = CGPoint(x: min(max(settings.pickerPlace[0], 0), 1), y: min(max(settings.pickerPlace[1], 0), 1)) }
        picker.onSwitchMoved = { settings.pickerPlace = [$0.x, $0.y] }
    }

    /// `hiding` (the card about the last screenshot) stays out of the picture, as this one's own
    /// message does. `frozen` is called once the screen is pictured, before the picker shows.
    func start(hiding hidden: Set<CGWindowID> = [], frozen: @escaping () -> Void = {}) {
        guard !running else { return }
        guard ScreenTextCapture.hasAccess else { return PermissionCard.shared.askForScreen() }
        running = true
        picker.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
        picker.start(hiding: hidden.union(toast.windowIDs), frozen: frozen) { [weak self] shot in
            guard let self else { return }
            guard let shot else { return self.running = false }
            // A tall picture takes a moment to encode.
            DispatchQueue.global(qos: .userInitiated).async {
                let png = Self.png(shot.image, scale: shot.scale)
                DispatchQueue.main.async { self.save(png, shot) }
            }
        }
    }

    func save(_ png: Data?, _ shot: PickedScreenshot) {
        running = false
        // Where it was taken, so floating it puts it back over that spot.
        let frame = shot.frame.flatMap { FloatingImages.placement(of: shot.image, at: $0) }
        if store.paused, let png {
            store.copyWithoutSaving(picture: png)
            toast.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
            toast.show("Screenshot copied, not saved", symbol: "pause.circle.fill")
            onUnsaved?(shot.image, frame)
            return
        }
        guard let png, let item = store.addImage(png, source: "Screenshot", screenFrame: frame) else { return NSSound.beep() }
        store.copyToPasteboard(item)
        if settings.screenshotAction == .copy {
            toast.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
            toast.show("Screenshot copied", symbol: "checkmark.circle.fill")
        }
        onCaptured?(item)
    }

    /// A PNG that knows its size in points (144 dpi on a Retina screen), as the system's screenshots do.
    private static func png(_ image: CGImage, scale: CGFloat) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        return rep.representation(using: .png, properties: [:])
    }
}

/// Translates an area of the screen. The area is picked with the system's selection, and its
/// translation is put over that very spot.
final class ScreenTranslation {
    private var running = false
    private let area = PickedArea()
    /// Called with the screenshot and where on screen it was taken, when that's known (not for a
    /// window picked with Space).
    var onCaptured: ((CGImage, NSRect?) -> Void)?

    func start() {
        guard !running else { return }
        guard ScreenTextCapture.hasAccess else { return PermissionCard.shared.askForScreen() }
        running = true
        area.start()
        ScreenTextCapture.pickArea { [weak self] file in
            guard let self else { return }
            self.running = false
            self.area.stop()
            guard let file else { return }
            // Read into memory before the file goes: an image from a file source is only decoded
            // when it's drawn, which would find the file gone and draw nothing.
            let data = try? Data(contentsOf: file)
            try? FileManager.default.removeItem(at: file)
            let image = data.flatMap { CGImageSourceCreateWithData($0 as CFData, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) }
                .flatMap { CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) }
            guard let image else { return }
            self.onCaptured?(image, self.area.placement(of: image))
        }
    }
}

/// Where an area picked with the system's selection was on screen, found from where the drag
/// began and ended. The button and pointer are read as the drag goes: the selection's own window
/// keeps mouse events from other apps' monitors.
final class PickedArea {
    private var timer: Timer?
    private var down: NSPoint?
    private var up: NSPoint?

    func start() {
        down = nil
        up = nil
        timer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.watch() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func watch() {
        let pressed = NSEvent.pressedMouseButtons & 1 != 0
        let mouse = NSEvent.mouseLocation
        if pressed {
            // A new drag starts over (a click to pick a window, then a drag, say).
            if down == nil || up != nil { (down, up) = (mouse, nil) }
        } else if down != nil, up == nil {
            up = mouse
        }
    }

    /// The area dragged, if the screenshot is that size; a window picked with Space isn't. The
    /// button may be seen down a moment late, a little way into the drag, so the area is put
    /// where the drag ended, on the side it came from, at the screenshot's own size.
    func placement(of image: CGImage) -> NSRect? {
        guard let down else { return nil }
        let up = up ?? NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(up, $0.frame, false) }) else { return nil }
        let scale = screen.backingScaleFactor
        let size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        // Not a drag of about that size: a window was picked.
        guard abs(abs(up.x - down.x) - size.width) <= 40, abs(abs(up.y - down.y) - size.height) <= 40 else { return nil }
        let frame = NSRect(x: down.x < up.x ? up.x - size.width : up.x, y: down.y < up.y ? up.y - size.height : up.y,
                           width: size.width, height: size.height)
        return FloatingImages.placement(of: image, at: frame)
    }
}

/// A short message near the bottom of the screen with the mouse, that fades on its own.
final class Toast {
    private lazy var panel: NSPanel = {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }()
    private var hideWork: DispatchWorkItem?
    private let tone = GlowTone()
    private lazy var halo = GlowHalo(around: panel, kind: .panel, cornerRadius: 19, tone: tone)
    var sharingType = NSWindow.SharingType.readOnly
    /// Its windows, to leave out of a screenshot.
    var windowIDs: Set<CGWindowID> { panel.isVisible ? panel.idsWithChildren : [] }

    /// `stays` keeps it up until the next message, for work still going on.
    func show(_ message: String, symbol: String, preview: String? = nil, stays: Bool = false) {
        let excerpt = preview.map(Self.excerpt)
        let view = NSHostingView(rootView: ToastView(message: message, symbol: symbol, preview: excerpt,
                                                     previewWidth: excerpt.map(Self.width) ?? 0, tone: tone))
        let size = view.fittingSize
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
                ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        panel.contentView = view
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.minY + 80, width: size.width, height: size.height),
                       display: true)
        panel.alphaValue = 1
        panel.sharingType = sharingType
        panel.orderFrontRegardless()
        halo.cornerRadius = preview == nil ? 19 : 14
        halo.syncVisibility()

        hideWork?.cancel()
        guard !stays else { return }
        let work = DispatchWorkItem { [panel] in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                panel.animator().alphaValue = 0
            }, completionHandler: { if panel.alphaValue == 0 { panel.orderOut(nil) } })
        }
        hideWork = work
        // Long enough to read the text.
        DispatchQueue.main.asyncAfter(deadline: .now() + (preview == nil ? 1.6 : 3), execute: work)
    }

    /// Fades out a message shown to stay (as "Reading text…").
    func hide() {
        hideWork?.cancel()
        hideWork = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: { [panel] in if panel.alphaValue == 0 { panel.orderOut(nil) } })
    }

    /// The first lines of `text`, on one line each.
    private static func excerpt(_ text: String) -> String {
        text.split(separator: "\n").prefix(2).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
    }

    /// Width for the excerpt: as wide as its longest line, up to the toast's limit. Text given
    /// only a maximum width is measured on one line, so a line that wraps got cut off.
    private static func width(of excerpt: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: ToastView.previewFontSize)
        let widest = excerpt.split(separator: "\n").map { (String($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return min(ceil(widest) + 2, ToastView.maxPreviewWidth)
    }
}

extension NSWindow {
    /// Its number on the window server, or nil when it has none there: `windowNumber` is then
    /// negative, or (the menu bar icon's window) far beyond what a window's number can be.
    var cgWindowID: CGWindowID? { windowNumber > 0 ? CGWindowID(exactly: windowNumber) : nil }

    /// Its number and those of the windows attached to it (its glow).
    var idsWithChildren: Set<CGWindowID> { Set(([self] + (childWindows ?? [])).compactMap(\.cgWindowID)) }
}

private struct ToastView: View {
    let message: String
    let symbol: String
    var preview: String?
    var previewWidth: CGFloat = 0
    let tone: GlowTone

    static let previewFontSize: CGFloat = 12
    static let maxPreviewWidth: CGFloat = 360

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                Text(message).font(.system(size: 13, weight: .medium))
            }
            if let preview {
                Text(preview)
                    .font(.system(size: Self.previewFontSize))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .frame(width: previewWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .lightRim(cornerRadius: preview == nil ? 19 : 14, tone: tone)
        .background(GlassBackground(cornerRadius: preview == nil ? 19 : 14))
        .fixedSize()
    }
}
