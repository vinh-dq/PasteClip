import AppKit
import Combine
import PasteClipCore
import SwiftUI

/// One thing to click in the card panel. The view draws them and the arrow keys walk them, from
/// the same rows, so what's drawn and what the keys reach can't differ.
struct PanelButton: Identifiable {
    let id: String
    var title: String
    var symbol: String?
    /// Its key, shown while ⌘ is held.
    var key: String?
    var color: Color?
    var on = false
    let perform: () -> Void
}

/// What the card panel does outside itself.
struct CardPanelActions {
    var paste: ([ClipItem], Bool) -> Void = { _, _ in }
    var copy: ([ClipItem]) -> Void = { _ in }
    var preview: (ClipItem) -> Void = { _ in }
    var edit: (ClipItem) -> Void = { _ in }
    var rename: (ClipItem) -> Void = { _ in }
    var delete: ([ClipItem]) -> Void = { _ in }
    var note: ([ClipItem]) -> Void = { _ in }
    var float: ([ClipItem]) -> Void = { _ in }
    /// Translates a picture where its text is.
    /// Translates the clips, or the selected text, into a language in the translation panel; with AI
    /// if the last is true, else with the service chosen in Settings.
    var translate: ([ClipItem], String?, String, Bool) -> Void = { _, _, _, _ in }
    var translateImage: (ClipItem, String) -> Void = { _, _ in }
    /// Opens the answer window; the panel's work is done.
    var answer: (AnswerRequest) -> Void = { _ in }
    var openSettings: () -> Void = {}
    /// The AI window, for something else than this.
    var openChats: () -> Void = {}
    var close: () -> Void = {}
}

/// Which button the arrow keys are on, and whether the keys are shown. Apart from the models, so
/// the buttons of the card panel and of an answer window are the same.
final class PanelFocus: ObservableObject {
    @Published var highlighted: String?
    @Published var showsKeys = false
}

/// The one panel for a card: what can be done with the clip, and what AI can do with it. Answers open in a window of their own.
final class CardPanelModel: ObservableObject {
    enum Screen: Equatable { case home, more, newPrompt, newBoard }

    let settings: AppSettings
    let store: ClipStore
    let access: AIAccess
    let focus = PanelFocus()
    private var subscriptions = Set<AnyCancellable>()
    var actions = CardPanelActions()

    @Published private(set) var screen = Screen.home
    /// The clips it's about, looked up again as they change (pinned, renamed); empty for selected text.
    @Published private(set) var items: [ClipItem] = []
    /// Text selected in another app, when it's not about clips.
    @Published private(set) var selectedText: String?
    @Published var field = ""
    @Published var secondField = ""
    /// Bumped to put the cursor in the field.
    @Published private(set) var focusRequest = 0
    /// Bumped to take it out again.
    @Published private(set) var blurRequest = 0

    init(access: AIAccess) {
        self.access = access
        store = access.store
        settings = access.settings
        store.$items.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refresh() }.store(in: &subscriptions)
        access.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
    }

    // MARK: - Opening

    func open(_ items: [ClipItem], text: String?, typing: Bool) {
        focusPending = false
        self.items = items
        selectedText = text
        access.refresh()
        field = ""
        focus.highlighted = nil
        focus.showsKeys = false
        screen = text == nil ? .home : .more
        if typing, showsAI, canAsk { focusField() }
        if canAsk { settings.aiHintSeen = true }
        if showsAI { access.prepare(for: items) }
    }

    private func refresh() {
        guard !items.isEmpty else { return }
        let current = items.compactMap { store.item(withID: $0.id) }
        if current.isEmpty { return actions.close() }
        if current != items { items = current }
    }

    func focusField() {
        focusPending = true
        focusRequest += 1
    }

    /// Whether a field that has just appeared should take the cursor. Asked once.
    func takeFocus() -> Bool {
        defer { focusPending = false }
        return focusPending
    }

    private var focusPending = false
    func leaveField() { blurRequest += 1 }

    // MARK: - What it's about

    var several: Bool { items.count > 1 }

    /// Whether AI has anything to go on: a link or a file is only an address or a name.
    var showsAI: Bool { settings.aiEnabled && (selectedText != nil || AIAccess.canAsk(about: items)) }

    private var subject: AIAction.Subject {
        if several { return .several }
        return items.first?.isImage == true ? .image : .text
    }

    var noun: String {
        if selectedText != nil { return "this text" }
        return several ? "these clips" : subject == .image ? "this picture" : "this clip"
    }

    private var translatable: Bool {
        selectedText != nil || items.contains { $0.isImage || $0.translatableText?.isEmpty == false }
    }

    var setup: AIAccess.Setup { access.setup }
    var canAsk: Bool { access.canAsk }

    // MARK: - Buttons

    var tiles: [PanelButton] {
        var tiles = [
            PanelButton(id: "paste", title: several ? "Paste \(items.count)" : "Paste", symbol: "doc.on.clipboard", key: "↩") { [weak self] in
                self.map { $0.actions.paste($0.items, false) }
            },
            PanelButton(id: "plain", title: "Plain text", symbol: "textformat", key: "\(settings.plainTextModifier.symbol)↩") { [weak self] in
                self.map { $0.actions.paste($0.items, true) }
            },
            PanelButton(id: "copy", title: "Copy", symbol: "doc.on.doc", key: "⌘C") { [weak self] in self.map { $0.actions.copy($0.items) } },
        ]
        if !several, let item = items.first {
            tiles.append(PanelButton(id: "preview", title: "Preview", symbol: "eye", key: "Space") { [weak self] in self?.actions.preview(item) })
        }
        return tiles
    }

    /// Every ready-made action and saved prompt.
    var asks: [PanelButton] {
        AIAction.all(for: subject).map { action in
            PanelButton(id: "ai-" + action.rawValue, title: action.title, symbol: action.symbol, key: action.key) { [weak self] in self?.ask(action) }
        } + settings.aiPrompts.enumerated().map { i, prompt in
            PanelButton(id: "prompt-\(prompt.id)", title: prompt.name, symbol: "star", key: i < 9 ? "\(i + 1)" : nil) { [weak self] in
                self?.ask(prompt.name, prompt.text)
            }
        }
    }

    var chips: [PanelButton] {
        Array(asks.prefix(3)) + [PanelButton(id: "more", title: "More", color: .accentColor) { [weak self] in self?.show(.more) }]
    }

    var newPrompt: PanelButton {
        PanelButton(id: "new-prompt", title: "New prompt…", symbol: "plus", color: .accentColor) { [weak self] in
            self?.field = ""
            self?.secondField = ""
            self?.show(.newPrompt)
            self?.focusField()
        }
    }

    var languages: [PanelButton] {
        guard translatable else { return [] }
        return settings.translationTargets.map { language in
            PanelButton(id: "to-" + language, title: Translator.shortName(of: language)) { [weak self] in self?.translate(into: language) }
        }
    }

    var boards: [PanelButton] {
        guard !items.isEmpty else { return [] }
        return store.pinboards.map { board in
            let on = items.allSatisfy { $0.pinboardID == board.id }
            return PanelButton(id: "pin-\(board.id)", title: board.name, color: board.color, on: on) { [weak self] in
                guard let self else { return }
                self.items.forEach { self.store.setPinboard($0, on ? nil : board) }
            }
        } + [PanelButton(id: "new-board", title: "", symbol: "plus") { [weak self] in
            self?.field = ""
            self?.show(.newBoard)
            self?.focusField()
        }]
    }

    var tools: [PanelButton] {
        guard !items.isEmpty else { return [] }
        var tools: [PanelButton] = []
        if !several, let item = items.first {
            if item.isTextual || item.isImage {
                tools.append(PanelButton(id: "edit", title: "Edit", symbol: "pencil", key: "⌘E") { [weak self] in self?.actions.edit(item) })
            }
            tools.append(PanelButton(id: "rename", title: "Rename", symbol: "character.cursor.ibeam", key: "⌘R") { [weak self] in self?.actions.rename(item) })
        }
        let images = items.filter(\.isImage)
        if !images.isEmpty {
            tools.append(PanelButton(id: "float", title: "Float", symbol: "pip", key: settings.floatImageKey?.display) { [weak self] in self?.actions.float(images) })
        }
        if settings.notesEnabled, items.contains(where: \.isTextual) {
            tools.append(PanelButton(id: "note", title: "Note", symbol: "note.text") { [weak self] in self.map { $0.actions.note($0.items) } })
        }
        let stacked = items.allSatisfy { store.stack.contains($0.id) }
        tools.append(PanelButton(id: "stack", title: stacked ? "Unstack" : "Stack", symbol: "square.stack.3d.up", on: stacked) { [weak self] in
            guard let self else { return }
            self.items.forEach { stacked ? self.store.removeFromStack($0) : self.store.addToStack($0) }
            self.actions.close()
        })
        tools.append(PanelButton(id: "delete", title: "Delete", symbol: "trash", key: "⌘⌫", color: TimerWidget.alert) { [weak self] in
            self.map { $0.actions.delete($0.items) }
        })
        return tools
    }

    var setupButtons: [PanelButton] {
        var buttons: [PanelButton] = []
        if setup == .turnedOff {
            buttons.append(PanelButton(id: "turn-on", title: "Turn On…") { [weak self] in
                self?.actions.close()
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!)
            })
        }
        buttons.append(PanelButton(id: "add-key", title: settings.aiProvider == .onDevice ? "AI Settings…" : "Add Key…") { [weak self] in
            self?.actions.openSettings()
        })
        return buttons
    }

    /// The buttons on screen, row by row.
    var rows: [[PanelButton]] {
        let rows: [[PanelButton]]
        switch screen {
        case .home: rows = [tiles, showsAI ? (canAsk ? chips : setupButtons) : [], languages, boards, tools]
        case .more:
            let all = canAsk ? asks + [newPrompt] : setupButtons
            rows = stride(from: 0, to: all.count, by: 2).map { Array(all[$0..<min($0 + 2, all.count)]) }
        case .newPrompt, .newBoard: rows = []
        }
        return rows.filter { !$0.isEmpty }
    }

    // MARK: - Moving about

    func show(_ screen: Screen) {
        self.screen = screen
        focus.highlighted = nil
        leaveField()
    }

    /// One step back; false if there's nowhere to go back to, and the panel should close.
    @discardableResult
    func back() -> Bool {
        field = ""
        switch screen {
        case .home: return false
        case .more:
            guard selectedText == nil else { return false }
            show(.home)
        case .newPrompt: show(.more)
        case .newBoard: show(.home)
        }
        return true
    }

    func moveHighlight(x: Int, y: Int) {
        let rows = rows
        guard !rows.isEmpty else { return }
        guard let id = focus.highlighted, let row = rows.firstIndex(where: { $0.contains { $0.id == id } }),
              let column = rows[row].firstIndex(where: { $0.id == id }) else {
            focus.highlighted = (y < 0 ? rows.last : rows.first)?.first?.id
            return
        }
        if x != 0 { focus.highlighted = rows[row][min(max(column + x, 0), rows[row].count - 1)].id }
        if y != 0 {
            let next = rows[min(max(row + y, 0), rows.count - 1)]
            // Rows differ in length: the button nearest in place, not in number.
            let place = Double(column) / Double(max(rows[row].count - 1, 1))
            let two = screen == .more
            focus.highlighted = next[two ? min(column, next.count - 1) : Int((place * Double(next.count - 1)).rounded())].id
        }
    }

    /// Presses the button the arrow keys are on; false if there's none.
    func pressHighlighted() -> Bool {
        guard let button = rows.joined().first(where: { $0.id == focus.highlighted }) else { return false }
        button.perform()
        return true
    }

    /// Return in the field.
    func submit() {
        let text = field.trimmingCharacters(in: .whitespacesAndNewlines)
        switch screen {
        case .home, .more:
            guard !text.isEmpty else { return }
            ask(text, text)
        case .newPrompt:
            let prompt = secondField.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !prompt.isEmpty else { return }
            settings.aiPrompts.append(AIPrompt(name: text, text: prompt))
            field = ""
            show(.more)
        case .newBoard:
            guard !text.isEmpty else { return }
            let board = store.createPinboard(name: text, colorIndex: store.pinboards.count)
            items.forEach { store.setPinboard($0, board) }
            field = ""
            show(.home)
        }
    }

    // MARK: - Asking

    func ask(_ action: AIAction) {
        guard canAsk else { return }
        if action == .translate { return actions.translate(items, selectedText, guessTarget(), true) }
        actions.answer(AnswerRequest(items: items, text: selectedText, title: action.title, request: action.request(language: nil, subject: subject), action: action))
    }

    func ask(_ title: String, _ request: String) {
        guard canAsk else { return }
        actions.answer(AnswerRequest(items: items, text: selectedText, title: title, request: request))
    }

    func translate(into language: String) {
        // A picture keeps its look: the translation is drawn where the text is.
        if !several, let item = items.first, item.isImage { return actions.translateImage(item, language) }
        actions.translate(items, selectedText, language, false)
    }

    /// The first language of the list the text isn't in.
    private func guessTarget() -> String {
        let text = selectedText ?? items.lazy.compactMap(\.translatableText).first ?? ""
        return Translator.target(for: Translator.detectLanguage(text), priority: settings.translationTargets)
    }
}
