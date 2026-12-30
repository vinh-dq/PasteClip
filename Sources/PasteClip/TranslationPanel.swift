import AppKit
import Combine
import PasteClipCore
import PasteClipSystem
import SwiftUI
import Translation

/// Shows the translation of a clip, the selected text or the clipboard in a small panel by the
/// pointer. It takes keys without taking focus from the app in front, so a translation can be
/// pasted straight back into it.
final class TranslationController {
    private let store: ClipStore
    private let settings: AppSettings
    private let keys: APIKeys
    private let model: TranslationModel
    private let panel = TranslationPanel()
    private let hosting: HostingView<TranslationView>
    private let toast = Toast()
    private let tone = GlowTone()
    private lazy var halo = GlowHalo(around: panel, kind: .panel, cornerRadius: TranslationView.cornerRadius, tone: tone)
    private var keyMonitor: Any?
    private var clickMonitor: Any?
    private var subscriptions = Set<AnyCancellable>()
    /// The edge of the panel next to the pointer, which stays put as the content grows.
    private var anchor: CGFloat = 0
    private var opensUpward = false
    /// True while PasteClip itself places the panel, so only moves by the user are noticed.
    private var placing = false
    /// Its height when last placed. SwiftUI may already have made the window taller by itself.
    private var placedHeight: CGFloat = 0
    private var reading = false
    /// The image clip being translated, which Show on Image floats with the translation on it.
    private var imageItem: ClipItem?
    var onShowOnImage: (ClipItem, String) -> Void = { _, _ in }
    var openSettings: () -> Void = {}
    /// Goes on with a chat in the AI window.
    var openChat: (AnswerModel) -> Void = { _ in }
    /// Starts a chat in its list.
    var newChat: (AnswerRequest) -> AnswerModel? = { _ in nil }

    init(store: ClipStore, settings: AppSettings, keys: APIKeys, access: AIAccess) {
        self.store = store
        self.settings = settings
        self.keys = keys
        model = TranslationModel(settings: settings, keys: keys, access: access)
        hosting = HostingView(rootView: TranslationView(model: model, tuner: model.tuner, settings: settings, keys: keys, tone: tone))
        // Clipped to the glass's rounded corners, so nothing square shows behind them and the
        // window's shadow takes the same shape.
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = TranslationView.cornerRadius
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true
        panel.contentView = hosting
        hosting.rootView.onCopy = { [weak self] in self?.copyAndClose() }
        hosting.rootView.onPaste = { [weak self] in self?.paste() }
        hosting.rootView.onClose = { [weak self] in self?.hide() }
        hosting.rootView.openSettings = { [weak self] in
            self?.hide()
            self?.openSettings()
        }
        hosting.rootView.onShowOnImage = { [weak self] in self?.showOnImage() }
        hosting.rootView.onChat = { [weak self] in self?.goOnInChat() }
        hosting.rootView.onCopyPart = { [weak self] in self?.keep($0) }
        model.tuner.newChat = { [weak self] in self?.newChat($0) }
        hosting.rootView.onDownload = { [weak self] source, target in self?.download(source, target) }
        // Once dragged, the panel stays where it was put, growing downwards from there.
        NotificationCenter.default.publisher(for: NSWindow.didMoveNotification, object: panel)
            .sink { [weak self] _ in
                guard let self, !self.placing else { return }
                self.opensUpward = false
                self.anchor = self.panel.frame.maxY
            }
            .store(in: &subscriptions)
        model.tuner.$open.sink { [weak self] open in if open { self?.growDown() } }.store(in: &subscriptions)
        // Fit the panel to its content after each change has been laid out.
        model.objectWillChange.merge(with: keys.objectWillChange, model.tuner.objectWillChange, settings.$aiTextSize.map { _ in }.eraseToAnyPublisher())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.fit() }
            .store(in: &subscriptions)
    }

    var isVisible: Bool { panel.isVisible }
    var onTranslateImage: (ClipItem) -> Void = { _ in }

    /// For the shortcut: the text selected in the front app, or else the clipboard.
    func translateSelectionOrClipboard() {
        guard !reading, !SelectedText.isReading else { return }
        // A pinned panel takes the next text, once the keys are back with the app that has it.
        if panel.isVisible {
            guard model.pinned else { return hide() }
            letGo()
        }
        guard settings.translateSelection, Paster.isTrusted, !NSApp.isActive else { return translateClipboard() }
        // The panel shows at once, translating, while the selection is copied. Not when the clipboard
        // holds an image: if nothing is selected it goes to the floating translation, and a panel
        // shown and closed again first would flash.
        reading = true
        if !clipboardHoldsImage { showWaiting() }
        SelectedText.read(suspending: store) { [weak self] text in
            guard let self else { return }
            self.reading = false
            if let text { self.show(text) } else { self.translateClipboard() }
        }
    }

    /// `image` is the image clip the text was read from, if it was.
    func show(_ text: String, target: String? = nil, image: ClipItem? = nil, withAI: Bool = false) {
        imageItem = image
        model.fromImage = image != nil
        // Already up while the selection was read: it stays where it is.
        let placed = panel.isVisible
        model.start(text, target: target, withAI: withAI)
        if !placed { position() }
        panel.level = .statusBar
        panel.makeKeyAndOrderFront(nil)
        // A window coming to the front gives its first field the cursor; here the keys pick
        // languages until the user asks for the field.
        panel.makeFirstResponder(nil)
        DispatchQueue.main.async { [panel] in panel.makeFirstResponder(nil) }
        halo.syncVisibility()
        installMonitors()
        fit()
    }

    /// Translates clips, a line apart: their text, or the text in an image. Images not read yet
    /// are read first, with the panel already showing that it's working.
    func show(_ items: [ClipItem], target: String? = nil, withAI: Bool = false) {
        // One image can also show its translation on the image itself.
        let image = items.count == 1 && items[0].isImage ? items[0] : nil
        let texts = items.map(\.translatableText)
        if !texts.contains(where: { $0 == nil }) {
            let text = texts.compactMap { $0 }.filter { !Self.isBlank($0) }.joined(separator: "\n")
            return Self.isBlank(text) ? showToast("Nothing to translate", symbol: "character.bubble")
                : show(text, target: target, image: image, withAI: withAI)
        }
        showWaiting()
        var found = [String?](repeating: nil, count: items.count)
        let group = DispatchGroup()
        for (i, item) in items.enumerated() {
            group.enter()
            store.readText(in: item) { text in
                found[i] = text
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            let text = found.compactMap { $0 }.filter { !Self.isBlank($0) }.joined(separator: "\n")
            guard !Self.isBlank(text) else {
                self.hide()
                return self.showToast(TextRecognizer.isFailing || items.count == 1 ? TextRecognizer.nothingFoundMessage : "No text found",
                                      symbol: "text.viewfinder")
            }
            self.show(text, target: target, image: image, withAI: withAI)
        }
    }

    /// Puts the panel up, translating, before there's text. It isn't made key, so the ⌘C that
    /// copies the selection still goes to the app in front.
    private func showWaiting() {
        let placed = panel.isVisible
        model.wait()
        if !placed { position() }
        panel.level = .statusBar
        panel.orderFrontRegardless()
        halo.syncVisibility()
    }

    private func position() {
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main!
        let visible = screen.visibleFrame
        // Below the pointer, or above it when there isn't room for the panel at its tallest.
        opensUpward = mouse.y - 16 - TranslationView.maxHeight < visible.minY
        anchor = opensUpward ? min(mouse.y + 16, visible.maxY - TranslationView.maxHeight - 8) : min(mouse.y - 16, visible.maxY - 8)
        let x = min(max(mouse.x - 24, visible.minX + 8), visible.maxX - size.width - 8)
        place(frame(x: x, size: size))
        panel.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
        panel.alphaValue = 1
    }

    func hide() {
        removeMonitors()
        model.stop()
        model.pinned = false
        model.showsKeys = false
        panel.orderOut(nil)
        halo.syncVisibility()
    }

    /// The keys go back to the app in front. A pinned panel stays on screen.
    private func letGo() {
        guard model.pinned else { return hide() }
        model.editing = false
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        halo.syncVisibility()
    }

    /// Puts the cursor in the field for AI. What it offers opens under it, so nothing above moves.
    private func ask() {
        guard model.hasText, model.tuner.access.canAsk else { return NSSound.beep() }
        growDown()
        model.tuner.focusRequest += 1
    }

    /// From here on the panel's top stays where it is.
    private func growDown() {
        guard opensUpward else { return }
        opensUpward = false
        anchor = panel.frame.maxY
    }

    /// What `translateClipboard` would translate is an image: no text on the clipboard, and the latest clip is one.
    private var clipboardHoldsImage: Bool {
        let pasteboard = NSPasteboard.general
        let hasText = !(pasteboard.types ?? []).contains(.fileURL)
            && pasteboard.string(forType: .string).map { !Self.isBlank($0) } == true
        return !hasText && store.items.first?.isImage == true
    }

    private func translateClipboard() {
        let pasteboard = NSPasteboard.general
        let types = pasteboard.types ?? []
        if types.contains(.init("org.nspasteboard.ConcealedType")) {
            hide()
            return showToast("The clipboard holds a password", symbol: "lock.fill")
        }
        if !types.contains(.fileURL), let text = pasteboard.string(forType: .string), !Self.isBlank(text) {
            return show(text)
        }
        // An image on the clipboard (or a copied image file): translated where its text is.
        if let first = store.items.first, first.isImage {
            hide()
            return onTranslateImage(first)
        }
        if let text = store.items.first?.translatableText, !Self.isBlank(text) { return show(text) }
        hide()
        showToast("Nothing to translate", symbol: "character.bubble")
    }

    private func showToast(_ message: String, symbol: String) {
        toast.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
        toast.show(message, symbol: symbol)
    }

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func fit() {
        guard panel.isVisible else { return }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        guard size != panel.frame.size || size.height != placedHeight else { return }
        place(frame(x: panel.frame.minX, size: size))
    }

    private func place(_ frame: NSRect) {
        placing = true
        panel.setFrame(frame, display: true)
        placing = false
        placedHeight = frame.height
        // The shadow follows what's drawn; recomputed once the new size is on screen.
        DispatchQueue.main.async { [panel] in panel.invalidateShadow() }
    }

    private func frame(x: CGFloat, size: NSSize) -> NSRect {
        var y = opensUpward ? anchor : anchor - size.height
        // Growing past the bottom of the screen, it moves up instead.
        if !opensUpward, size.height > placedHeight, panel.isVisible, let room = panel.screen?.visibleFrame {
            y = max(y, room.minY + 8)
            anchor = y + size.height
        }
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    // MARK: - Actions

    private func copy() {
        guard let text = model.shownCopy else { return NSSound.beep() }
        keep(text)
    }

    /// Copy and Paste both keep the translation in the clip list, from "Translation".
    private func keep(_ text: AnswerCopy) {
        if let item = store.addText(text.plain, source: "Translation", html: text.html) {
            store.copyToPasteboard(item)
        } else {
            store.copyWithoutSaving(text.plain, html: text.html)
        }
    }

    /// Takes the keys now, and AI can be asked: the AI shortcut goes on from this translation.
    var offersChat: Bool { panel.isKeyWindow && model.offersChat }

    /// The text, its translation and all that was asked about it move to the AI window.
    func goOnInChat() {
        // The text was just changed: with its own translation.
        if model.pending { return model.finish { [weak self] in self?.goOnInChat() } }
        guard let chat = model.goOnInChat() else { return NSSound.beep() }
        letGo()
        // Pinned, it stays, but not over the window that comes.
        panel.level = .floating
        openChat(chat)
    }

    private func copyAndClose() {
        if model.pending { return model.finish { [weak self] in self?.copyAndClose() } }
        guard model.shown != nil else { return NSSound.beep() }
        copy()
        if model.pinned { model.copied.tell() } else { hide() }
    }

    private func paste() {
        // The text was just changed: what is on screen is still the translation of the one before.
        if model.pending { return model.finish { [weak self] in self?.paste() } }
        guard model.shown != nil else { return NSSound.beep() }
        copy()
        letGo()
        PermissionCard.shared.paste(after: 0.05)
    }

    private var downloader: NSWindow?

    /// Downloads Apple's languages in a window of its own: macOS asks there, where its prompt can
    /// take clicks. The panel stays open meanwhile and translates once the download is done.
    private func download(_ source: String, _ target: String) {
        // Asked already: macOS may still be downloading, and asking again makes its prompt flicker.
        // Its own list in System Settings shows the progress.
        if model.requestedDownload(from: source, to: target) {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension")!)
            return
        }
        model.noteDownloadRequested(from: source, to: target)
        removeClickMonitor()
        downloader?.close()
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Download Languages"
        window.isReleasedWhenClosed = false
        // Above the panel, which sits at status bar level.
        window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        var ready = false
        window.contentView = NSHostingView(rootView: AppleLanguageDownload(source: source, target: target) { [weak window] done in
            ready = done
            window?.close()
        })
        // However the window closes (its close button too), the panel goes back to normal.
        var observer: NSObjectProtocol?
        observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                          queue: .main) { [weak self] _ in
            if let observer { NotificationCenter.default.removeObserver(observer) }
            guard let self else { return }
            self.downloader = nil
            guard self.panel.isVisible else { return }
            self.installClickMonitor()
            self.panel.makeKey()
            if ready { self.model.retry() }
        }
        window.center()
        downloader = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - Keyboard

    private func installMonitors() {
        removeMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.panel.isKeyWindow else { return event }
            if event.type == .flagsChanged {
                self.model.showsKeys = event.modifierFlags.contains(.command)
                return event
            }
            return self.handle(event) ? nil : event
        }
        installClickMonitor()
    }

    private func installClickMonitor() {
        removeClickMonitor()
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard self?.model.pinned == false else { return }
            self?.hide()
        }
    }

    private func removeClickMonitor() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    private func removeMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        keyMonitor = nil
        clickMonitor = nil
    }

    /// Key codes of 1…9 on the number row.
    private static let digitKeys: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        let tuner = model.tuner
        let editor = (panel.firstResponder as? NSTextView).flatMap { $0.isEditable ? $0 : nil }
        // Letters being put together (Vietnamese, Japanese…) keep every key.
        if editor?.hasMarkedText() == true { return false }
        if isReturn, model.asksConsent || tuner.asksConsent {
            let shown = model.asksConsent ? model.consentShown : tuner.consentShown
            // Not the Return that asked, nor one still held.
            if !event.isARepeat, Date().timeIntervalSince(shown) > 0.6 { model.asksConsent ? model.agree() : tuner.agree() }
            return true
        }
        if flags == .command, key == "p" { model.pinned.toggle(); return true }
        // Larger or smaller words, as in the AI window. + is ⇧= on most keyboards.
        if flags == .command || flags == [.command, .shift], let size = AnswerWindow.textSize(for: key ?? "", from: settings.aiTextSize) {
            size == settings.aiTextSize ? NSSound.beep() : (settings.aiTextSize = size)
            return true
        }
        // One press, one step: held, it went through all of them and closed the panel.
        if event.keyCode == 53, event.isARepeat { return true }
        // The field for AI has the keys.
        let asking = editor != nil && !model.editing
        if asking {
            if event.keyCode == 53 {
                if tuner.working {
                    tuner.giveUp()
                } else if model.giveUpWaiting() {
                } else if tuner.field.isEmpty {
                    panel.makeFirstResponder(nil)
                    tuner.close()
                } else {
                    tuner.field = ""
                }
                return true
            }
            if isReturn {
                if event.isARepeat { return true }
                if flags == .command { paste() } else { tuner.submit() }
                return true
            }
            if flags == .command, key == "c", editor?.selectedRange().length == 0 { copyAndClose(); return true }
            if let n = Self.digitKeys.firstIndex(of: event.keyCode), flags == .command {
                if settings.translationTargets.indices.contains(n) { model.choose(settings.translationTargets[n]) }
                return true
            }
            if EditCommands.perform(event) { return true }
            if flags == .command, key == "w" { hide(); return true }
            return false
        }
        // 1…9 pick a language, or ⌘1…9 while the text is being edited.
        if let n = Self.digitKeys.firstIndex(of: event.keyCode), flags == .command || (flags.isEmpty && !model.editing) {
            if settings.translationTargets.indices.contains(n) { model.choose(settings.translationTargets[n]) }
            return true
        }
        if model.editing {
            if event.keyCode == 53 { model.editing = false; return true }       // Esc: done editing
            if isReturn, flags == .command { paste(); return true }
            if EditCommands.perform(event) { return true }
            guard flags == .command else { return false }                     // Everything else is typing.
            switch key {
            case "w": hide(); return true
            default: return false
            }
        }
        switch event.keyCode {
        case 53:                                                              // Esc: first what AI said
            if tuner.working { tuner.giveUp() } else if model.giveUpWaiting() {} else if tuner.open { tuner.close() } else { hide() }
            return true
        case 48 where flags.isEmpty: model.editing = true; return true        // Tab
        case 123 where flags.isEmpty: model.cycle(-1); return true            // ←
        case 124 where flags.isEmpty: model.cycle(1); return true             // →
        case 126 where flags.isEmpty: model.cycleService(-1); return true     // ↑
        case 125 where flags.isEmpty: model.cycleService(1); return true      // ↓
        default: break
        }
        if isReturn {
            if event.isARepeat { return true }
            if flags.contains(.command) { paste() } else { copyAndClose() }
            return true
        }
        if flags.isEmpty {
            switch key {
            case "e": model.editing = true; return true
            case "r": model.reverse(); return true
            case "a": if settings.aiEnabled { ask() }; return true
            default: return false
            }
        }
        guard flags == .command else { return false }
        switch key {
        case "c":
            // Words selected in the translation, or else all of it.
            let before = NSPasteboard.general.changeCount
            if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil), NSPasteboard.general.changeCount != before { return true }
            copyAndClose()
            return true
        case "o": model.showsOriginal.toggle(); return true
        case "w": hide(); return true
        case "i": showOnImage(); return true
        default: return false
        }
    }

    /// Floats the image with the translation written where its text is.
    private func showOnImage() {
        guard let imageItem else { return NSSound.beep() }
        let target = model.target
        hide()
        onShowOnImage(imageItem, target)
    }
}

/// A panel that can take keys without making PasteClip the active app.
private final class TranslationPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .statusBar
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
    }

    override var canBecomeKey: Bool { true }
}

// MARK: - Model

final class TranslationModel: ObservableObject {
    enum Phase: Equatable {
        /// Nothing to translate: the text was cleared while editing.
        case idle
        case working
        case done(TranslationResult)
        /// What went wrong, and whether trying again could help (a network error) or not (a missing key).
        case failed(String, retryable: Bool = true)
        /// Apple could translate this once both languages are downloaded.
        case needsDownload(source: String, target: String)
        /// The first text for an AI service with the user's key waits for a yes.
        case needsConsent
    }

    @Published private(set) var text = ""
    /// The text as it came, before any editing.
    @Published private(set) var original = ""
    /// The text is being edited in the panel; keys go to it rather than to the panel.
    @Published var editing = false
    /// Edited, and not translated yet: typing goes on, or the pause before translating.
    @Published private(set) var pending = false
    /// The last translation, shown faded while the next one comes.
    @Published private(set) var previous: String?
    private(set) var previousIsLaidOut = false
    @Published private(set) var target = Translator.defaultTargets[0]
    /// The language the text is in, once known.
    @Published private(set) var source: String?
    @Published private(set) var phase = Phase.working {
        didSet {
            if case .failed = phase { giveUpWaiting() }
            if phase != .working, let next = whenDone {
                whenDone = nil
                // Once the versions and the note of this one are in place.
                if translation != nil { DispatchQueue.main.async(execute: next) }
            }
            // Nothing will come until the user downloads something: AI needn't wait for that.
            if case .needsDownload = phase, waiting != nil { DispatchQueue.main.async { [weak self] in if self?.waiting != nil { self?.useAI() } } }
        }
    }
    /// Who translated in place of the service in Settings, which was limiting requests.
    @Published private(set) var standIn: TranslationService?
    /// What the user asked AI before there was a translation; it goes out once there is.
    private var waiting: TranslationTuner.Ask?
    @Published var showsOriginal = true {
        didSet { if settings.translationShowsOriginal != showsOriginal { settings.translationShowsOriginal = showsOriginal } }
    }
    /// The text was longer than `Translator.maxLength` and only its start is translated.
    @Published private(set) var shortened = false
    /// Something to know about the translation shown, such as a part that couldn't be translated.
    @Published private(set) var note: String?
    /// The text was read from an image, which can show the translation in place.
    @Published var fromImage = false
    /// Language pairs ("ja>vi") whose download was asked for in this session. Asking macOS again
    /// while it's still downloading makes its prompt flicker, so later asks show its progress instead.
    @Published private(set) var requestedDownloads: Set<String> = []
    /// Checks every few seconds whether the languages being waited for are downloaded yet.
    private var downloadWatch: Task<Void, Never>?
    /// Set when Apple's service should translate; the view hands it to `.translationTask`.
    @Published private(set) var appleConfiguration: TranslationSession.Configuration?

    /// Translated by AI, as asked for from the AI actions, rather than by the service in Settings.
    @Published private(set) var usesAI = false
    /// Stays on screen after pasting and when another app is clicked; the next text shows in it.
    @Published var pinned = false
    let copied = CopiedMark()
    /// ⌘ is held: the buttons show their keys.
    @Published var showsKeys = false
    private(set) var consentShown = Date.distantPast
    /// Other versions of the translation, and questions about it.
    let tuner: TranslationTuner

    let settings: AppSettings
    private let keys: APIKeys
    private let access: AIAccess
    private var task: Task<Void, Never>?
    /// The target was picked by hand, so it's kept even if the text turns out to be in it.
    private var picked = false
    /// Counts runs, so a late answer for an earlier text or language is dropped.
    private var generation = 0
    private var cache: [String: TranslationResult] = [:]
    private var cachedBy: [String: TranslationService] = [:]
    private var editWork: DispatchWorkItem?

    init(settings: AppSettings, keys: APIKeys, access: AIAccess) {
        self.settings = settings
        self.keys = keys
        self.access = access
        tuner = TranslationTuner(access: access)
        tuner.askBefore = { [weak self] in self?.askFirst($0) }
    }

    var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// AI can be asked whether or not a service translated: it then translates itself first.
    private func askFirst(_ ask: TranslationTuner.Ask) {
        guard hasText else { return }
        // One was waiting already: its words go back to the field rather than being lost.
        giveUpWaiting()
        waiting = ask
        switch phase {
        case .working, .needsConsent, .done: break
        case .idle, .failed, .needsDownload: useAI()
        }
    }

    /// The question isn't sent; typed words are back in the field. False if none was waiting.
    @discardableResult
    func giveUpWaiting() -> Bool {
        guard let ask = waiting else { return false }
        waiting = nil
        if ask.kind == nil, tuner.field.isEmpty { tuner.field = ask.title }
        return true
    }

    /// AI as another way to go when a service fails; nil when it's what failed, or there's none.
    var aiInstead: String? {
        guard settings.aiEnabled, access.canAsk, !usesAI else { return nil }
        return access.usesKey ? access.provider : "Apple Intelligence"
    }

    var service: TranslationService { settings.translationService }

    var translation: String? {
        if case .done(let result) = phase { return result.text }
        return nil
    }

    /// The version on screen, which Copy and Paste take.
    var shown: String? { translation == nil ? nil : tuner.current ?? translation }

    /// The same as it's copied: a table or headings AI made at the user's wish, as such.
    var shownCopy: AnswerCopy? { shown.map { AnswerCopy($0, markdown: tuner.isLaidOut) } }

    var offersChat: Bool { settings.aiEnabled && access.canAsk && hasText }

    /// The chat to go on in; without a translation yet, AI makes one there.
    func goOnInChat() -> AnswerModel? {
        guard offersChat else { return nil }
        if translation != nil { return tuner.handOver() }
        guard let chat = tuner.newChat(tuner.request) else { return nil }
        let ask = waiting
        waiting = nil
        chat.start()
        chat.type(tuner.field)
        tuner.field = ""
        if let ask { chat.ask(ask.title, request: ask.kind?.words ?? ask.title) }
        return chat
    }

    /// Who translates, for the menu's label.
    var serviceName: String {
        if let maker = tuner.maker { return maker }
        if usesAI { return access.usesKey ? standIn?.title ?? access.provider : "Apple Intelligence" }
        let service = standIn ?? service
        return service == .apple ? "Apple" : service.title
    }
    /// The service asked first, which another may stand in for.
    var asked: TranslationService { usesAI ? access.keyService ?? service : service }
    /// Apple's model as a choice of the menu, when it's ready; a service with a key is there by its own name.
    var aiName: String? { settings.aiEnabled && access.onDevice == .ready ? "Apple Intelligence" : nil }
    /// Whether `service` made the translation, picked in Settings or as the AI with the user's key.
    func isUsing(_ service: TranslationService) -> Bool {
        usesAI ? access.usesKey && access.keyService == service : self.service == service
    }
    var asksConsent: Bool { phase == .needsConsent }
    var consentService: String { access.provider }

    func agree() {
        access.allow()
        run()
    }

    func useAppleAI() {
        if access.usesKey { access.choices.first { $0.id == "mac" }?.choose?() }
        useAI()
    }

    func useAI() {
        usesAI = true
        run()
    }

    var edited: Bool { text != original }

    func start(_ text: String, target: String? = nil, withAI: Bool = false) {
        access.refresh()
        usesAI = withAI
        waiting = nil
        tuner.close()
        shortened = text.count > Translator.maxLength
        self.text = String(text.prefix(Translator.maxLength))
        original = self.text
        editing = false
        pending = false
        forgetTranslation()
        editWork?.cancel()
        showsOriginal = settings.translationShowsOriginal
        source = Self.language(of: self.text)
        picked = target != nil
        self.target = target ?? Translator.target(for: source, priority: settings.translationTargets)
        run()
    }

    /// For another text. The phase goes too: `run` keeps what is shown, faded, for the wait, which is
    /// right for the same text in another language, but here it was the translation of the last one.
    private func forgetTranslation() {
        previous = nil
        phase = .working
    }

    /// Translating, before the text has arrived.
    func wait() {
        stop()
        text = ""
        original = ""
        editing = false
        pending = false
        previous = nil
        source = nil
        tuner.close()
        phase = .working
    }

    /// The text as edited in the panel. It's translated once typing pauses, not on every key.
    func edit(_ newText: String) {
        guard newText != text else { return }
        shortened = newText.count > Translator.maxLength
        text = String(newText.prefix(Translator.maxLength))
        pending = true
        whenDone = nil
        editWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.textChanged() }
        editWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Translates what was just typed without waiting for a pause, then does `next`; nothing if it can't, or more is typed.
    func finish(_ next: @escaping () -> Void) {
        editWork?.cancel()
        whenDone = next
        textChanged()
    }
    private var whenDone: (() -> Void)?

    /// Back to the text as it came.
    func revert() {
        editWork?.cancel()
        text = original
        shortened = false
        textChanged()
    }

    /// Translates the translation back: it becomes the text, going into the language the text was in.
    func reverse() {
        guard let translation = shownCopy?.plain else { return NSSound.beep() }
        let from = source
        editWork?.cancel()
        text = translation
        original = translation
        shortened = false
        pending = false
        forgetTranslation()
        source = Translator.detectLanguage(translation) ?? target
        picked = true
        let back = from.flatMap { from in settings.translationTargets.first { Translator.base(of: $0) == Translator.base(of: from) } }
        target = back ?? Translator.target(for: source, priority: settings.translationTargets)
        run()
    }

    private func textChanged() {
        pending = false
        source = Self.language(of: text)
        if !picked { target = Translator.target(for: source, priority: settings.translationTargets) }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            stop()
            previous = nil
            return phase = .idle
        }
        run()
    }

    func choose(_ target: String) {
        picked = true
        // The one it's in already: translated anew, the versions AI made of it were lost.
        if target == self.target, translation != nil || phase == .working { return }
        self.target = target
        run()
    }

    func cycle(_ delta: Int) {
        let targets = settings.translationTargets
        guard !targets.isEmpty else { return }
        let i = targets.firstIndex(of: target) ?? 0
        choose(targets[(i + delta + targets.count) % targets.count])
    }

    /// Moves to the previous or next service that can be used now.
    func cycleService(_ delta: Int) {
        let services = keys.available
        guard services.count > 1 else { return }
        let i = services.firstIndex(of: service) ?? 0
        use(services[(i + delta + services.count) % services.count])
    }

    func use(_ service: TranslationService) {
        StandIns.shared.wake(service)
        settings.translationService = service
        usesAI = false
        run()
    }

    func retry() {
        cache[cacheKey] = nil
        StandIns.shared.wake(asked)
        run()
    }

    func requestedDownload(from source: String, to target: String) -> Bool {
        requestedDownloads.contains("\(source)>\(target)")
    }

    func noteDownloadRequested(from source: String, to target: String) {
        requestedDownloads.insert("\(source)>\(target)")
    }

    func stop() {
        editWork?.cancel()
        whenDone = nil
        downloadWatch?.cancel()
        tuner.cancel()
        waiting = nil
        task?.cancel()
        generation += 1
        appleConfiguration = nil
    }

    private static func language(of text: String) -> String? {
        InterfaceTerms.language(of: text) ?? Translator.detectLanguage(text)
    }

    private var cacheKey: String { "\(usesAI ? "ai " + access.provider : service.rawValue)|\(target)|\(text)" }

    private func run() {
        if let shown { (previousIsLaidOut, previous) = (tuner.isLaidOut, shown) }
        tuner.begin(nil, original: text, target: target)
        downloadWatch?.cancel()
        task?.cancel()
        generation += 1
        note = nil
        standIn = nil
        // What the other service gave counts only while this one can't.
        if let cached = cache[cacheKey], cachedBy[cacheKey] == nil || StandIns.shared.isResting(asked) {
            standIn = cachedBy[cacheKey]
            return done(cached)
        }
        if usesAI { return runAI() }
        // A label on its own ("Billing", "On") says too little for a service to go by.
        if !service.isAI, let term = InterfaceTerms.translation(of: text, to: target) {
            return done(TranslationResult(text: term, source: source))
        }
        phase = .working
        if service == .apple { return runApple() }
        appleConfiguration = nil
        let key = keys.key(for: service)
        guard !service.needsKey || !key.isEmpty else {
            return phase = keys.hasKey(service) ? .failed(APIKeys.stillInKeychain, retryable: true)
                : .failed("Add an API key for \(service.title) in Settings → Translation.", retryable: false)
        }
        let backup = access.backup(for: service).map { WebTranslator(service: $0, key: keys.key(for: $0), model: settings.translationModels[$0.rawValue] ?? "") }
        let translator = WebTranslator(service: service, key: key, region: settings.microsoftRegion,
                                       model: settings.translationModels[service.rawValue] ?? "").backed(by: backup)
        // Lines broken only for their width are put back together, so sentences go whole.
        let generation = generation, text = TextSegments(text).text, target = target
        let mayStandIn = settings.translationStandIn, source = source
        task = Task { @MainActor [weak self] in
            do {
                let (result, by) = try await translator.translate(text, to: target, standIn: mayStandIn)
                guard let self, generation == self.generation else { return }
                self.finish(result, generation, by: by == self.service ? nil : by)
            } catch is CancellationError {
            } catch {
                // Both are limiting requests: this Mac, when it has the languages.
                if #available(macOS 26.0, *), mayStandIn, translator.service.needsKey == false, error as? TranslationFailure == .limited,
                   let self, let source, generation == self.generation, await AppleSessions.shared.session(from: source, to: target) != nil {
                    guard generation == self.generation else { return }
                    return await self.translateSegments(from: source, to: target, generation, by: .apple)
                }
                self?.fail(error, generation)
            }
        }
    }

    private func runAI() {
        appleConfiguration = nil
        guard !access.needsConsent else {
            consentShown = Date()
            return phase = .needsConsent
        }
        let engine: AIConversation.Engine
        var other: TranslationService?
        switch access.engine(tookOver: { other = $0 }) {
        case .success(let ready): engine = ready
        case .failure(let problem): return phase = .failed(problem.localizedDescription, retryable: false)
        }
        phase = .working
        let generation = generation, target = target, source = source
        let request = AIAction.translate.request(language: target, subject: .text), words = TextSegments(text).text
        task = Task { @MainActor [weak self] in
            do {
                let text = try await AIConversation(engine: engine, instructions: AIPromptText.instructions(language: target)).ask(request, readyMade: true, texts: [words], language: target, known: [], update: { _ in })
                self?.finish(TranslationResult(text: text, source: source), generation, by: other)
            } catch is CancellationError {
            } catch {
                self?.fail(error, generation)
            }
        }
    }

    /// Apple's service, only between languages already downloaded, and always told the language
    /// of the text: asked to work either out, Apple opens its own windows inside this panel, which
    /// can't take their clicks. A language that isn't downloaded gets PasteClip's own offer instead.
    private func runApple() {
        appleConfiguration = nil
        let target = target, generation = generation
        let likely = source == nil ? Translator.likelyLanguages(text) : []
        // The language found, or the likeliest one when unsure (a Vietnamese text full of English words).
        if let guess = source ?? likely.first, Translator.base(of: guess) == Translator.base(of: target) {
            // Into the next language, as with the other services, unless this one was picked.
            let next = Translator.target(for: guess, priority: settings.translationTargets)
            if !picked, Translator.base(of: next) != Translator.base(of: target) {
                self.target = next
                return run()
            }
            // Already in this language: the text stays, with any pieces in other languages translated.
            if #available(macOS 26.0, *) {
                task = Task { @MainActor [weak self] in await self?.translateSegments(from: guess, to: target, generation) }
            } else {
                done(TranslationResult(text: text, source: guess))
            }
            return
        }
        // The language found for the text, or else the likeliest ones, however unsure.
        let candidates = (source.map { [$0] } ?? likely)
            .filter { Translator.base(of: $0) != Translator.base(of: target) }
        guard !candidates.isEmpty else {
            return phase = .failed("Apple can't tell which language this is. Try another service with ↑ or ↓.", retryable: false)
        }
        task = Task { @MainActor [weak self] in
            let availability = LanguageAvailability()
            var installed: String?
            var supported: String?
            for candidate in candidates {
                let status = await availability.status(from: Locale.Language(identifier: candidate),
                                                       to: Locale.Language(identifier: target))
                if status == .installed { installed = candidate; break }
                if status == .supported, supported == nil { supported = candidate }
            }
            guard let self, generation == self.generation else { return }
            guard let source = installed else {
                if let source = supported {
                    self.phase = .needsDownload(source: source, target: target)
                    return self.watchDownload(from: source, to: target, generation: generation)
                }
                return self.phase = .failed("Apple can't translate \(Translator.name(of: candidates[0])) into "
                                            + "\(Translator.name(of: target)). Try another service with ↑ or ↓.", retryable: false)
            }
            if #available(macOS 26.0, *) {
                return await self.translateSegments(from: source, to: target, generation)
            }
            // Before macOS 26, through the view's task, with both languages given so there's nothing to ask.
            self.appleConfiguration = TranslationSession.Configuration(source: Locale.Language(identifier: source),
                                                                       target: Locale.Language(identifier: target))
        }
    }

    /// Translates each paragraph or line from the language it's in, all those of one language
    /// together: a message with Japanese, English and Vietnamese lines comes out whole in `target`,
    /// laid out as it was. Lines in a language that isn't downloaded stay, and a note says so.
    @available(macOS 26.0, *)
    @MainActor
    private func translateSegments(from main: String, to target: String, _ generation: Int, by standIn: TranslationService? = nil) async {
        let plan = TextSegments(text)
        let languages = plan.languages(main: main, allowed: settings.translationTargets + settings.textLanguages.compactMap(Translator.normalized))
        var results = plan.segments.map(\.text)
        var groups: [String: [Int]] = [:]
        for (i, language) in languages.enumerated() {
            guard let language else { continue }
            if let term = InterfaceTerms.translation(of: results[i], to: target) {
                results[i] = term
            } else if Translator.base(of: language) == Translator.base(of: target) {
                results[i] = await translatingForeignRuns(in: results[i], to: target)
            } else {
                groups[language, default: []].append(i)
            }
        }
        do {
            var missing: [String] = []
            for (language, indices) in groups {
                guard let session = await AppleSessions.shared.session(from: language, to: target) else {
                    missing.append(language)
                    continue
                }
                let requests = indices.map { TranslationSession.Request(sourceText: results[$0], clientIdentifier: "\($0)") }
                for response in try await session.translations(from: requests) {
                    guard let i = response.clientIdentifier.flatMap(Int.init), results.indices.contains(i) else { continue }
                    results[i] = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard generation == self.generation else { return }
            }
            guard generation == self.generation else { return }
            finish(TranslationResult(text: plan.joined(results), source: main), generation, by: standIn)
            if !missing.isEmpty, case .done = phase {
                note = "\(missing.map(Translator.name(of:)).sorted().joined(separator: " and ")) isn't downloaded for Apple's service, so that part stays as it is."
                // Not kept: the language may be downloaded by the next time.
                cache[cacheKey] = nil
            }
        } catch is CancellationError {
        } catch {
            fail(error, generation)
        }
    }

    /// `text` with the pieces that aren't in `target` (a Japanese phrase in a Vietnamese sentence,
    /// English words) translated into it, through Apple's installed languages; what can't be is kept.
    private func translatingForeignRuns(in text: String, to target: String) async -> String {
        guard #available(macOS 26.0, *) else { return text }
        let checker = NSSpellChecker.shared
        let runs = MixedText.foreignRuns(in: text, target: target) { word in
            checker.checkSpelling(of: word, startingAt: 0, language: "en", wrap: false,
                                  inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }
        var translations = runs.map(\.text)
        for (i, run) in runs.enumerated() {
            guard let session = await AppleSessions.shared.session(from: run.language, to: target),
                  let response = try? await session.translate(run.text) else { continue }
            translations[i] = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return MixedText.replacing(runs, with: translations, in: text)
    }

    /// Translates as soon as the languages are downloaded, however that happens: from the
    /// Download window, System Settings, or another app. Gives up after half an hour.
    private func watchDownload(from source: String, to target: String, generation: Int) {
        downloadWatch?.cancel()
        downloadWatch = Task { @MainActor [weak self] in
            let from = Locale.Language(identifier: source), to = Locale.Language(identifier: target)
            for _ in 0..<900 {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, generation == self.generation else { return }
                if await LanguageAvailability().status(from: from, to: to) == .installed {
                    guard generation == self.generation else { return }
                    return self.retry()
                }
            }
        }
    }

    /// Translates with Apple's service, through a kept session or the view's translation task.
    @MainActor
    func translate(with session: TranslationSession) async {
        let generation = generation, text = TextSegments(text).text
        do {
            var parts: [String] = []
            var source: String?
            for chunk in Translator.chunks(of: text) {
                if chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    parts.append(chunk)
                    continue
                }
                let response = try await session.translate(chunk)
                parts.append(Translator.keepingLineBreaks(of: chunk, in: response.targetText))
                source = source ?? Translator.normalized(response.sourceLanguage.minimalIdentifier)
            }
            finish(TranslationResult(text: parts.joined(separator: "\n"), source: source), generation)
        } catch is CancellationError {
        } catch {
            fail(error, generation)
        }
    }

    private func finish(_ result: TranslationResult, _ generation: Int, by: TranslationService? = nil) {
        guard generation == self.generation else { return }
        if let found = result.source { source = found }
        // The text was already in this language: move on to the next one.
        if !picked, let found = result.source, Translator.base(of: found) == Translator.base(of: target) {
            let next = Translator.target(for: found, priority: settings.translationTargets)
            if next != target {
                target = next
                return run()
            }
        }
        if cache.count > 50 { cache.removeAll(); cachedBy.removeAll() }
        cache[cacheKey] = result
        cachedBy[cacheKey] = by
        standIn = by
        done(result)
    }

    private func done(_ result: TranslationResult) {
        tuner.begin(result.text, original: text, target: target)
        phase = .done(result)
        if let ask = waiting {
            waiting = nil
            tuner.ask(ask)
        }
    }

    private func fail(_ error: Error, _ generation: Int) {
        guard generation == self.generation else { return }
        var message = error.localizedDescription
        if !usesAI, error as? TranslationFailure == .limited {
            message = "\(service.title) is limiting requests right now" + (settings.translationStandIn && !service.needsKey ? ", and no other free service could step in." : ".")
        }
        if !usesAI, service == .apple, #available(macOS 26.0, *) {
            // A session that failed may stay broken; Try Again starts afresh.
            Task { @MainActor in AppleSessions.shared.removeAll() }
        }
        if !usesAI, service == .apple {
            message += " You can download languages in System Settings → General → Language & Region → Translation Languages."
        }
        phase = .failed(message)
    }
}

/// Apple translation sessions for language pairs that are downloaded, kept while PasteClip runs.
@available(macOS 26.0, *)
@MainActor
final class AppleSessions {
    static let shared = AppleSessions()
    private var sessions: [String: TranslationSession] = [:]

    /// A session from `source` to `target`, or nil if the pair isn't downloaded.
    func session(from source: String, to target: String) async -> TranslationSession? {
        let key = "\(source)>\(target)"
        if let session = sessions[key] { return session }
        let from = Locale.Language(identifier: source), to = Locale.Language(identifier: target)
        guard await LanguageAvailability().status(from: from, to: to) == .installed else { return nil }
        let session = TranslationSession(installedSource: from, target: to)
        sessions[key] = session
        return session
    }

    func removeAll() {
        sessions.removeAll()
    }
}

/// Moves its window when dragged, for a panel without a title bar. With `clicked`, a press that
/// doesn't become a drag is a click.
struct WindowDragArea: NSViewRepresentable {
    var clicked: (() -> Void)?

    final class DragView: NSView {
        var clicked: (() -> Void)?
        private var press: NSEvent?

        override var mouseDownCanMoveWindow: Bool { clicked == nil }
        /// Dragged at once while another app is in front, without a click to wake the window first.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if clicked == nil { window?.performDrag(with: event) } else { press = event }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let press, abs(event.locationInWindow.x - press.locationInWindow.x) + abs(event.locationInWindow.y - press.locationInWindow.y) > 3 else { return }
            self.press = nil
            window?.performDrag(with: press)
        }

        override func mouseUp(with event: NSEvent) {
            if press != nil { clicked?() }
            press = nil
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) { view.clicked = clicked }
}

/// Asks macOS to download two languages for Apple's translation, in an ordinary window where
/// its prompt works, then reports whether they're ready.
private struct AppleLanguageDownload: View {
    let source: String
    let target: String
    let finish: (Bool) -> Void
    @StateObject private var configuration = ViewState<TranslationSession.Configuration?>(nil)
    @StateObject private var error = ViewState<String?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 30)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Download \(Translator.name(of: source)) and \(Translator.name(of: target))").font(.headline)
                    Text("Apple translates on this Mac once both languages are downloaded. Choose Download when macOS asks; "
                         + "it can take a few minutes, and the translation appears when it's done.")
                        .foregroundStyle(.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let message = error.value {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Open Translation Languages…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension")!)
                }
                Spacer()
                Button("Close") { finish(false) }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 440)
        .translationTask(configuration.value) { session in
            do {
                try await session.prepareTranslation()
                await MainActor.run { finish(true) }
            } catch {
                await MainActor.run { self.error.value = error.localizedDescription }
            }
        }
        .onAppear {
            configuration.value = TranslationSession.Configuration(source: Locale.Language(identifier: source),
                                                                   target: Locale.Language(identifier: target))
        }
    }
}

// MARK: - View

struct TranslationView: View {
    static let width: CGFloat = 552
    static let cornerRadius: CGFloat = 24
    /// The tallest the translation and the text get; longer text scrolls inside them.
    static let maxTranslationHeight: CGFloat = 240
    static let maxOriginalHeight: CGFloat = 130
    /// The tallest the panel gets.
    static let maxHeight: CGFloat = 540
    private static let padding: CGFloat = 14
    /// Where text starts inside the panel's padding.
    private static let indent: CGFloat = 8

    @ObservedObject var model: TranslationModel
    @ObservedObject var tuner: TranslationTuner
    @ObservedObject var settings: AppSettings
    @ObservedObject var keys: APIKeys
    @ObservedObject var tone: GlowTone
    var onCopy: () -> Void = {}
    var onPaste: () -> Void = {}
    var onClose: () -> Void = {}
    var openSettings: () -> Void = {}
    var onShowOnImage: () -> Void = {}
    var onChat: () -> Void = {}
    var onCopyPart: (AnswerCopy) -> Void = { _ in }
    var onDownload: (String, String) -> Void = { _, _ in }
    @StateObject private var hoveringText = ViewState(false)
    @StateObject private var hoveringChat = ViewState(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            languages
            if model.editing || (model.showsOriginal && !model.original.isEmpty) {
                source.padding(.top, 8)
                Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 1)
                    .padding(.horizontal, Self.indent).padding(.top, 8)
            }
            content.padding(.top, 11)
            engine.padding(.top, 5)
            footer.padding(.top, 10)
            if tuner.open {
                TranslationTunerView(tuner: tuner, dismiss: tuner.dismissNote, copy: onCopyPart).padding(.top, 10)
            }
        }
        .padding(Self.padding)
        .frame(width: Self.width)
        // Empty space anywhere in the panel moves it.
        .background(WindowDragArea())
        // Made for reading, over any window: much less see-through than the shelf.
        .background(PanelBacking())
        .lightRim(cornerRadius: Self.cornerRadius, tone: tone)
        .background(GlassBackground(cornerRadius: Self.cornerRadius))
        // Only while AI is at work, not a translation service.
        .aiWorking(tuner.working || (model.usesAI && model.phase == .working), cornerRadius: Self.cornerRadius)
        .translationTask(model.appleConfiguration) { session in
            await model.translate(with: session)
        }
    }

    // MARK: Languages

    /// The text's language, the reverse button, and the target languages; their keys show while ⌘ is held.
    private var languages: some View {
        HStack(spacing: 3) {
            QuietButton(symbol: "xmark", help: "Close (Esc)", action: onClose)
            Text(sourceName)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.quiet)
                .lineLimit(1)
                .frame(maxWidth: 120, alignment: .leading)
                .fixedSize()
                .allowsHitTesting(false)
                .padding(.leading, 5)
            QuietButton(symbol: "arrow.left.arrow.right", help: "Translate the translation back (R)", action: model.reverse)
                .disabled(model.shown == nil)
            // Scrolls only when there are too many: a scroll view takes all the room there is, and the
            // empty part of it couldn't be dragged.
            ViewThatFits(in: .horizontal) {
                targets
                ScrollView(.horizontal) { targets }.scrollIndicators(.never)
            }
            Spacer(minLength: 0)
            QuietButton(symbol: model.pinned ? "pin.fill" : "pin", help: model.pinned ? "Unpin (⌘P)" : "Keep on screen (⌘P)", on: model.pinned) {
                model.pinned.toggle()
            }
        }
        .frame(height: 28)
    }

    private var targets: some View {
        HStack(spacing: 3) {
            ForEach(Array(settings.translationTargets.enumerated()), id: \.element) { i, language in
                LanguageChip(code: Self.shortName(of: language), key: i < 9 && model.showsKeys ? "\(i + 1)" : nil,
                             selected: language == model.target) { model.choose(language) }
                    .help(Translator.name(of: language) + (i < 9 ? " (\(i + 1))" : ""))
            }
        }
        .slidingFill(model.target) { RaisedFill(shape: Capsule(), dark: 0.11) }
    }

    private var sourceName: String {
        if let source = model.source { return Translator.name(of: source) }
        return model.text.isEmpty && !model.editing ? "" : "Auto-detect"
    }

    /// "VI", "EN", "JA", "ZH"; Traditional Chinese is "ZH-TW".
    static func shortName(of language: String) -> String {
        language == "zh-Hant" ? "ZH-TW" : Translator.base(of: language).uppercased()
    }

    // MARK: Text

    /// The text being translated: one quiet line while it's read, all of it in place while it's
    /// edited, after a click, E or Tab.
    @ViewBuilder
    private var source: some View {
        if model.editing {
            let width = Self.width - Self.padding * 2
            let height = min(max(SourceEditor.height(of: model.text, width: width), 30), Self.maxOriginalHeight)
            VStack(alignment: .trailing, spacing: 0) {
                SourceEditor(text: model.text, editing: true, onChange: { model.edit($0) })
                    .frame(height: height)
                    .overlay(alignment: .topLeading) {
                        if model.text.isEmpty {
                            Text("Type to translate")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.faint)
                                .padding(EdgeInsets(top: SourceEditor.inset.height, leading: SourceEditor.inset.width, bottom: 0, trailing: 0))
                                .allowsHitTesting(false)
                        }
                    }
                if model.edited {
                    Button(action: model.revert) {
                        Label("Revert", systemImage: "arrow.uturn.backward").font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.quiet).padding(.horizontal, 10).frame(height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).focusable(false).help("Back to the text as it came").padding(.bottom, 3)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.field))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1.05))
        } else {
            Text(model.text.prefix(400).split(whereSeparator: \.isWhitespace).joined(separator: " "))
                .font(.system(size: 12.5))
                .foregroundStyle(hoveringText.value ? Color.primary : .quiet)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Self.indent)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hoveringText.value ? 0.05 : 0)))
                .allowsHitTesting(false)
                // A click opens it; a drag moves the panel, as from anywhere else.
                .overlay(WindowDragArea { model.editing = true })
                .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hoveringText.value = inside } }
                .help("See or edit the text (E)")
                .accessibilityAddTraits(.isButton)
        }
    }

    // MARK: Translation

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            Text("The translation appears here.")
                .font(.system(size: 13))
                .foregroundStyle(.faint)
                .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
        case .working:
            if let previous = model.previous {
                Self.fitting(maxHeight: Self.maxTranslationHeight) { translation(previous, isLaidOut: model.previousIsLaidOut) }
                    .opacity(0.45)
                    .overlay(alignment: .topTrailing) { ProgressView().controlSize(.mini) }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Translating…").foregroundStyle(.quiet)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        case .done(let result):
            VStack(alignment: .leading, spacing: 6) {
                Self.fitting(maxHeight: Self.maxTranslationHeight) { translation(model.shown ?? result.text, isLaidOut: tuner.isLaidOut) }
                    // Not while something is said about it: then it stays as it is.
                    .opacity(model.pending || tuner.working && tuner.note == nil ? 0.45 : 1)
                    .animation(.easeOut(duration: 0.12), value: model.pending || tuner.working && tuner.note == nil)
                if model.shortened {
                    Text("Only the first \(Translator.maxLength.formatted()) characters were translated.")
                        .font(.caption).foregroundStyle(.quiet).padding(.horizontal, Self.indent)
                }
                if let note = model.note {
                    Text(note).font(.caption).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true).padding(.horizontal, Self.indent)
                }
            }
        case .failed(let message, let retryable):
            VStack(alignment: .leading, spacing: 8) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                // Only where another go could turn out differently.
                HStack(spacing: 6) {
                    if let ai = model.aiInstead { CapsuleButton(title: "Use \(ai)", symbol: AIColors.symbol, action: model.useAI) }
                    if model.usesAI { CapsuleButton(title: "Use \(model.service.title)") { model.use(model.service) } }
                    if retryable { CapsuleButton(title: "Try Again", action: model.retry) }
                }
            }
            .padding(.horizontal, Self.indent)
            .frame(maxWidth: .infinity, alignment: .leading)
        case .needsConsent:
            ConsentRow(noun: "this text", service: model.consentService, agree: model.agree, decline: onClose)
        case .needsDownload(let source, let target):
            VStack(alignment: .leading, spacing: 10) {
                Label("To translate \(Translator.name(of: source)) into \(Translator.name(of: target)) on this Mac, "
                      + "Apple needs both languages downloaded.", systemImage: "arrow.down.circle")
                    .foregroundStyle(.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    CapsuleButton(title: model.requestedDownload(from: source, to: target) ? "Download Progress…" : "Download…") {
                        onDownload(source, target)
                    }
                    CapsuleButton(title: "Use Google Translate") { model.use(.google) }
                    if let ai = model.aiInstead { CapsuleButton(title: "Use \(ai)", symbol: AIColors.symbol, action: model.useAI) }
                }
                if model.requestedDownload(from: source, to: target) {
                    Text("The translation appears here as soon as the download is done.")
                        .font(.caption).foregroundStyle(.quiet)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// `content` at its own height when it fits in `maxHeight`, so short text gives a short panel;
    /// past that, it stays `maxHeight` tall and scrolls, faded at the edges instead of a scroll bar.
    static func fitting<Content: View>(maxHeight: CGFloat, @ViewBuilder _ content: () -> Content) -> some View {
        let content = content()
        return ViewThatFits(in: .vertical) {
            content
            FadingScroll { content }
        }
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func translation(_ text: String, isLaidOut: Bool) -> some View {
        let scale = settings.aiTextSize.scale
        if isLaidOut {
            AnswerWords(text: text, markdown: true, scale: scale, room: Self.width - (Self.padding + Self.indent) * 2, copy: onCopyPart).equatable().padding(.horizontal, Self.indent)
        } else {
            Text(text)
                .font(.system(size: 16 * scale))
                .lineSpacing(3 * scale)
                .textSelection(.enabled)
                .padding(.horizontal, Self.indent)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 6) {
            if settings.aiEnabled {
                if tuner.access.canAsk {
                    TranslationAskField(tuner: tuner) { model.editing = false }.disabled(!model.hasText)
                } else {
                    PanelBarButton(title: "Set Up AI…", symbol: "sparkles", help: "AI can change a translation or explain it", action: openSettings)
                    Spacer(minLength: 0)
                }
            } else {
                Spacer(minLength: 0)
            }
            if model.fromImage {
                PanelBarButton(symbol: "photo", key: model.showsKeys ? "I" : nil,
                               help: "Show on Image: float it with the translation where its text is (⌘I)", action: onShowOnImage)
            }
            Group {
                PanelBarButton(title: "Copy", key: model.showsKeys ? "C" : nil,
                               help: "Copy the translation and keep it as a clip (⌘C or Return)", action: onCopy)
                    .modifier(TellsCopied(mark: model.copied))
                PanelBarButton(title: "Paste", key: "⌘↩", prominent: true, help: "Paste into the app (⌘Return)", action: onPaste)
            }
            .disabled(model.shown == nil || tuner.working)
        }
    }

    /// Who made what's shown, a menu for everything about that, and the versions.
    private var engine: some View {
        HStack(spacing: 6) {
            Menu {
                Section("Translate with") {
                    ForEach(keys.available) { service in
                        Toggle(isOn: Binding(get: { model.isUsing(service) }, set: { _ in model.use(service) })) { ServiceLabel(service: service) }
                    }
                    if let ai = model.aiName {
                        Toggle(isOn: Binding(get: { model.usesAI && !tuner.access.usesKey }, set: { _ in model.useAppleAI() })) { ServiceLabel(service: .apple, title: ai) }
                    }
                }
                if settings.aiEnabled {
                    Section("Ask AI") {
                        ForEach(tuner.access.choices) { choice in
                            Toggle(isOn: Binding(get: { choice.on }, set: { _ in
                                choice.choose?()
                                if model.usesAI { model.useAI() }
                            })) { ServiceLabel(service: choice.service, title: choice.title) }
                            .disabled(choice.choose == nil)
                        }
                    }
                }
                Divider()
                Button("Models and Keys…", action: openSettings)
            } label: {
                HStack(spacing: 4) {
                    // Nothing about who it stands in for once AI has made a version of its own.
                    ServiceName(name: model.serviceName, insteadOf: tuner.maker == nil && model.standIn != nil ? model.asked.title : nil, tellsWell: true).font(.system(size: 12, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                }
                .foregroundStyle(.quiet)
                .padding(.horizontal, 10).frame(height: 26)
                .background(RaisedFill(shape: Capsule()))
                .contentShape(Capsule())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().focusable(false)
            .help(model.standIn != nil && tuner.maker == nil
                ? "\(model.asked.title) is busy, limiting requests, or can't be reached. Settings → \(model.asked.isAI ? "AI" : "Translation") can turn this off" : "Who translates (↑ ↓), and which AI is asked")
            Spacer(minLength: 0)
            if tuner.versions.count > 1 { versions }
            // Last, so that it stays where it is when versions come.
            if settings.aiEnabled, tuner.access.canAsk {
                Button(action: onChat) {
                    HStack(spacing: 5) {
                        Image(systemName: "bubble.left").font(.system(size: 10.5, weight: .medium))
                        Text("Chat").font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.quiet)
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(RaisedFill(shape: Capsule(), hovering: hoveringChat.value))
                    .contentShape(Capsule())
                }
                .buttonStyle(PressedStyle()).focusable(false).disabled(!model.hasText).opacity(model.hasText ? 1 : 0.4)
                .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hoveringChat.value = inside } }
                .help("Go on in the AI window\(settings.aiHotKey.map { " (\($0.display))" } ?? ""). What you ask here is kept there")
            }
        }
        .frame(height: 26).padding(.top, 4)
    }

    /// Steps through the versions AI made; the first is the service's own.
    private var versions: some View {
        HStack(spacing: 3) {
            step("chevron.left", "Previous version", -1)
            Text("\(tuner.index + 1)/\(tuner.versions.count)").font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                .foregroundStyle(.quiet)
            step("chevron.right", "Next version", 1)
        }
        .disabled(tuner.working)
    }

    private func step(_ symbol: String, _ help: String, _ delta: Int) -> some View {
        let can = tuner.versions.indices.contains(tuner.index + delta)
        return Button { tuner.step(delta) } label: {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(.quiet)
                .frame(width: 22, height: 22).contentShape(Circle())
        }
        .buttonStyle(.plain).focusable(false).disabled(!can).opacity(can ? 1 : 0.35).help(help).accessibilityLabel(help)
    }
}

/// A target language: its short name, with the key that picks it while ⌘ is held.
private struct LanguageChip: View {
    let code: String
    let key: String?
    let selected: Bool
    let action: () -> Void
    @StateObject private var hovering = ViewState(false)

    var body: some View {
        Button(action: action) {
            Text(code).font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(selected ? Color.primary : Color.quiet)
                .padding(.horizontal, 11)
                .frame(height: 26)
                .background { if !selected { Capsule().fill(Color.primary.opacity(hovering.value ? 0.06 : 0)) } }
                .slidesWhenPicked(selected)
                // Over the name rather than beside it, so nothing shifts when ⌘ is pressed.
                .overlay(alignment: .topTrailing) { KeyBadge(key: key) }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering.value = inside } }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A key in the corner of what it presses.
private struct KeyBadge: View {
    let key: String?

    var body: some View {
        if let key {
            // Small print inside the corner, as on the card's panel.
            Text(key).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.quiet).fixedSize()
                .padding(.top, 1).padding(.trailing, 3)
                .allowsHitTesting(false)
        }
    }
}

/// A round button that is only its symbol until it's pointed at.
struct QuietButton: View {
    let symbol: String
    let help: String
    var on = false
    let action: () -> Void
    @StateObject private var hovering = ViewState(false)
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(on ? Color.onInk : Color.quiet)
                .frame(width: 26, height: 26)
                .background(Circle().fill(on ? Color.ink : Color.primary.opacity(hovering.value && isEnabled ? 0.09 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain).focusable(false).opacity(isEnabled ? 1 : 0.4)
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering.value = inside } }
        .help(help).accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Something was copied and the window, being pinned, stayed: its Copy button says so for a moment.
final class CopiedMark: ObservableObject {
    @Published private(set) var shown = false
    private var end: DispatchWorkItem?

    func tell() {
        end?.cancel()
        shown = true
        let work = DispatchWorkItem { [weak self] in self?.shown = false }
        end = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }
}

/// “✓ Copied” in place of a button's words, which keep their room: nothing beside it moves.
struct TellsCopied: ViewModifier {
    @ObservedObject var mark: CopiedMark

    func body(content: Content) -> some View {
        content.opacity(mark.shown ? 0 : 1)
            .overlay {
                if mark.shown {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                        Text("Copied").font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.good).fixedSize().allowsHitTesting(false).transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.14), value: mark.shown)
    }
}

/// A button of the bottom bar: words alone, or the one filled button.
struct PanelBarButton: View {
    var title: String?
    var symbol: String?
    var key: String?
    var prominent = false
    /// Its key is always there to see, beside its name.
    var showsKey = false
    let help: String
    let action: () -> Void
    @StateObject private var hovering = ViewState(false)
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if symbol == AIColors.symbol { AISymbol() } else if let symbol { Image(systemName: symbol).font(.system(size: 12, weight: .medium)) }
                if let title { Text(title).font(.system(size: 13, weight: .semibold)) }
                if prominent || showsKey, let key { Text(key).font(.system(size: 11, weight: .medium, design: .rounded)).opacity(prominent ? 0.75 : 0.55) }
            }
            .foregroundStyle(!isEnabled ? .faint : prominent ? Color.onInk : Color.primary)
            .padding(.horizontal, title == nil ? 10 : 14)
            .frame(height: 34)
            .background {
                // Nothing to press yet: a quiet place for it, not a faded one with words nobody can read.
                if prominent, isEnabled { FlatFill(shape: Capsule(), hovering: hovering.value) } else {
                    Capsule().fill(Color.primary.opacity(prominent ? 0.07 : hovering.value && isEnabled ? 0.09 : 0))
                }
            }
            .overlay(alignment: .topTrailing) { if !prominent, !showsKey { KeyBadge(key: key) } }
            .contentShape(Capsule())
        }
        .buttonStyle(PressedStyle()).focusable(false).fixedSize()
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering.value = inside } }
        .help(help).accessibilityLabel(title ?? help)
    }
}

/// A scroll view without a scroll bar: its content fades out at an edge it can scroll towards.
private struct FadingScroll<Content: View>: View {
    @ViewBuilder let content: Content
    /// Whether the top and the bottom fade: there's more to scroll to there.
    @StateObject private var fades = ViewState([false, true])

    var body: some View {
        ScrollView { content }
            .scrollIndicators(.never)
            .onScrollGeometryChange(for: [Bool].self) { geometry in
                let offset = geometry.contentOffset.y + geometry.contentInsets.top
                return [offset > 1, offset + geometry.containerSize.height < geometry.contentSize.height - 1]
            } action: { _, edges in
                if fades.value != edges { fades.value = edges }
            }
            .mask(LinearGradient(stops: [
                .init(color: fades.value[0] ? .clear : .black, location: 0),
                .init(color: .black, location: 0.1),
                .init(color: .black, location: 0.86),
                .init(color: fades.value[1] ? .clear : .black, location: 1),
            ], startPoint: .top, endPoint: .bottom))
    }
}

/// The text being translated, while it's edited in place; no scroll bar, as the panel fits it up to `TranslationView.maxOriginalHeight`.
private struct SourceEditor: NSViewRepresentable {
    static let font = NSFont.systemFont(ofSize: 12.5)
    static let inset = NSSize(width: 10, height: 7)
    let text: String
    let editing: Bool
    let onChange: (String) -> Void

    /// The height `text` takes laid out `width` wide, as the editor shows it.
    static func height(of text: String, width: CGFloat) -> CGFloat {
        // A trailing line break starts a line of its own, which measuring ignores.
        let measured = text.isEmpty || text.hasSuffix("\n") ? text + " " : text
        let rect = (measured as NSString).boundingRect(
            with: NSSize(width: width - inset.width * 2, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return ceil(rect.height) + inset.height * 2
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = OverlayScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false
        let view = NSTextView(frame: .zero)
        view.font = Self.font
        view.textContainerInset = Self.inset
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.string = text
        view.delegate = context.coordinator
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        context.coordinator.onChange = onChange
        // Text set from outside (revert, reverse); typing already matches, and a word still being
        // composed by an input method isn't interrupted.
        if view.string != text, !view.hasMarkedText() { view.string = text }
        view.isEditable = editing
        view.textColor = editing ? .labelColor : .secondaryLabelColor
        view.insertionPointColor = .controlAccentColor
        if editing, view.window?.firstResponder !== view {
            // Started with a key rather than a click: the caret goes to the end.
            DispatchQueue.main.async {
                guard view.window?.makeFirstResponder(view) == true else { return }
                view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
                view.scrollToEndOfDocument(nil)
            }
        } else if !editing, view.window?.firstResponder === view {
            view.setSelectedRange(NSRange(location: 0, length: 0))
            view.window?.makeFirstResponder(nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var onChange: (String) -> Void

        init(onChange: @escaping (String) -> Void) { self.onChange = onChange }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            onChange(view.string)
        }
    }
}
