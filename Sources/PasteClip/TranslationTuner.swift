import AppKit
import PasteClipCore
import SwiftUI

/// What AI makes of a translation: other versions of it, which take its place, and answers to
/// questions about it, shown beside it. What it offers shows once its field is clicked; most
/// translations are only read and pasted.
final class TranslationTuner: ObservableObject {
    struct Ask {
        let title: String
        /// A ready-made request; nil for words the user typed, which are sorted first.
        var kind: AIFollowUp?
    }

    struct Note: Equatable {
        let question: String
        let answer: String
    }

    static let chips: [Ask] = [
        Ask(title: AIRefinement.natural.title, kind: .change("Make the text sound natural, the way a native speaker would write it, with the same meaning.")),
        Ask(title: AIRefinement.shorter.title, kind: .change(AIRefinement.shorter.request)),
        Ask(title: "Explain", kind: .question("What does this say, and what is its tone? Explain any difficult word.")),
    ]

    let access: AIAccess
    @Published private(set) var open = false
    @Published var field = ""
    /// The service's translation, then each one AI made of it.
    @Published private(set) var versions: [String] = []
    @Published private(set) var index = 0
    /// Who made each version; nil for the service's own.
    private var makers: [String?] = []
    /// Which of them AI gave a layout of their own. Told once for each: they're drawn with every letter typed.
    private var laidOut: [Bool] = []
    /// Asks the field to take the cursor.
    @Published var focusRequest = 0
    @Published private(set) var note: Note?
    @Published private(set) var working = false {
        didSet {
            guard working != oldValue else { return }
            clock?.cancel()
            waited = 0
            guard working else { return }
            clock = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(8))
                for seconds in 8... {
                    // What is being written shows by itself.
                    guard !Task.isCancelled, let self, self.working, self.note == nil else { return }
                    self.waited = seconds
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }
    /// Seconds without an answer, once that's longer than it usually takes; else 0.
    @Published private(set) var waited = 0
    private var clock: Task<Void, Never>?
    @Published private(set) var failure: String?
    @Published private(set) var asksConsent = false
    /// When consent was asked for, so the Return that asked the question doesn't also give it.
    private(set) var consentShown = Date.distantPast

    /// Asked while there's no translation to ask about: one is made first.
    var askBefore: (Ask) -> Void = { _ in }

    /// Starts a chat in the list of the AI window.
    var newChat: (AnswerRequest) -> AnswerModel? = { _ in nil }
    /// Where all that was asked about this translation is kept, to be found again and gone on with. None until something is:
    /// most translations are only read, and would bury the chats.
    private(set) var chat: AnswerModel?
    /// The version of the text that chat has last, and how many answers it had then.
    private var kept: String?, count = 0

    /// What is being translated, and into which language.
    var original = ""
    var target = ""
    private var last: Ask?
    private var task: Task<Void, Never>?

    init(access: AIAccess) { self.access = access }

    /// The version shown, which Copy and Paste take.
    var current: String? { versions.indices.contains(index) ? versions[index] : nil }
    var isLaidOut: Bool { laidOut.indices.contains(index) && laidOut[index] }
    var maker: String? { makers.indices.contains(index) ? makers[index] : nil }
    var source: String { access.provider }

    /// A new translation: what was made of the one before goes.
    func begin(_ translation: String?, original: String, target: String) {
        cancel()
        versions = translation.map { [$0] } ?? []
        makers = translation.map { _ in [nil] } ?? []
        laidOut = translation.map { _ in [false] } ?? []
        index = 0
        note = nil
        failure = nil
        asksConsent = false
        (chat, kept) = (nil, nil)
        self.original = original
        self.target = target
    }

    func close() {
        cancel()
        open = false
        field = ""
        failure = nil
        asksConsent = false
        note = nil
    }

    func show() {
        guard !open else { return }
        access.refresh()
        open = true
        access.prepare(for: [])
    }

    /// Still being written, it isn't wanted any more.
    func dismissNote() {
        cancel()
        note = nil
    }

    /// The cursor left the field: what it offered goes, unless there's something to read or decide.
    func left() {
        if open, field.isEmpty, !working, note == nil, failure == nil, !asksConsent { close() }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if working { working = false }
    }

    /// Esc while AI is at work: the request is given up, and typed words are back in the field.
    func giveUp() {
        if last?.kind == nil, field.isEmpty { field = last?.title ?? "" }
        cancel()
        note = nil
    }

    func step(_ delta: Int) {
        guard !working, versions.indices.contains(index + delta) else { return }
        index += delta
    }

    func submit() {
        let words = field.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !working, access.canAsk else { return }
        field = ""
        ask(Ask(title: words))
    }

    func ask(_ ask: Ask) {
        guard !working, access.canAsk else { return }
        guard current != nil else { return askBefore(ask) }
        last = ask
        run()
    }

    func retry() { run() }

    func agree() {
        access.allow()
        asksConsent = false
        run()
    }

    func decline() { asksConsent = false }

    private func run() {
        guard let ask = last, let text = current else { return }
        failure = nil
        note = nil
        guard !access.needsConsent else {
            consentShown = Date()
            asksConsent = true
            return
        }
        let engine: AIConversation.Engine
        var other: TranslationService?
        switch access.engine(tookOver: { other = $0 }) {
        case .success(let ready): engine = ready
        case .failure(let problem): return failure = problem.localizedDescription
        }
        working = true
        let maker = access.usesKey ? "Changed by \(source)" : "Changed by AI on this Mac"
        let original = original, target = target, source = source, earlier = earlier
        task = Task { @MainActor [weak self] in
            do {
                // About the version on screen, which may be an earlier one; what was asked before is known, for “and the other word?”.
                var drawn = Date.distantPast
                let reply = try await AIConversation(engine: engine, instructions: AIPromptText.instructions(language: target, look: .asAsked), turns: earlier)
                    .reply(ask.title, asked: ask.kind, to: text, original: original, language: target,
                           reader: self?.access.settings.translationTargets.first, aside: { [weak self] part in
                        // Read as it's written. A new version takes the place of the old one only when it's whole.
                        guard !Task.isCancelled, !part.isEmpty, Date().timeIntervalSince(drawn) > 0.1 else { return }
                        drawn = Date()
                        self?.note = Note(question: ask.title, answer: part)
                    }, update: { _ in })
                guard !Task.isCancelled, let self else { return }
                self.working = false
                self.take(reply, to: ask, by: other?.title ?? source, maker: other.map { "Changed by \($0.title)" } ?? maker)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), let self else { return }
                self.working = false
                self.note = nil
                self.failure = error.localizedDescription
            }
        }
    }
}

// MARK: - Its chat

extension TranslationTuner {
    /// The translation as a question to AI: what its chat begins with.
    var request: AnswerRequest {
        AnswerRequest(text: original, title: AIAction.translate.title, request: AIAction.translate.request(language: target, subject: .text), action: .translate, language: target)
    }

    /// Gone on with in the AI window since, or removed there: what is asked here is no part of it any more.
    private var wentOn: Bool { chat.map { $0.working || $0.turns.count != count || !$0.isListed } ?? false }

    /// What was asked here before, as the model is told it.
    private var earlier: [AITurn] {
        guard let chat, !wentOn else { return [] }
        return chat.turns.dropFirst().suffix(6).flatMap { [AITurn(.user, $0.question ?? ""), AITurn(.assistant, AIFollowUp.said($0.answer, isAside: $0.isAside))] }
    }

    /// An answer: a new version of the text, or something said about it. Either way it's kept in the chat.
    func take(_ reply: (text: String, isAside: Bool), to ask: Ask, by service: String, maker: String) {
        if wentOn { (chat, kept) = (nil, nil) }
        let chat = chatSoFar()
        chat?.add(answered: AnswerModel.Turn(question: ask.title, request: ask.kind?.words ?? ask.title, answer: reply.text, isAside: reply.isAside), by: service)
        count = chat?.turns.count ?? 0
        if reply.isAside { return note = Note(question: ask.title, answer: reply.text) }
        makers.append(maker)
        laidOut.append(AnswerBlock.isLaidOut(reply.text, from: original))
        versions.append(reply.text)
        index = versions.count - 1
        kept = reply.text
    }

    /// The chat, with the version on screen as its last: that is what is asked about next, and what Paste takes there.
    private func chatSoFar() -> AnswerModel? {
        guard let current, let first = versions.first else { return nil }
        if chat == nil, let made = newChat(request) {
            made.add(answered: AnswerModel.Turn(request: made.request.request, answer: first))
            (chat, kept, count) = (made, first, 1)
        }
        if let chat, current != kept {
            // Asked again in the chat, it gives the same.
            chat.add(answered: AnswerModel.Turn(question: "Go on from this version", request: "Go on from this version of the text. Answer with it alone, word for word:\n\n\(current)", answer: current))
            (kept, count) = (current, chat.turns.count)
        }
        return chat
    }

    /// The chat for the AI window. What was typed goes along, and so does a question that has no answer yet.
    func handOver() -> AnswerModel? {
        let unanswered = working || asksConsent || failure != nil ? last : nil
        // Opened before and gone on with there: the same one, unless another version is on screen.
        if wentOn, current != kept || unanswered != nil || chat?.isListed == false { (chat, kept) = (nil, nil) }
        guard let chat = chatSoFar() else { return nil }
        cancel()
        chat.type(field)
        field = ""
        (asksConsent, failure, note) = (false, nil, nil)
        if let unanswered { chat.ask(unanswered.title, request: unanswered.kind?.words ?? unanswered.title) }
        return chat
    }
}

/// The field for AI, always at hand beside Copy and Paste.
struct TranslationAskField: View {
    @ObservedObject var tuner: TranslationTuner
    /// The cursor came to the field.
    let began: () -> Void
    @FocusState private var typing: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 8) {
            AISymbol()
            TextField("", text: $tuner.field)
                .textFieldStyle(.plain).tint(.brand).focused($typing)
                .prompt(!tuner.working || tuner.note != nil ? "Change it, or ask anything…" : tuner.waited > 0 ? "Still waiting · \(tuner.waited) s" : "AI is writing…", showing: tuner.field.isEmpty)
                .font(.system(size: 13)).monospacedDigit()
            // One place for both: stops an answer, sends what's typed.
            if tuner.working || !tuner.field.isEmpty {
                Button { tuner.working ? tuner.giveUp() : tuner.submit() } label: {
                    Image(systemName: tuner.working ? "stop.fill" : "arrow.up").font(.system(size: tuner.working ? 9 : 11, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24).background(Circle().fill(Color.brandFill))
                }
                .buttonStyle(.plain).focusable(false).help(tuner.working ? "Stop (Esc)" : "Ask (Return)").accessibilityLabel(tuner.working ? "Stop" : "Ask")
            }
        }
        .padding(.leading, 12).padding(.trailing, 5)
        .frame(height: 34)
        .background(Capsule().fill(Color.field))
        .aiRim(Capsule(), glow: typing ? 0.38 : 0)
        .animation(.easeOut(duration: 0.18), value: typing)
        .opacity(isEnabled ? 1 : 0.5)
        .contentShape(Capsule())
        .onTapGesture { typing = true }
        // No tooltip: it would cover the suggestions under the field.
        .accessibilityLabel("Change the translation with AI, or ask anything")
        .onChange(of: tuner.focusRequest) { typing = true }
        .onChange(of: typing) { _, now in
            if now {
                began()
                tuner.show()
            } else {
                // A moment later, as pressing a suggestion may take the cursor for an instant.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { if !typing { tuner.left() } }
            }
        }
    }
}

/// What AI offers and says, under the bar with its field: nothing above it moves when it comes or goes.
struct TranslationTunerView: View {
    @ObservedObject var tuner: TranslationTuner
    let dismiss: () -> Void
    /// Copies a table or code in an answer.
    let copy: (AnswerCopy) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if tuner.asksConsent {
                ConsentRow(noun: "this text", service: tuner.source, agree: tuner.agree, decline: tuner.decline)
            } else {
                HStack(spacing: 6) {
                    ForEach(TranslationTuner.chips, id: \.title) { chip in SuggestionChip(title: chip.title) { tuner.ask(chip) } }
                }
                .disabled(tuner.working)
                if let failure = tuner.failure {
                    VStack(alignment: .leading, spacing: 7) {
                        Label(failure, systemImage: "exclamationmark.circle").font(.system(size: 12.5)).foregroundStyle(.quiet)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 5) {
                            CapsuleButton(title: "Try Again") { tuner.retry() }
                        }
                    }
                    .padding(.horizontal, 8)
                }
                if let note = tuner.note { answer(note) }
            }
        }
    }

    /// Said about the translation; Copy and Paste pass it over.
    private func answer(_ note: TranslationTuner.Note) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(note.question).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                Button(action: dismiss) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.quiet)
                        .frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false).help("Dismiss (Esc)").accessibilityLabel("Dismiss")
            }
            TranslationView.fitting(maxHeight: 200) {
                AnswerWords(text: note.answer, markdown: true, scale: 13 / 14 * tuner.access.settings.aiTextSize.scale, quiet: true, room: TranslationView.width - 61, copy: copy)
            }
            .padding(.trailing, 14)
        }
        .padding(.leading, 12).padding(.trailing, 7).padding(.top, 7).padding(.bottom, 10)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.primary.opacity(0.055)))
    }
}

/// A suggestion under the field: white on a light panel, an outline on a dark one, quieter than the buttons above it.
struct SuggestionChip: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    var height: CGFloat = 28
    var minWidth: CGFloat?
    let action: () -> Void
    @StateObject private var hovering = ViewState(false)
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12.5, weight: .medium))
                .lineLimit(1).padding(.horizontal, minWidth == nil ? 12 : 8).frame(minWidth: minWidth).frame(height: height)
                .background {
                    if colorScheme == .dark {
                        Capsule().fill(Color.primary.opacity(hovering.value && isEnabled ? 0.08 : 0))
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
                    } else {
                        RaisedFill(shape: Capsule(), hovering: hovering.value && isEnabled)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).focusable(false).opacity(isEnabled ? 1 : 0.4)
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering.value = inside } }
    }
}

/// Asks before the first text goes to a service.
struct ConsentRow: View {
    let noun: String
    let service: String
    let agree: () -> Void
    let decline: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Send \(noun) to \(service)?").font(.system(size: 13, weight: .semibold))
                Text("\(service) answers with your key, so the text leaves this Mac. You're asked only once.")
                    .font(.system(size: 11.5)).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            CapsuleButton(title: "Not Now", action: decline)
            CapsuleButton(title: "Send", prominent: true, action: agree)
        }
        .padding(.leading, 10)
    }
}
