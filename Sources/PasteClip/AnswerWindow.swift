import AppKit
import Combine
import PasteClipCore
import PasteClipSystem
import SwiftUI

/// The windows answers open in: one that each new answer takes over, and any the user has pinned.
final class AnswerWindows {
    private let access: AIAccess
    private var windows: [AnswerWindow] = []
    var paste: (String) -> Void = { _ in }
    var openSettings: () -> Void = {}

    init(access: AIAccess) { self.access = access }

    func show(_ request: AnswerRequest) {
        access.refresh()
        if let window = windows.first(where: { !$0.model.pinned }) { return window.show(request) }
        let window = AnswerWindow(request, access: access)
        window.model.paste = { [weak self, weak window] text in
            window?.letGo()
            self?.paste(text)
        }
        window.model.openSettings = { [weak self] in self?.openSettings() }
        window.onClose = { [weak self, weak window] in self?.windows.removeAll { $0 === window } }
        // Clear of the pinned ones already there.
        window.open(offset: CGFloat(windows.count) * 28)
        windows.append(window)
    }
}

/// A floating window that takes keys without taking the focus from the app in front, so an answer
/// can be pasted straight into it.
private final class AnswerPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
}

final class AnswerWindow {
    static let defaultSize = NSSize(width: 600, height: 430)
    static let minSize = NSSize(width: 440, height: 290)

    let model: AnswerModel
    var onClose: () -> Void = {}
    private let panel = AnswerPanel()
    private let access: AIAccess
    private let tone = GlowTone()
    private let reader = AnswerReader()
    private lazy var halo = GlowHalo(around: panel, kind: .panel, cornerRadius: AnswerView.cornerRadius, tone: tone)
    private var keyMonitor: Any?
    private var subscriptions = Set<AnyCancellable>()
    /// While the app places the window itself, that isn't remembered as the user's choice.
    private var placing = false

    init(_ request: AnswerRequest, access: AIAccess) {
        self.access = access
        model = AnswerModel(request, access: access)
        let hosting = HostingView(rootView: AnswerView(model: model, access: access, settings: access.settings, tone: tone, reader: reader))
        hosting.sizingOptions = []
        panel.contentView = hosting
        model.close = { [weak self] in self?.close() }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            NotificationCenter.default.publisher(for: name, object: panel)
                .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in self?.rememberFrame() }
                .store(in: &subscriptions)
        }
    }

    func open(offset: CGFloat) {
        var frame = Self.frame(access.settings.answerWindowFrame)
        frame.origin.x += offset
        frame.origin.y -= offset
        placing = true
        panel.setFrame(frame, display: true)
        panel.sharingType = access.settings.hideDuringScreenSharing ? .none : .readOnly
        panel.alphaValue = 0
        model.start()
        panel.makeKeyAndOrderFront(nil)
        halo.syncVisibility()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.placing = false }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.panel.isKeyWindow else { return event }
            if event.type == .flagsChanged {
                self.reader.focus.showsKeys = event.modifierFlags.contains(.command)
                return event
            }
            return self.handle(event) ? nil : event
        }
    }

    /// Another answer, in the same place.
    func show(_ request: AnswerRequest) {
        model.show(request)
        panel.sharingType = access.settings.hideDuringScreenSharing ? .none : .readOnly
        panel.makeKeyAndOrderFront(nil)
        reader.focusRequest += 1
    }

    func close() {
        guard panel.isVisible else { return }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        model.stop()
        panel.orderOut(nil)
        halo.syncVisibility()
        onClose()
    }

    /// Before pasting: the keys go back to the app in front. A pinned window stays on screen.
    func letGo() {
        guard model.pinned else { return close() }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        halo.syncVisibility()
    }

    // MARK: - Place

    /// Where the user left it, on the screen the pointer is on; else in the middle, a little up.
    private static func frame(_ saved: [Double]) -> NSRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let room = (screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)).insetBy(dx: 12, dy: 12)
        var frame = saved.count == 4 ? NSRect(x: saved[0], y: saved[1], width: saved[2], height: saved[3]) : NSRect(origin: .zero, size: defaultSize)
        frame.size.width = min(max(frame.width, minSize.width), room.width)
        frame.size.height = min(max(frame.height, minSize.height), room.height)
        if saved.count != 4 || !room.contains(NSPoint(x: frame.midX, y: frame.midY)) {
            frame.origin = NSPoint(x: room.midX - frame.width / 2, y: room.midY - frame.height / 2 + room.height * 0.06)
        }
        frame.origin.x = min(max(frame.minX, room.minX), room.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, room.minY), room.maxY - frame.height)
        return frame
    }

    private func rememberFrame() {
        guard !placing, panel.isVisible else { return }
        let frame = panel.frame
        access.settings.answerWindowFrame = [frame.minX, frame.minY, frame.width, frame.height].map { Double($0) }
    }

    // MARK: - Keys

    /// Returns true when the key was handled and shouldn't go on to the field.
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let editor = (panel.firstResponder as? NSTextView).flatMap { $0.isEditable ? $0 : nil }
        // Letters being put together (Vietnamese, Japanese…) keep every key.
        if editor?.hasMarkedText() == true { return false }
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        // A held Return would go on to press what the first one brought up: Send, or Paste.
        if isReturn, event.isARepeat { return true }

        if event.keyCode == 53 {
            // A question being typed is only cleared by the first one.
            if model.asksConsent { model.decline() } else if !model.field.isEmpty { model.field = "" } else if !model.giveUp() { close() }
            return true
        }
        if isReturn {
            if model.asksConsent {
                if Date().timeIntervalSince(model.consentShown) > 0.6 { model.agree() }
            } else if flags == .command {
                model.pasteAnswer()
            } else if model.field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model.copyAnswer()
            } else {
                model.submit()
            }
            return true
        }
        switch event.keyCode {
        case 121: reader.turnPage(1); return true
        case 116: reader.turnPage(-1); return true
        case 125 where flags.isEmpty: reader.turnPage(0.25); return true
        case 126 where flags.isEmpty: reader.turnPage(-0.25); return true
        case 49 where editor == nil: reader.turnPage(flags == .shift ? -1 : 1); return true
        default: break
        }
        if flags == .command {
            switch chars {
            case "c" where (editor?.selectedRange().length ?? 0) == 0:
                // Part of the answer when some of it is selected, else all of it.
                let before = NSPasteboard.general.changeCount
                if editor == nil, NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil), NSPasteboard.general.changeCount != before { return true }
                model.copyAnswer()
                return true
            case "p":
                model.pinned.toggle()
                return true
            case "w":
                close()
                return true
            default: return EditCommands.perform(event)
            }
        }
        // Typing goes to the field, wherever the last click left the cursor.
        if editor == nil, flags.isSubset(of: .shift), !chars.isEmpty, let field = Self.field(in: panel.contentView) {
            panel.makeFirstResponder(field)
            field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        }
        return false
    }

    /// Focused at once rather than through SwiftUI, or the first letter would be lost.
    private static func field(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap(field(in:)).first
    }
}

/// What the keys do to the view: turn pages, and put the cursor in the field.
final class AnswerReader: ObservableObject {
    let focus = PanelFocus()
    @Published var focusRequest = 0
    /// Pages to scroll by, on or back.
    let pages = PassthroughSubject<Double, Never>()
    func turnPage(_ pages: Double) { self.pages.send(pages) }
}

// MARK: - View

struct AnswerView: View {
    @ObservedObject var model: AnswerModel
    let access: AIAccess
    @ObservedObject var settings: AppSettings
    let tone: GlowTone
    @ObservedObject var reader: AnswerReader
    @FocusState private var typing: Bool
    @Environment(\.colorScheme) private var colorScheme

    static let cornerRadius: CGFloat = 24

    var body: some View {
        VStack(spacing: 8) {
            header
            AnswerSource(request: model.request, store: access.store).allowsHitTesting(false)
            if model.asksConsent {
                consent
            } else {
                AnswerThread(model: model, reader: reader)
                footer
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Moved by any empty space, as the translation panel is.
        .background(WindowDragArea())
        // Made for reading, over any window: less see-through than the shelf.
        .background(Color(nsColor: .windowBackgroundColor).opacity(TranslationView.backing(colorScheme)))
        .lightRim(cornerRadius: Self.cornerRadius, tone: tone)
        .background(GlassBackground(cornerRadius: Self.cornerRadius))
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .glassEdge(cornerRadius: Self.cornerRadius)
        .aiWorking(model.working, cornerRadius: Self.cornerRadius)
        .overlay { ResizeEdges() }
        .onAppear { DispatchQueue.main.async { typing = true } }
        .onChange(of: reader.focusRequest) { typing = true }
    }

    private var header: some View {
        HStack(spacing: 6) {
            QuietButton(symbol: "xmark", help: "Close (Esc)") { model.close() }
            Text(model.title).font(.system(size: 14, weight: .semibold)).lineLimit(1).allowsHitTesting(false)
            Spacer(minLength: 8)
            AIChooser(access: access, settings: settings, title: model.source, askAgain: model.canUse ? { model.askAgain() } : nil,
                      changed: { model.providerChanged() }, openSettings: { model.openSettings() })
            QuietButton(symbol: model.pinned ? "pin.fill" : "pin", help: model.pinned ? "Unpin (⌘P)" : "Keep on screen after pasting (⌘P)", on: model.pinned) {
                model.pinned.toggle()
            }
        }
        .frame(height: 28)
    }

    private var consent: some View {
        VStack(spacing: 8) {
            Spacer()
            Text("Send \(model.noun) to \(model.source)?").font(.system(size: 15, weight: .semibold))
            Text((access.onDevice == .downloading ? "The model on this Mac isn't ready yet. " : "")
                 + "\(model.source) answers with your key, so what you ask about leaves this Mac. You're asked only once.")
                .font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 340)
            HStack(spacing: 6) {
                PanelEnding(button: PanelButton(id: "agree", title: "Send") { model.agree() }, prominent: true, focus: reader.focus).fixedSize()
                PanelEnding(button: PanelButton(id: "decline", title: "Not Now") { model.decline() }, prominent: false, focus: reader.focus).fixedSize()
            }
            .padding(.top, 8)
            Spacer()
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(AIRefinement.allCases) { change in
                    SuggestionChip(title: change.title) { model.change(change.title, change.request) }
                }
            }
            .disabled(!model.canChange)
            HStack(spacing: 6) {
                field
                AnswerButtons(model: model, focus: reader.focus)
            }
        }
    }

    private var field: some View {
        HStack(spacing: 8) {
            AISymbol()
            TextField(access.canAsk ? "Ask for a change, or anything else…" : "Set up AI in Settings to ask for changes", text: $model.field)
                .textFieldStyle(.plain).font(.system(size: 13)).focused($typing)
                .disabled(!access.canAsk)
            if !model.field.isEmpty {
                Button { model.submit() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.accentColor)
                        .frame(width: 25, height: 25).background(Circle().fill(Color.accentColor.opacity(0.16)))
                }
                .buttonStyle(.plain).focusable(false).disabled(model.working).accessibilityLabel("Ask")
            }
        }
        .padding(.leading, 12).padding(.trailing, 5)
        .frame(height: 34)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .aiRim(Capsule(), glow: typing ? 0.6 : 0)
        .animation(.easeOut(duration: 0.18), value: typing)
        .contentShape(Capsule())
        .onTapGesture { typing = true }
    }
}

/// Resizes the window from any edge or corner. The system's own corner handles are mostly
/// outside the round corners, where there's nothing to press.
private struct ResizeEdges: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Handle() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Handle: NSView {
        private struct Edges: OptionSet {
            let rawValue: Int
            static let left = Edges(rawValue: 1), right = Edges(rawValue: 2), top = Edges(rawValue: 4), bottom = Edges(rawValue: 8)
        }

        private var start: (mouse: NSPoint, frame: NSRect, edges: Edges)?
        private var showsCursor = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        /// The edges at a point of this view: thin along the sides, larger in the corners.
        private func edges(at point: NSPoint) -> Edges {
            guard bounds.contains(point) else { return [] }
            let y = isFlipped ? bounds.height - point.y : point.y
            func near(_ reach: CGFloat) -> Edges {
                var edges: Edges = []
                if point.x < reach { edges.insert(.left) } else if point.x > bounds.width - reach { edges.insert(.right) }
                if y < reach { edges.insert(.bottom) } else if y > bounds.height - reach { edges.insert(.top) }
                return edges
            }
            let corner = near(16)
            let isCorner = !corner.isDisjoint(with: [.left, .right]) && !corner.isDisjoint(with: [.top, .bottom])
            return isCorner ? corner : near(5)
        }

        // Everything inside the edges goes to what's under this view.
        override func hitTest(_ point: NSPoint) -> NSView? {
            edges(at: superview.map { convert(point, from: $0) } ?? point).isEmpty ? nil : self
        }

        // Tracked by hand: cursor rectangles only work in the active app's windows.
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved], owner: self))
        }

        override func mouseMoved(with event: NSEvent) { showCursor(edges(at: convert(event.locationInWindow, from: nil))) }
        override func mouseExited(with event: NSEvent) { if start == nil { showCursor([]) } }

        private func showCursor(_ edges: Edges) {
            let position: NSCursor.FrameResizePosition? = switch edges {
            case .left: .left
            case .right: .right
            case .top: .top
            case .bottom: .bottom
            case [.left, .top]: .topLeft
            case [.right, .top]: .topRight
            case [.left, .bottom]: .bottomLeft
            case [.right, .bottom]: .bottomRight
            default: nil
            }
            if let position { NSCursor.frameResize(position: position, directions: .all).set() } else if showsCursor { NSCursor.arrow.set() }
            showsCursor = position != nil
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            start = (NSEvent.mouseLocation, window.frame, edges(at: convert(event.locationInWindow, from: nil)))
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let start else { return }
            let mouse = NSEvent.mouseLocation, least = AnswerWindow.minSize
            let across = mouse.x - start.mouse.x, up = mouse.y - start.mouse.y
            // The opposite edge stays where it is.
            var frame = start.frame
            if start.edges.contains(.right) { frame.size.width = max(frame.width + across, least.width) }
            if start.edges.contains(.left) {
                frame.size.width = max(frame.width - across, least.width)
                frame.origin.x = start.frame.maxX - frame.width
            }
            if start.edges.contains(.top) { frame.size.height = max(frame.height + up, least.height) }
            if start.edges.contains(.bottom) {
                frame.size.height = max(frame.height - up, least.height)
                frame.origin.y = start.frame.maxY - frame.height
            }
            window.setFrame(frame, display: true)
        }

        override func mouseUp(with event: NSEvent) {
            start = nil
            showCursor(edges(at: convert(event.locationInWindow, from: nil)))
        }
    }
}

private struct AnswerButtons: View {
    @ObservedObject var model: AnswerModel
    @ObservedObject var focus: PanelFocus

    var body: some View {
        Group {
            PanelBarButton(title: "Copy", key: focus.showsKeys ? "C" : nil, help: "Copy the answer and keep it as a clip (⌘C)") { model.copyAnswer() }
            PanelBarButton(title: "Paste", key: "⌘↩", prominent: true, help: "Paste into the app (⌘Return)") { model.pasteAnswer() }
        }
        .disabled(!model.canUse)
    }
}

/// What the answer is about, on one line.
private struct AnswerSource: View {
    let request: AnswerRequest
    let store: ClipStore

    var body: some View {
        HStack(spacing: 8) {
            mark
            Text(line).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .font(.system(size: 12)).foregroundStyle(.secondary)
        .padding(.horizontal, 8).frame(height: 24)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 1).padding(.horizontal, 8) }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var mark: some View {
        if request.items.count == 1, let item = request.items.first, item.isImage, let url = store.pictureURL(for: item),
           let picture = FileThumbnails.image(at: url.path, maxPixels: 120) {
            Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill).frame(width: 30, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        } else if request.items.count == 1, let item = request.items.first, let icon = AppTint.icon(for: item) {
            Image(nsImage: icon).resizable().frame(width: 16, height: 16)
        } else {
            Image(systemName: request.items.count > 1 ? "square.stack" : "text.quote").font(.system(size: 11, weight: .medium))
        }
    }

    private var line: String {
        if let text = request.text { return Self.oneLine(text) }
        if request.items.count > 1 { return "\(request.items.count) clips" }
        guard let item = request.items.first else { return "" }
        return item.title ?? (item.isImage ? "Picture" : Self.oneLine(item.text ?? ""))
    }

    private static func oneLine(_ text: String) -> String {
        text.prefix(300).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// The answer and the changes asked for after it, read like a conversation.
private struct AnswerThread: View {
    @ObservedObject var model: AnswerModel
    let reader: AnswerReader
    @StateObject private var position = ViewState(ScrollPosition(edge: .top))
    @StateObject private var place = ViewState(Place())
    /// Where the last question is, from the top of the conversation.
    @StateObject private var questionTop = ViewState(CGFloat(0))
    /// The newest answer is being kept in sight; until the user scrolls.
    @StateObject private var following = ViewState(false)

    private struct Place: Equatable {
        var offset: CGFloat = 0, page: CGFloat = 0, height: CGFloat = 0
        var above: Bool { offset > 1 }
        var below: Bool { height - offset - page > 1 }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(model.turns) { turn in
                    row(turn, last: turn.id == model.turns.last?.id)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .coordinateSpace(.named("thread"))
            // The empty part under a short answer moves the window too.
            .frame(minHeight: place.value.page, alignment: .top)
            .background(WindowDragArea())
        }
        .scrollIndicators(.never)
        .scrollPosition($position.value)
        .onScrollGeometryChange(for: Place.self) { Place(offset: $0.contentOffset.y, page: $0.containerSize.height, height: $0.contentSize.height) } action: { _, new in
            let grew = new.height != place.value.height || new.page != place.value.page
            place.value = new
            if grew { follow() }
        }
        .onScrollPhaseChange { _, phase in if phase == .interacting || phase == .tracking { following.value = false } }
        // It fades out only at an edge with more past it, so the first and last lines are never dimmed.
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(place.value.above ? 0.08 : 1), .black], startPoint: .top, endPoint: .bottom).frame(height: 20)
                Color.black
                LinearGradient(colors: [.black, .black.opacity(place.value.below ? 0.08 : 1)], startPoint: .top, endPoint: .bottom).frame(height: 26)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onReceive(reader.pages) { pages in
            following.value = false
            let here = place.value
            let y = min(max(here.offset + here.page * 0.85 * pages, 0), max(here.height - here.page, 0))
            withAnimation(.easeOut(duration: 0.18)) { position.value.scrollTo(y: y) }
        }
        .onChange(of: model.turns.last?.id) {
            following.value = model.turns.count > 1
            if following.value { follow() } else { position.value.scrollTo(edge: .top) }
        }
    }

    @ViewBuilder private func row(_ turn: AnswerModel.Turn, last: Bool) -> some View {
        if let question = turn.question {
            Text(question).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white)
                .padding(.horizontal, 13).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Color.accentColor))
                .frame(maxWidth: 380, alignment: .trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("thread")).minY } action: { if last { questionTop.value = $0 } }
        }
        if last, model.working {
            if model.writing { LiveAnswer(live: model.live) } else { AIWaiting() }
        } else if last, let failure = model.failure {
            failed(failure)
        } else {
            if turn.isAside {
                // Quieter than the text itself, which is what Paste and Copy take.
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    AISymbol(size: 11)
                    Text(turn.answer).font(.system(size: 13)).lineSpacing(3).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.primary.opacity(0.05)))
            } else {
                AnswerWords(text: turn.answer)
            }
            if let notice = turn.notice { Text(notice).font(.system(size: 11.5)).foregroundStyle(.secondary) }
        }
    }

    /// Scrolls along with a later answer, but never past its question, so it's read from its start.
    /// The first one stays at its beginning.
    private func follow() {
        guard following.value else { return }
        DispatchQueue.main.async {
            let y = max(min(place.value.height - place.value.page, questionTop.value - 6), 0)
            if following.value, abs(y - place.value.offset) > 0.5 { position.value.scrollTo(y: y) }
        }
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(message, systemImage: "exclamationmark.circle").font(.system(size: 13)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button("Try Again") { model.retry() }
                if let service = model.offersKey { Button("Use \(service.title)") { model.retry(withKey: true) } }
            }
            .buttonStyle(SettingsButtonStyle())
        }
        .padding(.vertical, 4)
    }
}

private struct AnswerWords: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 14)).lineSpacing(4.5).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct LiveAnswer: View {
    @ObservedObject var live: AnswerText

    var body: some View { AnswerWords(text: live.text) }
}
