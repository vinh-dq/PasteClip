import AppKit
import Combine
import PasteClipCore
import PasteClipSystem
import SwiftUI
import UniformTypeIdentifiers

/// The windows answers open in: one that each new answer takes over, and any the user has pinned.
/// All of them list the same conversations.
final class AnswerWindows {
    private let access: AIAccess
    private let history: AnswerHistory
    /// The chat not started yet: there's only one, and what's typed in it waits there.
    private var blank: AnswerModel?
    private var windows: [AnswerWindow] = []
    private var aiOff: AnyCancellable?
    var paste: (AnswerCopy) -> Void = { _ in }
    var openSettings: () -> Void = {}
    var openAboutYou: () -> Void = {}

    init(access: AIAccess) {
        self.access = access
        history = AnswerHistory(access: access)
        history.isShown = { [weak self] model in self.map { $0.shows(model) || $0.isInShelf(model) } ?? false }
        // Turned off, nothing is sent any more, from an open window either.
        aiOff = access.settings.$aiEnabled.dropFirst().filter { !$0 }.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.windows.forEach { $0.close() }
        }
    }

    /// The window the keys go to, if they go to one.
    var active: AnswerWindow? { windows.first(where: \.isKey) }

    /// Conversations are written now. Call before quitting.
    func flush() { history.flush() }

    /// Whether the shelf's frame has a chat, for one of its clips.
    var isInShelf: (AnswerModel) -> Bool = { _ in false }
    func shows(_ model: AnswerModel) -> Bool { windows.contains { $0.desk.current === model } }

    /// Asks, or goes back to the conversation if the same was asked before and answered by the same model. In no window yet.
    func answer(_ request: AnswerRequest) -> AnswerModel {
        access.refresh()
        if let known = history.all.first(where: { !$0.isFromBefore && $0.request.key == request.key && ($0.source == access.provider || request.action == .readText) && ($0.working || !$0.answer.isEmpty) }) {
            return known
        }
        let model = AnswerModel(request, access: access, history: history)
        history.use(model)
        model.start()
        return model
    }

    func show(_ request: AnswerRequest) { open(answer(request)) }

    /// A chat for something done in another panel, in the list from now on. In no window yet.
    func chat(_ request: AnswerRequest) -> AnswerModel {
        let model = AnswerModel(request, access: access, history: history)
        history.use(model)
        return model
    }

    /// The window as it is, if there's one; else a new chat, with the earlier ones beside it.
    func open() {
        access.refresh()
        history.prune()
        if let window = windows.last { window.show(window.desk.current) } else { open(newChat()) }
        access.prepare(for: [])
    }

    /// A new chat with a picture waiting over the field.
    func ask(about image: CGImage, name: String?) {
        access.refresh()
        let model = newChat()
        model.offer {
            [MarkupRenderer.pngData(image).flatMap { AnswerAttachment.picture($0, name: name ?? "Picture") }.map { .success($0) } ?? .failure(.picture)]
        }
        open(model)
        access.prepare(for: [])
    }

    func ask(about item: ClipItem) {
        access.refresh()
        let model = newChat()
        model.offer([item])
        open(model)
        access.prepare(for: [])
    }

    /// Opened from the shelf: about the clips chosen there, if any can be asked about.
    func open(about items: [ClipItem]) {
        let items = Array(items.filter(AttachMenu.canAttach).prefix(10))
        guard !items.isEmpty else { return open() }
        access.refresh()
        let model = newChat()
        model.offer(items)
        open(model)
        access.prepare(for: [])
    }

    private func newChat() -> AnswerModel {
        if let blank, blank.isNew { return blank }
        let model = AnswerModel(.chat, access: access, history: history)
        blank = model
        return model
    }

    /// Forgets the conversations, and closes their windows.
    func clear() {
        windows.forEach { $0.close() }
        history.clear()
        blank = nil
    }

    func open(_ model: AnswerModel) {
        if let window = windows.first(where: { $0.desk.current === model }) ?? windows.first(where: { !$0.desk.pinned }) { return window.show(model) }
        let window = AnswerWindow(model, history: history, access: access)
        window.desk.paste = { [weak self, weak window] text in
            window?.letGo()
            self?.paste(text)
        }
        window.desk.fresh = { [weak self] in self?.newChat() }
        window.desk.openSettings = { [weak self] in self?.openSettings() }
        window.desk.openAboutYou = { [weak self] in self?.openAboutYou() }
        window.onClose = { [weak self, weak window] in
            guard let self else { return }
            let shown = window?.desk.current
            self.windows.removeAll { $0 === window }
            // Closed, nothing more goes out or is paid for: only what another window shows goes on.
            // One not in the list yet may have a question waiting for its picture.
            for model in self.history.all + [shown, self.blank].compactMap({ $0 }) where !self.shows(model) && (model === shown || !self.isInShelf(model)) { model.stop() }
        }
        // Clear of the pinned ones already there.
        window.open(offset: CGFloat(windows.count) * 28)
        windows.append(window)
    }
}

/// What one window has on screen: a conversation, picked from the list beside it.
final class AnswerDesk: ObservableObject {
    @Published private(set) var current: AnswerModel
    @Published var pinned = false
    let copied = CopiedMark()
    let history: AnswerHistory
    var paste: (AnswerCopy) -> Void = { _ in }
    var close: () -> Void = {}
    var openSettings: () -> Void = {}
    var openAboutYou: () -> Void = {}
    /// The chat not started yet.
    var fresh: () -> AnswerModel? = { nil }
    /// Asks for the cursor in the field.
    var focusField: () -> Void = {}

    init(_ model: AnswerModel, history: AnswerHistory) {
        current = model
        self.history = history
    }

    func pick(_ model: AnswerModel) {
        if current !== model { current = model }
    }

    func newChat() {
        if let model = fresh() { pick(model) }
        focusField()
    }

    /// Takes a conversation off the list; the next one takes its place on screen.
    func remove(_ model: AnswerModel) {
        let index = found.firstIndex { $0 === model } ?? 0
        history.removeWithUndo(model)
        if model.isNew { model.forget() }
        guard model === current else { return }
        let left = found
        guard let next = left.isEmpty ? history.all.first : left[min(index, left.count - 1)] else { return newChat() }
        current = next
    }

    func togglePin(_ model: AnswerModel) {
        // Nothing in it to keep yet.
        guard !model.isNew else { return NSSound.beep() }
        history.togglePin(model)
    }

    func undoRemove() -> Bool {
        guard let model = history.undo() else { return false }
        pick(model)
        return true
    }

    // MARK: Searching

    @Published var isSearching = false { didSet { if !isSearching, !query.isEmpty { query = "" } } }
    @Published var query = ""
    /// The cursor is in the search field.
    var typesQuery = false

    private var queryWords: [String] { AnswerModel.folded(query).split(whereSeparator: \.isWhitespace).map(String.init) }
    /// Those listed, in the order they are on screen.
    var found: [AnswerModel] {
        let words = queryWords
        let list = words.isEmpty ? history.all : history.all.filter { $0.find(words) }
        return list.filter(\.isPinned) + list.filter { !$0.isPinned }
    }
    func foundLine(in model: AnswerModel) -> String? { queryWords.lazy.compactMap(model.line(with:)).first }

    /// The next or previous one of those listed.
    func step(_ by: Int) {
        let list = found
        guard !list.isEmpty else { return }
        let i = list.firstIndex { $0 === current }
        pick(list[min(max(i.map { $0 + by } ?? 0, 0), list.count - 1)])
    }

    func endSearch() {
        isSearching = false
        focusField()
    }

    /// Not sent: with nothing answered there's nothing to keep.
    func decline() {
        if !current.decline() { remove(current) }
    }

    /// `plain`: its words alone, for a place that shouldn't take its look.
    func pasteAnswer(plain: Bool = false) {
        guard current.canUse else { return NSSound.beep() }
        let answer = current.copyableAnswer
        paste(plain ? AnswerCopy(answer.plain, markdown: false) : answer)
    }

    func copyAnswer() {
        guard current.canUse else { return NSSound.beep() }
        current.copy(current.copyableAnswer)
        if pinned { copied.tell() } else { close() }
    }
}

/// A floating window that takes keys without taking the focus from the app in front, so an answer
/// can be pasted straight into it.
private final class AnswerPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
}

final class AnswerWindow {
    static let defaultSize = NSSize(width: 820, height: 490)
    static let minSize = NSSize(width: 620, height: 380)

    let desk: AnswerDesk
    private var model: AnswerModel { desk.current }
    var onClose: () -> Void = {}
    var isKey: Bool { panel.isKeyWindow }
    private let panel = AnswerPanel()
    private let access: AIAccess
    private let tone = GlowTone()
    private let reader = AnswerReader()
    private lazy var halo = GlowHalo(around: panel, kind: .panel, cornerRadius: AnswerView.cornerRadius, tone: tone)
    private var keyMonitor: Any?, clickMonitor: Any?
    private var subscriptions = Set<AnyCancellable>()
    /// While the app places the window itself, that isn't remembered as the user's choice.
    private var placing = false

    init(_ model: AnswerModel, history: AnswerHistory, access: AIAccess) {
        self.access = access
        desk = AnswerDesk(model, history: history)
        let hosting = HostingView(rootView: AnswerDeskView(desk: desk, access: access, tone: tone, reader: reader))
        hosting.sizingOptions = []
        panel.contentView = hosting
        desk.close = { [weak self] in self?.close() }
        desk.focusField = { [weak self] in
            self?.panel.makeKey()
            self?.reader.focusRequest += 1
        }
        NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: panel)
            .sink { [weak self] _ in self?.reader.picked.clear() }
            .store(in: &subscriptions)
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            NotificationCenter.default.publisher(for: name, object: panel)
                .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in self?.rememberFrame() }
                .store(in: &subscriptions)
        }
    }

    func open(offset: CGFloat) {
        var frame = Self.frame(access.settings.answerWindowFrame)
        frame.origin.x += offset
        frame.origin.y -= offset
        placing = true
        panel.setFrame(frame, display: true)
        panel.sharingType = access.settings.hideDuringScreenSharing ? .none : .readOnly
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        halo.syncVisibility()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.placing = false }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.reader.picked.pressed(event)
            return event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.panel.isKeyWindow else { return event }
            if event.type == .flagsChanged {
                self.reader.focus.showsKeys = event.modifierFlags.contains(.command)
                return event
            }
            return self.handle(event) ? nil : event
        }
    }

    /// Another conversation, in the same place.
    func show(_ model: AnswerModel) {
        desk.pick(model)
        panel.sharingType = access.settings.hideDuringScreenSharing ? .none : .readOnly
        panel.makeKeyAndOrderFront(nil)
        reader.focusRequest += 1
    }

    func close() {
        guard panel.isVisible else { return }
        [keyMonitor, clickMonitor].compactMap { $0 }.forEach(NSEvent.removeMonitor)
        (keyMonitor, clickMonitor) = (nil, nil)
        reader.picked.drop()
        panel.orderOut(nil)
        halo.syncVisibility()
        onClose()
    }

    func regainKeys() { panel.makeKey() }

    /// Takes what's on the clipboard, as ⌘V in it does: for clips picked in the shelf while it was in use.
    func takeClipboard() {
        panel.makeKeyAndOrderFront(nil)
        halo.syncVisibility()
        pasteIn()
    }

    /// Pictures, files and long texts go along with the question; other text goes into it.
    private func pasteIn() {
        // In a question being changed there's only room for words.
        if model.typesEdit { _ = NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: panel.firstResponder, from: nil); return }
        if let pasted = AnswerAttachment.pasted(.general, longText: model.pageMissing ? 80 : AnswerAttachment.longText) {
            pasted.links.forEach { model.attach($0) }
            if let load = pasted.load { model.attach(load) }
            return
        }
        // Not into an answer that was clicked: nothing can be written there, and it was lost without a word.
        if (panel.firstResponder as? NSTextView)?.isEditable != true, let field = Self.field(in: panel.contentView) { panel.makeFirstResponder(field) }
        NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: panel.firstResponder, from: nil)
    }

    /// Before pasting: the keys go back to the app in front. A pinned window stays on screen.
    func letGo() {
        guard desk.pinned else { return close() }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        halo.syncVisibility()
    }

    // MARK: - Place

    /// Where the user left it, on the screen the pointer is on; else in the middle, a little up.
    private static func frame(_ saved: [Double]) -> NSRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let room = (screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)).insetBy(dx: 12, dy: 12)
        var frame = saved.count == 4 ? NSRect(x: saved[0], y: saved[1], width: saved[2], height: saved[3]) : NSRect(origin: .zero, size: defaultSize)
        frame.size.width = min(max(frame.width, minSize.width), room.width)
        frame.size.height = min(max(frame.height, minSize.height), room.height)
        if saved.count != 4 || !room.contains(NSPoint(x: frame.midX, y: frame.midY)) {
            frame.origin = NSPoint(x: room.midX - frame.width / 2, y: room.midY - frame.height / 2 + room.height * 0.06)
        }
        frame.origin.x = min(max(frame.minX, room.minX), room.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, room.minY), room.maxY - frame.height)
        return frame
    }

    private func rememberFrame() {
        guard !placing, panel.isVisible else { return }
        let frame = panel.frame
        access.settings.answerWindowFrame = [frame.minX, frame.minY, frame.width, frame.height].map { Double($0) }
    }

    // MARK: - Keys

    /// Returns true when the key was handled and shouldn't go on to the field.
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let editor = (panel.firstResponder as? NSTextView).flatMap { $0.isEditable ? $0 : nil }
        // Letters being put together (Vietnamese, Japanese…) keep every key.
        if editor?.hasMarkedText() == true { return false }
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        // A held Return would go on to press what the first one brought up: Send, or Paste.
        if isReturn, event.isARepeat { return true }
        // One press, one step: held, Esc stopped the answer, took the question back, dropped it and closed the window.
        if event.keyCode == 53, event.isARepeat { return true }

        if flags == [.command, .control], chars == "s" {
            toggleList()
            return true
        }
        if flags == [.command, .shift], chars == "p" {
            desk.togglePin(model)
            return true
        }
        // Larger or smaller words. + is ⇧= on most keyboards, and a key of its own beside the digits.
        if flags == .command || flags == [.command, .shift], let size = Self.textSize(for: chars, from: access.settings.aiTextSize) {
            access.settings.aiTextSize = size
            reader.showTextSize()
            return true
        }
        // The chat just removed, while Undo is offered and nothing was typed since.
        if flags == .command, chars == "z", !desk.history.removed.isEmpty, !model.hasQuestion || desk.typesQuery, desk.undoRemove() { return true }
        if desk.isSearching, desk.typesQuery {
            switch event.keyCode {
            case 53: desk.endSearch(); return true
            case 36, 76:
                if !desk.found.contains(where: { $0 === desk.current }) { desk.step(0) }
                desk.endSearch()
                return true
            case 125: desk.step(1); return true
            case 126: desk.step(-1); return true
            default: break
            }
            guard flags == .command, ["n", "p", "w", "f"].contains(chars) else { return EditCommands.perform(event) }
        }
        // A question being changed: Return asks it anew, Esc leaves all as it was.
        if model.editing != nil {
            if event.keyCode == 53 {
                model.cancelEdit()
                desk.focusField()
                return true
            }
            // The text it's about has lines of its own: there ⌘Return asks.
            if model.typesEdit, isReturn, model.editing?.inText == true, !flags.contains(.command) { return false }
            if model.typesEdit, isReturn {
                if flags == .shift || flags == .option { editor?.insertNewlineIgnoringFieldEditor(nil) } else {
                    model.sendEdit()
                    desk.focusField()
                }
                return true
            }
            // From the question to the text it's about, and back.
            if event.keyCode == 48, model.editing?.text != nil {
                model.editing?.inText.toggle()
                return true
            }
            // They move the cursor in it.
            if model.typesEdit, [125, 126].contains(event.keyCode) { return false }
        }
        if let prompts = model.prompts, flags.isEmpty, !model.typesEdit {
            switch event.keyCode {
            case 53: model.field = ""; return true
            case 125 where !prompts.isEmpty: model.promptIndex = min(model.promptIndex + 1, prompts.count - 1); return true
            case 126 where !prompts.isEmpty: model.promptIndex = max(model.promptIndex - 1, 0); return true
            case 36, 76, 48:
                if prompts.isEmpty { desk.openSettings() } else { model.insert(prompts[min(model.promptIndex, prompts.count - 1)]) }
                return true
            default: break
            }
        }
        if event.keyCode == 53 {
            // One step at a time: stop the answer, then clear a question being typed, then close.
            if reader.picked.pick != nil { reader.picked.drop() } else if model.asksConsent { desk.decline() } else if model.working { model.stop() } else if !model.clearQuestion() { close() }
            return true
        }
        if isReturn {
            if model.asksConsent {
                if Date().timeIntervalSince(model.consentShown) > 0.6 { model.agree() }
            } else if flags == .command {
                desk.pasteAnswer()
            } else if flags == [.command, .shift] {
                desk.pasteAnswer(plain: true)
            } else if flags == .shift || flags == .option, let editor {
                editor.insertNewlineIgnoringFieldEditor(nil)
            } else if !model.hasQuestion, model.quote != nil || !model.attachments.isEmpty {
                // Nothing to ask yet about the part picked, or only a page that couldn't be read.
                NSSound.beep()
            } else if !model.hasQuestion {
                // While an answer is coming there's nothing to copy yet, and nothing was typed.
                if !model.working, !model.isNew { desk.copyAnswer() }
            } else {
                model.submit()
            }
            return true
        }
        // In a question of several lines the arrows move the cursor.
        let isTall = (editor?.bounds.height ?? 0) > 30
        switch event.keyCode {
        case 121: reader.turnPage(1); return true
        case 116: reader.turnPage(-1); return true
        case 125 where flags.isEmpty && !isTall: reader.turnPage(0.25); return true
        case 126 where flags.isEmpty && !isTall: reader.turnPage(-0.25); return true
        case 49 where editor == nil: reader.turnPage(flags == .shift ? -1 : 1); return true
        default: break
        }
        if flags == .command {
            switch chars {
            case "c" where (editor?.selectedRange().length ?? 0) == 0:
                // Part of the answer when some of it is selected, else all of it.
                let before = NSPasteboard.general.changeCount
                if editor == nil, NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil), NSPasteboard.general.changeCount != before { return true }
                desk.copyAnswer()
                return true
            case "v":
                pasteIn()
                return true
            case "f":
                if desk.isSearching { desk.endSearch() } else {
                    access.settings.aiShowsChats = true
                    desk.isSearching = true
                }
                return true
            // With nothing typed to take back, the chat just removed, or what a changed question replaced.
            case "z" where !model.hasQuestion && !model.typesEdit && (model.undoClear() || desk.undoRemove() || model.undoEdit()): return true
            case "e":
                guard let last = model.lastQuestion else { NSSound.beep(); return true }
                model.edit(last)
                return true
            case "n":
                desk.isSearching = false
                desk.newChat()
                return true
            case "p":
                desk.pinned.toggle()
                return true
            case "w":
                close()
                return true
            default: return EditCommands.perform(event)
            }
        }
        // Typing goes to the field, wherever the last click left the cursor.
        if editor == nil, flags.isSubset(of: .shift), !chars.isEmpty, model.editing == nil, let field = Self.field(in: panel.contentView) {
            panel.makeFirstResponder(field)
            field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        }
        return false
    }

    /// The list of chats comes or goes, and stays so the next time.
    private func toggleList() {
        if desk.isSearching { desk.endSearch() }
        access.settings.aiShowsChats.toggle()
    }

    static func textSize(for chars: String, from size: AITextSize) -> AITextSize? {
        switch chars {
        case "+", "=": size.step(1)
        case "-", "_": size.step(-1)
        case "0": .standard
        default: nil
        }
    }

    /// Focused at once rather than through SwiftUI, or the first letter would be lost.
    private static func field(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        // The last one: the search field, when it's there, comes before it.
        return view.subviews.reversed().lazy.compactMap(field(in:)).first
    }
}

/// What the keys do to the view: turn pages, and put the cursor in the field.
final class AnswerReader: ObservableObject {
    let focus = PanelFocus()
    @Published var focusRequest = 0
    let picked = PickedWords()
    /// Pages to scroll by, on or back.
    let pages = PassthroughSubject<Double, Never>()
    func turnPage(_ pages: Double) { self.pages.send(pages) }

    /// The size of the words is told for a moment after it was changed, also when it can't go further.
    @Published private(set) var tellsTextSize = false
    private var untell: DispatchWorkItem?
    func showTextSize() {
        untell?.cancel()
        tellsTextSize = true
        let work = DispatchWorkItem { [weak self] in self?.tellsTextSize = false }
        untell = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: work)
    }
}

// MARK: - View

/// The window: the conversations on the left, the picked one beside them.
struct AnswerDeskView: View {
    @ObservedObject var desk: AnswerDesk
    @ObservedObject var settings: AppSettings
    let access: AIAccess
    let tone: GlowTone
    let reader: AnswerReader

    init(desk: AnswerDesk, access: AIAccess, tone: GlowTone, reader: AnswerReader) {
        (self.desk, self.access, self.tone, self.reader) = (desk, access, tone, reader)
        settings = access.settings
    }

    var body: some View {
        HStack(spacing: 0) {
            // As it was left, also the last time.
            if settings.aiShowsChats {
                AnswerList(desk: desk, history: desk.history).frame(width: 200)
                Rectangle().fill(Color.primary.opacity(0.09)).frame(width: 1)
            }
            // Each has its own place in its text.
            AnswerView(desk: desk, model: desk.current, access: access, settings: settings, reader: reader).id(desk.current.id)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Moved by any empty space, as the translation panel is.
        .background(WindowDragArea())
        // Made for reading, over any window: less see-through than the shelf.
        .background(PanelBacking())
        .lightRim(cornerRadius: AnswerView.cornerRadius, tone: tone)
        .background(GlassBackground(cornerRadius: AnswerView.cornerRadius))
        .clipShape(RoundedRectangle(cornerRadius: AnswerView.cornerRadius, style: .continuous))
        .glassEdge(cornerRadius: AnswerView.cornerRadius)
        .overlay { AnswerRim(model: desk.current) }
        .overlay { ResizeEdges() }
    }
}

private struct AnswerRim: View {
    @ObservedObject var model: AnswerModel

    var body: some View { Color.clear.aiWorking(model.working, cornerRadius: AnswerView.cornerRadius).allowsHitTesting(false) }
}

private struct AnswerList: View {
    @ObservedObject var desk: AnswerDesk
    @ObservedObject var history: AnswerHistory

    @FocusState private var typing: Bool

    private var days: [(name: String, chats: [AnswerModel])] {
        let calendar = Calendar.current, today = calendar.startOfDay(for: Date())
        let groups = Dictionary(grouping: desk.found) { model in
            if model.isPinned { return "Pinned" }
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: model.used), to: today).day ?? 0
            return days <= 0 ? "Today" : days == 1 ? "Yesterday" : days < 7 ? "Last 7 days" : "Older"
        }
        return ["Pinned", "Today", "Yesterday", "Last 7 days", "Older"].compactMap { name in groups[name].map { (name, $0) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                // In the window's corner, as in the translation panel; it stays there while searching.
                QuietButton(symbol: "xmark", help: "Close (Esc)") { desk.close() }
                if desk.isSearching {
                    search.padding(.leading, 4)
                } else {
                    Text("Chats").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.quiet).padding(.leading, 4).allowsHitTesting(false)
                    Spacer(minLength: 0)
                    if !history.all.isEmpty { QuietButton(symbol: "magnifyingglass", help: "Search chats (⌘F)") { desk.isSearching = true } }
                    QuietButton(symbol: "square.and.pencil", help: "New chat (⌘N)") { desk.newChat() }
                }
            }
            .frame(height: 28)
            ScrollViewReader { list in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    let days = days
                    if days.isEmpty, desk.isSearching {
                        Text("No chats found").font(.system(size: 12)).foregroundStyle(.quiet).padding(.leading, 9).padding(.top, 4)
                    }
                    ForEach(days, id: \.name) { day in
                        Text(day.name).font(.system(size: 11, weight: .medium)).foregroundStyle(.faint)
                            .padding(.leading, 9).padding(.top, day.name == days.first?.name ? 0 : 8).frame(height: day.name == days.first?.name ? 16 : 24)
                        ForEach(day.chats) { model in
                            AnswerRow(model: model, on: model === desk.current, line: desk.query.isEmpty ? nil : desk.foundLine(in: model),
                                      pick: { desk.pick(model) }, pin: { desk.togglePin(model) }, remove: { desk.remove(model) })
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            // Walked through with the arrow keys, the one shown stays in sight.
            .onChange(of: desk.current.id) { withAnimation(.easeOut(duration: 0.15)) { list.scrollTo(desk.current.id) } }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 14)
        // Over the list, so nothing in it moves.
        .overlay(alignment: .bottom) {
            ZStack {
                if !history.removed.isEmpty {
                    HStack(spacing: 8) {
                        Text(history.removed.count == 1 ? "Chat removed" : "\(history.removed.count) chats removed").monospacedDigit().font(.system(size: 12)).foregroundStyle(.quiet)
                        Button("Undo") { _ = desk.undoRemove() }.buttonStyle(.plain).focusable(false)
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary).help("Undo (⌘Z)")
                    }
                    .padding(.horizontal, 13).frame(height: 30)
                    .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.18), value: history.removed.isEmpty)
            .padding(.bottom, 14)
        }
    }

    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.quiet)
            TextField("", text: $desk.query).textFieldStyle(.plain).focused($typing).prompt("Search chats", showing: desk.query.isEmpty).font(.system(size: 12))
            Button { desk.endSearch() } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(.quiet).frame(width: 20, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false).help("End search (Esc)").accessibilityLabel("End search")
        }
        .padding(.leading, 10).padding(.trailing, 4).frame(height: 28)
        .background(Capsule().fill(Color.field))
        .onAppear { DispatchQueue.main.async { typing = true } }
        .onChange(of: typing) { _, now in desk.typesQuery = now }
        .onDisappear { desk.typesQuery = false }
    }
}

private struct AnswerRow: View {
    @ObservedObject var model: AnswerModel
    let on: Bool
    /// Where a searched word is, when not in the title.
    var line: String?
    let pick: () -> Void
    let pin: () -> Void
    let remove: () -> Void
    @StateObject private var hovering = ViewState(false)

    /// What was done, when that is one of the ready-made things: its symbol at the end says it, and the line has room for what it's about.
    private var action: AIAction? { model.subjectLine.isEmpty ? nil : model.request.action }
    private var full: String { [model.title, model.subjectLine].filter { !$0.isEmpty }.joined(separator: " · ") }
    private var name: String { action == nil ? full : model.subjectLine }

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.system(size: 12.5, weight: on ? .semibold : .regular)).lineLimit(1).truncationMode(.tail)
                    if let line { Text(line).font(.system(size: 11)).foregroundStyle(.quiet).lineLimit(1).truncationMode(.tail) }
                }
                Spacer(minLength: 0)
                // Another one still being answered.
                if model.working, !on, !hovering.value { AISymbol(size: 10) }
                else if let action, !hovering.value { Image(systemName: action.symbol).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.quiet).frame(width: 14) }
                if model.isPinned, !hovering.value { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(.quiet) }
            }
            .padding(.leading, 9).padding(.trailing, hovering.value ? (model.isNew ? 28 : 52) : 9).frame(height: line == nil ? 30 : 42)
            .background {
                let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                if on { RaisedFill(shape: shape, dark: 0.09) } else { shape.fill(Color.primary.opacity(hovering.value ? 0.05 : 0)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false).help(full).accessibilityLabel(full)
        .accessibilityAddTraits(on ? .isSelected : [])
        .overlay(alignment: .trailing) {
            if hovering.value {
                HStack(spacing: 0) {
                    if !model.isNew {
                        Button(action: pin) {
                            Image(systemName: model.isPinned ? "pin.fill" : "pin").font(.system(size: 10, weight: .medium)).foregroundStyle(.quiet)
                                .frame(width: 24, height: 30).contentShape(Rectangle())
                        }
                        .help(model.isPinned ? "Unpin (⇧⌘P)" : "Pin: kept, first in the list (⇧⌘P)").accessibilityLabel(model.isPinned ? "Unpin" : "Pin")
                    }
                    Button(action: remove) {
                        Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.quiet)
                            .frame(width: 26, height: 30).contentShape(Rectangle())
                    }
                    .help("Remove from the list").accessibilityLabel("Remove")
                }
                .buttonStyle(.plain).focusable(false)
            }
        }
        .contextMenu {
            if !model.isNew { Button(model.isPinned ? "Unpin" : "Pin", action: pin) }
            Button("Remove", action: remove)
        }
        .onHover { hovering.value = $0 }
    }
}

/// One conversation.
struct AnswerView: View {
    let desk: AnswerDesk
    @ObservedObject var model: AnswerModel
    let access: AIAccess
    @ObservedObject var settings: AppSettings
    @ObservedObject var reader: AnswerReader
    @FocusState private var typing: Bool
    @StateObject private var dropping = ViewState(false)

    static let cornerRadius: CGFloat = 24

    var body: some View {
        VStack(spacing: 8) {
            AnswerHeader(desk: desk, model: model, settings: settings)
            // Over the answer it's told by the question itself.
            if !model.isChat, model.asksConsent { AnswerSource(request: model.request, line: model.subjectLine, store: access.store) }
            if model.asksConsent {
                consent
            } else {
                if model.isNew { AnswerStart(model: model, access: access) { desk.openSettings() } } else { AnswerThread(model: model, reader: reader, scale: scale).environment(\.pickedWords, reader.picked) }
                footer
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay {
            if dropping.value {
                RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.accentColor.opacity(0.08)))
                    .padding(8).allowsHitTesting(false).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: dropping.value)
        .overlay(alignment: .top) {
            if reader.tellsTextSize {
                Text(settings.aiTextSize == .largest ? "Text \(settings.aiTextSize.percent), the largest" : settings.aiTextSize == .smallest ? "Text \(settings.aiTextSize.percent), the smallest" : "Text \(settings.aiTextSize.percent)")
                    .font(.system(size: 12, weight: .semibold)).monospacedDigit().padding(.horizontal, 13).frame(height: 28)
                    .background(RaisedFill(shape: Capsule(), dark: 0.16)).background(PanelBacking().clipShape(Capsule()))
                    .padding(.top, 50).allowsHitTesting(false).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: reader.tellsTextSize)
        .overlay { PickedBar(picked: reader.picked, model: model) { desk.focusField() } }
        .onDrop(of: [ClipDrag.type, .fileURL, .image, .plainText], isTargeted: $dropping.value, perform: take)
        // Walking through the chats found, the cursor stays with the search.
        .onAppear { if !desk.isSearching { DispatchQueue.main.async { typing = true } } }
        .onChange(of: reader.focusRequest) { typing = true }
    }

    /// Clips dragged from the shelf, files, and pictures or text from other apps.
    private func take(_ providers: [NSItemProvider]) -> Bool {
        guard access.canAsk else { return false }
        for provider in providers {
            if ClipDrag.receive([provider], { id in if let item = access.store.item(withID: id) { model.attach(item) } }) { continue }
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { model.attach(files: [url]) } }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    DispatchQueue.main.async { model.attach { [data.flatMap { AnswerAttachment.picture($0) }.map { .success($0) } ?? .failure(.picture)] } }
                }
            } else {
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    if let text, !text.isEmpty { DispatchQueue.main.async { model.attach { [.success(.text(text))] } } }
                }
            }
        }
        typing = true
        return true
    }

    private var scale: Double { settings.aiTextSize.scale }

    private var consent: some View {
        VStack(spacing: 8) {
            Spacer()
            Text("Send \(model.noun) to \(model.source)?").font(.system(size: 15, weight: .semibold))
            Text((access.onDevice == .downloading ? "The model on this Mac isn't ready yet. " : "")
                 + "\(model.source) answers with your key, so what you ask about leaves this Mac. You're asked only once.")
                .font(.system(size: 13)).foregroundStyle(.quiet).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 340)
            HStack(spacing: 6) {
                PanelEnding(button: PanelButton(id: "agree", title: "Send") { model.agree() }, prominent: true, focus: reader.focus).fixedSize()
                if access.onDevice == .ready {
                    PanelEnding(button: PanelButton(id: "mac", title: "Keep on This Mac") { model.keepOnMac() }, prominent: false, focus: reader.focus).fixedSize()
                }
                PanelEnding(button: PanelButton(id: "decline", title: "Not Now") { desk.decline() }, prominent: false, focus: reader.focus).fixedSize()
            }
            .padding(.top, 8)
            Spacer()
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            // What is done with the answer stays right over the field, however long the answer is.
            if !model.isNew {
                // What is asked next at the left, what is taken away at the right, over the arrow that sends.
                HStack(spacing: 4) {
                    if notice == nil, !model.pageMissing { suggestions }
                    Spacer(minLength: 8)
                    QuietButton(symbol: "arrow.clockwise", help: "Ask again") { model.askAgain() }.disabled(model.working)
                    AnswerButtons(desk: desk, model: model)
                }
            }
            if let notice {
                Label(notice, systemImage: model.refusal == nil ? "clock" : "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(.quiet).padding(.leading, 8)
            } else if model.pageMissing {
                // In the place of the questions, which can't be asked of it.
                HStack(spacing: 6) {
                    SuggestionChip(title: "Try Again") { model.readAgain() }
                    SuggestionChip(title: "Open in Browser") { model.missingPages.forEach { NSWorkspace.shared.open($0) } }
                }
            } else if model.isNew {
                if model.offersAsks { suggestions } else if model.tellsOfAboutYou {
                    AboutYouLine { desk.openAboutYou() } close: { settings.aboutYouSeen = true }
                }
            }
            field
                .overlay(alignment: .top) {
                    // Its bottom edge just over the field.
                    ZStack {
                        if let prompts = model.prompts { PromptList(model: model, prompts: prompts) { desk.openSettings() }.transition(.opacity) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .alignmentGuide(.top) { $0[.bottom] + 8 }
                }
                .animation(.easeOut(duration: 0.12), value: model.prompts == nil)
                .onChange(of: model.field) { if model.promptIndex != 0, model.field.count < 2 || model.prompts.map({ model.promptIndex >= $0.count }) == true { model.promptIndex = 0 } }
        }
    }

    private var notice: String? { model.refusal ?? (model.goesWhenReady ? "Goes out as soon as what’s over it is read. Type on to hold it back." : nil) }

    /// In a narrow window the last ones give way.
    private var suggestions: some View {
        let all = model.suggestions
        return ViewThatFits(in: .horizontal) {
            ForEach(Array((0...min(all.count, 6)).reversed()), id: \.self) { suggestions(all.prefix($0)) }
        }
        .disabled(!model.canSuggest)
    }

    private func suggestions(_ all: ArraySlice<AISuggestion>) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(all), id: \.title) { suggestion in SuggestionChip(title: suggestion.title) { model.ask(suggestion) } }
        }
        .fixedSize()
    }

    private var isBlank: Bool { !model.hasQuestion }

    private var prompt: String {
        guard access.canAsk else { return "Set up AI in Settings to ask" }
        if model.pageMissing { return "Paste the page's text to ask about it…" }
        if model.quote != nil { return "Ask about this part…" }
        if model.attachments.contains(where: \.isReadable) { return "Ask about it, or just press Return…" }
        return model.isNew ? settings.aiPrompts.isEmpty ? "Ask anything…" : "Ask anything, or / for your prompts…" : model.isChat ? "Ask a follow-up…" : "Ask anything about \(model.noun)…"
    }

    private var field: some View {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            if let quote = model.quote { QuotedPart(words: quote) { model.quote = nil } }
            if !model.attachments.isEmpty || model.attaching > 0 {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(model.attachments) { item in AttachmentTile(attachment: item) { model.detach(item) } }
                        // A link shows by itself that it's being read.
                        if model.attaching > model.attachments.count(where: \.isReading) { ProgressView().controlSize(.small).frame(width: 48, height: 48) }
                    }
                        .padding(.top, 8).padding(.trailing, 8)
                }
                .scrollIndicators(.never).frame(height: 56).padding(.leading, 3)
            }
            line
        }
        .padding(.leading, 7).padding(.trailing, 6).padding(.bottom, 1)
        .background(shape.fill(Color.field))
        .aiRim(shape, glow: typing ? 0.38 : 0)
        .animation(.easeOut(duration: 0.18), value: typing)
        .contentShape(shape)
        .onTapGesture { typing = true }
    }

    /// What is typed, and under it what goes along, who answers, and what sends it.
    private var line: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("", text: $model.field, axis: .vertical)
                .textFieldStyle(.plain).tint(.brand).lineLimit(1...5).focused($typing)
                .prompt(prompt, showing: model.field.isEmpty)
                .font(.system(size: 13 * scale))
                .disabled(!access.canAsk)
                // In a low window the answer gives way, not the lines being typed.
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 7).padding(.top, 11).padding(.bottom, 5)
            HStack(spacing: 4) {
                AttachMenu(model: model, store: access.store, prompts: settings.aiPrompts, returned: desk.focusField).disabled(!access.canAsk)
                AIChooser(access: access, settings: settings, title: model.source, insteadOf: model.standsInFor, quiet: true, changed: { model.providerChanged() },
                          about: (model.knowsYou, { model.setKnowsYou($0) }, { desk.openAboutYou() }), openSettings: { desk.openSettings() })
                Spacer(minLength: 0)
                // One place for both, so nothing moves: stops an answer, sends what's typed.
                let stops = model.working && isBlank
                Button { stops ? model.stop() : model.submit() } label: {
                    Image(systemName: stops ? "stop.fill" : "arrow.up").font(.system(size: stops ? 9 : 11, weight: .bold)).foregroundStyle(!stops && isBlank ? Color.brandFill : .white)
                        .frame(width: 24, height: 24).background(Circle().fill(Color.brandFill.opacity(!stops && isBlank ? 0.2 : 1)))
                }
                // With nothing to send the arrow is orange on a wash: white, it was lost on a white field.
                .buttonStyle(.plain).focusable(false).disabled(!stops && isBlank)
                .help(stops ? "Stop (Esc)" : model.working ? "Ask after this answer (Return)" : "Ask (Return, ⇧Return for a new line)")
                .accessibilityLabel(stops ? "Stop" : "Ask")
            }
            .frame(height: 32)
        }
    }
}

/// Once, in a new chat: that answers can be made to fit.
private struct AboutYouLine: View {
    let open: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle").font(.system(size: 14, weight: .medium)).foregroundStyle(.quiet)
            Text("Say who you are and how you like your answers, once for all chats.").font(.system(size: 12.5)).lineLimit(1).minimumScaleFactor(0.9)
            Spacer(minLength: 8)
            SuggestionChip(title: "Set Up…", action: open)
            QuietButton(symbol: "xmark", help: "Don’t show this again", action: close)
        }
        .padding(.leading, 12).padding(.trailing, 6).frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
        .transition(.opacity)
    }
}

private struct AnswerHeader: View {
    @ObservedObject var desk: AnswerDesk
    @ObservedObject var model: AnswerModel
    @ObservedObject var settings: AppSettings

    var body: some View {
        HStack(spacing: 4) {
            // In the window's corner, where it is with the list too.
            if !settings.aiShowsChats { QuietButton(symbol: "xmark", help: "Close (Esc)") { desk.close() } }
            QuietButton(symbol: "sidebar.left", help: settings.aiShowsChats ? "Hide the chats (⌃⌘S)" : "Show the chats (⌃⌘S)") {
                if desk.isSearching { desk.endSearch() }
                settings.aiShowsChats.toggle()
            }
            if !settings.aiShowsChats { QuietButton(symbol: "square.and.pencil", help: "New chat (⌘N)") { desk.newChat() } }
            Text(model.title).font(.system(size: 14, weight: .semibold)).lineLimit(1).allowsHitTesting(false).padding(.leading, 4)
            Spacer(minLength: 8)
            QuietButton(symbol: desk.pinned ? "pin.fill" : "pin", help: desk.pinned ? "Unpin (⌘P)" : "Keep on screen after pasting (⌘P)", on: desk.pinned) {
                desk.pinned.toggle()
            }
        }
        // Its symbols in line with the text under them.
        .padding(.leading, settings.aiShowsChats ? 1 : -4)
        .frame(height: 28)
    }
}

/// Resizes the window from any edge or corner. The system's own corner handles are mostly
/// outside the round corners, where there's nothing to press.
private struct ResizeEdges: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Handle() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Handle: NSView {
        private struct Edges: OptionSet {
            let rawValue: Int
            static let left = Edges(rawValue: 1), right = Edges(rawValue: 2), top = Edges(rawValue: 4), bottom = Edges(rawValue: 8)
        }

        private var start: (mouse: NSPoint, frame: NSRect, edges: Edges)?
        private var showsCursor = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        /// The edges at a point of this view: thin along the sides, larger in the corners.
        private func edges(at point: NSPoint) -> Edges {
            guard bounds.contains(point) else { return [] }
            let y = isFlipped ? bounds.height - point.y : point.y
            func near(_ reach: CGFloat) -> Edges {
                var edges: Edges = []
                if point.x < reach { edges.insert(.left) } else if point.x > bounds.width - reach { edges.insert(.right) }
                if y < reach { edges.insert(.bottom) } else if y > bounds.height - reach { edges.insert(.top) }
                return edges
            }
            let corner = near(16)
            let isCorner = !corner.isDisjoint(with: [.left, .right]) && !corner.isDisjoint(with: [.top, .bottom])
            return isCorner ? corner : near(5)
        }

        // Everything inside the edges goes to what's under this view.
        override func hitTest(_ point: NSPoint) -> NSView? {
            edges(at: superview.map { convert(point, from: $0) } ?? point).isEmpty ? nil : self
        }

        // Tracked by hand: cursor rectangles only work in the active app's windows.
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved], owner: self))
        }

        override func mouseMoved(with event: NSEvent) { showCursor(edges(at: convert(event.locationInWindow, from: nil))) }
        override func mouseExited(with event: NSEvent) { if start == nil { showCursor([]) } }

        private func showCursor(_ edges: Edges) {
            let position: NSCursor.FrameResizePosition? = switch edges {
            case .left: .left
            case .right: .right
            case .top: .top
            case .bottom: .bottom
            case [.left, .top]: .topLeft
            case [.right, .top]: .topRight
            case [.left, .bottom]: .bottomLeft
            case [.right, .bottom]: .bottomRight
            default: nil
            }
            if let position { NSCursor.frameResize(position: position, directions: .all).set() } else if showsCursor { NSCursor.arrow.set() }
            showsCursor = position != nil
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            start = (NSEvent.mouseLocation, window.frame, edges(at: convert(event.locationInWindow, from: nil)))
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let start else { return }
            let mouse = NSEvent.mouseLocation, least = AnswerWindow.minSize
            let across = mouse.x - start.mouse.x, up = mouse.y - start.mouse.y
            // The opposite edge stays where it is.
            var frame = start.frame
            if start.edges.contains(.right) { frame.size.width = max(frame.width + across, least.width) }
            if start.edges.contains(.left) {
                frame.size.width = max(frame.width - across, least.width)
                frame.origin.x = start.frame.maxX - frame.width
            }
            if start.edges.contains(.top) { frame.size.height = max(frame.height + up, least.height) }
            if start.edges.contains(.bottom) {
                frame.size.height = max(frame.height - up, least.height)
                frame.origin.y = start.frame.maxY - frame.height
            }
            window.setFrame(frame, display: true)
        }

        override func mouseUp(with event: NSEvent) {
            start = nil
            showCursor(edges(at: convert(event.locationInWindow, from: nil)))
        }
    }
}

private struct AnswerButtons: View {
    let desk: AnswerDesk
    @ObservedObject var model: AnswerModel

    var body: some View {
        Group {
            PanelBarButton(title: "Copy", key: "⌘C", showsKey: true, help: "Copy the answer and keep it as a clip (⌘C)") { desk.copyAnswer() }
                .modifier(TellsCopied(mark: desk.copied))
            PanelBarButton(title: "Paste", key: "⌘↩", prominent: true, help: "Paste into the app (⌘Return, ⇧⌘Return without formatting)") { desk.pasteAnswer() }
        }
        .disabled(!model.canUse)
    }
}

/// What the answer is about, on one line.
private struct AnswerSource: View {
    let request: AnswerRequest
    let line: String
    let store: ClipStore

    var body: some View {
        HStack(spacing: 8) {
            mark
            Text(line).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        // The window is moved by it; only the arrow is a button.
        .allowsHitTesting(false)
        .padding(.trailing, request.link == nil ? 0 : 26)
        .overlay(alignment: .trailing) {
            if let link = request.link {
                QuietButton(symbol: "arrow.up.right", help: "Open in the browser") { NSWorkspace.shared.open(link) }.padding(.trailing, -6)
            }
        }
        .font(.system(size: 12)).foregroundStyle(.quiet)
        .padding(.horizontal, 8).frame(height: 24)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 1).padding(.horizontal, 8) }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var mark: some View {
        if let link = request.link {
            SiteIcon(link: link, size: 16)
        } else if request.items.count == 1, let item = request.items.first, item.isImage, let url = store.pictureURL(for: item),
           let picture = FileThumbnails.image(at: url.path, maxPixels: 120) {
            Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill).frame(width: 30, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        } else if request.items.count == 1, request.items[0].isImage {
            Image(systemName: "photo").font(.system(size: 11, weight: .medium))
        } else if request.items.count == 1, let item = request.items.first, let icon = AppTint.icon(for: item) {
            Image(nsImage: icon).resizable().frame(width: 16, height: 16)
        } else {
            Image(systemName: request.items.count > 1 ? "square.stack" : "text.quote").font(.system(size: 11, weight: .medium))
        }
    }
}

/// The answer and the changes asked for after it, read like a conversation.
private struct AnswerThread: View {
    @ObservedObject var model: AnswerModel
    let reader: AnswerReader
    let scale: Double
    /// How far down the conversation was when its words changed size: what was being read stays in sight.
    @StateObject private var keeps = ViewState<Double?>(nil)
    @StateObject private var position = ViewState(ScrollPosition(edge: .top))
    @StateObject private var place = ViewState(Place())
    /// Where the last question is, from the top of the conversation.
    @StateObject private var questionTop = ViewState(CGFloat(0))
    /// The newest answer is being kept in sight; until the user scrolls.
    @StateObject private var following = ViewState(false)
    /// The question being changed that was brought into view.
    @StateObject private var shownEdit = ViewState<UUID?>(nil)
    @Environment(\.pickedWords) private var picked

    private struct Place: Equatable {
        var offset: CGFloat = 0, page: CGFloat = 0, height: CGFloat = 0
        var above: Bool { offset > 1 }
        var below: Bool { height - offset - page > 1 }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                let edited = model.editing.flatMap { editing in model.turns.firstIndex { $0.id == editing.id } } ?? .max
                ForEach(Array(model.turns.enumerated()), id: \.element.id) { i, turn in
                    // What gives way to the new answer is dimmed while the question is changed.
                    row(turn, last: turn.id == model.turns.last?.id, isEdited: i == edited, fades: i >= edited, gone: i > edited)
                }
                // Typed meanwhile: they go out one by one.
                ForEach(model.queued) { bubble($0).opacity(0.45).frame(maxWidth: .infinity, alignment: .trailing) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .coordinateSpace(.named("thread"))
            // The empty part under a short answer moves the window too.
            .frame(minHeight: place.value.page, alignment: .top)
            .background(WindowDragArea())
        }
        .scrollIndicators(.never)
        .scrollPosition($position.value)
        .onScrollGeometryChange(for: Place.self) { Place(offset: $0.contentOffset.y, page: $0.containerSize.height, height: $0.contentSize.height) } action: { _, new in
            if new.offset != place.value.offset || new.page != place.value.page { picked?.clear() }
            let grew = new.height != place.value.height || new.page != place.value.page
            place.value = new
            if grew, let share = keeps.value {
                keeps.value = nil
                let y = min(max(share * new.height, 0), max(new.height - new.page, 0))
                DispatchQueue.main.async { position.value.scrollTo(y: y) }
            } else if grew { follow() }
        }
        .onScrollPhaseChange { _, phase in if phase == .interacting || phase == .tracking { following.value = false } }
        // It fades out only at an edge with more past it, so the first and last lines are never dimmed.
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(place.value.above ? 0.08 : 1), .black], startPoint: .top, endPoint: .bottom).frame(height: 20)
                Color.black
                LinearGradient(colors: [.black, .black.opacity(place.value.below ? 0.08 : 1)], startPoint: .top, endPoint: .bottom).frame(height: 26)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onReceive(reader.pages) { pages in
            following.value = false
            let here = place.value
            let y = min(max(here.offset + here.page * 0.85 * pages, 0), max(here.height - here.page, 0))
            withAnimation(.easeOut(duration: 0.18)) { position.value.scrollTo(y: y) }
        }
        .onChange(of: scale) {
            // While the newest answer is followed, it stays followed.
            if !following.value, place.value.height > 0 { keeps.value = place.value.offset / place.value.height }
        }
        .onAppear { following.value = model.turns.count > 1 }
        .onChange(of: model.editing?.id) {
            following.value = false
            shownEdit.value = nil
            picked?.clear()
        }
        .onChange(of: model.turns.last?.id) {
            following.value = model.turns.count > 1
            if following.value { follow() } else { position.value.scrollTo(edge: .top) }
        }
    }

    @ViewBuilder private func row(_ turn: AnswerModel.Turn, last: Bool, isEdited: Bool, fades: Bool, gone: Bool) -> some View {
        if model.asked(turn) != nil || !turn.attachments.isEmpty {
            Group {
                if isEdited {
                    QuestionEdit(model: model, turn: turn, scale: scale)
                        // The question may be out of sight, over a long answer or half past the edge: it comes into view.
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("thread")) } action: { old, new in
                            // Once as it opens and as it grows, not while the user scrolls.
                            guard shownEdit.value != turn.id || old.height != new.height else { return }
                            shownEdit.value = turn.id
                            guard new.minY < place.value.offset + 6 || new.maxY > place.value.offset + place.value.page - 20 else { return }
                            // Not where `follow` stops: going there again, after AppKit scrolled along with a selection, does nothing.
                            let y = max(new.minY - 8, 0)
                            DispatchQueue.main.async { position.value.scrollTo(y: y) }
                        }
                } else {
                    AskedQuestion(canEdit: model.asked(turn) != nil && !model.working && model.canType, copy: model.asked(turn) == nil ? nil : { model.copyQuestion(turn) }) { model.edit(turn) } question: { bubble(turn) }
                        .opacity(gone ? 0.35 : 1)
                }
            }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("thread")).minY } action: { if last { questionTop.value = $0 } }
        }
        said(turn, last: last).opacity(fades ? 0.35 : 1).allowsHitTesting(!fades)
    }

    @ViewBuilder private func said(_ turn: AnswerModel.Turn, last: Bool) -> some View {
        if last, model.working {
            if model.writing { LiveAnswer(live: model.live, markdown: { model.isMarkdown(turn, written: $0) }, scale: scale) } else {
                AIWaiting()
                SlowAnswer(live: model.live, model: model)
            }
        } else if last, let failure = model.failure {
            AnswerFailed(message: failure, model: model)
        } else if turn.answer.isEmpty {
            HStack(spacing: 10) {
                Text("Stopped.").font(.system(size: 13)).foregroundStyle(.quiet)
                Button("Ask Again") { model.askAgain() }.buttonStyle(SettingsButtonStyle())
            }
        } else {
            AnswerDone(turn: turn, last: last, model: model, scale: scale)
        }
    }

    private func bubble(_ turn: AnswerModel.Turn) -> some View {
        VStack(alignment: .trailing, spacing: 5) {
            if model.opens(turn) { AskedMaterial(model: model, scale: scale) }
            AskedAttachments(all: turn.attachments, scale: scale)
            if let question = model.asked(turn) {
                VStack(alignment: .leading, spacing: 4) {
                    if let quote = turn.quote {
                        Text(quote.split(whereSeparator: \.isWhitespace).joined(separator: " ")).font(.system(size: 11.5 * scale)).foregroundStyle(.quiet).lineLimit(1).truncationMode(.tail)
                            .padding(.leading, 8)
                            .overlay(alignment: .leading) { Capsule().fill(Color.primary.opacity(0.22)).frame(width: 2) }
                            .help(quote)
                    }
                    Text(question).font(.system(size: 12.5 * scale, weight: .medium)).textSelection(.enabled)
                }
                    .padding(.horizontal, 13).padding(.vertical, 6)
                    // Quiet and without colour: only the field wears AI's.
                    .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Color.primary.opacity(0.08)))
                    .frame(maxWidth: 380 * scale, alignment: .trailing)
            }
        }
    }

    /// Scrolls along with a later answer, but never past its question, so it's read from its start.
    /// The first one stays at its beginning.
    private func follow() {
        guard following.value else { return }
        DispatchQueue.main.async {
            let y = max(min(place.value.height - place.value.page, questionTop.value - 6), 0)
            if following.value, abs(y - place.value.offset) > 0.5 { position.value.scrollTo(y: y) }
        }
    }
}

/// Why there's no answer, and the ways on.
struct AnswerFailed: View {
    let message: String
    @ObservedObject var model: AnswerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(message, systemImage: "exclamationmark.circle").font(.system(size: 13)).foregroundStyle(.quiet)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button("Try Again") { model.retry() }
                if let page = model.unreadPage { Button("Open in Browser") { NSWorkspace.shared.open(page) } }
                if let service = model.offersKey { Button("Use \(service.title)") { model.retry(withKey: true) } }
                if model.offersMac { Button("Answer on This Mac") { model.answerHere() } }
            }
            .buttonStyle(SettingsButtonStyle())
        }
        .padding(.vertical, 4)
    }
}

/// A question, with a pencil beside it under the pointer. Its room is always there, so nothing moves.
private struct AskedQuestion<Question: View>: View {
    let canEdit: Bool
    var copy: (() -> Void)?
    let edit: () -> Void
    @ViewBuilder let question: Question
    @StateObject private var hovering = ViewState(false)
    @StateObject private var copied = ViewState(false)

    var body: some View {
        // Beside the question, which is under what it's about.
        HStack(alignment: .bottom, spacing: 0) {
            QuietButton(symbol: copied.value ? "checkmark" : "doc.on.doc", help: "Copy this question") {
                copy?()
                copied.value = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied.value = false }
            }
            .opacity(copy != nil && hovering.value ? 1 : 0).allowsHitTesting(copy != nil && hovering.value).accessibilityHidden(copy == nil)
            QuietButton(symbol: "pencil", help: "Edit this question (⌘E for the last one)", action: edit)
                .opacity(canEdit && hovering.value ? 1 : 0).allowsHitTesting(canEdit && hovering.value).accessibilityHidden(!canEdit).padding(.trailing, 4)
            question
        }
        .contentShape(Rectangle())
        .onHover { hovering.value = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering.value)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// What went along with a question: texts as cards that open, the rest side by side.
private struct AskedAttachments: View {
    let all: [AnswerAttachment]
    let scale: Double

    private func words(_ one: AnswerAttachment) -> String? { if case .text(let text) = one.content { text } else { nil } }

    var body: some View {
        let others = all.filter { words($0) == nil }
        if !others.isEmpty { HStack(spacing: 6) { ForEach(others.prefix(4)) { AttachmentTile(attachment: $0, height: 84) }
            if others.count > 4 {
                Text("+\(others.count - 4)").font(.system(size: 13, weight: .semibold)).foregroundStyle(.quiet).padding(.horizontal, 6)
                    .help(others.dropFirst(4).map(\.name).joined(separator: "\n"))
            }
        } }
        ForEach(all.filter { words($0) != nil }) { AskedText(text: words($0) ?? "", scale: scale) }
    }
}

/// A question being changed, in its own place.
private struct QuestionEdit: View {
    @ObservedObject var model: AnswerModel
    let turn: AnswerModel.Turn
    let scale: Double
    private enum Place { case text, words }
    @FocusState private var place: Place?
    private var typing: Bool { place != nil }

    private var text: Binding<String> { Binding { model.editing?.text ?? "" } set: { model.editing?.text = $0 } }
    private var words: Binding<String> { Binding { model.editing?.words ?? "" } set: { model.editing?.words = $0 } }
    private var isEmpty: Bool { words.wrappedValue.allSatisfy(\.isWhitespace) || model.editing?.text?.allSatisfy(\.isWhitespace) == true }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        VStack(alignment: .trailing, spacing: 5) {
            let editsText = model.editing?.text != nil
            if model.opens(turn), !editsText { AskedMaterial(model: model, scale: scale) }
            AskedAttachments(all: turn.attachments.filter { if case .text = $0.content { !editsText || model.opens(turn) } else { true } }, scale: scale)
            VStack(alignment: .leading, spacing: 6) {
                if let text = model.editing?.text {
                    Text("Text").font(.system(size: 11, weight: .medium)).foregroundStyle(.quiet)
                    TextEditor(text: self.text).textEditorStyle(.plain).scrollContentBackground(.hidden).scrollIndicators(.never).tint(.brand)
                        .font(.system(size: 12.5 * scale)).focused($place, equals: .text)
                        // The editor's own margin, so its words are in line with the question's.
                        .padding(.leading, -5)
                        .frame(height: min(max(AskedText.height(text + " ", size: 12.5 * scale, width: 400 * scale), 18 * scale) + 4, 150 * scale))
                        .accessibilityLabel("Text it's about")
                    Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 1)
                    Text("Question").font(.system(size: 11, weight: .medium)).foregroundStyle(.quiet)
                }
                TextField("", text: words, axis: .vertical).textFieldStyle(.plain).tint(.brand).labelsHidden()
                    .font(.system(size: 13 * scale)).lineLimit(1...8).focused($place, equals: .words).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Text("Replaces what follows").font(.system(size: 11)).foregroundStyle(.quiet).help("⌘Z brings it back")
                    Spacer(minLength: 0)
                    SuggestionChip(title: "Cancel") { model.cancelEdit() }.help("Leave it as it was (Esc)")
                    Button { model.sendEdit() } label: {
                        Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)).foregroundStyle(isEmpty ? Color.brandFill : .white)
                            .frame(width: 24, height: 24).background(Circle().fill(Color.brandFill.opacity(isEmpty ? 0.2 : 1)))
                    }
                    .buttonStyle(.plain).focusable(false).disabled(isEmpty).help(model.editing?.inText == true ? "Ask again with these words (⌘Return)" : "Ask again with these words (Return)").accessibilityLabel("Ask")
                }
            }
            .padding(.leading, 13).padding(.trailing, 7).padding(.top, 9).padding(.bottom, 6)
            .background(shape.fill(Color.field))
            .aiRim(shape, glow: typing ? 0.38 : 0)
            .frame(maxWidth: 440 * scale)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .onAppear { DispatchQueue.main.async { place = .words } }
        .onChange(of: place) {
            model.typesEdit = place != nil
            // At the end, not with all of it selected: one key would take the question away.
            if place == .words {
                DispatchQueue.main.async {
                    guard let editor = NSApp.windows.lazy.filter({ $0 is AnswerPanel }).compactMap({ $0.firstResponder as? NSTextView }).first(where: { $0.isFieldEditor && $0.string == words.wrappedValue }) else { return }
                    editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                }
            }
            if let place, model.editing != nil, model.editing?.inText != (place == .text) { model.editing?.inText = place == .text }
        }
        .onChange(of: model.editing?.inText) { if let inText = model.editing?.inText { place = inText ? .text : .words } }
        .onDisappear { model.typesEdit = false }
    }
}

/// The part of an answer a question is about, over the field.
private struct QuotedPart: View {
    let words: String
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(words.split(whereSeparator: \.isWhitespace).joined(separator: " ")).font(.system(size: 12)).foregroundStyle(.quiet)
                .lineLimit(2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Capsule().fill(Color.primary.opacity(0.22)).frame(width: 2.5) }
            Spacer(minLength: 0)
            QuietButton(symbol: "xmark", help: "Ask about all of it instead", action: remove)
        }
        .padding(.leading, 6).padding(.top, 8)
        .accessibilityElement(children: .contain).accessibilityLabel("About this part")
    }
}

/// Under words picked in an answer: ask about them, or copy them. There only while they are.
private struct PickedBar: View {
    @ObservedObject var picked: PickedWords
    let model: AnswerModel
    let focusField: () -> Void
    @StateObject private var copied = ViewState(false)
    private static let size = CGSize(width: 193, height: 32)

    private func middle(_ words: CGRect, in height: CGFloat) -> CGFloat {
        let lowest = height - 108 - Self.size.height / 2, below = words.maxY + 6 + Self.size.height / 2
        // Of a long part that fills the window, over its end.
        return below <= lowest ? below : max(words.minY - 6 - Self.size.height / 2, words.minY < 90 ? lowest : 0)
    }

    var body: some View {
        GeometryReader { space in
            let frame = space.frame(in: .global)
            if let pick = picked.pick, model.canType {
                HStack(spacing: 0) {
                    PickedButton(width: 128) {
                        model.quote = pick.words
                        picked.drop()
                        focusField()
                    } label: {
                        HStack(spacing: 5) {
                            AISymbol(size: 11)
                            Text("Ask about this")
                        }
                    }
                    Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1, height: 16)
                    PickedButton(width: 64) {
                        guard !copied.value else { return }
                        model.copy(AnswerCopy(pick.words, markdown: false))
                        copied.value = true
                        // Seen before it goes.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                            copied.value = false
                            if picked.pick == pick { picked.drop() }
                        }
                    } label: { if copied.value { Image(systemName: "checkmark").foregroundStyle(.good).accessibilityLabel("Copied") } else { Text("Copy") } }
                }
                .clipShape(Capsule())
                .font(.system(size: 12.5, weight: .medium)).buttonStyle(.plain).focusable(false)
                .frame(width: Self.size.width, height: Self.size.height)
                .background(RaisedFill(shape: Capsule(), dark: 0.16)).background(PanelBacking().clipShape(Capsule()))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                .pointerStyle(.default)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { picked.bar = $0 }
                // Below the words, or above them where the field is in the way; never past the window's sides.
                .position(x: min(max(pick.place.midX - frame.minX, Self.size.width / 2 + 12), space.size.width - Self.size.width / 2 - 12),
                          y: middle(pick.place.offsetBy(dx: 0, dy: -frame.minY), in: space.size.height))
                .transition(.opacity)
            }
        }
        // The words are somewhere else then.
        .onGeometryChange(for: CGSize.self) { $0.size } action: { old, new in if old != new { picked.clear() } }
        .animation(.easeOut(duration: 0.12), value: picked.pick == nil)
    }
}

private struct PickedButton<Label: View>: View {
    let width: CGFloat
    let action: () -> Void
    @ViewBuilder let label: Label
    @StateObject private var hovering = ViewState(false)

    var body: some View {
        Button(action: action) {
            label.lineLimit(1).fixedSize().frame(width: width, height: 32)
                .background(Color.primary.opacity(hovering.value ? 0.08 : 0)).contentShape(Rectangle())
        }
        .onHover { hovering.value = $0 }
    }
}

/// Said when a service keeps the user waiting, with a way out.
struct SlowAnswer: View {
    @ObservedObject var live: AnswerText
    let model: AnswerModel

    var body: some View {
        if live.isReading {
            Text("Reading the page…").font(.system(size: 13)).foregroundStyle(.quiet).transition(.opacity)
        } else if live.waited > 0 {
            VStack(alignment: .leading, spacing: 9) {
                Text("\(model.source == "On this Mac" ? "This Mac" : model.source) is taking longer than usual · \(live.waited) s")
                    .font(.system(size: 13)).monospacedDigit().foregroundStyle(.quiet)
                HStack(spacing: 6) {
                    if model.offersFast { Button("Switch to Fast") { model.useFast() }.help("From now on. Pick Thorough again under the name at the top") }
                    if model.offersMac { Button("Answer on This Mac") { model.answerHere() } }
                    if let service = model.offersReader { Button("Use \(service.title)") { model.readWithService() } }
                }
                .buttonStyle(SettingsButtonStyle())
            }
            .transition(.opacity)
        }
    }
}

/// A finished answer. What can be done with the last one is over the field; each can be copied by itself, under the
/// pointer. The room for that is always there, so nothing moves.
private struct AnswerDone: View {
    let turn: AnswerModel.Turn
    let last: Bool
    let model: AnswerModel
    let scale: Double
    @StateObject private var hovering = ViewState(false)
    @StateObject private var copied = ViewState(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if turn.isAside {
                // Quieter than the text itself, which is what Paste and Copy take.
                HStack(alignment: .top, spacing: 8) {
                    AISymbol(size: 11 * scale).frame(height: 17 * scale)
                    AnswerWords(text: turn.answer, markdown: true, scale: scale * 13 / 14, quiet: true) { model.copy($0) }.equatable()
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.primary.opacity(0.05)))
            } else {
                AnswerWords(text: turn.answer, markdown: model.isMarkdown(turn), scale: scale) { model.copy($0) }.equatable()
            }
            HStack(spacing: 0) {
                if hovering.value {
                    QuietButton(symbol: copied.value ? "checkmark" : "doc.on.doc", help: "Copy this answer") {
                        model.copy(model.copyable(turn))
                        copied.value = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied.value = false }
                    }
                }
                if last || hovering.value {
                    if turn.isCut == true {
                        Text(turn.brokeOff.map { "Cut off: \($0) stopped answering" } ?? "Cut off by the service before its end").font(.system(size: 11.5)).foregroundStyle(.quiet).padding(.leading, 4)
                    }
                    if last, turn.brokeOff != nil, let other = model.backupName {
                        CapsuleButton(title: "Ask \(other)", help: "Ask the same again, this time \(other)") { model.askAgain() }.padding(.leading, 6)
                    }
                    if turn.stopped { Text("Stopped").font(.system(size: 11.5)).foregroundStyle(.quiet).padding(.leading, 4) }
                }
            }
            .frame(height: 26).padding(.leading, -7)
        }
        .contentShape(Rectangle())
        .onHover { hovering.value = $0 }
    }
}

struct LiveAnswer: View {
    @ObservedObject var live: AnswerText
    /// Asked anew as it grows: whether it's a table only shows after a line or two.
    let markdown: (String) -> Bool
    let scale: Double

    var body: some View { AnswerWords(text: live.text, markdown: markdown(live.text), scale: scale) { _ in } }
}
