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
    /// The clips' pictures as they were sent, for when the clips are gone.
    var pictures: [Data] = []
    /// The text read in them, for a model that can't look at pictures.
    var pictureTexts: [String]?

    static let chat = AnswerRequest(title: "New chat", request: "")
    var isChat: Bool { items.isEmpty && text == nil }

    /// The same for the same thing asked about the same clips, unchanged since.
    var key: String {
        [request, text ?? items.map { "\($0.id) \($0.contentKey.hashValue)" }.joined(separator: ",")].joined(separator: "\u{1}")
    }

    var subject: AIAction.Subject { items.count > 1 ? .several : items.first?.isImage == true ? .image : .text }
}

/// The words being written, apart from the model: each new one redraws the text and nothing else.
final class AnswerText: ObservableObject {
    @Published fileprivate(set) var text = ""
    /// Seconds without a word, once that's longer than it usually takes; else 0.
    @Published fileprivate(set) var waited = 0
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
        /// The service ended it at its longest; nil in chats from before this was told.
        var isCut: Bool?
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
    private var settings: AppSettings { access.settings }

    @Published private(set) var request: AnswerRequest { didSet { foldedText = nil } }
    /// The last one is being answered while `working`.
    @Published private(set) var turns: [Turn] = [] { didSet { foldedText = nil } }
    let live = AnswerText()
    @Published private(set) var working = false
    /// The first words are there, so no more waiting is shown.
    @Published private(set) var writing = false
    @Published private(set) var failure: String?
    @Published private(set) var asksConsent = false
    @Published private(set) var source = ""
    @Published private(set) var title = ""
    @Published var field = ""
    /// What goes along with the question being typed.
    @Published private(set) var attachments: [AnswerAttachment] = []
    /// Something couldn't be attached: said over the field until the next change.
    @Published private(set) var refusal: String?
    /// Pictures and files still being made ready to go along.
    @Published private(set) var attaching = 0
    /// Return was pressed before they were: the question goes out once they are.
    private var submitsWhenReady = false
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
    private var prefersKey = false
    /// This Mac answers instead, chosen while a service kept the user waiting.
    private var here = false
    private var asksAgain = false

    init(_ request: AnswerRequest, access: AIAccess, history: AnswerHistory) {
        id = UUID()
        isFromBefore = false
        self.request = request
        self.access = access
        self.history = history
        store = access.store
        title = request.title.replacingOccurrences(of: "\n", with: " ")
        source = access.provider()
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
        field = saved.draft ?? ""
        source = saved.source
        self.access = access
        self.history = history
        store = access.store
    }

    var saved: SavedChat { SavedChat(id: id, used: used, title: title, source: source, request: request, turns: replaced.map { turns.dropLast() + [$0.turn] } ?? turns, pinned: isPinned ? true : nil,
                                          draft: field.isEmpty ? nil : field) }

    /// Taken off the list before anything was asked: what was in the field goes with it.
    func forget() {
        field = ""
        attachments = []
        refusal = nil
        submitsWhenReady = false
        title = request.title.replacingOccurrences(of: "\n", with: " ")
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
        return request.items.count > 1 ? "these clips" : request.items.first?.isImage == true ? "this picture" : "this clip"
    }

    /// What it's about in a few words, to tell conversations apart.
    var subjectLine: String {
        func oneLine(_ text: String) -> String { text.prefix(300).split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        if isChat { return "" }
        if let text = request.text { return oneLine(text) }
        if request.items.count > 1 { return "\(request.items.count) clips" }
        guard let item = request.items.first else { return "" }
        return item.title ?? (item.isImage ? "Picture" : oneLine(item.text ?? ""))
    }

    /// The answer Paste and Copy act on: the last finished one that is the text itself.
    var answer: String { turns.last { !$0.answer.isEmpty && !$0.isAside }?.answer ?? "" }

    var canUse: Bool { !working && !answer.isEmpty }
    /// A question can always be typed: while an answer is being written it waits for its turn.
    var canType: Bool { access.canAsk && !asksConsent }
    /// There's something to send.
    var hasQuestion: Bool { attaching > 0 || !attachments.isEmpty || !field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var picturesWait: Bool { attachments.contains { $0.jpeg != nil } }

    var suggestions: [AISuggestion] {
        if picturesWait { return AISuggestion.waiting(language: settings.translationTargets.first ?? "en") }
        if isChat, turns.contains(where: { $0.attachments.contains { $0.jpeg != nil } }) {
            return AISuggestion.chatWithPicture(language: settings.translationTargets.first ?? "en")
        }
        return ownSuggestions
    }

    private var ownSuggestions: [AISuggestion] {
        isChat ? AISuggestion.chat : AISuggestion.all(for: request.subject).filter { $0.title != title }
    }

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
        attach {
            let made = await load()
            let ids = made.compactMap { try? $0.get().id }
            await MainActor.run { self.offered = Set(ids) }
            return made
        }
    }

    func offer(_ items: [ClipItem]) {
        let store = store
        offer {
            var made: [AnswerAttachment.Made] = []
            for item in items { made.append(await AnswerAttachment.clip(item, in: store)) }
            return made
        }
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

    func attach(_ item: ClipItem) {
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
        guard submitsWhenReady, attaching == 0 else { return }
        submitsWhenReady = false
        // Not without something the user meant to send along.
        if refusal == nil { submit() }
    }

    func detach(_ attachment: AnswerAttachment) {
        attachments.removeAll { $0.id == attachment.id }
        refusal = nil
    }

    /// Esc in an unsent question. False if there was none.
    func clearQuestion() -> Bool {
        guard hasQuestion else { return false }
        if field.isEmpty { attachments = [] }
        field = ""
        refusal = nil
        submitsWhenReady = false
        // One whose question was taken back, and now given up.
        if isNew, attachments.isEmpty, title != request.title {
            title = request.title
            history?.remove(self)
        }
        return true
    }

    var canSuggest: Bool { canType && attaching == 0 && !working && (canUse || picturesWait) }

    /// A failed answer from this Mac can be tried with the key, unless the user said this Mac only.
    var offersKey: TranslationService? {
        guard failure != nil, settings.aiProvider == .automatic, !here, !access.usesKey(prefersKey: prefersKey) else { return nil }
        return access.keyService
    }

    /// Whether this Mac could answer in place of a service that is slow or fails.
    var offersMac: Bool { !here && access.usesKey(prefersKey: prefersKey) && access.onDevice == .ready }

    /// Whether a faster model could answer. With one sample picture, Gemini's small one took 0.6–1.8 s
    /// to the first word, and a larger one 11–79 s.
    var offersFast: Bool { !here && access.usesKey(prefersKey: prefersKey) && access.speed == .thorough }

    func useFast() {
        settings.aiSpeed = .fast
        switchEngine()
    }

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
        asksConsent = false
        live.text = ""
        live.waited = 0
        latest = ""
    }

    /// Stops the answer being written. What there is of it stays; with nothing yet, typed words go back
    /// to the field, to be changed and asked again.
    func stop() {
        // Nor does a question go out that waits for its picture.
        submitsWhenReady = false
        guard working, var last = turns.last else { return }
        let written = latest.trimmingCharacters(in: .whitespacesAndNewlines)
        reset()
        conversation = nil
        var back = queued
        queued = []
        if !restore() {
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
        turns[turns.count - 1] = Turn(question: last.question, request: last.request, attachments: last.attachments, suggestion: last.suggestion)
        conversation = nil
    }

    /// Questions that didn't go out are put back where they were typed, before what's typed since.
    private func giveBack(_ asked: [Turn]) {
        guard !asked.isEmpty else { return }
        // A suggestion's words weren't typed; what went along with it was put there by the user.
        field = (asked.compactMap { $0.suggestion == nil ? $0.question : nil } + [field]).filter { !$0.isEmpty }.joined(separator: "\n")
        attachments = asked.flatMap(\.attachments) + attachments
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
        prefersKey = false
        here = false
        switchEngine()
    }

    /// This Mac takes over from a service that is slow or failed.
    func answerHere() {
        here = true
        switchEngine()
    }

    private func switchEngine() {
        let unanswered = working || failure != nil || asksConsent || turns.last?.answer.isEmpty == true
        guard turns.count == 1 || (unanswered && !isNew) else { return source = provider }
        replaceLast()
        send()
    }

    func retry(withKey: Bool = false) {
        guard !turns.isEmpty else { return }
        if withKey { prefersKey = true }
        send()
    }

    func submit() {
        guard hasQuestion, canType else { return }
        guard attaching == 0 else { return submitsWhenReady = true }
        let text = field.trimmingCharacters(in: .whitespacesAndNewlines)
        // Something sent without a word: what most people want to know about it.
        let request = !text.isEmpty ? text : attachments.contains { $0.jpeg != nil } ? "What is this? Explain what it shows." : "Explain this."
        let turn = Turn(question: text.isEmpty ? nil : text, request: request, attachments: attachments)
        field = ""
        attachments = []
        refusal = nil
        if working { queued.append(turn) } else { add(turn) }
    }

    func ask(_ suggestion: AISuggestion) {
        guard canSuggest else { return }
        // A picture waiting over the field is what it's about; words typed there stay.
        let pictures = picturesWait ? attachments : []
        attachments = picturesWait ? [] : attachments
        refusal = nil
        add(Turn(question: suggestion.title, request: suggestion.request, attachments: pictures, suggestion: suggestion))
    }

    private func add(_ turn: Turn) {
        var turn = turn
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
        if isChat, turns.count == 1 {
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

    /// Not sent: back to the answer there was. False with none, when there's nothing to show.
    func decline() -> Bool {
        asksConsent = false
        if restore() {
            prefersKey = false
            return true
        }
        guard turns.count > 1 || isChat else { return false }
        let last = turns.removeLast()
        giveBack([last])
        history?.save(self)
        return true
    }

    private var provider: String { here ? "On this Mac" : access.provider(prefersKey: prefersKey) }

    private func consents() -> Bool {
        source = provider
        guard !here, access.needsConsent(prefersKey: prefersKey) else { return true }
        consentShown = Date()
        consentTo = access.keyService
        asksConsent = true
        return false
    }

    /// Who answers now, as chosen here or in Settings.
    private var currentPartner: String {
        guard !here, access.usesKey(prefersKey: prefersKey), let service = access.keyService else { return "mac" }
        return "\(service.rawValue) \(access.model(of: service, at: settings.aiSpeed)) \(settings.aiSpeed == .thorough)"
    }

    private func engine() -> Result<AIConversation.Engine, TranslationFailure> { here ? .success(.onDevice) : access.engine(prefersKey: prefersKey) }

    /// The language to answer in; nil for the clip's own.
    private var answerLanguage: String? {
        if request.action?.keepsLanguage == true { return nil }
        // A picture has no language of its own: the first one the user reads.
        let picture = request.text == nil && request.items.allSatisfy(\.isImage)
        return settings.aiLanguage ?? (picture ? settings.translationTargets.first : nil)
    }

    /// Sends the last message.
    private func send() {
        guard let turn = turns.last else { return }
        reset()
        let varied = asksAgain
        asksAgain = false
        let language = answerLanguage
        if turn.suggestion?.readsText == true || (turn.question == nil && !isChat && request.action == .readText) {
            source = "On this Mac"
            // The conversation doesn't know of it: told anew with the next question.
            conversation = nil
            return run { model, _ in
                let words = try await model.wordsInPictures()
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
            if let target = turn.suggestion?.language, case .onDevice = engine {
                // Apple's model copies a picture's words rather than translating them; given as text, it does.
                let words = try await model.wordsInPictures()
                guard !words.isEmpty else { return ("There's no text to read in this picture.", true) }
                let translated = try await AIConversation(engine: engine, instructions: AIPromptText.instructions(language: target))
                    .ask(AIAction.translate.request(language: target, subject: .text), readyMade: true, texts: [words], language: target, known: known, varied: varied, update: update)
                model.conversation = nil
                return (translated, false)
            }
            let conversation = try await model.conversation(with: engine, language: language)
            let isFirst = before.isEmpty && !model.isChat
            if model.isChat || !turn.attachments.isEmpty && !isFirst {
                return (try await model.say(turn, in: conversation, after: last, varied: varied, update: update), false)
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
                                                   language: language, known: known, varied: varied, update: update), false)
            }
            if let suggestion = turn.suggestion, suggestion.standsAlone {
                return (try await conversation.ask(suggestion.request, readyMade: true, texts: [], language: nil, known: known, varied: varied, update: update), false)
            }
            let source = model.request.text ?? model.request.items.compactMap { $0.isImage ? nil : $0.text }.joined(separator: "\n\n")
            return try await conversation.reply(turn.request, asked: turn.suggestion.map { .change($0.request) }, to: before, source: source,
                                                language: language, reader: known.first, varied: varied, update: update)
        }
    }

    /// The conversation so far, told anew to a model that wasn't in it.
    @MainActor
    private func conversation(with engine: AIConversation.Engine, language: String?) async throws -> AIConversation {
        if let conversation { return conversation }
        let instructions = isChat ? AIPromptText.chat : AIPromptText.instructions(language: language)
        let sees = AIConversation(engine: engine, instructions: "").seesPictures
        var said: [AITurn] = []
        for (i, turn) in turns.dropLast().enumerated() where !turn.answer.isEmpty {
            var (texts, images) = try await contents(of: turn, pictures: sees)
            if i == 0, !isChat, let material = try? await material(pictures: sees) {
                texts = material.texts + texts
                images = material.images + images
            }
            said += [AITurn(.user, AIPromptText.message(turn.request, texts: texts, pictures: images.count), images: images), AITurn(.assistant, turn.answer)]
        }
        try Task.checkCancellation()
        let made = AIConversation(engine: engine, instructions: instructions, turns: said)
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
        if turn.suggestion?.language == nil, words == nil || isOnDevice || turn.suggestion != nil {
            let language = words.flatMap { AILanguage.of($0, known: known) } ?? settings.aiLanguage ?? known.first ?? "en"
            message += "\n\nAnswer in \(Translator.fullName(of: language))\(turn.question == nil || turn.suggestion != nil ? "." : ", unless the request names another language.")"
        }
        return try await conversation.send(message, images: images, exact: isOnDevice && !varied, update: update)
    }

    private func run(_ body: @escaping @MainActor (AnswerModel, @escaping (String) -> Void) async throws -> (text: String, isAside: Bool)) {
        working = true
        turns[turns.count - 1].stopped = false
        turns[turns.count - 1].isCut = nil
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
                self.fail(error)
            }
        }
    }

    private func finish(_ text: String, isAside: Bool, isCut: Bool = false) {
        turns[turns.count - 1].isCut = isCut ? true : nil
        turns[turns.count - 1].isAside = isAside
        turns[turns.count - 1].answer = text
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
                for image in images { if let text = await AIPicture.text(in: image, languages: languages) { texts.append(text) } }
                return texts
            }.value
            request.pictureTexts = read
        }
        let texts = request.items.compactMap { $0.isImage ? nil : $0.text } + (pictures ? [] : request.pictureTexts ?? [])
        let images = pictures ? request.pictures : []
        if texts.allSatisfy({ $0.isEmpty }), images.isEmpty { throw AIFailure.cannotSee }
        guard texts.reduce(0, { $0 + $1.count }) <= AIPromptText.maxLength else { throw AIFailure.tooMuch }
        return (texts, images)
    }

    // MARK: - Using the answer

    /// Whether a model marked it up. Text made from a clip, or read in a picture, has only signs of its own.
    func isMarkdown(_ turn: Turn) -> Bool { isChat && turn.suggestion?.readsText != true }

    /// An answer as it's pasted and copied.
    func plain(_ turn: Turn) -> String { isMarkdown(turn) ? AnswerBlock.plain(turn.answer) : turn.answer }

    /// The one Paste and Copy take.
    var plainAnswer: String { turns.last { !$0.answer.isEmpty && !$0.isAside }.map(plain) ?? "" }

    /// Whether a word is anywhere in it; for searching.
    private var foldedText: String?
    func find(_ words: [String]) -> Bool {
        let names = Self.folded(title + "\n" + subjectLine)
        let said = foldedText ?? Self.folded(([request.text ?? ""] + request.items.compactMap(\.text) + turns.flatMap { [$0.question ?? "", $0.answer] }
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
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).replacingOccurrences(of: "đ", with: "d")
    }

    /// Copies an answer and keeps it in the clip list.
    func copy(_ answer: String) {
        // Already a clip, such as a sentence that had nothing to correct: adding it again would move
        // that clip to the front and change where it says it's from.
        if !store.items.contains(where: { $0.isTextual && $0.text == answer }),
           let item = store.addText(answer, source: "AI") {
            store.copyToPasteboard(item)
        } else {
            store.copyWithoutSaving(answer)
        }
    }
}
