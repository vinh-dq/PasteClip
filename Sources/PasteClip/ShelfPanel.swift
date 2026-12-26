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

    override var canBecomeKey: Bool { true }
}

final class ShelfController {
    private let panel = ShelfPanel()
    private let state: ShelfState
    private let store: ClipStore
    private let settings: AppSettings
    private var keyMonitor: Any?
    private var clickMonitor: Any?
    private var localClickMonitor: Any?
    private var scrollMonitor: Any?
    private var flagsMonitor: Any?
    private let height: CGFloat = 340
    /// Gap between the floating shelf and the screen edges.
    private let margin: CGFloat = 10
    private let popup: PreviewPopupController
    private let cardPanel: CardPanelController
    private let shortcutsSheet: ShortcutsSheetController
    private let toast = Toast()
    private let tone = GlowTone()
    private lazy var halo = GlowHalo(around: panel, kind: .panel, cornerRadius: 26, tone: tone)
    private var subscriptions = Set<AnyCancellable>()

    var onPasted: () -> Void = {}
    var onTranslate: (ClipItem, String?) -> Void = { _, _ in }
    /// Translates clips: their text, or the text in images.
    var onTranslateItems: ([ClipItem]) -> Void = { _ in }
    var onEditImage: (ClipItem) -> Void = { _ in }
    var onFloatImages: ([ClipItem]) -> Void = { _ in }
    /// Floats images with their text translated in place.
    var onTranslateImages: ([ClipItem]) -> Void = { _ in }
    /// Floats a picture with its text translated into the given language.
    var onTranslateImage: (ClipItem, String) -> Void = { _, _ in }
    /// Translates clips in the translation panel, into the given language, with AI or the usual service.
    var onTranslateInto: ([ClipItem], String, Bool) -> Void = { _, _, _ in }
    /// Opens an answer window for what was picked in the card panel.
    var onAnswer: (AnswerRequest) -> Void = { _ in }
    /// Opens the AI window.
    var onOpenChats: ([ClipItem]) -> Void = { _ in }
    /// Asked as the shelf opens: what takes the clipboard instead of the app in front, if one of
    /// PasteClip's own windows is being typed in.
    var receiver: () -> AnswerWindow? = { nil }
    private weak var chat: AnswerWindow?
    /// Makes a note of the text of clips.
    var onSaveAsNote: ([ClipItem]) -> Void = { _ in }

    var isVisible: Bool { panel.isVisible }

    init(store: ClipStore, settings: AppSettings, access: AIAccess, openSettings: @escaping (SettingsPage?) -> Void) {
        self.store = store
        self.settings = settings
        state = ShelfState(store: store)
        popup = PreviewPopupController(state: state, store: store, settings: settings)
        shortcutsSheet = ShortcutsSheetController(settings: settings)
        cardPanel = CardPanelController(access: access)
        state.onPaste = { [weak self] item, plain in self?.paste([item], plainText: plain) }
        state.onCopy = { [weak self] item in self?.copy([item]) }
        state.onPasteMany = { [weak self] items, plain in self?.paste(items, plainText: plain) }
        state.onTranslate = { [weak self] item, target in
            guard let self else { return }
            self.hide()
            self.onTranslate(item, target)
        }
        state.onEditImage = { [weak self] item in self?.editImage(item) }
        state.onFloatImages = { [weak self] items in self?.floatImages(items) }
        state.onTranslateImages = { [weak self] items in self?.translateImages(items) }
        state.onSaveAsNote = { [weak self] items in self?.onSaveAsNote(items) }
        state.onTranslateClip = { [weak self] item in
            guard let self else { return }
            if item.isImage { self.translateImages([item]) } else { self.state.onTranslate(item, nil) }
        }
        state.onOpenSettings = { [weak self] in
            self?.hide()
            openSettings(nil)
        }
        state.onOpenChats = { [weak self] items in
            self?.hide()
            self?.onOpenChats(items)
        }
        state.onAskAI = { [weak self] in self?.openCardPanel() }
        state.onUndoDelete = { [weak self] in self?.undoDelete() }
        cardPanel.model.actions.openSettings = { [weak self] in
            self?.hide()
            openSettings(.ai)
        }
        installCardActions()
        panel.contentView = HostingView(rootView: ShelfView(state: state, store: store, settings: settings, tone: tone))
        observePreview()
    }

    // MARK: - Card panel

    private func installCardActions() {
        let model = cardPanel.model
        model.actions.paste = { [weak self] in self?.paste($0, plainText: $1) }
        model.actions.copy = { [weak self] in self?.copy($0) }
        model.actions.answer = { [weak self] request in
            self?.hide()
            self?.onAnswer(request)
        }
        model.actions.translate = { [weak self] items, _, language, withAI in
            self?.hide()
            self?.onTranslateInto(items, language, withAI)
        }
        model.actions.delete = { [weak self] items in
            guard let self else { return }
            self.cardPanel.hide()
            self.delete(items)
        }
        model.actions.float = { [weak self] in self?.floatImages($0) }
        model.actions.note = { [weak self] items in
            self?.cardPanel.hide()
            self?.onSaveAsNote(items)
        }
        model.actions.translateImage = { [weak self] item, language in
            self?.hide()
            self?.onTranslateImage(item, language)
        }
        // These go on in the shelf, with the clip selected there.
        model.actions.preview = { [weak self] item in
            self?.cardPanel.hide()
            if self?.select(item) == true { self?.state.previewing = true }
        }
        model.actions.edit = { [weak self] item in
            guard let self else { return }
            self.cardPanel.hide()
            guard !item.isImage else { return self.editImage(item) }
            guard self.select(item) else { return }
            self.state.previewing = true
            self.state.editing = true
        }
        model.actions.rename = { [weak self] item in
            guard let self else { return }
            self.cardPanel.hide()
            if let index = self.state.visible.firstIndex(where: { $0.id == item.id }) { self.state.startRenaming(index) }
        }
    }

    /// Deletes clips, and offers Undo for a few seconds (⌘Z goes on working for some minutes).
    private func delete(_ items: [ClipItem]) {
        guard !items.isEmpty else { return }
        store.deleteForNow(items)
        state.selectionModel.clearPicks()
        state.deletedHint.value = items.count
        deletionHints += 1
        let hint = deletionHints
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            if let self, self.deletionHints == hint { self.state.deletedHint.value = 0 }
        }
    }

    private var deletionHints = 0

    private func undoDelete() {
        state.deletedHint.value = 0
        guard let first = store.undoDelete().first else { return }
        // Deleted under another tab or search: the history shows it.
        if !state.visible.contains(where: { $0.id == first.id }) { state.clearQuery() }
        if let index = state.visible.firstIndex(where: { $0.id == first.id }) { state.selectionModel.select(index, scroll: true) }
    }

    private func select(_ item: ClipItem) -> Bool {
        guard let index = state.visible.firstIndex(where: { $0.id == item.id }) else { return false }
        state.selectionModel.select(index, scroll: false)
        return true
    }

    /// Opens the panel over the selected card, ready to type to AI, once the card has said where it is.
    private func openCardPanel() {
        guard state.selectedItem != nil, !state.composing, state.renamingID == nil else { return NSSound.beep() }
        // About the clip as it's written now, and the keys go back to the shelf afterwards.
        if state.editing {
            state.commitEdit?()
            state.editing = false
        }
        if let frame = state.cardFrame.frame, state.previewing { return showCardPanel(over: frame) }
        state.panelPending = true
        pendings += 1
        let pending = pendings
        // A card scrolled out of the row isn't there to say where it is: it's brought back first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, self.state.panelPending, self.pendings == pending else { return }
            self.state.selectionModel.reveal()
        }
        // Never left waiting: it would open later, out of nowhere.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, self.state.panelPending, self.pendings == pending else { return }
            self.stopPending()
        }
    }

    /// Counts requests, so what was set up for an earlier one doesn't end a later one.
    private var pendings = 0

    private func stopPending() {
        state.panelPending = false
        if !state.previewing { state.cardFrame.frame = nil }
    }

    private func showCardPanel(over card: CGRect) {
        state.panelPending = false
        let onScreen = NSRect(x: panel.frame.minX + card.minX, y: panel.frame.maxY - card.maxY, width: card.width, height: card.height)
        cardPanel.show(state.selectedItems, over: onScreen, above: settings.shelfEdge == .bottom, typing: true, in: panel) { [weak self] in self?.takeKeys() }
        state.panelOpen = true
        if !state.previewing { state.cardFrame.frame = nil }
    }

    /// A right click on a card opens the panel at the pointer: for all the selected clips when the
    /// card is one of them, else for that card, which becomes the selected one.
    private func openCardPanelAtPointer() -> Bool {
        guard state.renamingID == nil, !state.composing, let id = state.hoveredCardID,
              let index = state.visible.firstIndex(where: { $0.id == id }) else { return false }
        if state.previewing {
            state.commitEdit?()
            state.closePreview()
        }
        stopPending()
        if !state.selectionModel.picked.contains(id) { state.selectionModel.select(index, scroll: false) }
        cardPanel.show(state.selectedItems, over: nil, above: true, typing: false, in: panel) { [weak self] in self?.takeKeys() }
        state.panelOpen = true
        return true
    }

    /// Back to the shelf's own keys when the card panel closes.
    private func takeKeys() {
        state.panelOpen = false
        guard panel.isVisible, !state.editing else { return }
        panel.makeKey()
    }

    // MARK: - Preview popup

    private func observePreview() {
        state.$shortcutsShown
            .receive(on: DispatchQueue.main)
            .sink { [weak self] shown in self?.updateShortcuts(shown) }
            .store(in: &subscriptions)
        Publishers.CombineLatest3(state.$previewing, state.selectionModel.$index, state.cardFrame.$frame)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] previewing, _, frame in self?.updatePopup(previewing: previewing, cardFrame: frame) }
            .store(in: &subscriptions)

        state.cardFrame.$frame
            .receive(on: DispatchQueue.main)
            .sink { [weak self] frame in
                guard let self, let frame, self.state.panelPending, self.panel.isVisible,
                      // Still on its way in from outside the row: the next frame says more.
                      frame.minX > -ClipCard.size.width / 2, frame.midX < self.panel.frame.width else { return }
                self.showCardPanel(over: frame)
            }
            .store(in: &subscriptions)

        // The popup takes keyboard focus while editing, and hands it back afterwards.
        state.$editing
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] editing in
                guard let self, self.panel.isVisible else { return }
                if editing { self.popup.panel.makeKey() } else { self.panel.makeKey() }
            }
            .store(in: &subscriptions)

        // Close the popup if its clip goes away.
        store.$items
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.state.previewing, self.state.selectedItem == nil else { return }
                self.state.closePreview()
            }
            .store(in: &subscriptions)
    }

    private func updateShortcuts(_ shown: Bool) {
        guard shown, panel.isVisible else { return shortcutsSheet.hide() }
        shortcutsSheet.show(over: panel, atTop: settings.shelfEdge == .top,
                            sharingType: settings.hideDuringScreenSharing ? .none : .readOnly)
    }

    private func updatePopup(previewing: Bool, cardFrame: CGRect?) {
        guard previewing, panel.isVisible, let cardFrame, let item = state.selectedItem else {
            if popup.isKey { panel.makeKey() }
            popup.hide()
            return
        }
        popup.show(item, over: cardFrame, in: panel,
                   sharingType: settings.hideDuringScreenSharing ? .none : .readOnly)
        // ⌘E on the shelf opens the popup already editing; it can only take focus once shown.
        if state.editing, !popup.isKey { popup.panel.makeKey() }
    }

    func toggle() {
        guard isVisible else { return show() }
        hide()
        chat?.regainKeys()
    }

    func showPreview() { state.togglePreview() }

    func showCardPanel() { openCardPanel() }

    /// The AI shortcut, as the Ask AI button: a chat about the cards chosen, if any.
    func askAI() { state.onOpenChats(state.chosenItems) }

    func show() {
        hides += 1
        let opens = !panel.isVisible
        if opens { chat = receiver() }
        state.reset()
        let hint = settings.aiEnabled && !settings.aiHintSeen
        if state.showsAIHint != hint { state.showsAIHint = hint }
        // No screen at all (a closed lid with no display attached): nothing to show on.
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
                ?? NSScreen.main ?? NSScreen.screens.first else { return }
        // The whole screen, so the shelf sits at the bottom edge over the Dock (the panel's level is
        // above the Dock's); at the top it stays below the menu bar.
        let frame = screen.frame
        let top = settings.shelfEdge == .top
        let target = NSRect(x: frame.minX + margin, y: top ? screen.visibleFrame.maxY - height - margin : frame.minY + margin,
                            width: frame.width - margin * 2, height: height)
        // Only the window's opacity animates. Animating its frame would re-layout the
        // whole SwiftUI view on every frame, which is what made opening feel slow.
        if panel.frame != target { panel.setFrame(target, display: false) }
        panel.alphaValue = 0
        panel.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
        CardDragMonitor.shared.hint.sharingType = panel.sharingType
        panel.makeKeyAndOrderFront(nil)
        // The search field waits for a click (or ⌘F): typing doesn't search until then.
        panel.makeFirstResponder(nil)
        halo.syncVisibility()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
        rise(fromTop: top)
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
    }

    func hide() {
        guard panel.isVisible else { return }
        removeMonitors()
        // However the shelf closes (a click in another app, its shortcut, pasting), an edit in
        // progress is saved, as a click outside the popup saves it.
        state.commitEdit?()
        state.closePreview()
        state.shortcutsShown = false
        state.panelPending = false
        cardPanel.hide()
        popup.hide()
        hides += 1
        let hide = hides
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.1
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            // Opened again while fading out: it stays.
            guard let self, self.hides == hide else { return }
            self.panel.orderOut(nil)
        })
    }

    /// Counts hides, so a fade-out that ends after the shelf was opened again leaves it up.
    private var hides = 0

    /// The shelf, its popup, or a window of theirs (a pinboard's popover).
    private func isShelf(_ window: NSWindow) -> Bool {
        if window.className.contains("Popover") { return true }
        var current: NSWindow? = window
        while let w = current {
            if w === panel || w === popup.panel { return true }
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
    /// keys work on the cards again instead of typing into the search.
    private func dropSearchFocus(for event: NSEvent) {
        guard let editor = panel.firstResponder as? NSTextView, let content = panel.contentView else { return }
        let owner = (editor.delegate as? NSView) ?? editor
        // `hitTest` takes the point in the superview's coordinates.
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        if let hit = content.hitTest(point), hit.isDescendant(of: owner) || hit.isDescendant(of: editor) { return }
        panel.makeFirstResponder(nil)
    }

    /// The clips a drag that starts on the card under the pointer takes: the picked ones if that
    /// card is one of several, else just that card. Nothing while a card's name is being typed.
    private func dragClips() -> [ClipItem]? {
        guard state.renamingID == nil, let id = state.hoveredCardID,
              let clip = state.visible.first(where: { $0.id == id }) else { return nil }
        let picked = state.selectionModel.picked
        return picked.count > 1 && picked.contains(id) ? state.selectedItems : [clip]
    }

    private func installDragSource() {
        let drag = CardDragMonitor.shared
        drag.store = store
        drag.shelfWindow = { [weak self] in self?.panel }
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

    private func installMonitors() {
        removeMonitors()
        installDragSource()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isKeyWindow || self.popup.isKey else { return event }
            return self.handle(event) ? nil : event
        }
        // Close when the user clicks anywhere outside the shelf.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hide()
        }
        // The global monitor only sees other apps' windows: a click on another of PasteClip's
        // (a floating image, the translation panel, the image editor) closes the shelf too.
        // Close the popup when the user clicks the shelf (or another card) outside it, keeping any edit.
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            if self.state.shortcutsShown { self.state.shortcutsShown = false }
            // The card panel's own clicks; it closes itself on any other.
            if event.window === self.cardPanel.panel { return event }
            if let window = event.window, !self.isShelf(window) {
                self.hide()
                return event
            }
            if event.window === self.panel { self.dropSearchFocus(for: event) }
            let secondary = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
            if event.window === self.panel, secondary, self.openCardPanelAtPointer() { return nil }
            guard self.state.previewing, event.window !== self.popup.panel else { return event }
            self.state.commitEdit?()
            self.state.closePreview()
            return event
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
        // The card row scrolls a little faster than a plain scroll view. The popup keeps normal speed.
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            if let self, event.window === self.panel { Self.scrollFurther(for: event, in: self.panel) }
            return event
        }
    }

    /// How far the card row scrolls compared with a plain scroll view.
    private static let scrollSpeed: CGFloat = 1.5

    /// Adds the extra distance to the horizontal scroll view under the pointer. The event itself is
    /// left alone: the scroll view follows the original trackpad gesture, and a rebuilt copy of the
    /// event made it ignore most of the gesture.
    private static func scrollFurther(for event: NSEvent, in window: NSWindow) {
        guard let hit = window.contentView?.hitTest(event.locationInWindow) else { return }
        var view: NSView? = hit
        while let v = view, !(v is NSScrollView) { view = v.superview }
        guard let scroll = view as? NSScrollView, let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let maxX = document.frame.width - clip.bounds.width
        guard maxX > 0 else { return }
        // A mouse wheel scrolls the row with its vertical wheel, in lines rather than points.
        var delta = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        if !event.hasPreciseScrollingDeltas { delta *= scroll.horizontalLineScroll }
        var origin = clip.bounds.origin
        let x = min(max(origin.x - delta * (scrollSpeed - 1), 0), maxX)
        guard x != origin.x else { return }
        origin.x = x
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func removeMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        keyMonitor = nil
        clickMonitor = nil
        localClickMonitor = nil
        scrollMonitor = nil
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        flagsMonitor = nil
        CardDragMonitor.shared.provider = nil
        state.heldKeys.update(false)
    }

    /// Returns true when the key was handled and shouldn't reach the focused text field.
    private func handle(_ event: NSEvent) -> Bool {
        // The shortcuts sheet closes on the next key (? included, which opened it).
        if state.shortcutsShown, event.type == .keyDown, !event.modifierFlags.contains(.command) || event.keyCode == 53 {
            state.shortcutsShown = false
            return true
        }
        // Naming a pinboard in its popover: every key is for its field and buttons.
        if state.pinboardFormOpen { return EditCommands.perform(event) }
        let typing = state.renamingID != nil || state.composing || state.textInputActive
        if typing, EditCommands.perform(event) { return true }
        // Renaming a card: every key goes to its title field (Return saves, Esc cancels).
        if state.renamingID != nil { return false }
        if state.composing {
            // Esc saves the new clip, ⌥Esc discards it, as in every editor.
            if event.keyCode == 53 {
                if flags(event).contains(.option) { state.closePreview() } else { state.commitEdit?() ?? state.closePreview() }
                return true
            }
            return false
        }
        return state.previewing ? handlePreviewKey(event) : handleShelfKey(event)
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

    private func handlePreviewKey(_ event: NSEvent) -> Bool {
        let cmd = event.modifierFlags.contains(.command)
        if event.keyCode == 53 {                                       // Esc
            if state.editing {
                // Saves, as in every editor; ⌥Esc discards.
                if !flags(event).contains(.option) { state.commitEdit?() }
                state.editing = false
            } else {
                state.closePreview()
            }
            return true
        }
        // Let typing reach the title field or the text editor.
        if state.textInputActive { return false }

        // ⌥← / ⌥→: the previous or next file of a clip with several files.
        if flags(event) == .option, event.keyCode == 123 || event.keyCode == 124, let step = state.stepFile {
            step(event.keyCode == 123 ? -1 : 1)
            return true
        }
        let chars = event.charactersIgnoringModifiers?.lowercased()
        switch event.keyCode {
        case 49: state.closePreview(); return true                    // Space
        case 123: state.move(-1); return true                         // ←
        case 124: state.move(1); return true                          // →
        case 36, 76:                                                   // Return
            if let item = state.selectedItem { paste([item], plainText: isHeld(settings.plainTextModifier, in: event)) }
            return true
        default: break
        }
        if cmd, chars == "y" { state.closePreview(); return true }
        if flags(event) == .command, chars == "c" {
            // Text selected in the popup is copied as such; otherwise the clip, as on the shelf.
            if let field = popup.panel.firstResponder as? NSTextView, field.selectedRange().length > 0 {
                field.copy(nil)
            } else if let item = state.selectedItem {
                copy([item])
            }
            return true
        }
        if matches(settings.activeFloatKey, event), let item = state.selectedItem { floatImages([item]); return true }
        if cmd, chars == "e", let item = state.selectedItem {
            if item.isTextual { state.editing = true } else { editImage(item) }
            return true
        }
        if flags(event).isEmpty, chars == "a", settings.aiEnabled { openCardPanel(); return true }
        // Swallow plain typing so it doesn't land in the hidden search field.
        return !cmd
    }

    /// The card menu's "Translate on the Image": the images, floated and translated where their text is.
    private func translateImages(_ items: [ClipItem]) {
        let images = items.filter(\.isImage)
        guard !images.isEmpty else { return NSSound.beep() }
        hide()
        onTranslateImages(images)
    }

    /// For the translate shortcut while the shelf is open: closes it, translates the selected
    /// images where their text is and hands the clips with text to the translation panel.
    func translateSelection() {
        let images = state.selectedItems.filter(\.isImage)
        let texts = state.selectedItems.filter { !$0.isImage && $0.translatableText?.isEmpty == false }
        guard !images.isEmpty || !texts.isEmpty else { return NSSound.beep() }
        hide()
        if !images.isEmpty { onTranslateImages(images) }
        if !texts.isEmpty { onTranslateItems(texts) }
    }

    private func handleShelfKey(_ event: NSEvent) -> Bool {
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

        let picking = !state.selectionModel.picked.isEmpty
        switch event.keyCode {
        case 53:                                                       // Esc: clear a selection, then close
            if picking { state.selectionModel.clearPicks() } else {
                hide()
                chat?.regainKeys()
            }
            return true
        case 123 where shift && !cmd: state.extend(-1); return true    // ⇧←
        case 124 where shift && !cmd: state.extend(1); return true     // ⇧→
        case 123: state.move(-1); return true                         // ←
        case 124: state.move(1); return true                          // →
        case 48: state.cycleBoard(shift ? -1 : 1); return true        // Tab / ⇧Tab
        case 44 where shift && !cmd && !(panel.firstResponder is NSText):  // ? with the search unfocused
            state.shortcutsShown.toggle()
            return true
        case 49 where state.search.text.isEmpty || !(panel.firstResponder is NSText):  // Space, unless typing a search
            state.togglePreview()
            return true
        case 36, 76:                                                   // Return / Enter
            paste(state.selectedItems, plainText: plain)
            return true
        // ⌘⌫ deletes the clips; in a search being typed it clears that, as in any text field.
        case 51 where cmd && (state.search.text.isEmpty || !(panel.firstResponder is NSText)):
            // Held down (clearing the search, say), it stops there rather than deleting clip after clip.
            guard !event.isARepeat else { return true }
            delete(state.selectedItems)
            return true
        default: break
        }

        guard cmd, let chars = event.charactersIgnoringModifiers?.lowercased() else {
            // Typing goes to the search field once it's been clicked (or ⌘F); before that it's
            // let go quietly, without a beep.
            let typing = flags(event).isDisjoint(with: [.control, .option, .command])
            if flags(event).isEmpty, !(panel.firstResponder is NSText), event.charactersIgnoringModifiers?.lowercased() == "a", settings.aiEnabled {
                openCardPanel()
                return true
            }
            return typing && !(panel.firstResponder is NSText)
        }
        // Editing keys belong to the search field, which takes the shelf's typing.
        if chars == "z", !shift, store.canUndoDelete, state.search.text.isEmpty || !(panel.firstResponder is NSText) {
            undoDelete()
            return true
        }
        let searchSelection = (panel.firstResponder as? NSTextView)?.selectedRange().length ?? 0
        if ["v", "x", "z"].contains(chars) || (chars == "c" && searchSelection > 0) || (chars == "a" && !state.search.text.isEmpty) {
            return EditCommands.perform(event)
        }
        switch chars {
        case "n":
            state.startComposing()
            return true
        case "q":
            NSApp.terminate(nil)
            return true
        case "y":
            state.togglePreview()
            return true
        case "e":
            if state.selectedItem?.isTextual == true {
                state.previewing = true
                state.editing = true
            } else if let item = state.selectedItem {
                editImage(item)
            }
            return true
        case "c":
            copy(state.selectedItems)
            return true
        case "a":
            state.selectionModel.selectAll(state.visible)
            return true
        case "f":
            state.focusToken = UUID()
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
