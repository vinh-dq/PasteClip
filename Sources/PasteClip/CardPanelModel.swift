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
    /// Its key is always there to see, rather than while ⌘ is held.
    var showsKey = false
    /// What Return does while nothing is typed.
    var takesReturn = false
    /// A few words beside its name, where there's room for them.
    var detail: String?
    /// More than its name, in the tooltip.
    var explained: String?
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
    /// Changes the selected text where it is, with what the user typed to go along with that.
    var change: (TextEdit, String, String?) -> Void = { _, _, _ in }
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
    /// `more` is all there is to ask, and for selected text the Ask side; `edit` is the side that changes that text,
    /// `style` where the user says how they write.
    enum Screen: Equatable { case home, more, edit, style, newPrompt, newBoard }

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
    /// Whether the selected text can be replaced where it is; nil when the app doesn't tell.
    @Published var canReplace: Bool?
    /// The selection when it's a link: asked about, it's the page that counts.
    private var selectedPage: ClipItem?
    /// What it's most likely wanted for, told from the clip.
    private var hint: ClipHint?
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

    func open(_ items: [ClipItem], text: String?, typing: Bool, editing: Bool = false, canReplace: Bool? = nil) {
        self.canReplace = canReplace
        keepDraft()
        focusPending = false
        self.items = items
        selectedText = text
        selectedPage = text.flatMap(PageText.link).map { ClipItem(kind: .link, text: $0.absoluteString) }
        access.refresh()
        findHint()
        field = ""
        focus.highlighted = nil
        focus.showsKeys = false
        screen = text == nil ? .home : editing && hasSides ? .edit : .more
        if typing, showsAI, canAsk { focusField() }
        if canAsk { settings.aiHintSeen = true }
        if showsAI { access.prepare(for: items) }
    }

    private func refresh() {
        guard !items.isEmpty else { return }
        let current = items.compactMap { store.item(withID: $0.id) }
        if current.isEmpty { return actions.close() }
        if current != items {
            items = current
            findHint()
        }
    }

    private func findHint() {
        hint = nil
        guard showsAI, !several, subject != .page else { return }
        let text = selectedText ?? items.first?.text
        hint = subject == .image ? items.first?.ocrText.flatMap(ClipHint.ofPicture) : text.flatMap { ClipHint.of($0, languages: settings.translationTargets) }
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

    // MARK: - Ask and Edit

    /// Selected text can be asked about or changed. A link is only asked about.
    var hasSides: Bool { selectedText != nil && selectedPage == nil }

    /// One of the two is showing, rather than a form over them.
    var showsSides: Bool { hasSides && (screen == .more || screen == .edit) }

    /// The other side of the panel. What is typed stays, in case it was typed on the wrong one.
    func switchSide() {
        guard showsSides else { return }
        show(screen == .more ? .edit : .more, leaving: false)
        if canAsk { focusField() }
    }

    // MARK: - What it's about

    var several: Bool { items.count > 1 }

    /// Whether AI has anything to go on: a file is only a name.
    var showsAI: Bool { settings.aiEnabled && (selectedText != nil || AIAccess.canAsk(about: items)) }

    private var subject: AIAction.Subject {
        if several { return .several }
        if hasSides { return .selection }
        return items.first?.isImage == true ? .image : selectedPage != nil || selectedText == nil && items.first?.page != nil ? .page : .text
    }

    var noun: String {
        if selectedText != nil, selectedPage == nil { return "this text" }
        return several ? "these clips" : subject == .image ? "this picture" : subject == .page ? "this page" : "this clip"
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

    /// Every ready-made action, numbered.
    ///
    /// What the clip seems to be for takes Return, as the usual change does on the other side. It keeps its place and its number,
    /// which are known by heart; one that is only offered then stands over the others.
    var asks: [PanelButton] {
        let all = AIAction.all(for: subject)
        func button(_ action: AIAction, _ number: Int?) -> PanelButton {
            let isLikely = action == hint?.action
            return PanelButton(id: "ai-" + action.rawValue, title: action.title, symbol: action.symbol, key: number.map(String.init), showsKey: true, takesReturn: isLikely,
                               detail: isLikely ? hint?.why : nil, explained: action.explained) { [weak self] in self?.ask(action) }
        }
        return (hint.map { all.contains($0.action) ? [] : [button($0.action, nil)] } ?? []) + all.enumerated().map { button($1, $0 + 1) }
    }

    /// What Return does with nothing typed, where buttons show it.
    var likelyAsk: PanelButton? { asks.first(where: \.takesReturn) }

    /// Why, for the foot of the panel: a button among the others has no room to say it.
    var likelyReason: String? {
        guard let likely = likelyAsk, likely.key != nil, let why = likely.detail else { return nil }
        return "\(why.prefix(1).uppercased())\(why.dropFirst()) · ↩ for \(likely.title)"
    }

    /// The saved prompts, whose numbers go on from the actions'.
    var prompts: [PanelButton] {
        let first = AIAction.all(for: subject).count + 1
        return settings.aiPrompts.enumerated().map { i, prompt in
            PanelButton(id: "prompt-\(prompt.id)", title: prompt.name, key: first + i <= 9 ? "\(first + i)" : nil, showsKey: true, explained: String(prompt.text.prefix(200))) { [weak self] in
                guard let self else { return }
                self.ask(self.titled(prompt.name), prompt.request(note: self.note))
            }
        }
    }

    /// Without a prompt yet, the way to the first one is in their place; else it's a small + over them.
    var promptPills: [PanelButton] { prompts.isEmpty ? [newPrompt] : prompts }

    /// Buttons in two columns, one under the other to be read down. Of an odd number the first has a row to itself.
    static func paired(_ buttons: [PanelButton]) -> [[PanelButton]] {
        // One over the usual ones has a row to itself, where there's room to say why it's there.
        if let first = buttons.first, first.takesReturn, first.key == nil { return [[first]] + paired(Array(buttons.dropFirst())) }
        let odd = buttons.count % 2
        return (odd == 1 ? [[buttons[0]]] : []) + stride(from: odd, to: buttons.count, by: 2).map { Array(buttons[$0..<$0 + 2]) }
    }

    /// What can be done to the selected text, numbered, then the languages.
    var edits: [PanelButton] { TextEdit.readyMade.enumerated().map { edit($1, number: $0 + 1) } }
    var editLanguages: [PanelButton] {
        settings.translationTargets.enumerated().map { edit(.translate($1), number: TextEdit.readyMade.count + $0 + 1) }
    }

    private func edit(_ edit: TextEdit, number: Int) -> PanelButton {
        PanelButton(id: "edit-" + (edit.id ?? ""), title: edit.title, symbol: TextEdit.readyMade.contains(edit) ? edit.symbol : nil, key: number <= 9 ? "\(number)" : nil,
                    showsKey: true, takesReturn: edit == usualEdit, detail: edit == .fix ? "spelling and grammar" : nil, explained: edit.explained) { [weak self] in self?.change(edit) }
    }

    /// What Return does: the change made last, unless that was into a language taken out of the list since.
    var usualEdit: TextEdit {
        if case .translate(let language) = settings.lastEdit, !settings.translationTargets.contains(language) { return .fix }
        return settings.lastEdit
    }

    /// What the number key `key` stands for on this screen.
    func numbered(_ key: String) -> PanelButton? {
        guard canAsk, !key.isEmpty else { return nil }
        switch screen {
        case .home where showsAI, .more: return (asks + prompts).first { $0.key == key }
        case .edit: return (edits + editLanguages).first { $0.key == key }
        default: return nil
        }
    }

    var chips: [PanelButton] {
        // The likeliest first; the others are the usual ones.
        (asks.filter(\.takesReturn) + asks.filter { !$0.takesReturn }).prefix(3).map { ask in
            var chip = ask
            chip.showsKey = false
            return chip
        } + [PanelButton(id: "more", title: "More to ask AI", symbol: "ellipsis") { [weak self] in self?.show(.more) }]
    }

    var newPrompt: PanelButton {
        PanelButton(id: "new-prompt", title: "New prompt", symbol: "plus", explained: "Save something you ask often") { [weak self] in
            self?.openForm(.newPrompt)
        }
    }

    var languages: [PanelButton] {
        guard settings.translationEnabled, translatable else { return [] }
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
            self?.openForm(.newBoard)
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
        if settings.floatEnabled, !images.isEmpty {
            tools.append(PanelButton(id: "float", title: "Float", symbol: "pip", key: settings.floatImageKey?.display) { [weak self] in self?.actions.float(images) })
        }
        if settings.notesEnabled, items.contains(where: \.isTextual) {
            tools.append(PanelButton(id: "note", title: "Note", symbol: "note.text") { [weak self] in self.map { $0.actions.note($0.items) } })
        }
        let stacked = items.allSatisfy { store.stack.contains($0.id) }
        if settings.stackEnabled { tools.append(PanelButton(id: "stack", title: stacked ? "Unstack" : "Stack", symbol: "square.stack.3d.up", on: stacked) { [weak self] in
            guard let self else { return }
            self.items.forEach { stacked ? self.store.removeFromStack($0) : self.store.addToStack($0) }
            self.actions.close()
        }) }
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
            rows = canAsk ? Self.paired(asks) + [prompts + [newPrompt]] : [setupButtons]
        case .edit: rows = canAsk ? Self.paired(edits) + [editLanguages] : [setupButtons]
        case .newPrompt, .newBoard, .style: rows = []
        }
        return rows.filter { !$0.isEmpty }
    }

    // MARK: - Moving about

    func show(_ screen: Screen, leaving: Bool = true) {
        self.screen = screen
        focus.highlighted = nil
        if leaving { leaveField() }
    }

    /// One step back; false if there's nowhere to go back to, and the panel should close.
    @discardableResult
    func back() -> Bool {
        // What was typed in a form is there when it's opened again, and what was typed before it is back.
        keepDraft()
        // The same field is on the first screen: its words stay.
        if isForm { field = before } else if screen != .more || selectedText != nil { field = "" }
        before = ""
        switch screen {
        case .home: return false
        case .more:
            guard selectedText == nil else { return false }
            show(.home)
        case .edit: return false
        case .style: show(.edit)
        case .newPrompt: show(.more)
        case .newBoard: show(.home)
        }
        return true
    }

    private var isForm: Bool { [.style, .newPrompt, .newBoard].contains(screen) }
    /// What was typed in the forms that were left without saving.
    private var drafts: [Screen: [String]] = [:]
    /// What was in the field when a form took its place.
    private var before = ""

    private func openForm(_ form: Screen) {
        before = field
        let draft = drafts[form] ?? ["", ""]
        (field, secondField) = (draft[0], draft[1])
        show(form)
        focusField()
    }

    private func keepDraft() { if isForm { drafts[screen] = [field, secondField] } }

    /// Saved: the form is empty the next time, and what was typed before it is back.
    private func closeForm() {
        drafts[screen] = nil
        field = before
        before = ""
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
            focus.highlighted = next[Int((place * Double(next.count - 1)).rounded())].id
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
            guard !text.isEmpty else {
                if screen == .more { likelyAsk?.perform() }
                return
            }
            ask(text, text)
        case .edit: change(text.isEmpty ? usualEdit : .custom(text))
        case .style:
            guard !text.isEmpty else { return }
            settings.writingStyle = text
            closeForm()
            show(.edit, leaving: false)
            change(.style)
        case .newPrompt:
            let prompt = secondField.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !prompt.isEmpty else { return }
            settings.aiPrompts.append(AIPrompt(name: text, text: prompt))
            closeForm()
            show(.more)
        case .newBoard:
            guard !text.isEmpty else { return }
            let board = store.createPinboard(name: text, colorIndex: store.pinboards.count)
            items.forEach { store.setPinboard($0, board) }
            closeForm()
            show(.home)
        }
    }

    // MARK: - Asking

    /// What was typed before something ready-made was picked: it goes along with that, and used to be lost.
    private var note: String? {
        let words = field.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? nil : words
    }

    /// The name of what was picked, as the question that is shown.
    private func titled(_ name: String) -> String { note.map { "\(name): \($0)" } ?? name }

    func ask(_ action: AIAction) {
        guard canAsk else { return }
        if action == .translate, subject == .page || note != nil || !settings.translationEnabled {
            // In the AI window: the panel for translations takes only text it's given, and no wishes, and is off with translating. A page is read first.
            let language = subject == .page ? settings.translationTargets.first ?? "en" : guessTarget()
            return actions.answer(AnswerRequest(items: selectedPage.map { [$0] } ?? items, text: selectedPage == nil ? selectedText : nil, title: titled(action.title),
                                                request: action.request(language: language, subject: subject, note: note), action: action, note: note, language: language))
        }
        if action == .translate { return actions.translate(items, selectedText, guessTarget(), true) }
        // A picture's words aren't counted before it's read.
        let length = selectedPage != nil ? nil : selectedText?.count ?? (items.contains { $0.isImage || $0.page != nil } ? nil : items.reduce(0) { $0 + ($1.text?.count ?? 0) })
        actions.answer(AnswerRequest(items: selectedPage.map { [$0] } ?? items, text: selectedPage == nil ? selectedText : nil, title: titled(action.title),
                                     request: action.request(language: nil, subject: subject, length: length, note: note), action: action, note: note))
    }

    /// Changes the selected text. The first time in the user's own style, they say what that is.
    func change(_ edit: TextEdit) {
        guard canAsk, let selectedText else { return }
        if edit == .style, settings.writingStyle.isEmpty {
            return openForm(.style)
        }
        if edit.id != nil { settings.lastEdit = edit }
        var isOwn = false
        if case .custom = edit { isOwn = true }
        actions.change(edit, selectedText, isOwn ? nil : note)
    }

    func ask(_ title: String, _ request: String) {
        guard canAsk else { return }
        actions.answer(AnswerRequest(items: selectedPage.map { [$0] } ?? items, text: selectedPage == nil ? selectedText : nil, title: title, request: request))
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
