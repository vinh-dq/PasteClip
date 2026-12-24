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
        Ask(title: "More natural", kind: .change("Make the text sound natural, the way a native speaker would write it, with the same meaning.")),
        Ask(title: AIRefinement.shorter.title, kind: .change(AIRefinement.shorter.request)),
        Ask(title: AIRefinement.formal.title, kind: .change(AIRefinement.formal.request)),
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
    /// Asks the field to take the cursor.
    @Published var focusRequest = 0
    @Published private(set) var note: Note?
    @Published private(set) var working = false
    @Published private(set) var failure: String?
    @Published private(set) var asksConsent = false
    /// When consent was asked for, so the Return that asked the question doesn't also give it.
    private(set) var consentShown = Date.distantPast

    /// Asked while there's no translation to ask about: one is made first.
    var askBefore: (Ask) -> Void = { _ in }

    /// What is being translated, and into which language.
    var original = ""
    var target = ""
    private var last: Ask?
    private var prefersKey = false
    private var task: Task<Void, Never>?

    init(access: AIAccess) { self.access = access }

    /// The version shown, which Copy and Paste take.
    var current: String? { versions.indices.contains(index) ? versions[index] : nil }
    var maker: String? { makers.indices.contains(index) ? makers[index] : nil }
    var source: String { access.provider(prefersKey: prefersKey) }

    /// A failed answer from this Mac can be tried with the key, unless the user said this Mac only.
    var offersKey: TranslationService? {
        guard failure != nil, access.settings.aiProvider == .automatic, !access.usesKey(prefersKey: prefersKey) else { return nil }
        return access.keyService
    }

    /// A new translation: what was made of the one before goes.
    func begin(_ translation: String?, original: String, target: String) {
        cancel()
        versions = translation.map { [$0] } ?? []
        makers = translation.map { _ in [nil] } ?? []
        index = 0
        note = nil
        failure = nil
        asksConsent = false
        prefersKey = false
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

    func dismissNote() { note = nil }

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

    func retry(withKey: Bool = false) {
        if withKey { prefersKey = true }
        run()
    }

    func agree() {
        access.allow()
        asksConsent = false
        run()
    }

    func decline() {
        asksConsent = false
        prefersKey = false
    }

    private func run() {
        guard let ask = last, let text = current else { return }
        failure = nil
        note = nil
        guard !access.needsConsent(prefersKey: prefersKey) else {
            consentShown = Date()
            asksConsent = true
            return
        }
        let engine: AIConversation.Engine
        switch access.engine(prefersKey: prefersKey) {
        case .success(let ready): engine = ready
        case .failure(let problem): return failure = problem.localizedDescription
        }
        working = true
        let maker = access.usesKey(prefersKey: prefersKey) ? "Changed by \(source)" : "Changed by AI on this Mac"
        let original = original, target = target
        task = Task { @MainActor [weak self] in
            do {
                // Each request stands on its own: it's about the version on screen, which may be an earlier one.
                let reply = try await AIConversation(engine: engine, instructions: AIPromptText.instructions(language: target))
                    .reply(ask.title, asked: ask.kind, to: text, original: original, language: target,
                           reader: self?.access.settings.translationTargets.first, update: { _ in })
                guard !Task.isCancelled, let self else { return }
                self.working = false
                if reply.isAside {
                    self.note = Note(question: ask.title, answer: reply.text)
                } else {
                    self.makers.append(maker)
                    self.versions.append(reply.text)
                    self.index = self.versions.count - 1
                }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), let self else { return }
                self.working = false
                self.failure = error.localizedDescription
            }
        }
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
            TextField("Change it, or ask about it…", text: $tuner.field)
                .textFieldStyle(.plain).tint(.brand).font(.system(size: 13)).focused($typing)
            if !tuner.field.isEmpty {
                Button { tuner.submit() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24).background(Circle().fill(Color.brandFill))
                }
                .buttonStyle(.plain).focusable(false).accessibilityLabel("Ask")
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
        .accessibilityLabel("Change the translation with AI, or ask about it")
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
                        Label(failure, systemImage: "exclamationmark.circle").font(.system(size: 12.5)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 5) {
                            CapsuleButton(title: "Try Again") { tuner.retry() }
                            if let service = tuner.offersKey { CapsuleButton(title: "Use \(service.title)") { tuner.retry(withKey: true) } }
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
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false).help("Dismiss (Esc)").accessibilityLabel("Dismiss")
            }
            TranslationView.fitting(maxHeight: 150) {
                Text(note.answer).font(.system(size: 13)).lineSpacing(3).foregroundStyle(Color.primary.opacity(0.8)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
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
    let action: () -> Void
    @StateObject private var hovering = ViewState(false)
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12.5, weight: .medium))
                .padding(.horizontal, 12).frame(height: 28)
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
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            CapsuleButton(title: "Not Now", action: decline)
            CapsuleButton(title: "Send", prominent: true, action: agree)
        }
        .padding(.leading, 10)
    }
}
