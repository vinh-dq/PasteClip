import AppKit
import PasteClipCore
import SwiftUI

/// What an answer window is opened with. Translations have a panel of their own.
struct AnswerRequest: Codable {
    /// The clips it's about; none for text selected in another app, or a chat of its own.
    var items: [ClipItem] = []
    var text: String?
    var title: String
    var request: String
    /// The ready-made action it is, if one.
    var action: AIAction?
    /// What the user typed to go along with it. The request has it too.
    var note: String?
    /// The clips' pictures as they were sent, for when the clips are gone.
    var pictures: [Data] = []
    /// The text read in them, for a model that can't look at pictures.
    var pictureTexts: [String]?
    /// The pages behind the links among them, once read.
    var pages: [PageText]?
    /// The one a translation goes into, when the request names it.
    var language: String?

    static let chat = AnswerRequest(title: "New chat", request: "")
    var isChat: Bool { items.isEmpty && text == nil }

    /// The same for the same thing asked about the same clips, unchanged since.
    var key: String {
        [request, text ?? items.map { "\($0.id) \($0.contentKey.hashValue)" }.joined(separator: ",")].joined(separator: "\u{1}")
    }

    var subject: AIAction.Subject { items.count > 1 ? .several : items.first?.isImage == true ? .image : link != nil ? .page : .text }

    /// The one link it's about.
    var link: URL? { text == nil && items.count == 1 ? items[0].page : nil }

    /// Asked about other words than the clip has, which stay in this chat.
    mutating func change(text new: String) {
        if text != nil { text = new } else if items.count == 1 {
            items[0].text = new
            items[0].kind = ClipKind.detect(new) == .link ? .link : .text
        }
        pages = nil
        // How long an answer should be goes by how long the text is.
        if let action, language == nil { request = action.request(language: nil, subject: subject, length: link == nil ? new.count : nil, note: note) }
    }

    /// No longer the ready-made one, if it was.
    mutating func change(question: String) {
        (title, request) = (question, question)
        (action, language, note) = (nil, nil, nil)
    }

    /// What the clips say; of a link, its page once that's read.
    var texts: [String] {
        var pages = (pages ?? [])[...]
        return items.compactMap { $0.isImage ? nil : $0.page != nil ? pages.popFirst()?.material ?? $0.text : $0.text }
    }
}

/// The words being written, apart from the model: each new one redraws the text and nothing else.
final class AnswerText: ObservableObject {
    @Published fileprivate(set) var text = ""
    /// Seconds without a word, once that's longer than it usually takes; else 0.
    @Published fileprivate(set) var waited = 0
    /// Not the model's turn yet: the page behind a link is being loaded.
    @Published fileprivate(set) var isReading = false
}

/// One conversation: the answer, the changes asked for, and theirs. It goes on while another one is
/// on screen, and can be gone on with another day.
final class AnswerModel: ObservableObject, Identifiable {
    struct Turn: Identifiable, Codable {
        var id = UUID()
        /// What was asked, as shown; nil for the first, which the window's title says.
        var question: String?
        /// The request itself, to send again.
        var request = ""
        /// What went along with it.
        var attachments: [AnswerAttachment] = []
        var answer = ""
        /// Said about the text, such as the answer to a question: shown, but not what Paste pastes.
        var isAside = false
        /// A ready-made request, whose words the model is given as they are.
        var suggestion: AISuggestion?
        /// Given up by the user, with or without some words of an answer.
        var stopped = false
        /// The part of an answer it's about.
        var quote: String?
        /// The service ended it at its longest; nil in chats from before this was told.
        var isCut: Bool?
        /// The service that stopped in the middle of it.
        var brokeOff: String?
        /// A translation the model gave a layout of its own, as asked: a table, headings.
        var isLaidOut: Bool?
    }

    let id: UUID
    let access: AIAccess
    private let store: ClipStore
    private weak var history: AnswerHistory?
    /// Kept from before PasteClip was last opened.
    let isFromBefore: Bool
    /// When something was last asked in it, or it was unpinned.
    private(set) var used = Date()
    /// Kept until it's unpinned, first in the list.
    @Published private(set) var isPinned = false
    /// Whether About you goes along in this chat: not when it's asked for someone else.
    @Published private(set) var knowsYou = true
    private var settings: AppSettings { access.settings }

    @Published private(set) var request: AnswerRequest { didSet { (foldedText, hasSigns, ownSigns) = (nil, nil, nil) } }
    /// The last one is being answered while `working`.
    @Published private(set) var turns: [Turn] = [] { didSet { foldedText = nil } }
    let live = AnswerText()
    @Published private(set) var working = false
    /// The first words are there, so no more waiting is shown.
    @Published private(set) var writing = false
    @Published private(set) var failure: String?
    /// The page couldn't be read, so nobody could have answered.
    @Published private(set) var unreadPage: URL?
    @Published private(set) var asksConsent = false
    @Published private(set) var source = ""
    /// The service chosen, while another one answers in its place.
    @Published private(set) var standsInFor: String?
    @Published private(set) var title = ""
    @Published var field = "" {
        // Typed on after Return: it isn't finished yet.
        didSet { if goesWhenReady, field != oldValue { goesWhenReady = false } }
    }
    /// What goes along with the question being typed.
    @Published private(set) var attachments: [AnswerAttachment] = []
    /// Part of an answer the question being typed is about.
    @Published var quote: String?
    /// An earlier question being changed in its place, and its words so far.
    @Published var editing: Editing?
    struct Editing {
        let id: UUID, start: String
        var words: String
        /// The text it's about, when that can be changed too, and as it was.
        var startText: String?, text: String?
        /// The cursor is in the text rather than the question.
        var inText = false
    }
    /// The cursor is in that one.
    var typesEdit = false
    /// What was there before a question was changed, until something else is asked.
    private var before: (turns: [Turn], source: String, request: AnswerRequest)?
    /// Something couldn't be attached: said over the field until the next change.
    @Published private(set) var refusal: String?
    /// Pictures and files still being made ready to go along.
    @Published private(set) var attaching = 0
    /// Return was pressed before they were: the question goes out once they are.
    @Published private(set) var goesWhenReady = false
    /// Questions asked while an answer is being written; they go out one by one after it.
    @Published private(set) var queued: [Turn] = []
    /// When consent was asked for, so the Return that asked the question doesn't also give it.
    private(set) var consentShown = Date.distantPast
    private var consentTo: TranslationService?

    private var conversation: AIConversation?
    /// Who the conversation is with: another one now, by whatever way it was chosen, takes over.
    private var partner = ""
    /// The answer being replaced by a new one, which comes back if that isn't given.
    private var replaced: (turn: Turn, source: String)?
    private var task: Task<Void, Never>?
    private var clock: Task<Void, Never>?
    /// All that's been written, drawn or not.
    private var latest = ""
    /// This Mac answers instead, chosen while a service kept the user waiting.
    private var here = false
    /// The words of a picture are read by the service too, as the user picked it, or macOS can't read them now.
    private var readsWithService = false
    private var asksAgain = false

    init(_ request: AnswerRequest, access: AIAccess, history: AnswerHistory) {
        id = UUID()
        isFromBefore = false
        self.request = request
        self.access = access
        self.history = history
        store = access.store
        title = request.title.replacingOccurrences(of: "\n", with: " ")
        source = access.provider
    }

    /// One kept from before.
    init(_ saved: SavedChat, access: AIAccess, history: AnswerHistory) {
        id = saved.id
        isFromBefore = true
        used = saved.used
        request = saved.request
        turns = saved.turns
        title = saved.title
        isPinned = saved.pinned ?? false
        knowsYou = saved.withoutAbout != true
        field = saved.draft ?? ""
        source = saved.source
        self.access = access
        self.history = history
        store = access.store
    }

    var saved: SavedChat { SavedChat(id: id, used: used, title: title, source: source, request: working && replaced == nil ? before?.request ?? request : request, turns: working && replaced == nil ? before?.turns ?? kept : kept, pinned: isPinned ? true : nil,
                                          draft: field.isEmpty ? nil : field, withoutAbout: knowsYou ? nil : true) }

    private var kept: [Turn] { replaced.map { turns.dropLast() + [$0.turn] } ?? turns }

    /// Taken off the list before anything was asked: what was in the field goes with it.
    func forget() {
        field = ""
        attachments = []
        quote = nil
        refusal = nil
        goesWhenReady = false
        title = request.title.replacingOccurrences(of: "\n", with: " ")
    }

    /// What the user said about themselves, as this chat is told of it. Only for services: Apple's small model answered worse with
    /// any of it, however short.
    private var aboutYou: String {
        guard settings.usesAboutYou, knowsYou, access.usesKey, !here else { return "" }
        // A translation or a reply picked in a chat is a text to use, as it is anywhere else.
        let picked = turns.last?.suggestion
        return picked?.language != nil ? "" : settings.aboutYou.instructions(for: picked?.action ?? request.action)
    }

    /// From the next question on; what was answered stays.
    func setKnowsYou(_ on: Bool) {
        knowsYou = on
        if !turns.isEmpty { history?.save(self) }
    }

    /// Unpinned, its time starts again.
    func pin(_ on: Bool) {
        isPinned = on
        if !on { used = Date() }
    }

    // MARK: - What it's about

    var isChat: Bool { request.isChat }
    /// Nothing asked yet.
    var isNew: Bool { turns.isEmpty }

    var noun: String {
        if isChat { return "your question" }
        if request.text != nil { return "this text" }
        return request.items.count > 1 ? "these clips" : request.items.first?.isImage == true ? "this picture" : request.link != nil ? "this page" : "this clip"
    }

    /// What it's about in a few words, to tell conversations apart.
    var subjectLine: String {
        func oneLine(_ text: String) -> String { text.prefix(300).split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        if isChat { return "" }
        if let text = request.text { return oneLine(text) }
        if request.items.count > 1 { return "\(request.items.count) clips" }
        guard let item = request.items.first else { return "" }
        if let link = request.link {
            let title = item.title ?? request.pages?.first?.title ?? LinkPreviews.shared.preview(for: link.absoluteString)?.title
            return title.map { "\(oneLine($0)) · \(PageText.site(link))" } ?? link.absoluteString
        }
        return item.title ?? (item.isImage ? "Picture" : oneLine(item.text ?? ""))
    }

    /// The answer Paste and Copy act on: the last finished one that is the text itself.
    var answer: String { turns.last { !$0.answer.isEmpty && !$0.isAside }?.answer ?? "" }

    var canUse: Bool { !working && !answer.isEmpty }
    /// A question can always be typed: while an answer is being written it waits for its turn.
    var canType: Bool { access.canAsk && !asksConsent }
    /// There's something to send.
    var hasQuestion: Bool {
        guard !pageMissing else { return false }
        // About a part that was picked, something has to be said.
        return !field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || quote == nil && (attaching > 0 || attachments.contains(where: \.isReadable))
    }

    /// A page over the field couldn't be read and there's nothing else to go on: any answer would only say so. The question
    /// stays until the page is there, its text was pasted, or it was taken off.
    var pageMissing: Bool { attaching == 0 && !attachments.isEmpty && !attachments.contains(where: \.isReadable) }
    var missingPages: [URL] { attachments.compactMap { $0.isReadable || $0.isReading ? nil : $0.page?.link } }

    func readAgain() { missingPages.forEach { attach($0) } }

    private var picturesWait: Bool { attachments.contains { $0.jpeg != nil } }
    private var pagesWait: Bool { attachments.contains { $0.page?.text != nil } }
    /// Something over the field that ready-made questions can be asked about.
    var offersAsks: Bool { !isNew || picturesWait || pagesWait || waitingText != nil }
    /// A text over the field, by itself.
    private var waitingText: String? {
        guard attachments.count == 1, case .text(let text) = attachments[0].content else { return nil }
        return text
    }

    var suggestions: [AISuggestion] {
        if pagesWait, !picturesWait { return AISuggestion.waitingPage(language: settings.translationTargets.first ?? "en") }
        if picturesWait { return AISuggestion.waiting(language: settings.translationTargets.first ?? "en") }
        if let waitingText { return textSuggestions(waitingText) }
        if isChat, turns.contains(where: { $0.attachments.contains { $0.jpeg != nil } }) {
            return AISuggestion.chatWithPicture(language: settings.translationTargets.first ?? "en")
        }
        return ownSuggestions
    }

    /// Told once for each text: the buttons are drawn at every letter typed.
    private func textSuggestions(_ text: String) -> [AISuggestion] {
        let id = attachments.first?.id
        if let known = forText, known.id == id { return known.asks }
        let asks = AISuggestion.waitingText(text, languages: settings.translationTargets)
        forText = (id, asks)
        return asks
    }
    private var forText: (id: UUID?, asks: [AISuggestion])?

    private var ownSuggestions: [AISuggestion] {
        if !isChat, request.subject == .image { return AISuggestion.all(for: .image).filter { $0.title != title } }
        let last = isChat ? turns.last?.answer ?? "" : answer
        return AISuggestion.after(last, of: request.action, inChat: isChat, languages: settings.translationTargets, small: here || !access.usesKey)
    }

    /// Told once, in a new chat, by who hasn't said anything about themselves yet.
    var tellsOfAboutYou: Bool { isChat && isNew && access.canAsk && access.usesKey && !settings.aboutYouSeen && settings.usesAboutYou && settings.aboutYou.isEmpty && attachments.isEmpty && attaching == 0 }

    // MARK: - Saved prompts

    /// Which of the prompts listed for "/" the arrow keys are on.
    @Published var promptIndex = 0

    /// "/" at the start lists the saved prompts, narrowed by what follows. Nil when there's nothing to
    /// list, so a question may start with a path.
    var prompts: [AIPrompt]? {
        guard field.hasPrefix("/"), !field.contains("\n") else { return nil }
        let words = Self.folded(String(field.dropFirst())).split(separator: " ").map(String.init)
        if settings.aiPrompts.isEmpty { return words.isEmpty ? [] : nil }
        let found = settings.aiPrompts.filter { prompt in words.allSatisfy(Self.folded(prompt.name + " " + prompt.text).contains) }
        return found.isEmpty ? nil : found
    }

    /// Put in the field rather than sent: most need something added.
    func insert(_ prompt: AIPrompt) {
        field = prompts != nil || field.isEmpty ? prompt.text : field + "\n" + prompt.text
        promptIndex = 0
    }

    // MARK: - Attaching

    /// Put there by opening the chat about something, rather than one by one: opened about something
    /// else before it was asked, those give way.
    private var offered: Set<UUID> = []

    func offer(_ load: @escaping @Sendable () async -> [AnswerAttachment.Made]) {
        attachments.removeAll { offered.contains($0.id) }
        offered = []
        attach {
            let made = await load()
            let ids = made.compactMap { try? $0.get().id }
            await MainActor.run { self.offered.formUnion(ids) }
            return made
        }
    }

    func offer(_ items: [ClipItem]) {
        let store = store, links = items.compactMap(\.page), items = items.filter { $0.page == nil }
        offer {
            var made: [AnswerAttachment.Made] = []
            for item in items { made.append(await AnswerAttachment.clip(item, in: store)) }
            return made
        }
        offered.formUnion(links.map(attach))
    }

    /// `load` runs away from the main thread.
    func attach(_ load: @escaping @Sendable () async -> [AnswerAttachment.Made]) {
        attaching += 1
        refusal = nil
        Task { @MainActor in
            let made = await Task.detached { await load() }.value
            self.attaching -= 1
            self.add(made)
        }
    }

    /// Its page is read at once, so it's ready by the time the question is typed.
    @discardableResult func attach(_ link: URL) -> UUID {
        if let same = attachments.first(where: { $0.page?.link == link }) {
            // Added again: another try, if it couldn't be read.
            guard !same.isReadable, !same.isReading else { return same.id }
            attachments.removeAll { $0.id == same.id }
        }
        refusal = nil
        let made = AnswerAttachment.link(link), id = made.id
        attachments.append(made)
        attaching += 1
        if settings.linkPreviews { LinkPreviews.shared.load(link.absoluteString) }
        let languages = store.recognitionLanguages
        Task { @MainActor in
            let read: Result<PageText, Error>
            do { read = .success(try await PageReader.shared.page(link, languages: languages)) } catch { read = .failure(error) }
            // Not on the main thread: a long page has many words to count.
            let words = await Task.detached { (try? read.get())?.words ?? 0 }.value
            self.attaching -= 1
            self.fill(id, link, read, words: words)
            self.sendWhenReady()
        }
        return id
    }

    private func fill(_ id: UUID, _ link: URL, _ read: Result<PageText, Error>, words: Int) {
        // Taken off meanwhile.
        guard let i = attachments.firstIndex(where: { $0.id == id }) else { return }
        var page = AnswerAttachment.Page(link: link)
        switch read {
        case .success(let found):
            let most = AIPromptText.maxLength * 9 / 10
            page.text = String(found.text.prefix(most))
            page.words = words
            if let title = found.title { attachments[i].name = title }
            if found.text.count > most { refusal = "Only the first part of this page was added: it's longer than \(most.formatted()) characters." }
        case .failure(let error):
            page.problem = error.localizedDescription
            // To be seen before the question goes out without it.
            goesWhenReady = false
        }
        attachments[i].content = .page(page)
    }

    func attach(_ item: ClipItem) {
        if let link = item.page { return _ = attach(link) }
        let store = store
        attach { [await AnswerAttachment.clip(item, in: store)] }
    }

    func attach(files: [URL]) {
        attach {
            var made: [AnswerAttachment.Made] = []
            for file in files { made.append(await AnswerAttachment.file(file)) }
            return made
        }
    }

    private func add(_ made: [AnswerAttachment.Made]) {
        let reasons = made.compactMap { if case .failure(let refusal) = $0 { refusal.localizedDescription } else { nil } }
        if let first = reasons.first { refusal = made.count > 1 ? "\(reasons.count) of \(made.count) not added. \(first)" : first }
        for var attachment in made.compactMap({ try? $0.get() }) {
            // Room is left for the question and what else goes along.
            let most = AIPromptText.maxLength * 9 / 10
            if let text = attachment.text, text.count > most {
                attachment.content = .text(String(text.prefix(most)))
                refusal = "Only the first part of \(attachment.name) was added: it's longer than \(most.formatted()) characters."
            }
            guard attachment.jpeg == nil || attachments.filter({ $0.jpeg != nil }).count < 10 else {
                refusal = "At most 10 pictures at once."
                continue
            }
            attachments.append(attachment)
        }
        sendWhenReady()
    }

    private func sendWhenReady() {
        guard goesWhenReady, attaching == 0 else { return }
        goesWhenReady = false
        // Not without something the user meant to send along.
        if refusal == nil { submit() }
    }

    func detach(_ attachment: AnswerAttachment) {
        attachments.removeAll { $0.id == attachment.id }
        refusal = nil
    }

    /// Esc in an unsent question. False if there was none.
    func clearQuestion() -> Bool {
        guard !field.isEmpty || hasQuestion || !attachments.isEmpty || quote != nil else { return false }
        // For ⌘Z: the words first, then what went along with them.
        if field.isEmpty {
            cleared = (cleared?.words ?? "", attachments, quote)
            attachments = []
            quote = nil
        } else { cleared = (field, [], nil) }
        field = ""
        refusal = nil
        goesWhenReady = false
        // One whose question was taken back, and now given up.
        if isNew, attachments.isEmpty, title != request.title {
            title = request.title
            history?.remove(self)
        }
        return true
    }

    /// What Esc took away last, until something is sent.
    private var cleared: (words: String, attachments: [AnswerAttachment], quote: String?)?

    /// Brings that back; false if there's nothing.
    func undoClear() -> Bool {
        guard let cleared, canType else { return false }
        (field, attachments, quote) = (cleared.words, attachments + cleared.attachments, quote ?? cleared.quote)
        self.cleared = nil
        return true
    }

    var canSuggest: Bool { canType && attaching == 0 && !working && (canUse || picturesWait || pagesWait || waitingText != nil) }

    /// This Mac took over from a service and failed too: back to the service.
    var offersKey: TranslationService? { failure != nil && unreadPage == nil && here && access.usesKey ? access.keyService : nil }

    /// Whether this Mac could answer in place of a service that is slow or fails.
    var offersMac: Bool { !here && !isReadingHere && unreadPage == nil && access.usesKey && access.onDevice == .ready }

    /// The service that could read a picture's words, while this Mac is slow to.
    var offersReader: TranslationService? { isReadingHere && access.usesKey ? access.keyService : nil }

    func readWithService() { providerChanged() }

    /// Whether a faster model could answer. With one sample picture, Gemini's small one took 0.6–1.8 s
    /// to the first word, and a larger one 11–79 s.
    var offersFast: Bool { !here && !isReadingHere && access.usesKey && access.speed == .thorough }

    func useFast() {
        settings.aiSpeed = .fast
        switchEngine()
    }

    // MARK: - Asked elsewhere

    /// Asked and answered in the panel for translations: kept, and gone on from, as if it had been here.
    func add(answered turn: Turn, by service: String? = nil) {
        var turn = turn
        if !turn.isAside { turn.isLaidOut = isLaidOut(turn.answer) }
        turns.append(turn)
        // The model wasn't told of it.
        conversation = nil
        if let service { source = service }
        used = Date()
        history?.use(self)
        history?.save(self)
    }

    /// Asked there and not answered yet. Typed words wait in the field while they can't go out.
    func ask(_ title: String, request: String) {
        guard canType else { return type(title) }
        let turn = Turn(question: title, request: request)
        if working { queued.append(turn) } else { add(turn) }
    }

    /// Nil for all but translations, which are plain unless something else is asked for.
    private func isLaidOut(_ answer: String) -> Bool? {
        guard request.action == .translate else { return nil }
        let own = ownSigns ?? AnswerBlock.signs(in: request.text ?? request.texts.joined(separator: "\n"))
        ownSigns = own
        return AnswerBlock.isLaidOut(answer, besides: own) ? true : nil
    }
    private var ownSigns: Set<String>?

    /// Still in the list: neither taken off it nor gone with a cleared history.
    var isListed: Bool { history?.all.contains { $0 === self } ?? false }

    /// Words typed elsewhere come after those already waiting here.
    func type(_ words: String) { field = [field, words].filter { !$0.isEmpty }.joined(separator: "\n") }

    // MARK: - Asking

    /// Starts over with what the window was opened for.
    func start() {
        turns = [Turn(request: request.request)]
        send()
    }

    /// Ends what's going on, without a word about it.
    private func reset() {
        task?.cancel()
        task = nil
        clock?.cancel()
        clock = nil
        working = false
        writing = false
        failure = nil
        unreadPage = nil
        asksConsent = false
        live.text = ""
        live.isReading = false
        live.waited = 0
        latest = ""
    }

    /// Stops the answer being written. What there is of it stays; with nothing yet, typed words go back
    /// to the field, to be changed and asked again.
    func stop() {
        // Nor does a question go out that waits for its picture.
        goesWhenReady = false
        guard working, var last = turns.last else { return }
        let written = latest.trimmingCharacters(in: .whitespacesAndNewlines)
        reset()
        conversation = nil
        var back = queued
        queued = []
        if written.isEmpty, replaced == nil, let changed = undoChange() {
            back.insert(changed, at: 0)
        } else if !restore() {
            last.stopped = true
            last.answer = written
            // Half a change is there to read; Paste keeps to the last whole text.
            last.isAside = turns.count > 1 && !isChat
            if written.isEmpty, turns.count > 1 || isChat {
                turns.removeLast()
                back.insert(last, at: 0)
            } else {
                turns[turns.count - 1] = last
            }
        }
        giveBack(back)
        history?.save(self)
    }

    /// Puts back the answer that was to be replaced. False if there was none.
    private func restore() -> Bool {
        guard let replaced else { return false }
        turns[turns.count - 1] = replaced.turn
        source = replaced.source
        self.replaced = nil
        conversation = nil
        return true
    }

    /// Takes the last answer away for a new one.
    private func replaceLast() {
        guard let last = turns.last else { return }
        if replaced == nil, !last.answer.isEmpty { replaced = (last, source) }
        turns[turns.count - 1] = Turn(question: last.question, request: last.request, attachments: last.attachments, suggestion: last.suggestion, quote: last.quote)
        conversation = nil
    }

    /// Questions that didn't go out are put back where they were typed, before what's typed since.
    private func giveBack(_ asked: [Turn]) {
        guard !asked.isEmpty else { return }
        // A suggestion's words weren't typed; what went along with it was put there by the user.
        field = (asked.compactMap { $0.suggestion == nil ? $0.question : nil } + [field]).filter { !$0.isEmpty }.joined(separator: "\n")
        attachments = asked.flatMap(\.attachments) + attachments
        quote = asked.lazy.compactMap(\.quote).first ?? quote
    }

    // MARK: - Changing a question

    /// The last question that was typed or picked, for ⌘E.
    var lastQuestion: Turn? { turns.last { asked($0) != nil } }

    /// The first question about a clip, which the request has rather than the turn.
    func opens(_ turn: Turn) -> Bool { !isChat && turn.id == turns.first?.id }

    /// What was asked, as it's shown; nil for something sent without a word.
    func asked(_ turn: Turn) -> String? { turn.question ?? (opens(turn) ? request.title : nil) }

    /// The one text it's about, if that is all there is.
    private func text(of turn: Turn) -> String? {
        if opens(turn) {
            if let text = request.text { return text }
            guard request.items.count == 1, let item = request.items.first, !item.isImage, item.page == nil else { return nil }
            return item.text
        }
        let texts = turn.attachments.compactMap { if case .text(let text) = $0.content { text } else { nil } }
        return texts.count == 1 ? texts[0] : nil
    }

    func copyQuestion(_ turn: Turn) { asked(turn).map { store.copyWithoutSaving($0) } }

    /// Not while an answer is coming: Esc gives its question back to be changed.
    func edit(_ turn: Turn) {
        guard !working, canType, var question = asked(turn) else { return NSSound.beep() }
        // Already open: what was typed there stays, as it does when another one is looked at in between.
        guard editing?.id != turn.id else { return }
        if let editing { drafts[editing.id] = editing }
        if let draft = drafts.removeValue(forKey: turn.id) { return editing = draft }
        // A saved prompt is shown by its name; its words are what can be changed.
        if turn.question == nil, request.action == nil { question = request.request }
        let text = text(of: turn)
        editing = Editing(id: turn.id, start: question, words: question, startText: text, text: text)
    }

    private var drafts: [UUID: Editing] = [:]

    func cancelEdit() {
        editing = nil
        typesEdit = false
    }

    /// Asks the question in its new words. Its answer and all that came after give way to the new one.
    func sendEdit() {
        guard let editing, !working, let i = turns.firstIndex(where: { $0.id == editing.id }) else { return cancelEdit() }
        let words = editing.words.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = editing.text != editing.startText ? editing.text : nil
        guard !words.isEmpty, text?.allSatisfy(\.isWhitespace) != true else { return NSSound.beep() }
        cancelEdit()
        // Nothing changed: what there is still answers it.
        let isSame = words == editing.start.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSame || text != nil else { return }
        var old = turns[i], all = (turns, source, request)
        if opens(old) {
            // Only here: the clip itself stays as it is.
            if let text { request.change(text: text) }
            if old.question == nil, !isSame { request.change(question: words) }
        } else if let text, let at = old.attachments.firstIndex(where: { if case .text = $0.content { true } else { false } }) {
            old.attachments[at] = .text(text)
        }
        let isFirst = opens(old) && old.question == nil
        turns.removeSubrange(i...)
        conversation = nil
        replaced = nil
        add(isFirst ? Turn(request: request.request, attachments: old.attachments)
            : isSame ? Turn(question: old.question, request: old.request, attachments: old.attachments, suggestion: old.suggestion, quote: old.quote)
            : Turn(question: words, request: Self.request(words, about: old.quote), attachments: old.attachments, quote: old.quote), restoring: all)
    }

    private static func request(_ words: String, about quote: String?) -> String { quote.map { AIPromptText.about($0, words) } ?? words }

    /// ⌘Z after a question was changed: what was there is back. False if there's nothing to bring back.
    func undoEdit() -> Bool {
        guard before != nil else { return false }
        let waiting = queued
        queued = []
        reset()
        _ = undoChange(opensAgain: false)
        giveBack(waiting)
        history?.save(self)
        return true
    }

    /// Gives back the changed question, without what went along with it: that is in the one that's back.
    private func undoChange(opensAgain: Bool = true) -> Turn? {
        guard let before, let changed = turns.last else { return nil }
        // Its text has no place in the field: the question is open for changing again, as it was sent.
        let words = opens(changed) && changed.question == nil && request.action != nil ? request.title : changed.question ?? request.request
        let text = text(of: changed), hadPlace = turns.count - 1
        (turns, source, request) = before
        if opensAgain, turns.indices.contains(hadPlace), opens(turns[hadPlace]) || text != self.text(of: turns[hadPlace]) {
            self.before = nil
            (replaced, conversation) = (nil, nil)
            edit(turns[hadPlace])
            editing?.words = words
            editing?.text = text
            return Turn()
        }
        self.before = nil
        replaced = nil
        conversation = nil
        return Turn(question: changed.question)
    }

    /// The last question once more, for another answer.
    func askAgain() {
        guard !working, !turns.isEmpty else { return }
        asksAgain = true
        replaceLast()
        send()
    }

    /// Another model was picked. A single answer is given anew by it; a longer conversation goes on
    /// with it from the next question.
    func providerChanged() {
        here = false
        readsWithService = access.usesKey
        switchEngine()
    }

    /// This Mac takes over from a service that is slow or failed.
    func answerHere() {
        here = true
        readsWithService = false
        switchEngine()
    }

    private func switchEngine() {
        let unanswered = working || failure != nil || asksConsent || turns.last?.answer.isEmpty == true
        guard turns.count == 1 || (unanswered && !isNew) else { standsInFor = nil; return source = provider }
        replaceLast()
        send()
    }

    func retry(withKey: Bool = false) {
        guard !turns.isEmpty else { return }
        if withKey { here = false }
        send()
    }

    func submit() {
        guard hasQuestion, canType else { return }
        guard attaching == 0 else { return goesWhenReady = true }
        let text = field.trimmingCharacters(in: .whitespacesAndNewlines)
        // Something sent without a word: what most people want to know about it.
        // Nothing said about the part that was picked, or only a page that couldn't be read.
        guard !text.isEmpty || quote == nil && attachments.contains(where: \.isReadable) else { return }
        let request = !text.isEmpty ? Self.request(text, about: quote) : attachments.contains { $0.jpeg != nil } ? "What is this? Explain what it shows." : "Explain this."
        let turn = Turn(question: text.isEmpty ? nil : text, request: request, attachments: attachments, quote: quote)
        field = ""
        attachments = []
        quote = nil
        refusal = nil
        if working { queued.append(turn) } else { add(turn) }
    }

    func ask(_ suggestion: AISuggestion) {
        guard canSuggest else { return }
        // A picture, page or text waiting over the field is what it's about; words typed there stay.
        let waits = picturesWait || pagesWait || waitingText != nil, about = waits ? attachments.filter(\.isReadable) : []
        if waits { attachments = [] }
        refusal = nil
        add(Turn(question: suggestion.title, request: suggestion.request, attachments: about, suggestion: suggestion))
    }

    private func add(_ turn: Turn, restoring old: (turns: [Turn], source: String, request: AnswerRequest)? = nil) {
        var turn = turn
        cancelEdit()
        (cleared, drafts) = (nil, [:])
        // Read past: it isn't told again.
        if isChat, access.usesKey, !settings.aboutYouSeen { settings.aboutYouSeen = true }
        before = old
        // One without an answer gives way to the next, which has its words and pictures too.
        if let last = turns.last, last.answer.isEmpty {
            turns.removeLast()
            turn.attachments = last.attachments + turn.attachments
            if turn.suggestion != nil, last.suggestion == nil, let typed = last.question {
                // Not what the suggestion asks: back where it was typed.
                field = [typed, field].filter { !$0.isEmpty }.joined(separator: "\n")
            } else if last.suggestion == nil, last.question != nil {
                turn.request = [last.question, turn.request].compactMap { $0 }.joined(separator: "\n")
                turn.question = [last.question, turn.question].compactMap { $0 }.joined(separator: "\n")
                if turn.question?.isEmpty == true { turn.question = nil }
            }
        }
        turns.append(turn)
        // A changed question keeps the chat's name, which the user knows it by.
        if isChat, turns.count == 1, old == nil {
            let name = (turn.question ?? turn.attachments.first?.name ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            title = String(name.prefix(80))
        }
        used = Date()
        history?.use(self)
        history?.save(self)
        send()
    }

    func agree() {
        // Settings may name another service by now, which hasn't been agreed to.
        if access.keyService == consentTo { access.allow() }
        send()
    }

    /// Not sent, now or later: this Mac answers, until someone else is picked at the top.
    func keepOnMac() {
        asksConsent = false
        access.keepOnMac()
        send()
    }

    /// Not sent: back to the answer there was. False with none, when there's nothing to show.
    func decline() -> Bool {
        asksConsent = false
        if restore() { return true }
        if let changed = undoChange() {
            giveBack([changed])
            history?.save(self)
            return true
        }
        guard turns.count > 1 || isChat else { return false }
        let last = turns.removeLast()
        giveBack([last])
        history?.save(self)
        return true
    }

    private var provider: String { here ? "On this Mac" : access.provider }

    private func consents() -> Bool {
        source = provider
        standsInFor = nil
        guard !here, access.needsConsent else { return true }
        consentShown = Date()
        consentTo = access.keyService
        asksConsent = true
        return false
    }

    /// Who answers now, as chosen here or in Settings.
    private var currentPartner: String { (here ? "mac" : access.terms) + aboutYou }

    private func engine() -> Result<AIConversation.Engine, TranslationFailure> {
        guard !here else { return .success(.onDevice) }
        let chosen = access.provider
        return access.engine { [weak self] other in
            self?.source = other?.title ?? chosen
            self?.standsInFor = other == nil ? nil : chosen
        }
    }

    /// Who would go on with an answer that broke off.
    var backupName: String? { here || !access.usesKey ? nil : access.keyService.flatMap(access.backup)?.title }

    /// The language to answer in; nil for the clip's own.
    private var answerLanguage: String? {
        if let language = request.language { return language }
        // Copied out as they are, never translated.
        if request.action?.keepsLanguage == true || request.action == .readText { return nil }
        // A picture has no language of its own: the first one the user reads.
        let picture = request.text == nil && request.items.allSatisfy(\.isImage)
        // Neither has an error: what a program writes says nothing about who reads it.
        return settings.aiLanguage ?? (picture || request.action == .findCause ? settings.translationTargets.first : nil)
    }

    private func readsText(_ turn: Turn) -> Bool { turn.suggestion?.readsText == true || (turn.question == nil && !isChat && request.action == .readText) }
    /// macOS is reading the words of a picture, whoever answers the rest.
    private var isReadingHere = false

    /// Sends the last message.
    private func send() {
        guard let turn = turns.last else { return }
        reset()
        let varied = asksAgain
        asksAgain = false
        let language = answerLanguage
        isReadingHere = readsText(turn) && !((readsWithService || TextRecognizer.isFailing) && access.usesKey && !here)
        if isReadingHere {
            source = "On this Mac"
            standsInFor = nil
            // The conversation doesn't know of it: told anew with the next question.
            conversation = nil
            return run { model, _ in
                let words = try await model.wordsInPictures()
                if words.isEmpty, TextRecognizer.isFailing {
                    // Not "no text": macOS couldn't read. The service does, if there's one.
                    guard model.access.usesKey, !model.here else { throw TranslationFailure.server(TextRecognizer.nothingFoundMessage) }
                    Task { @MainActor in model.send() }
                    throw CancellationError()
                }
                return words.isEmpty ? ("There's no text to read in this picture.", true) : (words, false)
            }
        }
        // Asked each time: Settings may say something else since the last question.
        guard consents() else { return }
        if partner != currentPartner {
            conversation = nil
            partner = currentPartner
        }
        let engine: AIConversation.Engine
        switch self.engine() {
        case .success(let ready): engine = ready
        case .failure(let problem): return fail(problem)
        }
        let known = settings.translationTargets, before = answer, last = turns.dropLast().last?.answer
        run { model, update in
            if let suggestion = turn.suggestion, let target = suggestion.language, !suggestion.standsAlone, case .onDevice = engine {
                // The answer there is, rather than what it was made from.
                let translated = try await AIConversation(engine: engine, instructions: AIPromptText.instructions(language: target))
                    .ask(AIAction.translate.request(language: target) + " Keep its bullets and ** signs.", readyMade: true, texts: [before], language: target, known: known, varied: varied, update: update)
                model.conversation = nil
                return (translated, false)
            }
            if let target = turn.suggestion?.language, case .onDevice = engine {
                // Apple's model copies a picture's words rather than translating them; given as text, it does.
                let texts = turn.attachments.compactMap(\.text)
                let words = texts.isEmpty ? try await model.wordsInPictures() : texts.joined(separator: "\n\n")
                guard !words.isEmpty else { return ("There's no text to read in this picture.", true) }
                let translated = try await AIConversation(engine: engine, instructions: AIPromptText.instructions(language: target))
                    .ask(AIAction.translate.request(language: target, subject: .text), readyMade: true, texts: [words], language: target, known: known, varied: varied, update: update)
                model.conversation = nil
                return (translated, false)
            }
            let conversation = try await model.conversation(with: engine, language: language)
            let isFirst = before.isEmpty && !model.isChat
            if model.isChat || (!turn.attachments.isEmpty || turn.quote != nil) && !isFirst {
                // About a part of the text, it isn't the text: Paste keeps to that one.
                return (try await model.say(turn, in: conversation, after: last, varied: varied, update: update), turn.quote != nil && !model.isChat)
            }
            if isFirst {
                // Nothing answered yet: the clips go along.
                var material = try await model.material(pictures: conversation.seesPictures)
                let attached = try await model.contents(of: turn, pictures: conversation.seesPictures)
                material.texts += attached.texts
                material.images += attached.images
                // Closed while a picture was being read: nothing goes out any more.
                try Task.checkCancellation()
                let readyMade = turn.question == nil && model.request.action != nil
                return (try await conversation.ask(turn.request, readyMade: readyMade, texts: material.texts, images: material.images,
                                                   language: language, known: known, varied: varied, action: readyMade ? model.request.action : nil, note: model.request.note,
                                                   read: await model.reading(material.images, for: conversation), update: update), false)
            }
            if let suggestion = turn.suggestion, suggestion.standsAlone {
                // The small model is shown the picture again rather than relying on what it remembers of it.
                if case .onDevice = engine, let action = suggestion.action, let pictures = try? await model.material(pictures: conversation.seesPictures), !pictures.images.isEmpty,
                   let answer = try await conversation.explain(suggestion.request, action: action, typed: false, texts: pictures.texts, images: pictures.images,
                                                               read: await model.reading(pictures.images, for: conversation), language: language ?? known.first, varied: varied, update: update) {
                    return (answer, false)
                }
                return (try await conversation.ask(suggestion.request, readyMade: true, texts: [], language: nil, known: known, varied: varied, update: update), false)
            }
            let source = model.request.text ?? model.request.texts.joined(separator: "\n\n")
            return try await conversation.reply(turn.request, asked: turn.suggestion.map { .change($0.request) }, to: before, source: source,
                                                language: language, reader: known.first, varied: varied, update: update)
        }
    }

    /// The conversation so far, told anew to a model that wasn't in it.
    @MainActor
    private func conversation(with engine: AIConversation.Engine, language: String?) async throws -> AIConversation {
        if let conversation { return conversation }
        var small = false
        if case .onDevice = engine { small = true }
        let words = String((request.text ?? request.items.compactMap(\.text).joined(separator: "\n")).prefix(4000))
        let instructions = isChat ? AIPromptText.chat(small: small) : AIPromptText.instructions(language: language, look: look, small: small)
            + (request.action == .rewrite ? AIPromptText.natural(in: AILanguage.of(words, known: settings.translationTargets), text: words)
               : request.action == .reply ? AIPromptText.natural(in: AILanguage.of(words, known: settings.translationTargets)) : "") + (request.action == .reply ? AIPromptText.style(settings.writingStyle) : "")
        let told = instructions + aboutYou
        let sees = AIConversation(engine: engine, instructions: "").seesPictures
        var said: [AITurn] = []
        for (i, turn) in turns.dropLast().enumerated() where !turn.answer.isEmpty {
            var (texts, images) = try await contents(of: turn, pictures: sees)
            if i == 0, !isChat, let material = try? await material(pictures: sees) {
                texts = material.texts + texts
                images = material.images + images
            }
            said += [AITurn(.user, AIPromptText.message(turn.request, texts: texts, pictures: images.count), images: images), AITurn(.assistant, isChat ? turn.answer : AIFollowUp.said(turn.answer, isAside: turn.isAside))]
        }
        try Task.checkCancellation()
        let made = AIConversation(engine: engine, instructions: told, turns: said)
        conversation = made
        return made
    }

    /// What went along with a question, as the model can take it.
    @MainActor
    private func contents(of turn: Turn, pictures: Bool) async throws -> (texts: [String], images: [Data]) {
        var texts = turn.attachments.compactMap(\.text)
        let images = turn.attachments.compactMap(\.jpeg)
        guard texts.reduce(0, { $0 + $1.count }) <= AIPromptText.maxLength else { throw AIFailure.tooMuch }
        if pictures || images.isEmpty { return (texts, images) }
        for picture in turn.attachments where picture.jpeg != nil {
            if let text = await picture.readText(languages: store.recognitionLanguages), !text.isEmpty { texts.append(text) }
        }
        return (texts, [])
    }

    /// The words in the pictures that go along, for Apple's model: it takes small print for something else.
    @MainActor
    private func reading(_ images: [Data], of turn: Turn? = nil, for conversation: AIConversation) async -> [String] {
        guard case .onDevice = conversation.engine, !images.isEmpty else { return [] }
        let sent = (turn ?? turns.last)?.attachments.filter { $0.jpeg != nil } ?? [], languages = store.recognitionLanguages
        let work = Task { @MainActor [weak self] () -> [String] in
            guard sent.isEmpty else {
                var read: [String] = []
                for picture in sent { read.append(await picture.readText(languages: languages) ?? "") }
                return read
            }
            _ = try? await self?.material(pictures: false)
            return self?.request.pictureTexts ?? []
        }
        // Usually well under a second. When macOS has to make its reader ready, or can't, that takes up to a minute
        // and a half: the picture alone has to do then.
        return await withCheckedContinuation { done in
            var isDone = false
            func finish(_ read: [String]) {
                guard !isDone else { return }
                isDone = true
                done.resume(returning: read)
            }
            Task { @MainActor in finish(await work.value) }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                finish([])
            }
        }
    }

    /// The words in the pictures sent last, read by Vision.
    @MainActor
    private func wordsInPictures() async throws -> String {
        var texts: [String] = []
        if let turn = turns.last(where: { $0.attachments.contains { $0.jpeg != nil } }) {
            texts = try await contents(of: Turn(attachments: turn.attachments.filter { $0.jpeg != nil }), pictures: false).texts
        } else {
            _ = try? await material(pictures: false)
            texts = (request.pictureTexts ?? []).filter { !$0.isEmpty }
        }
        return texts.joined(separator: "\n\n")
    }

    /// A message of its own, in a chat or with something attached.
    @MainActor
    private func say(_ turn: Turn, in conversation: AIConversation, after last: String?, varied: Bool, update: (String) -> Void) async throws -> String {
        let known = settings.translationTargets
        let (texts, images) = try await contents(of: turn, pictures: conversation.seesPictures)
        if !turn.attachments.isEmpty, texts.isEmpty, images.isEmpty { throw AIFailure.cannotSee }
        try Task.checkCancellation()
        var message = AIPromptText.message(turn.request, texts: texts, pictures: images.count)
        // Named to the model when the words don't tell it, or it's the small one, which guesses.
        // A picture is described in the user's own language, whatever the text read in it before was in.
        let words = turn.suggestion == nil ? turn.question : turn.suggestion?.standsAlone == true ? nil : last
        var isOnDevice = false
        if case .onDevice = conversation.engine { isOnDevice = true }
        if turn.suggestion?.language == nil, turn.suggestion?.readsText != true, words == nil || isOnDevice || turn.suggestion != nil {
            // A reply is written in the language of what it answers.
            let own = turn.suggestion?.action?.keepsLanguage == true ? texts.first.flatMap { AILanguage.of($0, known: known) } : nil
            let language = own ?? words.flatMap { AILanguage.of($0, known: known) } ?? settings.aiLanguage ?? known.first ?? "en"
            message += "\n\nAnswer in \(Translator.fullName(of: language))\(turn.question == nil || turn.suggestion != nil ? "." : ", unless the request names another language.")"
        }
        guard isOnDevice else { return try await conversation.send(message, images: images, update: update) }
        // Told in words to say it shorter, the small model left a line or two of a whole page.
        if let last, turn.attachments.isEmpty, turn.quote == nil, turn.suggestion?.request == AISuggestion.chat[0].request || turn.suggestion == nil && AIFollowUp.asksForLess(turn.request),
           let shorter = try await conversation.shorten(last, language: AILanguage.of(last, known: known), varied: varied, update: update) { return shorter }
        // The same for the other two, which came back word for word.
        if let last, turn.suggestion?.request == AISuggestion.simpler.request,
           let simpler = try await conversation.simplify(last, language: AILanguage.of(last, known: known), varied: varied, update: update) { return simpler }
        if let last, turn.suggestion?.request == AISuggestion.chat[1].request, let about = turns.dropLast().last(where: { !$0.attachments.isEmpty }) {
            let (texts, images) = try await contents(of: about, pictures: conversation.seesPictures)
            if let more = try await conversation.explain(turn.request, action: .explain, typed: false, texts: texts, images: images,
                                                          read: await reading(images, of: about, for: conversation), language: AILanguage.of(last, known: known), varied: varied, update: update),
               more.count > last.count { return more }
        }
        let read = await reading(images, for: conversation)
        // Sent without a word, it's to be explained.
        let action = turn.suggestion?.action ?? (turn.question == nil && turn.suggestion == nil ? .explain : nil)
        if turn.suggestion == nil || action != nil {
            let language = turn.question.flatMap { turn.suggestion == nil ? AILanguage.of($0, known: known) : nil } ?? settings.aiLanguage ?? known.first
            if let answer = try await conversation.explain(turn.request, action: action, typed: turn.question != nil && turn.suggestion == nil, texts: texts, images: images,
                                                           read: read, language: language, varied: varied, update: update) { return answer }
        }
        return try await conversation.send(message + AIPromptText.reading(read), images: images, exact: !varied, update: update)
    }

    private func run(_ body: @escaping @MainActor (AnswerModel, @escaping (String) -> Void) async throws -> (text: String, isAside: Bool)) {
        working = true
        turns[turns.count - 1].stopped = false
        turns[turns.count - 1].isCut = nil
        turns[turns.count - 1].brokeOff = nil
        used = Date()
        history?.use(self)
        history?.save(self)
        clock = Task { @MainActor [weak self] in
            // Most answers begin well before this; past it, the wait is told and there's a way out.
            // A thorough one takes its time, and was asked to.
            let patience = self?.offersFast == true ? 20 : 8
            try? await Task.sleep(for: .seconds(patience))
            for seconds in patience... {
                guard !Task.isCancelled, let self, self.working, !self.writing else { return }
                self.live.waited = seconds
                try? await Task.sleep(for: .seconds(1))
            }
        }
        task = Task { @MainActor [weak self] in
            do {
                // Some models send hundreds of words a second: drawn 16 times a second, it reads
                // the same and costs a fraction. The whole answer is set at the end.
                var drawn = Date.distantPast
                guard let model = self else { return }
                let reply = try await body(model) { [weak self] part in
                    guard !Task.isCancelled, let self else { return }
                    self.latest = part
                    guard Date().timeIntervalSince(drawn) > 0.06 else { return }
                    drawn = Date()
                    self.live.text = part
                    if !self.writing { self.writing = true }
                }
                guard !Task.isCancelled, let self else { return }
                self.finish(reply.text, isAside: reply.isAside)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), let self else { return }
                let written = self.latest.trimmingCharacters(in: .whitespacesAndNewlines)
                if error as? AIFailure == .cut, !written.isEmpty { return self.finish(written, isAside: self.turns.count > 1 && !self.isChat, isCut: true) }
                // What it wrote before it broke off is kept, unless there's a whole answer to go back to.
                if StandIns.passes(error), !written.isEmpty, self.replaced == nil {
                    self.turns[self.turns.count - 1].brokeOff = self.source
                    return self.finish(written, isAside: self.turns.count > 1 && !self.isChat, isCut: true)
                }
                self.fail(error)
            }
        }
    }

    private func finish(_ text: String, isAside: Bool, isCut: Bool = false) {
        turns[turns.count - 1].isCut = isCut ? true : nil
        turns[turns.count - 1].isAside = isAside
        turns[turns.count - 1].answer = text
        turns[turns.count - 1].isLaidOut = isAside ? nil : isLaidOut(text)
        replaced = nil
        reset()
        // The service doesn't know its answer was kept: told anew with the next question.
        if isCut { conversation = nil }
        history?.save(self)
        if !queued.isEmpty { add(queued.removeFirst()) }
    }

    private func fail(_ error: Error) {
        let message = error.localizedDescription
        reset()
        conversation = nil
        if let changed = before == nil || replaced != nil || error as? AIFailure != .tooMuch ? nil : undoChange() {
            giveBack([changed] + queued)
            queued = []
            refusal = message
            history?.save(self)
            return
        }
        if error is PageText.Failure { unreadPage = request.link }
        // Can't work however often it's asked: back to the field, to take something out.
        if let error = error as? AIFailure, [.tooMuch, .cannotSee].contains(error), replaced == nil, turns.count > 1 || isChat, let last = turns.last, last.suggestion == nil {
            turns.removeLast()
            giveBack([last] + queued)
            queued = []
            refusal = message
            history?.save(self)
            return
        }
        // The answer there was is worth more than the news that there's no other.
        if restore() { refusal = message } else { failure = message }
        // What was to follow is given back rather than sent after a question without an answer.
        giveBack(queued)
        queued = []
        history?.save(self)
    }

    /// The clips' texts and pictures. A model that can't look at pictures gets the text read in them.
    @MainActor
    private func material(pictures: Bool) async throws -> (texts: [String], images: [Data]) {
        if let text = request.text {
            guard text.count <= AIPromptText.maxLength else { throw AIFailure.tooMuch }
            return ([text], [])
        }
        // Kept once read: the clips may be gone when the chat is gone on with.
        if request.pictures.isEmpty {
            let items = request.items.filter(\.isImage)
            guard items.count <= 10 else { throw TranslationFailure.server("That's more than 10 pictures. Pick fewer.") }
            var images: [Data] = []
            for item in items { if let jpeg = await access.picture(of: item).value { images.append(jpeg) } }
            if !images.isEmpty { request.pictures = images }
        }
        if !pictures, request.pictureTexts == nil, !request.pictures.isEmpty {
            // From the clips as they are, while there are any: fine print is lost in what is sent.
            let files = request.items.filter(\.isImage).compactMap(store.pictureURL).compactMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
            let images = files.isEmpty ? request.pictures : files, languages = store.recognitionLanguages
            let read = await Task.detached {
                var texts: [String] = []
                for image in images { texts.append(await AIPicture.text(in: image, languages: languages) ?? "") }
                return texts
            }.value
            request.pictureTexts = read
        }
        let links = request.items.compactMap(\.page)
        if request.pages == nil, !links.isEmpty {
            guard links.count <= 10 else { throw TranslationFailure.server("That's more than 10 links. Pick fewer.") }
            live.isReading = true
            defer { live.isReading = false }
            if settings.linkPreviews { links.forEach { LinkPreviews.shared.load($0.absoluteString) } }
            let languages = store.recognitionLanguages
            // At the same time: each may take seconds.
            let reads = links.map { link in Task { try await PageReader.shared.page(link, languages: languages) } }
            var pages: [PageText] = []
            for (link, read) in zip(links, reads) {
                do { pages.append(try await read.value) } catch {
                    // Among other clips it's told to the model; alone there's nothing to ask about.
                    guard request.items.count > 1, !(error is CancellationError) else { throw error }
                    pages.append(PageText(url: link, title: nil, text: "(The page \(link.absoluteString) could not be read. Say so, and never guess what is on it.)"))
                }
            }
            try Task.checkCancellation()
            // Room is left for the question; that some is missing is told to the model.
            let most = AIPromptText.maxLength * 9 / 10 / links.count
            for (i, page) in pages.enumerated() where page.text.count > most { pages[i].text = page.text.prefix(most) + "\n(The rest of this page is too long to go along.)" }
            request.pages = pages
        }
        let texts = request.texts + (pictures ? [] : request.pictureTexts ?? [])
        let images = pictures ? request.pictures : []
        if texts.allSatisfy({ $0.isEmpty }), images.isEmpty { throw AIFailure.cannotSee }
        guard texts.reduce(0, { $0 + $1.count }) <= AIPromptText.maxLength else { throw AIFailure.tooMuch }
        return (texts, images)
    }

    // MARK: - Using the answer

    /// Whether a model laid it out. A text to paste, or one read in a picture, has only signs of its own.
    /// `written` is what there is of an answer still being written.
    func isMarkdown(_ turn: Turn, written: String? = nil) -> Bool {
        if let suggestion = turn.suggestion, suggestion.standsAlone { return !suggestion.readsText && (isChat || suggestion.language == nil) }
        if look == .asAsked, !turn.isAside { return written.map { isLaidOut($0) == true } ?? (turn.isLaidOut == true) }
        return isChat || turn.isAside || look != .plain
    }

    /// What answers about these clips look like.
    private var look: AIPromptText.Look {
        // Of a picture, the words are copied out with tabs, for a spreadsheet.
        if request.action == .table, !request.items.contains(where: \.isImage) { return .table }
        if request.action == .translate { return .asAsked }
        if let action = request.action { return action.look }
        return materialHasSigns ? .plain : .byRequest
    }

    /// Code, or a Markdown file: what is made of it keeps those signs, so they can't also be layout.
    private var materialHasSigns: Bool {
        if let hasSigns { return hasSigns }
        let has = AnswerBlock.hasSigns(String((request.text ?? request.items.compactMap { $0.page == nil ? $0.text : nil }.joined(separator: "\n")).prefix(20_000)))
        hasSigns = has
        return has
    }
    private var hasSigns: Bool?

    /// An answer as it's pasted and copied.
    func copyable(_ turn: Turn) -> AnswerCopy { AnswerCopy(turn.answer, markdown: isMarkdown(turn)) }

    /// The one Paste and Copy take.
    var copyableAnswer: AnswerCopy { turns.last { !$0.answer.isEmpty && !$0.isAside }.map(copyable) ?? AnswerCopy("", markdown: false) }

    /// Whether a word is anywhere in it; for searching.
    private var foldedText: String?
    func find(_ words: [String]) -> Bool {
        let names = Self.folded(title + "\n" + subjectLine)
        let said = foldedText ?? Self.folded(([request.text ?? ""] + request.items.compactMap(\.text) + (request.pages ?? []).map(\.material) + turns.flatMap { [$0.question ?? "", $0.answer] }
            + turns.flatMap { $0.attachments.map(\.name) }).joined(separator: "\n"))
        foldedText = said
        return words.allSatisfy { names.contains($0) || said.contains($0) }
    }

    /// The line a searched word is in, when the title doesn't have it.
    func line(with word: String) -> String? {
        guard !Self.folded(title + subjectLine).contains(word) else { return nil }
        for text in turns.flatMap({ [$0.question ?? "", $0.answer] }) {
            for line in text.split(whereSeparator: \.isNewline) where Self.folded(String(line)).contains(word) {
                // From a little before the word, so it's in sight.
                let folded = Self.folded(String(line))
                let start = folded.range(of: word).map { folded.distance(from: folded.startIndex, to: $0.lowerBound) } ?? 0
                return (start > 14 ? "…" : "") + line.dropFirst(start > 14 ? start - 8 : 0).prefix(80)
            }
        }
        return nil
    }

    /// Without accents and capitals, so "phat hanh" finds "Phát hành".
    static func folded(_ text: String) -> String {
        text.searchFolded
    }

    /// Copies an answer and keeps it in the clip list.
    func copy(_ answer: AnswerCopy) {
        // Already a clip, such as a sentence that had nothing to correct: adding it again would move
        // that clip to the front and change where it says it's from.
        if !store.items.contains(where: { $0.isTextual && $0.text == answer.plain }),
           let item = store.addText(answer.plain, source: "AI", html: answer.html) {
            store.copyToPasteboard(item)
        } else {
            store.copyWithoutSaving(answer.plain, html: answer.html)
        }
    }
}
