import AppKit
import Combine
import PasteClipCore
import PasteClipSystem
import SwiftUI

/// Changes the text selected in another app: asks a model, puts the result in its place, and offers Undo. Where that
/// can't be done, or it isn't certain that it would hit the right place, the result is shown instead.
final class TextEdits {
    enum Phase: Equatable {
        /// Something of the user's goes to a service for the first time.
        case consent(service: String)
        /// The seconds waited, told after a while.
        case working(String, waited: Int)
        case done(String)
        case nothing(String)
        case result(String, note: String, canReplace: Bool)
        case failed(String)
    }

    private struct Job {
        let edit: TextEdit
        let text: String
        /// What was typed to go along with it.
        let note: String?
        var canReplace: Bool?
        let app: pid_t?
        /// What the app itself says is selected, when it does.
        let said: String?
    }

    let model = TextEditModel()
    private let access: AIAccess
    private let settings: AppSettings
    private let store: ClipStore
    private let panel = PreviewPanel()
    private let tone = GlowTone()
    private lazy var halo = GlowHalo(around: panel, kind: .panel, cornerRadius: 20, tone: tone)
    private var job: Job?
    /// The user clicked somewhere else since: what was selected may not be any more.
    private var movedOn = false
    private var clickMonitor: Any?
    private var task: Task<Void, Never>?
    private var clock: Timer?
    private var keyMonitor: Any?
    /// Where the text is on the screen, when the app tells: what is shown goes beside it.
    var selection: CGRect?
    /// The top left corner of the panel it was picked in, for when it doesn't.
    private var corner = NSPoint.zero
    /// The user dragged it, or that panel, somewhere: it stays there.
    private var wasMoved = false
    private var placed = NSRect.zero
    var openSettings: () -> Void = {}

    init(access: AIAccess) {
        self.access = access
        settings = access.settings
        store = access.store
        let hosting = HostingView(rootView: TextEditView(model: model, tone: tone))
        hosting.sizingOptions = []
        panel.contentView = hosting
        model.press = { [weak self] in self?.press($0) }
    }

    var isVisible: Bool { panel.isVisible }

    /// `frame` is that of the panel it was picked in, whose place it takes.
    func start(_ edit: TextEdit, _ text: String, note: String? = nil, canReplace: Bool?, at frame: NSRect, wasMoved: Bool = false) {
        close()
        self.wasMoved = wasMoved
        corner = NSPoint(x: frame.minX, y: frame.maxY)
        job = Job(edit: edit, text: text, note: note, canReplace: canReplace, app: Self.front, said: Paster.selectedText())
        movedOn = false
        // Not told of clicks on the panel itself.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.moveOn() }
        model.offersMac = access.usesKey && access.onDevice == .ready
        if access.needsConsent { show(.consent(service: access.provider)) } else { run() }
    }

    /// Who did it in place of the service chosen.
    private var standIn: TranslationService?

    /// The text the app in front is being asked about: whether it can be replaced.
    private var asking: String?
    /// A result that came before the app told.
    private var waiting: AIConversation.Edited?

    func learning(about text: String) { asking = text }

    /// The app has told, or nil when it didn't.
    func learned(_ canReplace: Bool?, about text: String) {
        guard asking == text else { return }
        asking = nil
        guard job?.text == text, job?.canReplace == nil else { return }
        job?.canReplace = canReplace
        if let edited = waiting, let job {
            waiting = nil
            settle(edited, job)
        }
    }

    func close() {
        task?.cancel()
        task = nil
        clock?.invalidate()
        clock = nil
        job = nil
        waiting = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        hide()
    }

    private func moveOn() {
        movedOn = true
        if case .result(let text, let note, true) = model.phase, job != nil { show(.result(text, note: note, canReplace: false)) }
    }

    // MARK: - The work

    private func run(here: Bool = false) {
        guard let job else { return }
        task?.cancel()
        standIn = nil
        let engine: AIConversation.Engine
        if here { engine = .onDevice } else {
            switch access.engine(tookOver: { [weak self] in self?.standIn = $0 }) {
            case .success(let ready): engine = ready
            case .failure(let problem): return show(.failed(problem.localizedDescription))
            }
        }
        model.offersMac = !here && access.usesKey && access.onDevice == .ready
        show(.working(job.edit.doing, waited: 0))
        let began = Date()
        clock?.invalidate()
        clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, case .working(let doing, _) = self.model.phase else { return }
            let waited = Int(Date().timeIntervalSince(began))
            if waited >= 8 { self.show(.working(doing, waited: waited)) }
        }
        let style = settings.writingStyle, known = settings.translationTargets
        task = Task { @MainActor [weak self] in
            let outcome: Result<AIConversation.Edited, Error>
            do { outcome = .success(try await AIConversation.edit(job.edit, job.text, note: job.note, style: style, engine: engine, known: known)) } catch { outcome = .failure(error) }
            // As it is now: what the app tells may have come meanwhile.
            guard !Task.isCancelled, let self, let job = self.job else { return }
            if case .success(let edited) = outcome, job.canReplace == nil, self.asking == job.text { return self.waiting = edited }
            self.clock?.invalidate()
            switch outcome {
            case .success(let edited): self.settle(edited, job)
            case .failure(let error): self.show(.failed(error.localizedDescription))
            }
        }
    }

    private func settle(_ edited: AIConversation.Edited, _ job: Job) {
        clock?.invalidate()
        if edited.isAside { return show(.result(edited.text, note: "Your text is as it was", canReplace: false)) }
        if edited.text == job.text { return pass(.nothing(job.edit.nothing), for: 2.5) }
        let isPlausible = !edited.isDoubtful, isThere = isStillThere(job)
        guard job.canReplace == true, isPlausible, isThere else {
            let note = !isThere ? Self.wentOn : job.canReplace == false ? "This text can’t be changed here"
                : !isPlausible ? "Have a look before it replaces your text" : ""
            return show(.result(edited.text, note: note, canReplace: isThere && job.canReplace != false))
        }
        replace(with: edited.text, job)
    }

    /// Whether what was selected still is, as far as can be told: the same app in front, nothing clicked, and the
    /// selection the app tells of, if it does, the same.
    private func isStillThere(_ job: Job) -> Bool {
        guard Self.front == job.app, !movedOn else { return false }
        // An app that told only while it was asked to doesn't any more.
        guard let said = job.said, let now = Paster.selectedText() else { return true }
        return now == said
    }

    private func replace(with text: String, _ job: Job) {
        // The keys have to be the app's again before it's sent any.
        hide()
        // Put back once even a slow app has read the new text.
        SelectedText.borrowClipboard(for: text, of: store, seconds: 1.5)
        let pasting = UUID()
        self.pasting = pasting
        Paster.pasteIntoFrontApp(after: 0.06, if: { [weak self] in Self.front == job.app && self?.pasting == pasting }, sent: { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                guard let self, self.job != nil, self.pasting == pasting else { return }
                // The app still has the old text selected: it didn't take the new one.
                if let said = job.said, !said.isEmpty, said != text, Paster.selectedText() == said {
                    return self.show(.result(text, note: "This text can’t be changed here", canReplace: false))
                }
                self.pass(.done(job.edit.done + (self.standIn.map { " by \($0.title)" } ?? "")), for: 6)
            }
        }, refused: { [weak self] in
            SelectedText.giveBack()
            guard let self, self.job != nil, self.pasting == pasting else { return }
            self.movedOn = true
            self.show(.result(text, note: Self.wentOn, canReplace: false))
        })
    }

    /// The paste going on, so that what comes after an earlier one doesn't meddle with it.
    private var pasting: UUID?
    private static let wentOn = "You went on meanwhile, so nothing was replaced"

    // MARK: - Buttons

    enum Press { case stop, undo, replace, copy, again, here, allow, keepOnMac, settings }

    private func press(_ button: Press) {
        switch button {
        case .stop: close()
        case .undo:
            if Self.front == job?.app { Paster.undoInFrontApp() }
            close()
        case .replace:
            guard let job, case .result(let text, _, true) = model.phase else { return }
            guard isStillThere(job) else { return show(.result(text, note: Self.wentOn, canReplace: false)) }
            replace(with: text, job)
        case .copy:
            guard case .result(let text, _, _) = model.phase else { return }
            if !store.items.contains(where: { $0.isTextual && $0.text == text }), let item = store.addText(text, source: "AI") { store.copyToPasteboard(item) } else { store.copyWithoutSaving(text) }
            job = nil
            pass(.nothing("Copied"), for: 1.4)
        case .again: run()
        case .here: run(here: true)
        case .allow:
            access.allow()
            run()
        case .keepOnMac:
            access.keepOnMac()
            run()
        case .settings:
            close()
            openSettings()
        }
    }

    /// What Return does.
    private func confirm() {
        switch model.phase {
        case .consent: press(.allow)
        case .result(_, _, let canReplace): press(canReplace ? .replace : .copy)
        case .failed: press(.again)
        default: break
        }
    }

    // MARK: - The panel

    /// A line of news that goes by itself, or as soon as a key is pressed or another app comes forward: Undo
    /// would take back something else then. It leaves the keys to the app.
    private func pass(_ phase: Phase, for seconds: TimeInterval) {
        show(phase, takingKeys: false)
        let keys = Self.keys, app = Self.front, end = Date().addingTimeInterval(seconds)
        clock?.invalidate()
        clock = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            if Date() > end || Self.keys != keys || Self.front != app { self?.close() }
        }
    }

    private func show(_ phase: Phase, takingKeys: Bool = true) {
        model.phase = phase
        panel.takesKeys = takingKeys
        if panel.isVisible, panel.frame.origin != placed.origin {
            wasMoved = true
            corner = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        }
        model.title = job.map { Self.title(of: $0.edit, phase) } ?? ""
        let size = TextEditView.size(for: model)
        halo.cornerRadius = TextEditView.radius(of: phase)
        placed = NSRect(origin: origin(for: size), size: size)
        panel.setFrame(placed, display: true)
        placed = panel.frame
        panel.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
        let opens = !panel.isVisible
        if opens { panel.alphaValue = 0 }
        if takingKeys, opens, !movedOn { panel.makeKeyAndOrderFront(nil) } else {
            // Never taken back from where the user went on to type; and given up for a line of news, which a
            // window only does by leaving the screen.
            if !takingKeys, panel.isKeyWindow { panel.orderOut(nil) }
            if !panel.isVisible || opens { panel.orderFrontRegardless() }
        }
        halo.syncVisibility()
        if opens {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                panel.animator().alphaValue = 1
            }
        }
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isKeyWindow else { return event }
            self.handle(event)
            // Nothing is to be typed here, and it would beep.
            return nil
        }
    }

    /// Beside the text, never over it nor in the middle of the screen, unless the user put it somewhere.
    private func origin(for size: NSSize) -> NSPoint {
        let text = wasMoved ? nil : selection
        let screen = text.flatMap { text in NSScreen.screens.first { $0.frame.intersects(text) } }
            ?? NSScreen.screens.first { NSMouseInRect(NSPoint(x: corner.x + 1, y: corner.y - 1), $0.frame, false) } ?? NSScreen.main
        let room = (screen?.visibleFrame ?? .zero).insetBy(dx: 8, dy: 8)
        if let text { return PanelPlace.beside(text, size: size, in: room) ?? PanelPlace.apart(size: size, in: room) }
        // By the pointer's panel a line is small enough; a card would cover what it's about.
        if !wasMoved, size.height > 60 { return PanelPlace.apart(size: size, in: room) }
        return NSPoint(x: min(max(corner.x, room.minX), room.maxX - size.width), y: max(min(corner.y, room.maxY), room.minY + size.height) - size.height)
    }

    /// What a card is, in its header.
    private static func title(of edit: TextEdit, _ phase: Phase) -> String {
        switch phase {
        case .failed: "That didn’t work"
        case .result: switch edit { case .translate(let language): Translator.name(of: language); case .fix: "Fixed"; case .custom: "Changed"; default: edit.title }
        default: ""
        }
    }

    private func handle(_ event: NSEvent) {
        guard !event.isARepeat else { return }
        switch event.keyCode {
        case 53: close()
        case 36, 76: confirm()
        default:
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "c" {
                // Words selected in it, or else all of it.
                let before = NSPasteboard.general.changeCount
                if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil), NSPasteboard.general.changeCount != before { return }
                press(.copy)
            }
        }
    }

    private func hide() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        halo.syncVisibility()
    }

    // MARK: - What goes on outside

    private static var front: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    /// How many keys were pressed, not which.
    private static var keys: UInt32 { CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown) }
}

final class TextEditModel: ObservableObject {
    @Published var phase = TextEdits.Phase.nothing("")
    /// Whether the model on this Mac could do it instead.
    @Published var offersMac = false
    /// Over a card.
    var title = ""
    var press: (TextEdits.Press) -> Void = { _ in }
}

/// A line while it works and once it's done; a card for a result to look at, a question or a problem.
struct TextEditView: View {
    @ObservedObject var model: TextEditModel
    let tone: GlowTone

    private static let font = NSFont.systemFont(ofSize: 13.5)

    /// Wider for more words, so that a long text isn't a tall thin column.
    private static func width(of text: String) -> CGFloat { text.count > 700 ? 540 : text.count > 160 ? 460 : 380 }

    static func isCard(_ phase: TextEdits.Phase) -> Bool {
        switch phase {
        case .consent, .result, .failed: true
        default: false
        }
    }

    static func radius(of phase: TextEdits.Phase) -> CGFloat { isCard(phase) ? 22 : 20 }

    /// Of words over as many lines as they need, up to `most`.
    private static func height(of text: String, in width: CGFloat, most: CGFloat) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let box = (String(text.prefix(5000)) as NSString).boundingRect(with: NSSize(width: width - 36, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                                       attributes: [.font: font, .paragraphStyle: paragraph])
        return min(ceil(box.height) + 4, most)
    }

    static func size(for model: TextEditModel) -> NSSize {
        guard isCard(model.phase) else {
            let view = NSHostingView(rootView: TextEditView(model: model, tone: GlowTone()).line.fixedSize())
            return NSSize(width: ceil(view.fittingSize.width), height: 40)
        }
        switch model.phase {
        case .result(let words, _, _), .failed(let words):
            let width = width(of: words)
            return NSSize(width: width, height: 10 + 26 + 6 + height(of: words, in: width, most: 340) + 10 + 30 + 12)
        default: return NSSize(width: 400, height: 126)
        }
    }

    var body: some View {
        let radius = Self.radius(of: model.phase)
        Group { if Self.isCard(model.phase) { card } else { line } }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(WindowDragArea())
            .background(PanelBacking())
            .lightRim(cornerRadius: radius, tone: tone)
            .background(GlassBackground(cornerRadius: radius))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .glassEdge(cornerRadius: radius)
    }

    @ViewBuilder var line: some View {
        HStack(spacing: 10) {
            switch model.phase {
            case .working(let words, let waited):
                AISymbol(size: 13).symbolEffect(.pulse, options: .repeating)
                Text(waited > 0 ? "\(words.dropLast())… \(waited) s" : words).monospacedDigit()
                if waited > 0, model.offersMac { CapsuleButton(title: "On This Mac", help: "Have Apple's model on this Mac do it instead") { model.press(.here) } }
                CapsuleButton(title: "Stop", key: "Esc", help: "Leave the text as it is (Esc)") { model.press(.stop) }
            case .done(let words):
                Text(words)
                CapsuleButton(title: "Undo", key: "⌘Z", help: "Bring back the text as it was (⌘Z)") { model.press(.undo) }
            case .nothing(let words): Text(words).padding(.trailing, 10)
            default: EmptyView()
            }
        }
        .font(.system(size: 12.5, weight: .medium)).lineLimit(1)
        .padding(.leading, 16).padding(.trailing, 6).frame(height: 40)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch model.phase {
            case .consent(let service):
                Text("Send this text to \(service)?").font(.system(size: 14, weight: .semibold))
                Text("\(service) answers with your key, so what you ask about leaves this Mac. You’re asked only once.")
                    .font(.system(size: 12.5)).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                Spacer(minLength: 0)
                buttons("") {
                    CapsuleButton(title: "Not Now", key: "Esc") { model.press(.stop) }
                    if model.offersMac { CapsuleButton(title: "Keep on This Mac") { model.press(.keepOnMac) } }
                    CapsuleButton(title: "Send", key: "↩", prominent: true) { model.press(.allow) }
                }
            case .result(let text, let note, let canReplace):
                header
                FadingScroll { words(text) }.frame(height: Self.height(of: text, in: Self.width(of: text), most: 340))
                Spacer(minLength: 0)
                buttons(note) {
                    CapsuleButton(title: "Copy", key: canReplace ? "⌘C" : "↩", prominent: !canReplace) { model.press(.copy) }
                    if canReplace { CapsuleButton(title: "Replace", key: "↩", prominent: true) { model.press(.replace) } }
                }
            case .failed(let problem):
                header
                words(problem)
                Spacer(minLength: 0)
                buttons("Your text is as it was") {
                    if model.offersMac { CapsuleButton(title: "On This Mac") { model.press(.here) } }
                    CapsuleButton(title: "Try Again", key: "↩", prominent: true) { model.press(.again) }
                }
            default: EmptyView()
            }
        }
        .padding(.leading, 18).padding(.trailing, 12).padding(.top, 10).padding(.bottom, 12)
    }

    /// Close in the corner and what it is, as on every other panel. It's also what to drag it by.
    private var header: some View {
        HStack(spacing: 4) {
            QuietButton(symbol: "xmark", help: "Close (Esc)") { model.press(.stop) }.padding(.leading, -8)
            Text(model.title).font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 0)
        }
        .frame(height: 26).padding(.bottom, 6)
        .background(WindowDragArea())
    }

    private func words(_ text: String) -> some View {
        Text(text).font(.system(size: 13.5)).lineSpacing(3).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(.trailing, 6)
    }

    private func buttons<Buttons: View>(_ note: String, @ViewBuilder _ buttons: () -> Buttons) -> some View {
        HStack(spacing: 6) {
            Text(note).font(.system(size: 11.5)).foregroundStyle(.quiet).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            buttons()
        }
        .frame(height: 30)
    }
}

/// Scrolls, and fades out where it goes on, rather than cutting a line in half.
private struct FadingScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @StateObject private var fades = ViewState([false, false])

    var body: some View {
        ScrollView { content() }
            .scrollBounceBehavior(.basedOnSize).scrollIndicators(.never)
            .onScrollGeometryChange(for: [Bool].self) { [$0.contentOffset.y > 1, $0.contentSize.height - $0.contentOffset.y - $0.containerSize.height > 2] } action: { _, new in fades.value = new }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(fades.value[0] ? 0 : 1), .black], startPoint: .top, endPoint: .bottom).frame(height: 16)
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(fades.value[1] ? 0 : 1)], startPoint: .top, endPoint: .bottom).frame(height: 28)
                }
            }
    }
}
