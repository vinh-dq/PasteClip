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

/// What is done with what is picked, by whoever shows the buttons.
struct CardPanelActions {
    /// Translates the clips, or the selected text, into a language where translations are shown, by the service chosen in Settings.
    var translate: ([ClipItem], String?, String) -> Void = { _, _, _ in }
    /// Something was asked.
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

/// What AI can be asked about something: text selected in another app, in a panel by it, or the clips in the shelf's frame.
final class CardPanelModel: ObservableObject {
    /// `more` is all there is to ask; for selected text, `edit` is the side that changes that text and
    /// `style` where the user says how they write.
    enum Screen: Equatable { case more, edit, style, newPrompt }

    let settings: AppSettings
    let store: ClipStore
    let access: AIAccess
    let focus = PanelFocus()
    private var subscriptions = Set<AnyCancellable>()
    var actions = CardPanelActions()

    @Published private(set) var screen = Screen.more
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
    /// Typed on, Return sends the words: none of the buttons the arrows were on.
    @Published var field = "" { didSet { if !field.isEmpty, focus.highlighted != nil { focus.highlighted = nil } } }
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

    /// For text selected in another app.
    func open(text: String, editing: Bool = false, canReplace: Bool? = nil) {
        self.canReplace = canReplace
        keepDraft()
        focusPending = false
        items = []
        selectedText = text
        selectedPage = PageText.link(in: text).map { ClipItem(kind: .link, text: $0.absoluteString) }
        access.refresh()
        findHint()
        field = ""
        focus.highlighted = nil
        focus.showsKeys = false
        screen = editing && hasSides ? .edit : .more
        if showsAI, canAsk { focusField() }
        if showsAI { access.prepare(for: []) }
    }

    /// For the clips chosen in the shelf. What was typed stays: it may have been meant for the next clip.
    func about(_ items: [ClipItem]) {
        guard items != self.items else { return }
        if items.map(\.id) != self.items.map(\.id) { focus.highlighted = nil }
        self.items = items
        findHint()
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

    var setup: AIAccess.Setup { access.setup }
    var canAsk: Bool { access.canAsk }

    // MARK: - Buttons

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
        guard let likely = likelyAsk, let why = likely.detail else { return nil }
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

    /// Those on the sheet, with a number each; and one that is only offered for what the clip seems to be, first among the prompts:
    /// a row of its own over the others moved them all down.
    var sheetAsks: [PanelButton] { asks.filter { $0.key != nil } }
    var extraAsk: PanelButton? { asks.first { $0.key == nil } }

    /// Buttons in rows of three, read along, the last ones in their columns. One short of whole rows, the first is as wide as two and tells more.
    static func inThrees(_ buttons: [PanelButton]) -> [[PanelButton]] {
        let wide = isLeadWide(buttons) ? 1 : 0, first = min(3 - wide, buttons.count)
        guard first > 0 else { return [] }
        return [Array(buttons[..<first])] + stride(from: first, to: buttons.count, by: 3).map { Array(buttons[$0..<min($0 + 3, buttons.count)]) }
    }
    static func isLeadWide(_ buttons: [PanelButton]) -> Bool { buttons.count % 3 == 2 && buttons.first?.detail != nil && buttons.first?.id.hasPrefix("edit-") == true }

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
        case .more where showsAI: return (asks + prompts).first { $0.key == key }
        case .edit: return (edits + editLanguages).first { $0.key == key }
        default: return nil
        }
    }

    /// The few asked most often, one press away: what the clip seems to be for, then, of a picture, its translation and what is on it.
    var quick: [PanelButton] {
        let first = subject == .image ? ["ai-translate", "ai-describe"] : []
        func rank(_ button: PanelButton) -> Int { button.takesReturn ? -1 : first.firstIndex(of: button.id) ?? first.count }
        return asks.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    var newPrompt: PanelButton {
        PanelButton(id: "new-prompt", title: "New prompt", symbol: "plus", explained: "Save something you ask often") { [weak self] in
            guard let self else { return }
            // The shelf's frame has no form of its own for it.
            if self.selectedText == nil { self.actions.openSettings() } else { self.openForm(.newPrompt) }
        }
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
        case .more:
            rows = canAsk ? Self.inThrees(sheetAsks) + [[extraAsk].compactMap { $0 } + prompts + [newPrompt]] : [setupButtons]
        case .edit: rows = canAsk ? Self.inThrees(edits) + [editLanguages] : [setupButtons]
        case .newPrompt, .style: rows = []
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
        field = isForm ? before : ""
        before = ""
        switch screen {
        case .more, .edit: return false
        case .style: show(.edit)
        case .newPrompt: show(.more)
        }
        return true
    }

    private var isForm: Bool { [.style, .newPrompt].contains(screen) }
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
            // Under or over it; beside the wide one, by where they end.
            let isWide = screen == .edit && Self.isLeadWide(edits) && [row, row + y].contains(0) && next.count + rows[row].count == 5
            focus.highlighted = next[isWide ? (y > 0 ? column * 2 : column / 2) : min(column, next.count - 1)].id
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
        case .more:
            guard !text.isEmpty else { return likelyAsk?.perform() ?? () }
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
        if action == .translate { return actions.translate(items, selectedText, guessTarget()) }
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

    /// The first language of the list the text isn't in.
    func guessTarget() -> String {
        let text = selectedText ?? items.lazy.compactMap(\.translatableText).first ?? ""
        return Translator.target(for: Translator.detectLanguage(text), priority: settings.translationTargets)
    }
}
