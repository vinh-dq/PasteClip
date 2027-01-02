import AppKit
import Combine
import PasteClipCore
import PasteClipSystem
import SwiftUI

/// Borderless panel that can take keyboard focus without activating the app,
/// so the previously focused app stays frontmost and receives the paste.
final class ShelfPanel: NSPanel {
    init() {
        super.init(contentRect: .zero,
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        // Above the Dock, which it covers at the bottom of the screen. Set after isFloatingPanel,
        // which resets the level to .floating (below the Dock).
        level = .statusBar
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
    }

    /// Tried out by `Walkthrough`: it must never take the keys from the app in use, and acts as if it had them.
    var isTried = false
    override var canBecomeKey: Bool { !isTried }
    override var isKeyWindow: Bool { isTried || super.isKeyWindow }
}

final class ShelfController {
    let panel = ShelfPanel()
    let state: ShelfState
    private let store: ClipStore
    private let settings: AppSettings
    private var keyMonitor: Any?
    private var clickMonitor: Any?
    private var localClickMonitor: Any?
    private var flagsMonitor: Any?
    /// Gap between the floating shelf and the screen edges.
    private let margin: CGFloat = 10
    /// What the frame shows besides the clip.
    let frame: FrameModel
    let size = ShelfSize()
    /// The frame, in a view of its own over the shelf's.
    let frameHost: FrameHost
    private let shortcutsSheet: ShortcutsSheetController
    private let toast = Toast()
    private let tone = GlowTone()
    private lazy var halo = GlowHalo(around: panel, kind: .panel, cornerRadius: 26, tone: tone)
    private var subscriptions = Set<AnyCancellable>()

    var onPasted: () -> Void = {}
    var onEditImage: (ClipItem) -> Void = { _ in }
    var onFloatImages: ([ClipItem]) -> Void = { _ in }
    var onFloatUnsaved: (CGImage) -> Void = { _ in }
    /// Translates clips in the panel for translations, which can have languages downloaded.
    var onTranslateInto: ([ClipItem], String) -> Void = { _, _ in }
    /// Opens the AI window about some clips, or goes on with a chat in it.
    var onOpenChats: ([ClipItem]) -> Void = { _ in }
    var onOpenChat: (AnswerModel) -> Void = { _ in }
    /// Tried out by `Walkthrough`: behind the desktop, without taking the keys or watching clicks.
    static var isTried = false
    /// Asked as the shelf opens: what takes the clipboard instead of the app in front, if one of
    /// PasteClip's own windows is being typed in.
    var receiver: () -> AnswerWindow? = { nil }
    private weak var chat: AnswerWindow?
    /// Makes a note of the text of clips.
    var onSaveAsNote: ([ClipItem]) -> Void = { _ in }

    /// Not while it fades out: a press of the shortcut then is to open it again.
    var isVisible: Bool { isOpen && panel.isVisible }
    private var isOpen = false

    init(store: ClipStore, settings: AppSettings, access: AIAccess, openSettings: @escaping (SettingsPage?) -> Void) {
        self.store = store
        self.settings = settings
        state = ShelfState(store: store)
        frame = FrameModel(state: state, store: store, settings: settings, access: access)
        shortcutsSheet = ShortcutsSheetController(settings: settings)
        var actions = FrameActions()
        frameHost = FrameHost(rootView: FrameLayer(frame: frame, state: state, store: store, settings: settings, actions: actions, size: size))
        store.holdsStill = { [weak self] in self?.isVisible == true }
        state.isBusy = { [weak frame] in frame.map { $0.showsMade || $0.listShown || !$0.ask.field.isEmpty || $0.state.renamingID != nil } ?? false }
        state.onPaste = { [weak self] item, plain in self?.paste([item], plainText: plain) }
        state.onOpenSettings = { [weak self] in
            self?.hide()
            openSettings(nil)
        }
        state.onOpenChats = { [weak self] items in
            self?.hide()
            self?.onOpenChats(items)
        }
        state.onAskAI = { [weak self] in self?.askAI() }
        state.onUndoDelete = { [weak self] in self?.undoDelete() }
        state.onTell = { [weak self] in self?.tell($0) }
        state.onMenu = { [weak self] in self?.showMenu(forCard: true) }
        frame.openChat = { [weak self] model in
            self?.hide()
            self?.onOpenChat(model)
        }
        let settingsForAI = { [weak self] in
            self?.hide()
            openSettings(.ai)
        }
        frame.ask.actions.openSettings = settingsForAI
        actions.paste = { [weak self] in self?.pasteShown(plainText: $0) }
        actions.copy = { [weak self] in self?.copyShown() }
        actions.edit = { [weak self] in self?.edit() }
        actions.open = { [weak self] in self?.open($0) }
        actions.menu = { [weak self] in self?.showMenu(forCard: false) }
        actions.floatMade = { [weak self] in self?.floatMade() }
        actions.openSettings = settingsForAI
        actions.translateElsewhere = { [weak self] items, language in
            self?.hide()
            self?.onTranslateInto(items, language)
        }
        // Its size is the window's: a view that asked for its own would have the window follow it.
        let hosting = HostingView(rootView: ShelfView(state: state, store: store, settings: settings, frame: frame, tone: tone, size: size))
        hosting.sizingOptions = []
        hosting.isCovered = { [weak self] in self?.isInFrame($0) == true }
        frameHost.rootView = FrameLayer(frame: frame, state: state, store: store, settings: settings, actions: actions, size: size)
        frameHost.sizingOptions = []
        frameHost.isDrawn = { [weak self] in self?.holds($0) == true }
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 700))
        content.wantsLayer = true
        hosting.frame = content.bounds
        hosting.autoresizingMask = [.width, .height]
        frameHost.frame = NSRect(x: 0, y: 0, width: FrameLayer.width, height: content.bounds.height)
        frameHost.autoresizingMask = [.height]
        content.addSubview(hosting)
        content.addSubview(frameHost)
        panel.contentView = content
        fadeWithChanges()
        frame.onMoved = { [weak self] in self?.coverPinches() }
        size.$height.removeDuplicates().dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.fitHalo() }.store(in: &subscriptions)
        state.$shortcutsShown.receive(on: DispatchQueue.main).sink { [weak self] in self?.updateShortcuts($0) }.store(in: &subscriptions)
    }

    /// Whatever swaps what the frame shows fades it there as one: made larger, a side of it, the list, the editor. Each says so
    /// just before it changes. Another clip is there at once.
    private func fadeWithChanges() {
        func changing<P: Publisher<Bool, Never>>(_ one: P) -> AnyPublisher<Void, Never> { one.removeDuplicates().dropFirst().map { _ in }.eraseToAnyPublisher() }
        Publishers.MergeMany([changing(state.$enlarged), changing(state.$editing), changing(state.$composing), changing(state.$renamingID.map { $0 != nil }), changing(frame.$listShown),
                              changing(frame.ask.$field.map(\.isEmpty)), frame.changes.eraseToAnyPublisher()])
            .sink { [weak self] in self?.frameHost.fade() }.store(in: &subscriptions)
    }

    // MARK: - What is done with what the frame shows

    /// Pastes what is on screen: the clip, or what was made of it.
    private func pasteShown(plainText: Bool) {
        frame.follow()
        guard frame.showsMade else { return paste(state.selectedItems, plainText: plainText) }
        switch frame.usable {
        case .words(let words):
            store.copyWithoutSaving(words.plain, html: plainText || settings.alwaysPlainText ? nil : words.html)
            hide()
            sendPaste()
        case .picture(_, let picture):
            if copyUnsaved(picture) {
                hide()
                sendPaste()
            } else { picture.clip(in: store).map { paste([$0], plainText: false) } }
        case nil: NSSound.beep()
        }
    }

    /// While saving is paused a translated picture goes on the clipboard without becoming a clip.
    private func copyUnsaved(_ picture: PictureTranslation) -> Bool {
        guard store.paused, let png = (picture.made?.image).flatMap(MarkupRenderer.pngData) else { return false }
        store.copyWithoutSaving(picture: png)
        return true
    }

    private func copyShown() {
        frame.follow()
        guard frame.showsMade else { return copy(state.selectedItems) }
        switch frame.usable {
        case .words(let words):
            // Kept as a clip, as a copied answer is in the AI window.
            if case .answer(let model) = frame.made { model.copy(words) } else { store.copyMade(words.plain, source: "Translation") }
            hide()
        case .picture(_, let picture): if copyUnsaved(picture) { hide() } else { picture.clip(in: store).map { copy([$0]) } }
        case nil: NSSound.beep()
        }
    }

    private func edit() {
        frame.follow()
        guard let item = frame.item else { return NSSound.beep() }
        if item.isImage { return editImage(item) }
        guard item.isTextual else { return NSSound.beep() }
        // It's the clip that is changed, not an answer about it.
        if frame.showsMade { frame.show(.original) }
        frame.edit()
    }

    private func open(_ item: ClipItem) {
        if item.kind == .link, let url = URL(string: item.text ?? "") { NSWorkspace.shared.open(url) } else if let paths = item.filePaths {
            NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
        }
        hide()
    }

    private func floatMade() {
        if store.paused, case .picture(_, let picture) = frame.usable, let image = picture.made?.image {
            hide()
            return onFloatUnsaved(image)
        }
        guard case .picture(_, let picture) = frame.usable, let clip = picture.clip(in: store) else { return NSSound.beep() }
        floatImages([clip])
    }

    /// Says what was done, for a moment.
    private func tell(_ words: String, undoes: Bool = false) {
        state.news.value = .init(words: words, undoes: undoes)
        newsCount += 1
        let count = newsCount
        DispatchQueue.main.asyncAfter(deadline: .now() + (undoes ? 6 : 1.8)) { [weak self] in
            if let self, self.newsCount == count { self.state.news.value = nil }
        }
    }
    private var newsCount = 0

    /// Deletes clips, and offers Undo for a few seconds (⌘Z goes on working for some minutes).
    private func delete(_ items: [ClipItem]) {
        guard !items.isEmpty else { return }
        store.deleteForNow(items)
        // The one that takes its place is chosen, also after the last ones went.
        state.selectionModel.select(min(state.selection, max(state.visible.count - 1, 0)), scroll: false)
        tell(items.count == 1 ? "Clip deleted" : "\(items.count) clips deleted", undoes: true)
    }

    private func undoDelete() {
        state.news.value = nil
        guard let first = store.undoDelete().first else { return }
        // Deleted under another tab or search: the history shows it.
        if !state.visible.contains(where: { $0.id == first.id }) { state.clearQuery() }
        if let index = state.visible.firstIndex(where: { $0.id == first.id }) { state.selectionModel.select(index, scroll: true) }
    }

    private func pin(_ items: [ClipItem], to board: Pinboard) {
        let on = items.allSatisfy { $0.pinboardID == board.id }
        items.forEach { store.setPinboard($0, on ? nil : board) }
        tell(on ? "Unpinned from \(board.name)" : "Pinned to \(board.name)")
    }

    // MARK: - The menu

    /// All that is done with the clips now and then: the … button and a right click on a card open the same. From a card,
    /// away from the frame's buttons, it begins with what those do.
    private func showMenu(forCard: Bool) {
        frame.follow()
        let items = state.selectedItems
        guard let first = items.first, let view = panel.contentView else { return }
        let one = items.count == 1 ? first : nil, menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String?, _ key: String = "", _ held: NSEvent.ModifierFlags = .command, on: Bool = false, _ action: @escaping () -> Void) {
            let item = ActionItem(title, key: key, held: held, action: action)
            if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            item.state = on ? .on : .off
            menu.addItem(item)
        }
        if forCard {
            add(one == nil ? "Paste \(items.count)" : "Paste", "doc.on.clipboard", "\r", []) { [weak self] in self?.paste(items, plainText: false) }
            add("Copy", "doc.on.doc", "c") { [weak self] in self?.copy(items) }
            if one?.isTextual == true || one?.isImage == true { add("Edit", "pencil", "e") { [weak self] in self?.edit() } }
            if frame.asks { add("Ask AI…", AIColors.symbol, "a", []) { [weak self] in self?.frame.openList() } }
            if frame.translates { add("Translate", "translate") { [weak self] in self?.frame.translate() } }
            menu.addItem(.separator())
        }
        add("Paste as Plain Text", "textformat", "\r", Self.flag(settings.plainTextModifier)) { [weak self] in self?.paste(items, plainText: true) }
        if one != nil { add("Rename", "character.cursor.ibeam", "r") { [weak self] in self.map { $0.state.startRenaming($0.state.selection) } } }
        if let one, one.secret != nil { add("Not a Secret", "lock.open") { [weak self] in self?.store.isNoSecret(one) } }
        if let one, one.isImage, let text = one.ocrText, !text.isEmpty {
            add("Copy Text in Image", "text.viewfinder") { [weak self] in
                guard let self else { return }
                self.store.copyMade(text, source: "Screen Text")
                self.hide()
            }
        }
        if let one, one.kind == .link { add("Open in Browser", "safari") { [weak self] in self?.open(one) } }
        if let one, one.kind == .file { add("Show in Finder", "folder") { [weak self] in self?.open(one) } }
        if settings.floatEnabled, items.contains(where: \.isImage) { add("Float on Screen", "pip") { [weak self] in self?.floatImages(items) } }
        if settings.notesEnabled, items.contains(where: \.isTextual) { add("Save as Note", "note.text") { [weak self] in
            self?.onSaveAsNote(items)
            self?.tell("Saved as a note")
        } }
        if settings.stackEnabled {
            let stacked = items.allSatisfy { store.stack.contains($0.id) }
            add(stacked ? "Take off the Paste Stack" : "Add to Paste Stack", "square.stack.3d.up") { [weak self] in items.forEach { stacked ? self?.store.removeFromStack($0) : self?.store.addToStack($0) } }
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Pin to"))
        for board in store.pinboards {
            add(board.name, nil, on: items.allSatisfy { $0.pinboardID == board.id }) { [weak self] in self?.pin(items, to: board) }
            menu.items.last?.image = Self.dot(NSColor(board.color))
        }
        add("New Pinboard…", "plus") { [weak self] in self?.state.newBoardFor = items }
        menu.addItem(.separator())
        add("Delete", "trash", "\u{8}") { [weak self] in self?.delete(items) }
        menu.items.last?.attributedTitle = NSAttributedString(string: "Delete", attributes: [.foregroundColor: NSColor.danger])
        lastMenu = menu
        guard !Self.isTried else { return }
        state.heldKeys.update(false)
        menu.popUp(positioning: nil, at: view.convert(panel.mouseLocationOutsideOfEventStream, from: nil), in: view)
    }

    /// The one opened last, for `Walkthrough`.
    private(set) weak var lastMenuShown: NSMenu?
    private var lastMenu: NSMenu? { didSet { lastMenuShown = lastMenu } }

    private static func dot(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { _ in
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 2.5, y: 2.5, width: 9, height: 9)).fill()
            return true
        }
    }

    /// A menu's item that does something by itself.
    private final class ActionItem: NSMenuItem {
        private let perform: () -> Void
        init(_ title: String, key: String, held: NSEvent.ModifierFlags, action: @escaping () -> Void) {
            perform = action
            super.init(title: title, action: #selector(run), keyEquivalent: key)
            keyEquivalentModifierMask = held
            target = self
        }
        required init(coder: NSCoder) { fatalError() }
        // Once the menu has gone: what it opens would otherwise lose the keys to it.
        @objc private func run() { DispatchQueue.main.async(execute: perform) }
    }

    /// A right click on a card: for all the chosen clips when the card is one of them, else for that card, which becomes the chosen one.
    private func openMenu(at place: NSPoint) -> Bool {
        guard !isTyping, let id = state.cardAt(place), let index = state.visible.firstIndex(where: { $0.id == id }) else { return false }
        if !state.selectionModel.picked.contains(id) { state.click(index) }
        showMenu(forCard: true)
        return true
    }

    /// Something is being written in the frame.
    private var isTyping: Bool { state.renamingID != nil || state.editing || state.composing }

    private func updateShortcuts(_ shown: Bool) {
        guard shown, isVisible else { return shortcutsSheet.hide() }
        shortcutsSheet.show(over: panel, at: shelfFrame, atTop: settings.shelfEdge == .top,
                            sharingType: settings.hideDuringScreenSharing ? .none : .readOnly)
    }

    func toggle() {
        guard isVisible else { return show() }
        hide()
        chat?.regainKeys()
    }

    func showLarger() { state.enlarge(true) }
    func openList() { frame.openList() }

    /// The AI shortcut, as the Ask AI button: goes on with the answer the frame shows, else a chat about the cards chosen, if any.
    func askAI() {
        frame.follow()
        if frame.goOnInChat() { return }
        state.onOpenChats(state.chosenItems)
    }

    /// The shelf itself: its window is taller, for the frame to grow in.
    private var shelfFrame: NSRect {
        let frame = panel.frame, height = size.height
        return NSRect(x: frame.minX, y: settings.shelfEdge == .top ? frame.maxY - height : frame.minY, width: frame.width, height: height)
    }

    /// Whether something of the shelf is drawn at a point of its window; the rest is see-through.
    private func isDrawn(_ point: NSPoint) -> Bool {
        let onScreen = NSPoint(x: panel.frame.minX + point.x, y: panel.frame.minY + point.y)
        return shelfFrame.contains(onScreen) || isInFrame(point)
    }

    private func isInFrame(_ point: NSPoint) -> Bool { holds(NSPoint(x: point.x, y: panel.frame.height - point.y)) }

    /// Whether the frame, or its list, is at a point of the window from its top left.
    private func holds(_ fromTop: CGPoint) -> Bool { frame.place.contains(fromTop) || frame.listShown && frame.listPlace.contains(fromTop) }

    /// The glow and the shadow are around the shelf itself, not its window.
    private func fitHalo() {
        let top = settings.shelfEdge == .top, over = panel.frame.height - size.height
        halo.insets = NSEdgeInsets(top: top ? 0 : over, left: 0, bottom: top ? over : 0, right: 0)
    }

    func show() {
        hides += 1
        let opens = !isVisible, isGone = !panel.isVisible
        if opens { chat = receiver() }
        state.reset()
        frame.follow()
        frame.access.refresh()
        // No screen at all (a closed lid with no display attached): nothing to show on.
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
                ?? NSScreen.main ?? NSScreen.screens.first else { return }
        // The whole screen, so the shelf sits at the bottom edge over the Dock (the panel's level is
        // above the Dock's); at the top it stays below the menu bar.
        let frame = screen.frame
        let top = settings.shelfEdge == .top
        // Over the frame there's room for it to grow, up to the menu bar.
        let from = top ? ShelfView.edge + ShelfView.barHeight + ShelfView.gap : ShelfView.edge
        let all = screen.visibleFrame.maxY - (top ? screen.visibleFrame.minY : frame.minY) - margin
        let tallest = min(ClipFrameView.tallest, all - from - 10)
        if size.frameRoom != tallest { size.frameRoom = tallest }
        size.most = max(ShelfSize.least, min(640, (all * 0.72).rounded()))
        size.set(settings.shelfHeight)
        // Tall enough for whatever either may become, so that neither has the window follow it.
        let height = min(max(size.most, from + tallest) + ShelfView.shadowRoom, all)
        let target = NSRect(x: frame.minX + margin, y: top ? screen.visibleFrame.maxY - height - margin : frame.minY + margin,
                            width: frame.width - margin * 2, height: height)
        // Only the window's opacity animates. Animating its frame would re-layout the
        // whole SwiftUI view on every frame, which is what made opening feel slow.
        if panel.frame != target { panel.setFrame(target, display: false) }
        fitHalo()
        if isGone { panel.alphaValue = 0 }
        isOpen = true
        panel.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
        CardDragMonitor.shared.hint.sharingType = panel.sharingType
        panel.isTried = Self.isTried
        if Self.isTried { panel.level = .init(Int(CGWindowLevelForKey(.desktopWindow)) - 1); panel.orderFront(nil) } else { panel.makeKeyAndOrderFront(nil) }
        // The search field waits for a click (or ⌘F): typing doesn't search until then.
        panel.makeFirstResponder(nil)
        halo.syncVisibility()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
        // Opened again while it fades out, it comes back from there.
        if isGone { rise(fromTop: top) }
        if opens { state.opened.send(true) }
        installMonitors()
    }

    /// The shelf rises into place from its edge with a little spring. Only its layer moves, so
    /// nothing is laid out again on the way.
    private func rise(fromTop: Bool) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let layer = panel.contentView?.layer else { return }
        let spring = CASpringAnimation(keyPath: "transform.translation.y")
        spring.fromValue = fromTop ? 28 : -28
        spring.toValue = 0
        spring.mass = 1
        spring.stiffness = 320
        spring.damping = 22
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "rise")
        // Its glow and shadow are a window of their own.
        halo.move(with: spring, forKey: "rise")
    }

    func hide() {
        guard isVisible else { return }
        isOpen = false
        removeMonitors()
        // However the shelf closes (a click in another app, its shortcut, pasting), an edit in
        // progress is saved, as a click outside the frame saves it.
        state.commitEdit?()
        state.renamingID = nil
        frame.closeList()
        state.shortcutsShown = false
        hides += 1
        let hide = hides
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.1
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            // Opened again while fading out: it stays.
            guard let self, self.hides == hide else { return }
            self.panel.orderOut(nil)
            self.halo.syncVisibility()
            // Out of sight: it opens small, on the newest clip.
            self.state.enlarge(false)
        })
    }

    /// Counts hides, so a fade-out that ends after the shelf was opened again leaves it up.
    private var hides = 0

    /// The shelf, or a window of its own (a pinboard's popover).
    private func isShelf(_ window: NSWindow) -> Bool {
        if window.className.contains("Popover") { return true }
        var current: NSWindow? = window
        while let w = current {
            if w === panel { return true }
            current = w.parent
        }
        return false
    }

    private func editImage(_ item: ClipItem) {
        guard item.isImage else { return NSSound.beep() }
        hide()
        onEditImage(item)
    }

    /// Floats the selected images; beeps if none of the selected clips is an image.
    private func floatImages(_ items: [ClipItem]) {
        let images = items.filter(\.isImage)
        guard !images.isEmpty else { return NSSound.beep() }
        hide()
        onFloatImages(images)
    }

    /// For the float shortcut while the shelf is open.
    func floatSelection() { floatImages(state.selectedItems) }

    private func copy(_ items: [ClipItem]) {
        guard !items.isEmpty else { return }
        store.copyToPasteboard(items)
        hide()
    }

    private func paste(_ items: [ClipItem], plainText: Bool) {
        guard !items.isEmpty else { return }
        let plain = plainText || settings.alwaysPlainText
        store.copyToPasteboard(items, plainText: plain)
        hide()
        let front = NSWorkspace.shared.frontmostApplication
        let steps = ClipStore.pasteSteps(items, plainText: plain)
        if steps.count > 1, settings.pasteMode == .frontApp, chat == nil, Paster.isTrusted, let front, !Self.takesMixes.contains(front.bundleIdentifier ?? "") {
            return paste(steps[...], plainText: plain, into: front, after: 0.2)
        }
        sendPaste()
    }

    /// Apps known to take texts and pictures mixed from one ⌘V. Most take only the one or the other.
    private static let takesMixes: Set<String> = ["com.apple.finder", "com.apple.mail", "com.tinyspeck.slackmacgap"]

    /// One step after another, each with its own ⌘V, for as long as nothing else comes in between.
    private func paste(_ steps: ArraySlice<[ClipItem]>, plainText: Bool, into app: NSRunningApplication, after delay: TimeInterval) {
        guard let step = steps.first else { return onPasted() }
        store.putOnPasteboard(step, plainText: plainText)
        let change = NSPasteboard.general.changeCount
        // Not whether the shelf is on screen: on a busy Mac it may still be fading out.
        let shown = hides
        let undisturbed = { [weak self] in
            self?.hides == shown && NSPasteboard.general.changeCount == change
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
        }
        Paster.pasteIntoFrontApp(after: delay, if: undisturbed, sent: { [weak self] in
            // Apps read the clipboard a little after the ⌘V: the next one put there too soon would come twice.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard undisturbed() else { return }
                self?.paste(steps.dropFirst(), plainText: plainText, into: app, after: 0.05)
            }
        })
    }

    /// ⌘V to the app in front, for what was just put on the clipboard.
    private func sendPaste() {
        guard settings.pasteMode == .frontApp else { return }
        if let chat { return chat.takeClipboard() }
        // Without Accessibility permission macOS drops the ⌘V. The clip is on the clipboard either way:
        // a card says so and offers the permission, and after a no only the few words.
        if PermissionCard.shared.paste(after: 0.2) { onPasted() }
    }

    // MARK: - Keyboard

    /// A click anywhere but the focused text field takes the focus off it, so Space and the arrow
    /// keys work on the cards again instead of typing into it.
    private func dropFocus(for event: NSEvent) {
        guard let editor = panel.firstResponder as? NSTextView, editor.isEditable, let content = panel.contentView else { return }
        // The list belongs to the field it's over: gone with the press, there'd be nothing under its release.
        let place = event.locationInWindow, fromTop = NSPoint(x: place.x, y: panel.frame.height - place.y)
        if frame.listShown, frame.listPlace.contains(fromTop) { return }
        // The frame's own buttons (Save, Larger) don't end the writing by themselves.
        if state.editing || state.composing, isInFrame(place) { return }
        let owner = (editor.delegate as? NSView) ?? editor
        // `hitTest` takes the point in the superview's coordinates.
        if let hit = content.hitTest(content.superview?.convert(place, from: nil) ?? place), hit.isDescendant(of: owner) || hit.isDescendant(of: editor) { return }
        panel.makeFirstResponder(nil)
    }

    /// The clips a drag that starts on the card under the pointer takes: the picked ones if that
    /// card is one of several, else just that card. Nothing while a card's name is being typed.
    private func dragClips() -> [ClipItem]? {
        guard !isTyping, !isInFrame(panel.mouseLocationOutsideOfEventStream), !isOnEdge(panel.mouseLocationOutsideOfEventStream), let id = state.pressedCard() ?? state.cardAt(panel.mouseLocationOutsideOfEventStream),
              let clip = state.visible.first(where: { $0.id == id }) else { return nil }
        let picked = state.selectionModel.picked
        return picked.count > 1 && picked.contains(id) ? state.selectedItems : [clip]
    }

    /// On the shelf's free edge, which is dragged itself; at the top of the screen the cards run on under it.
    private func isOnEdge(_ point: NSPoint) -> Bool {
        settings.shelfEdge == .top ? point.y < panel.frame.height - size.height + ResizeEdge.height : point.y > size.height - ResizeEdge.height
    }

    private func installDragSource() {
        let drag = CardDragMonitor.shared
        drag.store = store
        drag.shelfWindow = { [weak self] in self?.panel }
        drag.shelfFrame = { [weak self] in self?.shelfFrame ?? .zero }
        drag.provider = { [weak self] in self?.dragClips() }
        drag.didBegin = { [weak self] clips in
            guard let self, clips.count == 1, let i = self.state.visible.firstIndex(where: { $0.id == clips[0].id }) else { return }
            self.state.reorder.start(clips[0].id, at: i)
        }
        drag.didEnd = { [weak self] in self?.state.reorder.end() }
        // Well away from the shelf, it fades out so nothing of it is left under the drag.
        drag.didLeaveShelf = { [weak self] in self?.hide() }
        drag.install()
    }

    /// Two fingers over the shelf, while another app is in front.
    private var zoomMonitor: Any?
    private lazy var pinches = {
        let watch = PinchWatch { [weak self] event in
            let place = Self.pointer()
            // Something of PasteClip's own lies over the shelf there.
            if let self, !self.pinched(event, at: place) { self.onPinchElsewhere(event, place) }
        }
        if Self.triedPointer != nil { watch.pointer = { Self.triedPointer?() ?? .zero } }
        return watch
    }()
    func preparePinches() { pinches.prepare() }
    /// A pinch over a floating image that lies over the shelf.
    var onPinchElsewhere: (NSEvent, NSPoint) -> Void = { _, _ in }
    /// Told where the shelf and its frame are, each time either moves.
    private func coverPinches() {
        guard isVisible, let first = NSScreen.screens.first else { return pinches.cover([]) }
        let window = panel.frame, frame = self.frame.place.offsetBy(dx: window.minX, dy: 0)
        let ofFrame = NSRect(x: frame.minX, y: window.maxY - frame.maxY, width: frame.width, height: frame.height)
        pinches.cover([shelfFrame, ofFrame].map { CGRect(x: $0.minX, y: first.frame.maxY - $0.maxY, width: $0.width, height: $0.height) })
    }
    static var triedPointer: (() -> CGPoint)?
    /// Where the pointer is on the screen; `Walkthrough` has one of its own.
    static var pointer: () -> NSPoint = { NSEvent.mouseLocation }

    /// `place` is on the screen. True when it was over the shelf: then it's nothing to the app behind, whether there's a picture or not.
    func pinched(_ event: NSEvent, at place: NSPoint) -> Bool {
        let isHere = isUnder(place)
        zoomLog.debug("gesture \(event.type.rawValue) by \(event.type == .magnify ? event.magnification : 0) phase \(event.phase.rawValue) over shelf \(isHere)")
        guard isHere else { return false }
        let spot = panel.convertPoint(fromScreen: place)
        zoomable(at: spot)?.pinch(event, at: spot)
        return true
    }

    private func isUnder(_ place: NSPoint) -> Bool {
        guard isVisible, isDrawn(panel.convertPoint(fromScreen: place)) else { return false }
        // A floating image or a note over it has its own pinches.
        let number = NSWindow.windowNumber(at: place, belowWindowWithWindowNumber: 0)
        return number == panel.windowNumber || NSApp.window(withWindowNumber: number) == nil
    }

    /// Whether an event sent to the shelf zooms the picture: a pinch, or ⌘ and a wheel. Taken here, before the views, so that it's the same over
    /// all of the frame, whatever SwiftUI lays over the picture.
    func zooms(_ event: NSEvent) -> Bool {
        guard event.type == .scrollWheel else {
            // They come here only with PasteClip in front, and don't say for which window. What the watch has seen is done already.
            return pinches.isOn ? isUnder(Self.pointer()) : pinched(event, at: Self.pointer())
        }
        guard event.window === panel else { return false }
        let spot = event.locationInWindow
        // Apps that smooth a mouse's wheel send events of their own, now and then without the key that is held.
        let isHeld = event.modifierFlags.contains(.command) || !Self.isTried && NSEvent.modifierFlags.contains(.command)
        guard isHeld else {
            // ⌘ let go of, what is left of the turn doesn't move the picture away.
            if wheelZooms, !event.momentumPhase.isEmpty { return true }
            wheelZooms = false
            return false
        }
        let picture = zoomable(at: spot)
        zoomLog.debug("⌘ wheel by \(event.scrollingDeltaY) precise \(event.hasPreciseScrollingDeltas) phase \(event.phase.rawValue) momentum \(event.momentumPhase.rawValue) picture \(picture != nil)")
        guard let picture else { return false }
        wheelZooms = true
        picture.wheel(by: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas, at: spot)
        return true
    }
    private var wheelZooms = false

    /// The picture under a point of the window, or the frame's when it's elsewhere on that.
    private func zoomable(at spot: NSPoint) -> FramePicture.PictureScroll? {
        if let picture = picture(at: spot) { return picture }
        guard isInFrame(spot), !frame.listShown, !isTyping, let picture = frame.zoom.picture, picture.window === panel, !picture.isHiddenOrHasHiddenAncestor else { return nil }
        return picture
    }

    /// The picture at a point of the window, unless something lies over it.
    func picture(at spot: NSPoint) -> FramePicture.PictureScroll? {
        var view = panel.contentView?.hitTest(spot)
        while let one = view, !(one is FramePicture.PictureScroll) { view = one.superview }
        return view as? FramePicture.PictureScroll
    }

    /// ⌘+, ⌘− and ⌘0. In the small frame, closer makes that large first.
    private func zoom(_ key: String) {
        guard let path = frame.picturePath, FileThumbnails.pixelSize(of: path) != nil else { return }
        guard state.enlarged else { return key == "+" ? state.enlarge(true) : () }
        switch key {
        case "0": frame.zoom.picture?.toFit()
        default: frame.zoom.picture?.step(closer: key == "+")
        }
    }

    private func installMonitors() {
        removeMonitors()
        guard !Self.isTried else { return }
        installDragSource()
        pinches.start()
        coverPinches()
        zoomMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .smartMagnify]) { [weak self] event in
            self?.zooms(event) == true ? nil : event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isKeyWindow else { return event }
            return self.handle(event) ? nil : event
        }
        // Close when the user clicks anywhere outside the shelf.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hide()
        }
        // The global monitor only sees other apps' windows: a click on another of PasteClip's
        // (a floating image, the translation panel, the image editor) closes the shelf too.
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            return self.pressed(event) ? nil : event
        }
        // The cards show their quick-paste numbers while its modifier is held.
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let self else { return event }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let wanted: NSEvent.ModifierFlags
            switch self.settings.quickPasteModifier {
            case .command: wanted = .command
            case .option: wanted = .option
            case .control: wanted = .control
            case .shift: wanted = .shift
            }
            self.state.heldKeys.update(flags == wanted)
            return event
        }
    }

    /// A press on the shelf, before it goes on to what's there; true when it has been dealt with.
    func pressed(_ event: NSEvent) -> Bool {
        if state.shortcutsShown { state.shortcutsShown = false }
        guard let window = event.window else { return false }
        guard isShelf(window), window !== panel || isDrawn(event.locationInWindow) else {
            hide()
            return false
        }
        guard window === panel else { return false }
        dropFocus(for: event)
        let inFrame = isInFrame(event.locationInWindow)
        // A click beside the frame ends what is written there, and keeps it.
        if !inFrame, state.editing || state.composing { state.commitEdit?() }
        if !inFrame, state.renamingID != nil { state.renamingID = nil }
        let secondary = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
        if secondary, !inFrame, openMenu(at: event.locationInWindow) { return true }
        return false
    }

    private func removeMonitors() {
        pinches.stop()
        if let zoomMonitor { NSEvent.removeMonitor(zoomMonitor) }
        zoomMonitor = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        keyMonitor = nil
        clickMonitor = nil
        localClickMonitor = nil
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        flagsMonitor = nil
        CardDragMonitor.shared.provider = nil
        state.heldKeys.update(false)
    }

    /// Returns true when the key was handled and shouldn't reach the focused text field.
    func handle(_ event: NSEvent) -> Bool {
        // The shortcuts sheet closes on the next key (? included, which opened it).
        if state.shortcutsShown, event.type == .keyDown, !event.modifierFlags.contains(.command) || event.keyCode == 53 {
            state.shortcutsShown = false
            return true
        }
        // Naming a pinboard in its popover: every key is for its field and buttons.
        if state.pinboardFormOpen { return EditCommands.perform(event) }
        // Letters being put together (Vietnamese, Japanese…) keep every key.
        let editor = (panel.firstResponder as? NSTextView).flatMap { $0.isEditable ? $0 : nil }
        if editor?.hasMarkedText() == true { return false }
        if isTyping {
            if EditCommands.perform(event) { return true }
            // Return and Esc in a name are its field's own.
            if state.renamingID != nil { return false }
            // Esc saves, ⌥Esc leaves all as it was, as in every editor.
            if event.keyCode == 53 {
                if flags(event).contains(.option) { frame.leaveEditing() } else { frame.save() }
                return true
            }
            if flags(event) == .command, event.charactersIgnoringModifiers?.lowercased() == "s" { frame.save(); return true }
            return false
        }
        frame.follow()
        if frame.secretQuestion != nil {
            // The Return that asked, still held, doesn't answer.
            if event.isARepeat { return true }
            if [36, 76].contains(event.keyCode) { frame.answerSecretQuestion(sendsAll: false); return true }
            if event.keyCode == 53 { frame.answerSecretQuestion(sendsAll: nil); return true }
        }
        if state.typesQuestion, editor != nil { return handleQuestionKey(event) }
        return handleShelfKey(event, typing: editor != nil)
    }

    /// In the field for AI. With nothing typed yet, a number is one of the list, and the arrows walk it.
    private func handleQuestionKey(_ event: NSEvent) -> Bool {
        let ask = frame.ask, flags = flags(event), chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let isEmpty = ask.field.isEmpty
        // A held Return would go on to paste what the first one asked for.
        if event.isARepeat, [36, 76, 53].contains(event.keyCode) { return true }
        if isEmpty, flags.isEmpty, !event.isARepeat, let button = ask.numbered(chars) {
            button.perform()
            return true
        }
        switch event.keyCode {
        // What was typed stays in the field.
        case 53: frame.closeList(); return true
        case 36, 76: frame.submit(); return true
        case 125 where isEmpty: ask.moveHighlight(x: 0, y: 1); return true
        case 126 where isEmpty: ask.moveHighlight(x: 0, y: -1); return true
        case 123 where isEmpty && ask.focus.highlighted != nil: ask.moveHighlight(x: -1, y: 0); return true
        case 124 where isEmpty && ask.focus.highlighted != nil: ask.moveHighlight(x: 1, y: 0); return true
        case 48: frame.closeList(); return true
        default: break
        }
        guard flags.contains(.command) else { return false }
        if EditCommands.perform(event) { return true }
        // ⌘F, ⌘E and the like are the shelf's.
        frame.closeList()
        return handleShelfKey(event, typing: false)
    }

    private func flags(_ event: NSEvent) -> NSEvent.ModifierFlags {
        event.modifierFlags.intersection([.command, .option, .control, .shift])
    }

    private func isHeld(_ key: ModifierKey, in event: NSEvent) -> Bool {
        flags(event).contains(Self.flag(key))
    }

    private static func flag(_ key: ModifierKey) -> NSEvent.ModifierFlags {
        switch key {
        case .command: return .command
        case .option: return .option
        case .control: return .control
        case .shift: return .shift
        }
    }

    private func matches(_ combo: KeyCombo?, _ event: NSEvent) -> Bool {
        guard let combo, Int(event.keyCode) == combo.keyCode else { return false }
        var mods = 0
        let f = flags(event)
        if f.contains(.command) { mods |= KeyCombo.command }
        if f.contains(.shift) { mods |= KeyCombo.shift }
        if f.contains(.option) { mods |= KeyCombo.option }
        if f.contains(.control) { mods |= KeyCombo.control }
        return mods == combo.modifiers
    }

    /// Key codes of 1…9 on the number row.
    private static let digitKeys: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    /// For the translate shortcut while the shelf is open: the chosen clips are translated in the frame.
    func translateSelection() {
        guard !isTyping else { return NSSound.beep() }
        frame.follow()
        frame.translate()
    }

    /// Esc: one step back, and the shelf closes when there's none.
    private func goBack() {
        if frame.stop() { return }
        if state.enlarged { return state.enlarge(false) }
        if frame.showsMade { return frame.show(.original) }
        if !state.selectionModel.picked.isEmpty { return state.selectionModel.clearPicks() }
        if !state.search.text.isEmpty { return state.type("") }
        hide()
        chat?.regainKeys()
    }

    private func handleShelfKey(_ event: NSEvent, typing: Bool) -> Bool {
        let cmd = event.modifierFlags.contains(.command)
        let shift = event.modifierFlags.contains(.shift)
        let plain = isHeld(settings.plainTextModifier, in: event)
        // Return, an arrow or a shortcut acts on what is found for all that is typed, not for the letters before.
        if !flags(event).isSubset(of: .shift) || [36, 76, 48, 53, 123, 124, 125, 126].contains(Int(event.keyCode)) { state.applySearch() }

        if matches(settings.nextPinboardKey, event) { state.cycleBoard(1); return true }
        if matches(settings.previousPinboardKey, event) { state.cycleBoard(-1); return true }
        if matches(settings.activeFloatKey, event) { floatImages(state.selectedItems); return true }

        // Quick paste: modifier + 1…9 (plus the plain-text modifier, if held).
        if let n = Self.digitKeys.firstIndex(of: event.keyCode), isHeld(settings.quickPasteModifier, in: event) {
            let items = state.visible
            if items.indices.contains(n) { paste([items[n]], plainText: plain && settings.plainTextModifier != settings.quickPasteModifier) }
            return true
        }

        // ⌥← / ⌥→: the previous or next file of a clip with several files.
        if flags(event) == .option, event.keyCode == 123 || event.keyCode == 124, frame.files.count > 1 {
            frame.showFile(frame.file + (event.keyCode == 123 ? -1 : 1))
            return true
        }
        switch event.keyCode {
        case 53:
            if !event.isARepeat { goBack() }
            return true
        case 123 where shift && !cmd: state.extend(-1); return true    // ⇧←
        case 124 where shift && !cmd: state.extend(1); return true     // ⇧→
        case 123: state.move(-1); return true                         // ←
        case 124: state.move(1); return true                          // →
        case 125, 126: state.moveRow(down: event.keyCode == 125, extending: shift && !cmd); return true
        case 48: state.cycleBoard(shift ? -1 : 1); return true        // Tab / ⇧Tab
        case 44 where shift && !cmd && !typing:                        // ? with the search unfocused
            state.shortcutsShown.toggle()
            return true
        case 49 where state.search.text.isEmpty || !typing:            // Space, unless typing a search
            if !event.isARepeat { state.enlarge(!state.enlarged) }
            return true
        case 36, 76:                                                   // Return / Enter
            if !event.isARepeat { pasteShown(plainText: plain) }
            return true
        // ⌘⌫ deletes the clips; in a search being typed it clears that, as in any text field.
        case 51 where cmd && (state.search.text.isEmpty || !typing):
            // Held down (clearing the search, say), it stops there rather than deleting clip after clip.
            guard !event.isARepeat else { return true }
            delete(state.selectedItems)
            return true
        default: break
        }

        guard cmd, let chars = event.charactersIgnoringModifiers?.lowercased() else {
            // Typing goes to the search field once it's been clicked (or ⌘F); before that it's
            // let go quietly, without a beep.
            if flags(event).isEmpty, !typing, event.charactersIgnoringModifiers?.lowercased() == "a", settings.aiEnabled {
                frame.openList()
                return true
            }
            return flags(event).isDisjoint(with: [.control, .option, .command]) && !typing
        }
        // Editing keys belong to the search field, which takes the shelf's typing.
        if chars == "z", !shift, store.canUndoDelete, state.search.text.isEmpty || !typing {
            undoDelete()
            return true
        }
        // Words picked in the frame, or in the search, are copied as such; otherwise what is shown.
        let picked = (panel.firstResponder as? NSTextView)?.selectedRange().length ?? 0
        if ["v", "x", "z"].contains(chars) || (chars == "c" && picked > 0) || (chars == "a" && !state.search.text.isEmpty) {
            return EditCommands.perform(event)
        }
        switch chars {
        case "n":
            frame.compose()
            return true
        case "q":
            NSApp.terminate(nil)
            return true
        case "+", "=": zoom("+"); return true
        case "-", "0": zoom(chars); return true
        case "y":
            state.enlarge(!state.enlarged)
            return true
        case "e":
            edit()
            return true
        case "c":
            copyShown()
            return true
        case "a":
            state.selectionModel.selectAll(state.visible)
            return true
        case "f":
            // The large frame lies over the field.
            state.enlarge(false)
            state.focusToken = UUID()
            return true
        case "j" where frame.secret != nil:
            frame.toggleSecret()
            return true
        case "k" where frame.secret != nil:
            frame.keepSecret()
            return true
        case "i":
            state.toggleImagesOnly()
            return true
        case "r":
            state.startRenaming(state.selection)
            return true
        case ",":
            state.onOpenSettings()
            return true
        default:
            return false
        }
    }
}
