import AppKit
import Combine
import PasteClipCore
import SwiftUI

/// The words and pictures the shelf's frame has besides the clip itself: what AI answered about it, or its translation. Each
/// stays with its clip, so that walking on and coming back finds it again.
final class FrameModel: ObservableObject {
    enum Made {
        /// A chat about it, which the AI window can go on with.
        case answer(AnswerModel)
        case translation(TranslationModel)
        /// The picture with its text translated where it is.
        case picture(PictureTranslation)
    }
    enum Side: String { case original, made, both }

    let state: ShelfState
    let store: ClipStore
    let settings: AppSettings
    let access: AIAccess
    /// What can be asked about the clips shown, and what is typed to ask.
    let ask: CardPanelModel
    private let pictures: ImageTranslator
    private var subscriptions = Set<AnyCancellable>()

    /// The clips shown: the chosen one, or all of several.
    @Published private(set) var items: [ClipItem] = []
    /// The selection has rested on them for a moment: what is slow to make ready can be. Holding an arrow key passes many.
    @Published private(set) var settled = true
    /// The list of all there is to ask is up, over the content.
    @Published var listShown = false
    /// How closely its picture is looked at.
    let zoom = FrameZoom()
    /// The clip whose keys and passwords are shown for now.
    @Published private(set) var uncovered: UUID?
    /// Whether AI, or a service that translates, may have the secrets in what it's asked about.
    struct SecretQuestion {
        let name: String, service: String
        /// What it gets without them.
        let words: String
        let isOfSeveral: Bool
        /// Without them, or with all.
        let go: (_ hides: Bool) -> Void
    }
    @Published private(set) var secretQuestion: SecretQuestion?
    /// Which file of a clip with several.
    @Published var file = 0
    /// The text being changed or written.
    let draft = EditDraft()

    /// Where the frame and its list are, in the shelf's window from its top left; for clicks beside them.
    var place = CGRect.zero { didSet { if place != oldValue { onMoved() } } }
    var listPlace = CGRect.zero
    var onMoved: () -> Void = {}

    /// Sent just before what it shows is swapped for something else, which then fades in all at once.
    let changes = PassthroughSubject<Void, Never>()

    // Set by who can do it.
    /// Asks, or finds the same asked before.
    var start: (AnswerRequest) -> AnswerModel? = { _ in nil }
    /// Goes on with a chat in the AI window.
    var openChat: (AnswerModel) -> Void = { _ in }
    /// Starts one in its list.
    var newChat: (AnswerRequest) -> AnswerModel? = { _ in nil }

    init(state: ShelfState, store: ClipStore, settings: AppSettings, access: AIAccess) {
        self.state = state
        self.store = store
        self.settings = settings
        self.access = access
        ask = CardPanelModel(access: access)
        pictures = ImageTranslator(settings: settings, access: access)
        ask.actions.answer = { [weak self] in self?.asked($0) }
        ask.actions.translate = { [weak self] _, _, language in self?.translate(into: language) }
        Publishers.CombineLatest3(state.selectionModel.$index, state.selectionModel.$picked, state.$visible)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _, _ in self?.follow() }
            .store(in: &subscriptions)
        access.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        store.$items.receive(on: DispatchQueue.main).sink { [weak self] items in self?.forget(all: items) }.store(in: &subscriptions)
        FormattedTexts.shared.arrived.sink { [weak self] id in if let self, self.items.contains(where: { $0.id == id }) { self.objectWillChange.send() } }.store(in: &subscriptions)
        // Turned off, nothing is sent any more.
        settings.$aiEnabled.dropFirst().filter { !$0 }.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.stopAll() }.store(in: &subscriptions)
    }

    // MARK: - What is shown

    var item: ClipItem? { items.count == 1 ? items[0] : nil }
    var several: Bool { items.count > 1 }
    var files: [String] { item?.kind == .file ? item?.filePaths ?? [] : [] }
    var filePath: String? { files.isEmpty ? nil : files[min(file, files.count - 1)] }

    /// The picture shown: a copied one, or a picture file.
    var picturePath: String? {
        guard let item else { return nil }
        if item.kind == .image { return store.imageURL(for: item)?.path }
        return filePath.flatMap { FileThumbnails.pixelSize(of: $0) == nil ? nil : $0 }
    }

    /// Now rather than with the next turn of the run loop: before a key that acts on what is shown.
    func follow() {
        let chosen = state.selectedItems
        guard chosen != items else { return }
        let others = chosen.map(\.id) != items.map(\.id)
        prepare(chosen)
        items = chosen
        ask.about(chosen)
        guard others else { return }
        if uncovered != nil { uncovered = nil }
        if secretQuestion != nil { secretQuestion = nil }
        if listShown { listShown = false }
        zoom.forget()
        if file != 0 { file = 0 }
        settle()
    }

    /// What is chosen, and what the arrows go to next.
    private func prepare(_ chosen: [ClipItem]) {
        guard chosen.count == 1 else { return }
        for i in [0, 1, -1, state.columns, -state.columns] { if let next = state.visible[safe: state.selection + i] { FormattedTexts.shared.prepare(next, store: store) } }
    }

    private var settling: DispatchWorkItem?
    private func settle() {
        settling?.cancel()
        if settled { settled = false }
        let work = DispatchWorkItem { [weak self] in self?.settled = true }
        settling = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    func showFile(_ n: Int) {
        let n = min(max(n, 0), files.count - 1)
        if n >= 0, n != file { file = n }
    }

    // MARK: - Secrets

    /// The clip with its secrets covered, which the row under it is about.
    var secret: ClipItem? { showsMade ? nil : item.flatMap { $0.secret == nil ? nil : $0 } }

    func toggleSecret() { if let secret { uncovered = uncovered == secret.id ? nil : secret.id } }
    func keepSecret() { if let secret, secret.timeLeft != nil { store.keepSecret(secret) } }

    /// Goes on at once when there's nothing to hide or it stays on this Mac; else asks first, in the frame.
    private func withConsent(to service: String?, _ go: @escaping (_ hides: Bool) -> Void) {
        guard let service, let first = items.first(where: { $0.secret != nil }) else { return go(false) }
        let words = items.filter(\.isTextual).compactMap(\.withoutSecrets.text).joined(separator: "\n\n")
        closeList()
        changes.send()
        secretQuestion = SecretQuestion(name: first.secret ?? "", service: service, words: String(words.prefix(4000)), isOfSeveral: several, go: go)
    }

    /// Nil leaves it.
    func answerSecretQuestion(sendsAll: Bool?) {
        guard let question = secretQuestion else { return }
        changes.send()
        secretQuestion = nil
        if let sendsAll { question.go(!sendsAll) }
    }

    // MARK: - Kept with the clips

    private struct Kept {
        let ids: [UUID]
        /// The clips as they were: changed since, it's about something else.
        let content: [String]
        let made: Made
        var side = Side.made
        let watch: AnyCancellable
    }
    private var kept: [String: Kept] = [:]
    /// Clips with something made of them by themselves, for the mark on their cards.
    let marks = ViewState(Set<UUID>())

    private static func key(_ items: [ClipItem]) -> String { items.map(\.id.uuidString).sorted().joined() }
    private static func content(_ items: [ClipItem]) -> [String] { items.map(\.contentKey).sorted() }
    private var shown: Kept? { kept[Self.key(items)].flatMap { $0.content == Self.content(items) ? $0 : nil } }

    var made: Made? { shown?.made }
    var side: Side { shown?.side ?? .original }
    /// What was made is on screen, by itself or beside the clip.
    var showsMade: Bool { side != .original }

    func show(_ side: Side) {
        guard let shown else { return }
        if shown.side != side { changes.send() }
        objectWillChange.send()
        kept[Self.key(items)]?.side = side
        guard side == .both else { return }
        // Two side by side need the room.
        state.enlarge(true)
        readLines()
    }

    private func keep(_ made: Made, changes: ObservableObjectPublisher) {
        stopReplaced()
        let watch = changes.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.objectWillChange.send() }
        let side: Side = self.side == .both ? .both : .made
        self.changes.send()
        objectWillChange.send()
        kept[Self.key(items)] = Kept(ids: items.map(\.id), content: Self.content(items), made: made, side: side, watch: watch)
        listShown = false
        mark()
        if side == .both { readLines() }
    }

    /// Something else is asked in its place: nobody would see the end of it.
    private func stopReplaced() {
        switch made {
        case .answer(let model) where model.working && !isElsewhere(model): model.stop()
        case .translation(let model): model.stop()
        case .picture(let picture): picture.stop()
        default: break
        }
    }

    private func stopAll() {
        listShown = false
        for one in kept.values {
            switch one.made {
            case .answer(let model): model.stop()
            case .translation(let model): if model.usesAI { model.stop() }
            case .picture(let picture): picture.stop()
            }
        }
        kept = kept.filter { if case .answer = $0.value.made { false } else { true } }
        mark()
    }

    /// Whether a chat is on screen in the AI window as well.
    var isElsewhere: (AnswerModel) -> Bool = { _ in false }

    func holds(_ model: AnswerModel) -> Bool {
        kept.values.contains { if case .answer(let own) = $0.made { own === model } else { false } }
    }

    private func mark() {
        let marked = Set(kept.values.filter { $0.ids.count == 1 }.flatMap(\.ids))
        if marks.value != marked { marks.value = marked }
    }

    /// What was made of clips that are gone, or changed, goes with them.
    private func forget(all items: [ClipItem]) {
        guard !kept.isEmpty else { return }
        let known = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let old = kept.count
        kept = kept.filter { _, one in Self.content(one.ids.compactMap { known[$0] }) == one.content }
        if kept.count != old { mark() }
    }

    // MARK: - Asking

    /// Whether AI, or a translation, has anything to go on here.
    var asks: Bool { ask.showsAI && ask.canAsk }
    var translates: Bool { settings.translationEnabled && items.contains { $0.isImage || $0.translatableText?.isEmpty == false } }

    /// The chat shown, which a question typed goes on with.
    var chat: AnswerModel? { if showsMade, case .answer(let model) = made { model } else { nil } }

    func openList() {
        guard asks else { return NSSound.beep() }
        if secretQuestion != nil {
            answerSecretQuestion(sendsAll: nil)
            // Once the field is there again to take the cursor.
            return DispatchQueue.main.async { [weak self] in self?.openList() }
        }
        listShown = true
        ask.focusField()
        // Who asks will ask soon: the picture is made small and the service's line opened meanwhile.
        access.prepare(for: items)
    }

    func closeList() {
        listShown = false
        ask.focus.highlighted = nil
        ask.leaveField()
    }

    /// What is typed is about the translation on screen rather than the clip.
    var asksOfTranslation: Bool { if showsMade, case .translation(let model) = made { model.offersChat } else { false } }

    /// Return in the field, or its arrow.
    func submit() {
        if ask.field.isEmpty, ask.pressHighlighted() { return }
        let words = ask.field.trimmingCharacters(in: .whitespacesAndNewlines)
        // Beside a translation it's about that one, as in the panel: its chat answers here.
        if asksOfTranslation, !words.isEmpty, case .translation(let model) = made, let chat = model.goOnInChat() {
            keep(.answer(chat), changes: chat.objectWillChange)
            chat.ask(words, request: words)
            ask.field = ""
            return closeList()
        }
        guard let chat, !words.isEmpty else { return ask.submit() }
        // A question after an answer is about that answer too.
        chat.field = words
        chat.submit()
        ask.field = ""
        closeList()
    }

    private func asked(_ request: AnswerRequest) {
        withConsent(to: access.usesKey && access.keyService?.isLocal != true ? access.provider : nil) { [weak self] hides in
            var request = request
            if hides { request.items = request.items.map(\.withoutSecrets) }
            self?.send(request)
        }
    }

    private func send(_ request: AnswerRequest) {
        guard let model = start(request) else { return }
        ask.field = ""
        closeList()
        keep(.answer(model), changes: model.objectWillChange)
    }

    func askAgain() {
        switch made {
        case .answer(let model): model.askAgain()
        case .translation(let model): model.retry()
        case .picture(let picture): picture.translate(into: picture.language)
        case nil: break
        }
    }

    /// With the answer or the translation shown. False if there's neither.
    @discardableResult
    func goOnInChat() -> Bool {
        guard showsMade else { return false }
        switch made {
        case .answer(let model): openChat(model)
        case .translation(let model):
            guard let chat = model.goOnInChat() else { return false }
            openChat(chat)
        default: return false
        }
        return true
    }

    // MARK: - Translating

    /// The languages it can go into, first the one it most likely should.
    var languages: [String] {
        let first = ask.guessTarget()
        return [first] + settings.translationTargets.filter { $0 != first }
    }

    var language: String? {
        switch made {
        case .translation(let model): model.target
        case .picture(let picture): picture.language
        default: nil
        }
    }

    /// Nil for the first language of the list it isn't in.
    func translate(into language: String? = nil) {
        guard translates else { return NSSound.beep() }
        listShown = false
        ask.leaveField()
        if let item, item.isImage {
            let work: PictureTranslation
            if case .picture(let known) = made { work = known } else {
                guard let url = store.pictureURL(for: item) else { return NSSound.beep() }
                work = PictureTranslation(url: url, clip: item, translator: pictures)
            }
            keep(.picture(work), changes: work.objectWillChange)
            return work.translate(into: language)
        }
        if case .translation(let model) = made {
            show(side == .both ? .both : .made)
            return model.choose(language ?? model.target)
        }
        withConsent(to: settings.translationService.isLocal ? nil : settings.translationService.title) { [weak self, items] hides in
            let items = hides ? items.map(\.withoutSecrets) : items, unread = items.filter { $0.isImage && $0.ocrText == nil }
            if unread.isEmpty { self?.translate(items, into: language) } else { self?.translate(items, reading: unread, into: language) }
        }
    }

    private func translate(_ items: [ClipItem], into language: String?) {
        let text = items.compactMap { $0.isImage ? $0.ocrText : $0.translatableText }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard !text.isEmpty else { return NSSound.beep() }
        let model = newTranslation()
        keep(.translation(model), changes: model.objectWillChange)
        model.start(text, target: language)
    }

    private func newTranslation() -> TranslationModel {
        let model = TranslationModel(settings: settings, keys: access.keys, access: access)
        model.tuner.newChat = { [weak self] in self?.newChat($0) }
        return model
    }

    /// The words of pictures that weren't read when they were copied are read first.
    private func translate(_ items: [ClipItem], reading unread: [ClipItem], into language: String?) {
        let model = newTranslation()
        model.wait()
        keep(.translation(model), changes: model.objectWillChange)
        var texts = Dictionary(items.map { ($0.id, ($0.isImage ? $0.ocrText : $0.translatableText) ?? "") }, uniquingKeysWith: { a, _ in a }), left = unread.count
        for item in unread {
            store.readText(in: item) { [weak self, weak model] text in
                DispatchQueue.main.async {
                    texts[item.id] = text ?? ""
                    left -= 1
                    guard left == 0, let self, let model, self.holds(model) else { return }
                    let all = items.compactMap { texts[$0.id] }.filter { !$0.isEmpty }.joined(separator: "\n\n")
                    if all.isEmpty { self.drop(model) } else { model.start(all, target: language) }
                }
            }
        }
    }

    private func holds(_ model: TranslationModel) -> Bool { kept.values.contains { if case .translation(let own) = $0.made { own === model } else { false } } }
    private func drop(_ model: TranslationModel) {
        NSSound.beep()
        objectWillChange.send()
        kept = kept.filter { if case .translation(let own) = $0.value.made { own !== model } else { true } }
    }

    // MARK: - Using it

    /// Something is still being written, asked or fetched.
    var working: Bool {
        switch made {
        case .answer(let model): model.working
        case .translation(let model): model.phase == .working
        case .picture(let picture): picture.working
        case nil: false
        }
    }

    /// What Paste and Copy take of what was made; nil while there's nothing yet.
    enum Usable { case words(AnswerCopy), picture(CGImage, PictureTranslation) }
    var usable: Usable? {
        switch made {
        case .answer(let model):
            // The one on screen, or none: never an earlier one while the last question has failed.
            guard !model.working, !model.asksConsent, model.failure == nil, let turn = model.turns.last, !turn.answer.isEmpty else { return nil }
            return .words(model.copyable(turn))
        case .translation(let model): return model.shown.map { .words(AnswerCopy($0, markdown: false)) }
        case .picture(let picture): return picture.working || picture.failure != nil ? nil : picture.made.map { .picture($0.image, picture) }
        case nil: return nil
        }
    }

    /// Stops what is being made. False if nothing is.
    func stop() -> Bool {
        guard showsMade, working else { return false }
        switch made {
        case .answer(let model): model.stop()
        case .translation(let model): model.stop()
        case .picture(let picture): picture.stop()
        case nil: break
        }
        if usable == nil { drop() }
        return true
    }

    /// Back to the clip alone.
    func drop() {
        objectWillChange.send()
        kept[Self.key(items)] = nil
        mark()
    }

    /// Where the words are in the picture shown, for the list beside it.
    func lines(of item: ClipItem) -> PictureTranslation? {
        if case .picture(let picture) = made { return picture }
        return read?.clip.id == item.id ? read : nil
    }

    /// Reads that, once for each picture, when its words are what was asked for.
    private func readLines() {
        guard let item, item.isImage, case .answer(let model) = made, model.request.action == .readText, read?.clip.id != item.id, let url = store.pictureURL(for: item) else { return }
        let work = PictureTranslation(url: url, clip: item, translator: pictures)
        read = work
        reads = work.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.objectWillChange.send() }
        work.read()
    }
    private var read: PictureTranslation?
    private var reads: AnyCancellable?

    // MARK: - Changing the clip

    func edit() {
        guard let item, item.isTextual, !state.composing else { return NSSound.beep() }
        answerSecretQuestion(sendsAll: nil)
        closeList()
        draft.begin(item.text ?? "", of: item.id)
        state.commitEdit = { [weak self] in self?.save() }
        state.editing = true
    }

    func compose() {
        // Written already: that isn't thrown away for an empty one.
        if state.composing { return }
        if state.editing { save() }
        answerSecretQuestion(sendsAll: nil)
        closeList()
        draft.begin("")
        state.renamingID = nil
        state.editing = false
        state.commitEdit = { [weak self] in self?.save() }
        state.composing = true
    }

    /// Saves what is being changed or written, and ends that. Nothing written: nothing is added.
    func save() {
        let edits = state.editing, writes = state.composing
        leaveEditing()
        if edits {
            // By its id, never whatever is chosen now: the clip may have gone meanwhile. What was written is kept then, as a new one.
            guard let item = draft.clip.flatMap(store.item(withID:)) else {
                if !draft.isEmpty { store.addText(draft.text) }
                return
            }
            if let rich = draft.rich { store.updateText(item, FrameText.withOriginalColours(rich)) } else if draft.text != item.text { store.updateText(item, draft.text) }
        } else if writes, !draft.isEmpty {
            let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let item = store.addText(draft.text, title: title.isEmpty ? nil : title) else { return }
            if let board = state.query.pinboardID.flatMap(store.pinboard(withID:)) { store.setPinboard(item, board) }
            if let i = state.visible.firstIndex(where: { $0.id == item.id }) { state.selection = i }
        }
    }

    func leaveEditing() {
        state.commitEdit = nil
        if state.editing { state.editing = false }
        if state.composing { state.composing = false }
    }
}

/// The text being changed or written, apart from the frame: typing redraws the editor only.
final class EditDraft: ObservableObject {
    @Published var text = ""
    @Published var title = ""
    /// Formatted text once it's changed.
    var rich: NSAttributedString? { didSet { if let rich { text = rich.string } } }
    /// The clip it's of; nil for a new one.
    private(set) var clip: UUID?
    var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }

    func begin(_ text: String, of clip: UUID? = nil) {
        self.clip = clip
        rich = nil
        self.text = text
        title = ""
    }
}

/// A picture's text, read and translated where it is.
final class PictureTranslation: ObservableObject {
    let clip: ClipItem
    private let url: URL
    private let translator: ImageTranslator
    /// Nil until it's known which languages the picture is in.
    @Published private(set) var language: String?
    @Published private(set) var made: ImageTranslator.Result?
    /// The language of that one, while another is on its way.
    private var madeIn: String?
    /// As far as it is, while a model is still at it.
    @Published private(set) var part: CGImage?
    @Published private(set) var reading: ImageTranslator.Reading?
    @Published private(set) var working = false
    @Published private(set) var failure: String?
    private var image: CGImage?
    private var done: [String: ImageTranslator.Result] = [:]
    private var task: Task<Void, Never>?
    /// The clip its translation was saved as when it was pasted or copied.
    private var saved: [String: UUID] = [:]

    init(url: URL, clip: ClipItem, translator: ImageTranslator) {
        self.url = url
        self.clip = clip
        self.translator = translator
    }

    func stop() {
        task?.cancel()
        task = nil
        working = false
        part = nil
        if let madeIn { language = madeIn }
    }

    @MainActor
    private func words() async throws -> (CGImage, ImageTranslator.Reading) {
        if let image, let reading { return (image, reading) }
        let url = url
        let loaded = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            Vault.shared.picture(at: url).flatMap { source in
                // Turned as it's shown, when it's kept another way.
                let kept = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                guard let way = kept?[kCGImagePropertyOrientation] as? Int, way != 1, let w = kept?[kCGImagePropertyPixelWidth] as? Int, let h = kept?[kCGImagePropertyPixelHeight] as? Int else {
                    return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
                }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: max(w, h)] as CFDictionary)
            }
        }.value
        guard let loaded else { throw ImageTranslator.Failure(message: "The picture couldn't be opened") }
        let read = try await translator.read(loaded)
        try Task.checkCancellation()
        (image, reading) = (loaded, read)
        return (loaded, read)
    }

    /// Only where its words are.
    func read() {
        guard reading == nil, task == nil else { return }
        run { model in _ = try await model.words() }
    }

    func translate(into target: String?) {
        if let target, let known = done[target] {
            stop()
            (language, made, madeIn, failure) = (target, known, target, nil)
            return
        }
        translator.getReady()
        // The one shown stays until the next is there.
        language = target ?? language
        run { model in
            let (image, reading) = try await model.words()
            let target = target ?? model.translator.defaultTarget(for: reading)
            model.language = target
            let made = try await model.translator.translate(image, reading: reading, to: target) { [weak model] image, _ in
                if model?.language == target, model?.working == true { model?.part = image }
            }
            try Task.checkCancellation()
            // With a language that failed, it's tried again the next time.
            if made.problem == nil { model.done[target] = made }
            model.take(made, in: target)
            // One pasted while part of it had failed was another picture.
            model.saved[target] = nil
        }
    }

    func take(_ result: ImageTranslator.Result, in target: String) { (made, madeIn) = (result, target) }

    private func run(_ body: @escaping @MainActor (PictureTranslation) async throws -> Void) {
        task?.cancel()
        working = true
        failure = nil
        part = nil
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do { try await body(self) } catch {
                guard !Task.isCancelled else { return }
                (self.made, self.madeIn) = (nil, nil)
                self.failure = error.localizedDescription
            }
            guard !Task.isCancelled else { return }
            self.part = nil
            self.working = false
            self.task = nil
        }
    }

    /// The translated picture as a clip, added once: it's what goes on the clipboard.
    func clip(in store: ClipStore) -> ClipItem? {
        guard let made, let language = madeIn else { return nil }
        if let known = saved[language].flatMap(store.item(withID:)) { return known }
        guard let png = MarkupRenderer.pngData(made.image) else { return nil }
        let name = Translator.name(of: language)
        let item = store.addImage(png, title: clip.title.map { "\($0) · \(name)" } ?? "\(name) translation", source: "Translation")
        saved[language] = item?.id
        return item
    }
}
