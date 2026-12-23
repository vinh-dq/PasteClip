import AppKit
import PasteClipCore
import SwiftUI

/// What an answer window is opened with. Translations have a panel of their own.
struct AnswerRequest {
    /// The clips it's about; none for text selected in another app.
    var items: [ClipItem] = []
    var text: String?
    var title: String
    var request: String
    /// The ready-made action it is, if one.
    var action: AIAction?

    var subject: AIAction.Subject { items.count > 1 ? .several : items.first?.isImage == true ? .image : .text }
}

/// The words being written, apart from the model: each new one redraws the text and nothing else.
final class AnswerText: ObservableObject {
    @Published fileprivate(set) var text = ""
}

/// One conversation in an answer window: the answer, the changes asked for, and theirs.
final class AnswerModel: ObservableObject {
    struct Turn: Identifiable {
        let id = UUID()
        /// What was asked, as shown; nil for the first, which the window's title says.
        var question: String?
        /// The request itself, to send again.
        var request = ""
        var answer = ""
        /// Said about the text, such as the answer to a question: shown, but not what Paste pastes.
        var isAside = false
        /// A ready-made change, whose words the model is given as they are.
        var asked = false
        /// Something to know about it, such as a part that couldn't be translated.
        var notice: String?
    }

    let access: AIAccess
    private let store: ClipStore
    private var settings: AppSettings { access.settings }

    @Published private(set) var request: AnswerRequest
    /// The last one is being answered while `working`.
    @Published private(set) var turns: [Turn] = []
    let live = AnswerText()
    @Published private(set) var working = false
    /// The first words are there, so no more waiting is shown.
    @Published private(set) var writing = false
    @Published private(set) var failure: String?
    @Published private(set) var asksConsent = false
    @Published private(set) var source = ""
    @Published private(set) var title = ""
    @Published var pinned = false
    @Published var field = ""
    /// When consent was asked for, so the Return that asked the question doesn't also give it.
    private(set) var consentShown = Date.distantPast

    var paste: (String) -> Void = { _ in }
    var close: () -> Void = {}
    var openSettings: () -> Void = {}

    private var conversation: AIConversation?
    private var task: Task<Void, Never>?
    private var prefersKey = false
    private var asksAgain = false

    init(_ request: AnswerRequest, access: AIAccess) {
        self.request = request
        self.access = access
        store = access.store
    }

    // MARK: - What it's about

    var noun: String {
        if request.text != nil { return "this text" }
        return request.items.count > 1 ? "these clips" : request.items.first?.isImage == true ? "this picture" : "this clip"
    }

    /// The answer Paste and Copy act on: the last finished one that is the text itself.
    var answer: String { turns.last { !$0.answer.isEmpty && !$0.isAside }?.answer ?? "" }

    var canUse: Bool { !working && !answer.isEmpty }
    var canChange: Bool { canUse && access.canAsk }

    /// A failed answer from this Mac can be tried with the key, unless the user said this Mac only.
    var offersKey: TranslationService? {
        guard failure != nil, settings.aiProvider == .automatic, !access.usesKey(prefersKey: prefersKey) else { return nil }
        return access.keyService
    }

    // MARK: - Asking

    /// Starts over with the request the window has now.
    func start() {
        stop()
        turns = [Turn()]
        title = request.title.replacingOccurrences(of: "\n", with: " ")
        turns[0].request = request.request
        ask()
    }

    /// Something else for the same window.
    func show(_ request: AnswerRequest) {
        self.request = request
        prefersKey = false
        start()
    }

    func stop() {
        task?.cancel()
        task = nil
        conversation = nil
        working = false
        writing = false
        failure = nil
        asksConsent = false
        live.text = ""
    }

    func askAgain() {
        asksAgain = true
        start()
    }

    /// Another model was picked: it answers what's on screen from the start.
    func providerChanged() {
        prefersKey = false
        start()
    }

    func retry(withKey: Bool = false) {
        if withKey { prefersKey = true }
        guard !turns.isEmpty else { return }
        failure = nil
        if turns.count == 1 { return ask() }
        // Another model takes over from the last answer; the same one goes on where it was.
        if withKey { conversation = nil }
        send()
    }

    /// Asks for a change to the last answer, or anything else about the clips.
    func change(_ words: String, _ text: String? = nil) {
        guard canUse else { return }
        // One that failed gives way to the next.
        if failure != nil, turns.last?.answer.isEmpty == true { turns.removeLast() }
        failure = nil
        turns.append(Turn(question: words, request: text ?? words, asked: text != nil))
        send()
    }

    func submit() {
        let text = field.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, canChange else { return }
        field = ""
        change(text)
    }

    /// Esc while a change is being written: it's given up, and its words are back in the field.
    /// False if there's no such change.
    func giveUp() -> Bool {
        guard working, turns.count > 1, let last = turns.last else { return false }
        task?.cancel()
        working = false
        writing = false
        live.text = ""
        turns.removeLast()
        if !last.asked, field.isEmpty { field = last.request }
        return true
    }

    func agree() {
        access.allow()
        asksConsent = false
        if turns.count > 1 { send() } else { ask() }
    }

    /// Not sent: back to the answer there was, or, with none, nothing more to show.
    func decline() {
        guard turns.count > 1 else { return close() }
        turns.removeLast()
        conversation = nil
        asksConsent = false
    }

    private func consents() -> Bool {
        source = access.provider(prefersKey: prefersKey)
        guard access.needsConsent(prefersKey: prefersKey) else { return true }
        consentShown = Date()
        asksConsent = true
        return false
    }

    /// The engine for a new conversation; nil, saying why, if there's none.
    private func engine() -> AIConversation.Engine? {
        switch access.engine(prefersKey: prefersKey) {
        case .success(let engine): return engine
        case .failure(let problem):
            failure = problem.localizedDescription
            return nil
        }
    }

    /// The language to answer in; nil for the clip's own.
    private var answerLanguage: String? {
        if request.action?.keepsLanguage == true { return nil }
        // A picture has no language of its own: the first one the user reads.
        let picture = request.text == nil && request.items.allSatisfy(\.isImage)
        return settings.aiLanguage ?? (picture ? settings.translationTargets.first : nil)
    }

    private func ask() {
        let text = request.request
        guard consents(), let engine = engine() else { return }
        let language = answerLanguage
        let question = [source, settings.translationModels[access.keyService?.rawValue ?? ""] ?? "", language ?? "", text, request.text
            ?? request.items.map { "\($0.id) \($0.contentKey.hashValue)" }.joined(separator: ",")].joined(separator: "\u{1}")
        if !asksAgain, let known = access.known(question) {
            conversation = known.conversation
            turns[turns.count - 1].answer = known.answer
            return
        }
        let varied = asksAgain
        asksAgain = false
        let known = settings.translationTargets
        let conversation = AIConversation(engine: engine, instructions: AIPromptText.instructions(language: language))
        self.conversation = conversation
        run { [weak self] update in
            guard let self else { return "" }
            let material = try await self.material(pictures: conversation.seesPictures)
            // Closed while a picture was being read: nothing goes out any more.
            try Task.checkCancellation()
            let answer = try await conversation.ask(text, readyMade: self.request.action != nil, texts: material.texts, images: material.images,
                                                    language: language, known: known, varied: varied, update: update)
            self.access.remember(answer, conversation, for: question)
            return answer
        }
    }

    /// Sends the last message. A model that takes over has no conversation yet: one starts from the
    /// answer there is.
    private func send() {
        guard let turn = turns.last else { return }
        if conversation == nil {
            guard consents(), let engine = engine() else { return }
            conversation = AIConversation(engine: engine, instructions: AIPromptText.instructions(language: answerLanguage))
        }
        guard let conversation else { return }
        let before = answer, language = answerLanguage, reader = settings.translationTargets.first
        let source = request.text ?? request.items.compactMap { $0.isImage ? nil : $0.text }.joined(separator: "\n\n")
        var isAside = false
        run({ update in
            let reply = try await conversation.reply(turn.request, asked: turn.asked ? .change(turn.request) : nil, to: before, source: source, language: language, reader: reader, update: update)
            isAside = reply.isAside
            return reply.text
        }, done: { [weak self] in self?.finish($0, isAside: isAside) })
    }

    private func run(_ body: @escaping @MainActor (@escaping (String) -> Void) async throws -> String, done: ((String) -> Void)? = nil) {
        task?.cancel()
        working = true
        writing = false
        failure = nil
        live.text = ""
        task = Task { @MainActor [weak self] in
            do {
                // Some models send hundreds of words a second: drawn 16 times a second, it reads
                // the same and costs a fraction. The whole answer is set at the end.
                var drawn = Date.distantPast
                let text = try await body { part in
                    guard !Task.isCancelled, let self, Date().timeIntervalSince(drawn) > 0.06 else { return }
                    drawn = Date()
                    self.live.text = part
                    if !self.writing { self.writing = true }
                }
                guard !Task.isCancelled, let self else { return }
                if let done { done(text) } else { self.finish(text) }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), let self else { return }
                self.fail(error.localizedDescription)
            }
        }
    }

    private func finish(_ text: String, notice: String? = nil, isAside: Bool = false) {
        turns[turns.count - 1].isAside = isAside
        turns[turns.count - 1].answer = text
        turns[turns.count - 1].notice = notice
        working = false
        writing = false
        live.text = ""
    }

    private func fail(_ message: String) {
        working = false
        writing = false
        live.text = ""
        failure = message
    }

    /// The clips' texts and pictures. A model that can't look at pictures gets the text read in them.
    @MainActor
    private func material(pictures: Bool) async throws -> (texts: [String], images: [Data]) {
        if let text = request.text {
            guard text.count <= AIPromptText.maxLength else { throw AIFailure.tooMuch }
            return ([text], [])
        }
        var texts: [String] = [], images: [Data] = []
        for item in request.items {
            if item.isImage, pictures {
                guard images.count < 10 else { throw TranslationFailure.server("That's more than 10 pictures. Pick fewer.") }
                if let jpeg = await access.picture(of: item).value { images.append(jpeg) }
            } else if item.isImage {
                if let text = await withCheckedContinuation({ done in store.readText(in: item) { done.resume(returning: $0) } }) { texts.append(text) }
            } else if let text = item.text {
                texts.append(text)
            }
        }
        if texts.allSatisfy({ $0.isEmpty }), images.isEmpty { throw AIFailure.cannotSee }
        guard texts.reduce(0, { $0 + $1.count }) <= AIPromptText.maxLength else { throw AIFailure.tooMuch }
        return (texts, images)
    }

    // MARK: - Using the answer

    func pasteAnswer() {
        guard canUse else { return NSSound.beep() }
        paste(answer)
    }

    /// Copies the answer and keeps it in the clip list.
    func copyAnswer() {
        guard canUse else { return NSSound.beep() }
        let answer = answer
        // Already a clip, such as a sentence that had nothing to correct: adding it again would move
        // that clip to the front and change where it says it's from.
        if !store.items.contains(where: { $0.isTextual && $0.text == answer }),
           let item = store.addText(answer, source: "AI") {
            store.copyToPasteboard(item)
        } else {
            store.copyWithoutSaving(answer)
        }
        if !pinned { close() }
    }
}
