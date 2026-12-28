import AppKit
import Combine
import PasteClipCore
import PasteClipSystem
import SwiftUI

/// A floating panel that can take typing without PasteClip coming to the front.
final class PreviewPanel: NSPanel {
    init() {
        super.init(contentRect: .zero,
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
    }

    /// Off for a line of news with a button, which leaves the keys to the app in front.
    var takesKeys = true
    override var canBecomeKey: Bool { takesKeys }
}

/// Shows the panel for text selected in another app, beside it. It takes the keys while it's up. Clips have the shelf's own frame.
final class CardPanelController {
    let panel = PreviewPanel()
    let model: CardPanelModel
    private let settings: AppSettings
    private let tone = GlowTone()
    private lazy var halo = GlowHalo(around: panel, kind: .panel, cornerRadius: CardPanelView.cornerRadius, tone: tone)
    private var keyMonitor: Any?
    private var clickMonitors: [Any] = []

    init(access: AIAccess) {
        settings = access.settings
        model = CardPanelModel(access: access)
        let hosting = HostingView(rootView: CardPanelView(model: model, settings: settings, tone: tone))
        // The panel's size is set when it opens; what it shows never resizes it.
        hosting.sizingOptions = []
        panel.contentView = hosting
        model.actions.close = { [weak self] in self?.hide() }
        // The two sides differ in height: the panel is as tall as what it shows, and its top stays where it is.
        model.$screen.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.fit() }.store(in: &subscriptions)
        settings.$aiPrompts.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.fit() }.store(in: &subscriptions)
        // Who answers decides what can be asked.
        access.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.fit() }.store(in: &subscriptions)
    }

    private var subscriptions = Set<AnyCancellable>()

    private func fit() {
        guard panel.isVisible else { return }
        let height = CardPanelView.size(for: model).height, old = panel.frame
        guard height != old.height else { return }
        let moved = wasMoved
        panel.setFrame(NSRect(x: old.minX, y: old.maxY - height, width: old.width, height: height), display: true)
        if !moved { placed = NSPoint(x: panel.frame.minX, y: panel.frame.maxY) }
    }

    /// Its top left corner as it was opened, to tell whether the user has dragged it somewhere else.
    private var placed = NSPoint.zero
    var wasMoved: Bool { abs(panel.frame.minX - placed.x) + abs(panel.frame.maxY - placed.y) > 2 }

    /// Where it is, for what goes on in its place.
    var frame: NSRect { panel.frame }

    var isVisible: Bool { panel.isVisible }

    /// For text selected in the app in front.
    func show(text: String, editing: Bool = false, canReplace: Bool? = nil, beside selection: CGRect? = nil) {
        hide()
        model.open(text: text, editing: editing, canReplace: canReplace)
        let mouse = NSEvent.mouseLocation
        let screen = selection.flatMap { place in NSScreen.screens.first { $0.frame.intersects(place) } } ?? NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        // Placed with room for the taller of its sides, so that it never moves.
        let size = CardPanelView.size(for: model), tallest = CardPanelView.tallest(for: model)
        var origin = Self.origin(at: NSPoint(x: mouse.x, y: mouse.y - 12), size: NSSize(width: size.width, height: tallest), in: screen)
        origin.y = max(origin.y, (screen?.frame.minY ?? 0) + 8) + tallest - size.height
        // Beside the text when the app tells where it is, else by the pointer, which is mostly at its end.
        if let selection, let beside = Self.origin(beside: selection, size: size, tallest: tallest) { origin = beside }
        opened = Date()
        present(NSRect(origin: origin, size: size), on: screen)
    }

    private static func origin(beside text: CGRect, size: NSSize, tallest: CGFloat) -> NSPoint? {
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(text) }),
              let at = PanelPlace.beside(text, size: NSSize(width: size.width, height: tallest), in: screen.visibleFrame.insetBy(dx: 8, dy: 8)) else { return nil }
        return NSPoint(x: at.x, y: at.y + tallest - size.height)
    }

    private var opened = Date.distantPast

    /// The app told where the text is just after the panel opened: it goes there while it's still fading in, never later.
    func place(beside text: CGRect) {
        guard isVisible, model.selectedText != nil, !wasMoved, Date().timeIntervalSince(opened) < 0.3,
              let origin = Self.origin(beside: text, size: panel.frame.size, tallest: CardPanelView.tallest(for: model)) else { return }
        panel.setFrameOrigin(origin)
        placed = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
    }

    /// Down and to the right of the pointer, as a menu; up or left where there's no room, so it
    /// never lands under the pointer.
    private static func origin(at point: NSPoint, size: NSSize, in screen: NSScreen?) -> NSPoint {
        let frame = screen?.frame ?? .zero
        return NSPoint(x: point.x + 2 + size.width <= frame.maxX - 8 ? point.x + 2 : point.x - 2 - size.width,
                       y: point.y - 2 - size.height >= frame.minY + 8 ? point.y - 2 - size.height : point.y + 2)
    }

    private func present(_ frame: NSRect, on screen: NSScreen?) {
        let room = screen.map { NSRect(x: $0.frame.minX, y: $0.frame.minY, width: $0.frame.width,
                                       height: $0.visibleFrame.maxY - $0.frame.minY).insetBy(dx: 8, dy: 8) } ?? frame
        var frame = frame
        frame.origin.x = min(max(frame.minX, room.minX), room.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, room.minY), room.maxY - frame.height)
        panel.setFrame(frame, display: true)
        placed = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        panel.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        halo.syncVisibility()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
        installMonitors()
    }

    func hide() {
        guard panel.isVisible else { return }
        removeMonitors()
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        halo.syncVisibility()
    }

    // MARK: - Keys and clicks

    private func installMonitors() {
        removeMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.panel.isKeyWindow else { return event }
            if event.type == .flagsChanged {
                self.model.focus.showsKeys = event.modifierFlags.contains(.command)
                return event
            }
            return self.handle(event) ? nil : event
        }
        // A click anywhere else closes it. One on the shelf goes on to what it was meant for.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in self?.hide() }) {
            clickMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            // A menu of the panel's own has no window here.
            if let self, let window = event.window, window !== self.panel { self.hide() }
            return event
        }) { clickMonitors.append(local) }
    }

    private func removeMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors = []
    }

    /// Returns true when the key was handled and shouldn't go on to the focused field.
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let editor = panel.firstResponder as? NSTextView
        // A held Return would go on to press what the first one brought up: Send, or Paste.
        if event.isARepeat, [36, 76, 53].contains(event.keyCode) { return true }
        if let editor, editor.isEditable {
            // Letters being put together (Vietnamese, Japanese…) keep every key.
            if editor.hasMarkedText() { return false }
            // Nothing typed yet: a number is one of the buttons, a letter starts a question.
            if model.field.isEmpty, flags.isEmpty, !event.isARepeat, let button = model.numbered(chars) {
                button.perform()
                return true
            }
            switch event.keyCode {
            case 53:
                // Out of the field first when there's something in it, so a slip loses nothing.
                if model.field.isEmpty || [.newPrompt, .style].contains(model.screen) { if !model.back() { hide() } } else { model.leaveField() }
                return true
            case 36, 76:
                model.submit()
                return true
            case 48 where model.showsSides:
                model.switchSide()
                return true
            case 125 where [.more, .edit].contains(model.screen):
                model.leaveField()
                model.focus.highlighted = nil
                model.moveHighlight(x: 0, y: 1)
                return true
            default: break
            }
            return flags.contains(.command) && EditCommands.perform(event)
        }

        switch event.keyCode {
        case 53: if !model.back() { hide() }; return true
        case 123: model.moveHighlight(x: -1, y: 0); return true
        case 124: model.moveHighlight(x: 1, y: 0); return true
        case 125: model.moveHighlight(x: 0, y: 1); return true
        case 126: model.moveHighlight(x: 0, y: -1); return true
        case 48 where model.showsSides: model.switchSide(); return true
        case 48: model.moveHighlight(x: flags.contains(.shift) ? -1 : 1, y: 0); return true
        case 36, 76:
            if model.pressHighlighted() { return true }
            if model.screen == .edit || model.screen == .more { model.submit() }
            return true
        default: break
        }

        if flags.isEmpty, [.more, .edit].contains(model.screen), model.showsAI, model.canAsk {
            if chars == "a" { model.focusField(); return true }
            if !event.isARepeat, let button = model.numbered(chars) { button.perform() }
        }
        // Nothing else is let through: it would beep, or reach the shelf behind.
        return !flags.contains(.command)
    }

}

extension KeyCombo {
    func matches(_ flags: NSEvent.ModifierFlags) -> Bool {
        var held = 0
        if flags.contains(.command) { held |= KeyCombo.command }
        if flags.contains(.shift) { held |= KeyCombo.shift }
        if flags.contains(.option) { held |= KeyCombo.option }
        if flags.contains(.control) { held |= KeyCombo.control }
        return held == modifiers
    }
}

// MARK: - View

struct CardPanelView: View {
    @ObservedObject var model: CardPanelModel
    @ObservedObject var settings: AppSettings
    let tone: GlowTone
    @FocusState private var focus: Field?

    private enum Field { case first, second }
    /// Its buttons' corners (14) and the room around them (10), so the two run side by side.
    static let cornerRadius: CGFloat = 24
    static let width: CGFloat = 400

    static func size(for model: CardPanelModel) -> NSSize { NSSize(width: width, height: height(of: model.screen, for: model)) }

    // Everything to press or type in is one of three heights: 34 for rows and fields, 28 for what stands in a line,
    // 24 for a round button at the end of one. Words are 13, 12 or 11 points.
    static let rowHeight: CGFloat = 34, pillHeight: CGFloat = 28
    private static let headerHeight: CGFloat = 28
    /// A header and the field under it, with the panel's own edges.
    private static let topHeight: CGFloat = 20 + headerHeight + 8 + rowHeight + 8

    /// As tall as what is on it, added up from the pieces below.
    private static func height(of screen: CardPanelModel.Screen, for model: CardPanelModel) -> CGFloat {
        guard model.canAsk else { return 132 }
        switch screen {
        case .style: return 20 + headerHeight + 8 + 92 + 8 + pillHeight + 8 + rowHeight + footHeight
        case .newPrompt: return 260
        default: return topHeight + sheetHeight(for: model) + pillsHeight + footHeight
        }
    }

    /// Both sides are as tall as the taller, so that changing between them moves nothing.
    private static func sheetHeight(for model: CardPanelModel) -> CGFloat {
        let rows = CardPanelModel.inThrees(model.sheetAsks).count
        return ActionSheet.height(rows: max(rows, model.hasSides ? CardPanelModel.inThrees(model.edits).count : 0)) + 8
    }

    static func tallest(for model: CardPanelModel) -> CGFloat { height(of: .more, for: model) }

    /// A row of pills under its name.
    private static let pillsHeight: CGFloat = 58
    private static let footHeight: CGFloat = 30

    var body: some View {
        Group {
            switch model.screen {
            // One view for both, so that the field and the cursor in it stay.
            case .more, .edit: sides
            case .style: style
            case .newPrompt: newPrompt
            }
        }
        .transition(.opacity)
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Moved by whatever isn't a button or a field.
        .background(WindowDragArea())
        // Read over whatever is behind it, cards most of the time: less see-through than the shelf.
        .background(PanelBacking())
        .lightRim(cornerRadius: Self.cornerRadius, tone: tone)
        .background(GlassBackground(cornerRadius: Self.cornerRadius))
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .glassEdge(cornerRadius: Self.cornerRadius)
        .animation(.easeOut(duration: 0.14), value: isForm)
        // Asked for before the field is there when the panel opens: also once it appears.
        .onChange(of: model.focusRequest) { if model.takeFocus() { DispatchQueue.main.async { focus = .first } } }
        .onChange(of: model.blurRequest) { focus = nil }
    }

    private var isForm: Bool { [.style, .newPrompt].contains(model.screen) }

    // MARK: Screens

    private var setup: some View {
        HStack(spacing: 8) {
            AISymbol(size: 15)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.setup == .downloading ? "AI isn't ready yet" : "Set up AI").font(.system(size: 13, weight: .semibold))
                Text(setupDetail).font(.system(size: 11)).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            ForEach(model.setupButtons) { PanelPill(button: $0, focus: model.focus) }
        }
    }

    private var setupDetail: String {
        switch model.setup {
        case .turnedOff: return "Free with Apple Intelligence"
        case .downloading: return "macOS hasn't got Apple's model yet"
        default: return "With your key from Gemini, OpenAI and others"
        }
    }

    /// Asking about the text and changing it. Only what is under the field changes with the side, fading where it is.
    private var sides: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("Ask AI", detail: "", back: false).padding(.bottom, 8)
            if model.canAsk {
                let edits = model.screen == .edit
                askField(edits ? "Or say what to change…" : model.hasSides ? "Ask about this text…" : "Ask AI about \(model.noun)…").padding(.bottom, 8)
                ZStack(alignment: .top) {
                    side(asking, on: !edits)
                    if model.hasSides { side(editing, on: edits) }
                }
                .animation(.easeOut(duration: 0.14), value: edits)
            } else {
                setup.padding(.horizontal, 6).frame(maxHeight: .infinity)
            }
        }
    }

    private func side(_ content: some View, on: Bool) -> some View { content.opacity(on ? 1 : 0).allowsHitTesting(on).accessibilityHidden(!on) }

    private var asking: some View {
        VStack(alignment: .leading, spacing: 0) {
            sheet(model.sheetAsks)
            row(model.extraAsk == nil ? "My prompts" : "Suggested, and my prompts", add: model.prompts.isEmpty ? nil : model.newPrompt) { PillRow(buttons: [model.extraAsk].compactMap { $0 } + model.promptPills, focus: model.focus, typing: typing) }
            foot(model.likelyReason ?? "The answer opens in a window")
        }
    }

    /// The side that changes the selected text where it is.
    private var editing: some View {
        VStack(alignment: .leading, spacing: 0) {
            sheet(model.edits)
            Group {
                if !model.editLanguages.isEmpty {
                    row("Translate") {
                        // As wide as the panel when they fit.
                        ViewThatFits(in: .horizontal) {
                            SnugRow(spacing: 6) { ForEach(model.editLanguages) { PanelPill(button: $0, focus: model.focus, typing: typing, fills: true) } }.frame(height: Self.pillHeight + 4)
                            PillRow(buttons: model.editLanguages, focus: model.focus, typing: typing)
                        }
                    }
                } else { Color.clear }
            }
            .frame(height: Self.pillsHeight)
            foot(model.canReplace == true ? "Replaces the selected text" : model.canReplace == false ? "Can’t be replaced here, so it’s shown" : "Replaces the text, or shows the result first")
        }
    }

    private func sheet(_ buttons: [PanelButton]) -> some View {
        ActionSheet(rows: CardPanelModel.inThrees(buttons), focus: model.focus, typing: typing, width: Self.width - 28)
            .padding(4).background(RaisedFill(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)))
            .frame(height: Self.sheetHeight(for: model), alignment: .top)
    }

    /// Asked once, the first time My style is picked.
    private var style: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("How do you write?", detail: "").padding(.bottom, 8)
            TextField("", text: $model.field, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...4).focused($focus, equals: .first)
                .prompt("Paste two or three messages you wrote, or describe it: “Short sentences. No emoji.”", showing: model.field.isEmpty, alignment: .topLeading)
                .font(.system(size: 13))
                .onAppear { DispatchQueue.main.async { focus = .first } }
                .padding(12).frame(maxWidth: .infinity).frame(height: 92, alignment: .topLeading)
                .background(FieldFill(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)))
                .contentShape(Rectangle()).onTapGesture { focus = .first }
            HStack(spacing: 6) {
                ForEach(WritingStyle.examples, id: \.self) { words in
                    PanelPill(button: PanelButton(id: "style-" + words, title: words) { model.field = WritingStyle.adding(words, to: model.field) }, focus: model.focus)
                }
            }
            .frame(height: Self.pillHeight).padding(.vertical, 8)
            finish("Save and Use", ready: !isBlank(model.field))
            Text("Also used when AI writes a reply. Change it in Settings → AI.").font(.system(size: 11)).foregroundStyle(.quiet)
                .padding(.leading, 6).frame(height: Self.footHeight, alignment: .bottom)
        }
    }

    private var newPrompt: some View {
        VStack(spacing: 8) {
            header("New prompt", detail: "")
            plainField("Name, such as “Reply to customer”", text: $model.field, field: .first)
            TextField("", text: $model.secondField, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(5...8).focused($focus, equals: .second)
                .prompt("What to ask, such as “Write a friendly reply in Japanese, under 5 sentences.”", showing: model.secondField.isEmpty, alignment: .topLeading)
                .font(.system(size: 13))
                .onSubmit { model.submit() }
                .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(FieldFill(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)))
            finish("Save Prompt", ready: !isBlank(model.field) && !isBlank(model.secondField))
        }
    }

    // MARK: Parts

    /// Ends a small form. Dimmed until it's filled in; pressing it before then does nothing.
    private func finish(_ title: String, ready: Bool) -> some View {
        PanelEnding(button: PanelButton(id: "finish", title: title) { model.submit() }, prominent: ready, waiting: !ready, focus: model.focus)
    }

    private func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func header(_ title: String, detail: String, back: Bool = true) -> some View {
        let sides = model.showsSides
        return HStack(spacing: 8) {
            if back {
                Button { model.back() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold))
                        .frame(width: Self.headerHeight, height: Self.headerHeight).background(RaisedFill(shape: Circle())).contentShape(Circle())
                }
                .buttonStyle(.plain).focusable(false).help("Back (Esc)").accessibilityLabel("Back")
            } else if !sides {
                AISymbol(size: 13).frame(width: Self.headerHeight, height: Self.headerHeight)
            }
            if sides { PanelSides(edits: model.screen == .edit) { model.switchSide() }; KeyHint(keys: "Tab", color: .faint) } else { Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1) }
            Spacer(minLength: 8)
            if !back, model.canAsk {
                QuietButton(symbol: "bubble.left.and.bubble.right", help: "AI chats") { model.actions.openChats() }
            }
            if !detail.isEmpty { Text(detail).font(.system(size: 11)).foregroundStyle(.quiet).lineLimit(1) }
        }
        .frame(height: Self.headerHeight)
    }

    /// A number is then a letter like any other, and Return sends what is typed.
    private var typing: Bool { !isBlank(model.field) }

    /// A row of pills under its name, and what adds one at its end.
    private func row<Pills: View>(_ title: String, add: PanelButton? = nil, @ViewBuilder pills: () -> Pills) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.quiet).padding(.leading, 6)
                Spacer(minLength: 0)
                if let add {
                    PanelButtonBody(button: add, focus: model.focus, shape: Circle(), fill: .clear, hoverFill: .primary.opacity(0.08)) { _ in
                        Image(systemName: "plus").font(.system(size: 11, weight: .medium)).foregroundStyle(.quiet).frame(width: 24, height: 24)
                    }
                }
            }
            .frame(height: 18)
            // In line with the buttons above: a row that scrolls keeps 2 pt for its shadows.
            pills().padding(.horizontal, title == "Translate" ? 0 : -2)
        }
        .padding(.top, 6).frame(height: Self.pillsHeight, alignment: .top)
    }

    /// What becomes of the answer, and who gives it, as in the shelf's list.
    private func foot(_ words: String) -> some View {
        HStack(spacing: 8) {
            // What was typed isn't lost by picking a button: nobody would guess that.
            Text(typing ? "Return sends it, a button takes it along" : words).lineLimit(1)
            Spacer(minLength: 0)
            AIChooser(access: model.access, settings: settings, title: model.access.provider, quiet: true, openSettings: model.actions.openSettings)
        }
        .font(.system(size: 11)).foregroundStyle(.quiet)
        .padding(.leading, 6).frame(height: Self.footHeight, alignment: .bottom)
    }

    private func askField(_ prompt: String) -> some View {
        HStack(spacing: 8) {
            AISymbol()
            TextField("", text: $model.field).textFieldStyle(.plain).tint(.brand)
                .focused($focus, equals: .first)
                .prompt(prompt, showing: model.field.isEmpty)
                .font(.system(size: 13))
                .onAppear { if model.takeFocus() { DispatchQueue.main.async { focus = .first } } }
            if isBlank(model.field) {
                KeyHint(keys: "A", color: .faint).frame(width: 24).opacity(focus == .first ? 0 : 1)
            } else {
                Button { model.submit() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24).background(Circle().fill(Color.brandFill))
                }
                .buttonStyle(.plain).focusable(false).accessibilityLabel("Ask")
            }
        }
        .padding(.leading, 11).padding(.trailing, 5)
        .frame(height: Self.rowHeight)
        .background(FieldFill(shape: Capsule()))
        .aiRim(Capsule(), glow: focus == .first ? 0.38 : 0)
        .contentShape(Capsule())
        .onTapGesture { focus = .first }
    }

    private func plainField(_ prompt: String, text: Binding<String>, field: Field) -> some View {
        TextField("", text: text).textFieldStyle(.plain).focused($focus, equals: field)
            .prompt(prompt, showing: text.wrappedValue.isEmpty)
            .font(.system(size: 13))
            .padding(.horizontal, 12).frame(height: Self.rowHeight)
            .background(FieldFill(shape: Capsule()))
            .overlay(Capsule().strokeBorder(Color.accentColor.opacity(focus == field ? 0.7 : 0), lineWidth: 1.05))
            .onAppear {
                DispatchQueue.main.async {
                    focus = field
                    // After what was typed before, not with all of it selected: one key would take it away.
                    DispatchQueue.main.async { (NSApp.keyWindow?.firstResponder as? NSTextView).map { $0.setSelectedRange(NSRange(location: ($0.string as NSString).length, length: 0)) } }
                }
            }
    }

}

/// Inside a field to type in: a hairline keeps it from melting into a light panel.
private struct FieldFill<S: InsettableShape>: View {
    let shape: S

    var body: some View {
        shape.fill(Color.field).overlay { shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5) }
    }
}

/// Pills in a row that scrolls when there are more than fit, so the panel never grows.
struct PillRow: View {
    let buttons: [PanelButton]
    let focus: PanelFocus
    var typing = false
    /// Whether there's more before the first and after the last pill shown.
    @StateObject private var fades = ViewState([false, false])

    var body: some View {
        // What the arrow keys are on comes into sight.
        ScrollViewReader { row in
            pills.onReceive(focus.$highlighted) { id in
                if let id, buttons.contains(where: { $0.id == id }) { withAnimation(.easeOut(duration: 0.15)) { row.scrollTo(id) } }
            }
        }
    }

    private var pills: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) { ForEach(buttons) { PanelPill(button: $0, focus: focus, typing: typing) } }.padding(2)
        }
        .scrollIndicators(.never)
        .scrollClipDisabled()
        .frame(height: CardPanelView.pillHeight + 4)
        // More to scroll to fades out at the edge rather than being cut through a word.
        .onScrollGeometryChange(for: [Bool].self) { [$0.contentOffset.x > 1, $0.contentSize.width - $0.contentOffset.x - $0.containerSize.width > 1] } action: { _, new in
            fades.value = new
        }
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(fades.value[0] ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing).frame(width: 18)
                Color.black
                LinearGradient(colors: [.black, .black.opacity(fades.value[1] ? 0 : 1)], startPoint: .leading, endPoint: .trailing).frame(width: 24)
            }
            // The row cuts nothing off by itself: the pills' shadows reach a little past it.
            .padding(.vertical, -4).padding(.leading, -3)
        }
    }
}

/// What every button of the panel has: its hover, the ring of the arrow keys, and its key while ⌘ is held.
struct PanelButtonBody<Label: View, S: InsettableShape>: View {
    let button: PanelButton
    @ObservedObject var focus: PanelFocus
    let shape: S
    /// Nil for the plain look of a button here (`RaisedFill`).
    var fill: Color?
    var hoverFill = Color.primary.opacity(0.13)
    /// Filled with this: the one that stands out, or is on.
    var lit: Color?
    @ViewBuilder let label: (Bool) -> Label
    @StateObject private var hovering = ViewState(false)

    var body: some View {
        Button(action: button.perform) {
            label(hovering.value)
                .background {
                    if let lit { FlatFill(shape: shape, tint: lit, hovering: hovering.value) } else if let fill { shape.fill(hovering.value ? hoverFill : fill) } else { RaisedFill(shape: shape, hovering: hovering.value) }
                }
                .overlay(shape.strokeBorder(Color.accentColor, lineWidth: focus.highlighted == button.id ? 2 : 0))
                .contentShape(shape)
        }
        .buttonStyle(PressedStyle())
        .focusable(false)
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering.value = inside } }
        .help([button.explained ?? button.title, button.key.map { "(\($0))" }].compactMap { $0 }.joined(separator: " "))
        .accessibilityLabel(button.title.isEmpty ? "New pinboard" : button.title)
        .accessibilityAddTraits(button.on ? .isSelected : [])
    }
}

/// One row in which each piece is as wide as its words, with the room left shared evenly: in equal columns
/// a longer name was cut short beside short ones with room to spare. Too much for the row: the widest give way.
struct SnugRow: Layout {
    let spacing: CGFloat

    private func widths(_ subviews: Subviews, in total: CGFloat) -> [CGFloat] {
        var widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        guard !widths.isEmpty else { return [] }
        let room = total - spacing * CGFloat(widths.count - 1)
        let left = room - widths.reduce(0, +)
        if left >= 0 { return widths.map { $0 + left / CGFloat(widths.count) } }
        // The width at which cutting only the longer ones makes them fit.
        var rest = room, count = widths.count
        for width in widths.sorted() {
            guard width * CGFloat(count) <= rest else { break }
            rest -= width
            count -= 1
        }
        let limit = max(0, rest / CGFloat(max(1, count)))
        widths = widths.map { min($0, limit) }
        return widths
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let natural = sizes.map(\.width).reduce(0, +) + spacing * CGFloat(max(0, sizes.count - 1))
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? natural
        return CGSize(width: width, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, width) in zip(subviews, widths(subviews, in: bounds.width)) {
            view.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}

/// The number key of a button, small and light beside its name, with a ↩ on the one Return stands for. Not there
/// while something is typed, when they do something else; its room stays.
private struct PanelKeys: View {
    let button: PanelButton
    let typing: Bool

    var body: some View {
        if button.showsKey, button.key != nil || button.takesReturn {
            HStack(spacing: 4) {
                if button.takesReturn { Image(systemName: "return").font(.system(size: 9, weight: .medium)) }
                if let key = button.key { NumberKey(key: key) }
            }
            .foregroundStyle(.faint).fixedSize()
            .opacity(typing ? 0 : 1).animation(.easeOut(duration: 0.12), value: typing)
        }
    }
}

struct PanelPill: View {
    let button: PanelButton
    let focus: PanelFocus
    var typing = false
    /// As wide as its share of the row.
    var fills = false

    var body: some View {
        PanelButtonBody(button: button, focus: focus, shape: Capsule(), lit: button.on ? button.color ?? .ink : nil) { _ in
            HStack(spacing: 5) {
                if let symbol = button.symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                if let color = button.color {
                    Circle().fill(button.on ? Color.white : color).frame(width: 8, height: 8)
                        .overlay(Circle().strokeBorder(Color.black.opacity(button.on ? 0 : 0.14), lineWidth: 0.5))
                }
                if !button.title.isEmpty { Text(button.title).lineLimit(1).fixedSize() }
                PanelKeys(button: button, typing: typing)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(button.on ? button.color == nil ? Color.onInk : .white : .primary)
            .padding(.leading, button.title.isEmpty ? 0 : 11).padding(.trailing, button.title.isEmpty ? 0 : button.showsKey && button.key != nil ? 7 : 11).frame(minWidth: CardPanelView.pillHeight, maxWidth: fills ? .infinity : nil)
            .frame(height: CardPanelView.pillHeight)
            .overlay(Capsule().strokeBorder(Color.brand.opacity(0.7), lineWidth: button.takesReturn && button.key == nil && !typing ? 1.2 : 0))
        }
    }
}

/// All there is to ask or to change, on one sheet in three columns. Faint lines part them, and each number sits on a small key:
/// without, a number and the symbol of the next one ran into each other.
struct ActionSheet: View {
    let rows: [[PanelButton]]
    let focus: PanelFocus
    var typing = false
    /// Without its edges.
    let width: CGFloat
    static let rowHeight: CGFloat = 32
    static func height(rows: Int) -> CGFloat { CGFloat(rows) * (rowHeight + 1) - 1 }

    var body: some View {
        let one = (width - 2) / 3, isWide = CardPanelModel.isLeadWide(rows.flatMap { $0 })
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { y, row in
                if y > 0 { line.frame(width: width - 12, height: 1).padding(.leading, 6) }
                HStack(spacing: 0) {
                    ForEach(Array(row.enumerated()), id: \.element.id) { x, button in
                        if x > 0 { line.frame(width: 1, height: Self.rowHeight - 12) }
                        SheetCell(button: button, focus: focus, typing: typing, isWide: isWide && x == 0 && y == 0).frame(width: isWide && x == 0 && y == 0 ? one * 2 + 1 : one)
                    }
                }
                .frame(height: Self.rowHeight)
            }
        }
        .frame(width: width, alignment: .leading)
    }

    private var line: some View { Rectangle().fill(Color.primary.opacity(0.09)) }
}

private struct SheetCell: View {
    let button: PanelButton
    @ObservedObject var focus: PanelFocus
    let typing: Bool
    let isWide: Bool
    @StateObject private var hovering = ViewState(false)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous), isPicked = focus.highlighted == button.id
        Button(action: button.perform) {
            HStack(spacing: 0) {
                // “Translate” is drawn half as wide again as the others and touched its name.
                Image(systemName: button.symbol ?? "").font(.system(size: button.symbol == "translate" ? 10.5 : 12, weight: .medium)).foregroundStyle(.quiet).frame(width: 17).padding(.trailing, 5)
                Text(button.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1).fixedSize()
                if isWide, let detail = button.detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(.quiet).lineLimit(1).padding(.leading, 6) }
                Spacer(minLength: 2).layoutPriority(-1)
                if let key = button.key { NumberKey(key: key).opacity(typing ? 0 : 1).animation(.easeOut(duration: 0.12), value: typing) }
            }
            .padding(.leading, 5).padding(.trailing, 6).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(Color.primary.opacity(hovering.value ? 0.06 : 0)).padding(1))
            // What Return does with nothing typed is ringed where it is.
            .overlay(shape.inset(by: 1).strokeBorder(isPicked ? Color.accentColor : .brand.opacity(0.7), lineWidth: isPicked ? 1.8 : button.takesReturn && !typing ? 1.2 : 0))
            .contentShape(shape)
        }
        .buttonStyle(PressedStyle()).focusable(false)
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering.value = inside } }
        .help([button.explained ?? button.title, button.key.map { "(\($0))" }].compactMap { $0 }.joined(separator: " "))
    }
}

/// The number that picks something, on a small key.
struct NumberKey: View {
    let key: String

    var body: some View {
        Text(key).font(.system(size: 10, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(.quiet)
            .frame(width: 16, height: 16).background(RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(Color.primary.opacity(0.07)))
    }
}

/// The two sides of the panel for selected text.
private struct PanelSides: View {
    let edits: Bool
    let change: () -> Void

    private static let width: CGFloat = 64

    var body: some View {
        HStack(spacing: 0) {
            side("Ask", on: !edits) { AISymbol(size: 11) }
            side("Edit", on: edits) { Image(systemName: "pencil").font(.system(size: 11, weight: .semibold)) }
        }
        .background(alignment: .leading) {
            RaisedFill(shape: Capsule(), dark: 0.16).frame(width: Self.width).offset(x: edits ? Self.width : 0).animation(.easeOut(duration: 0.16), value: edits)
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
        .frame(height: 28)
    }

    private func side<Symbol: View>(_ title: String, on: Bool, @ViewBuilder symbol: () -> Symbol) -> some View {
        Button { if !on { change() } } label: {
            HStack(spacing: 5) {
                symbol()
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(on ? Color.primary : .quiet)
            .frame(width: Self.width, height: 24)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).focusable(false)
        .help(title == "Ask" ? "Ask about the text (Tab)" : "Change the text where it is (Tab)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct PanelEnding: View {
    let button: PanelButton
    let prominent: Bool
    /// Not to be pressed yet.
    var waiting = false
    var height = CardPanelView.rowHeight
    let focus: PanelFocus

    var body: some View {
        PanelButtonBody(button: button, focus: focus, shape: Capsule(), fill: waiting ? .primary.opacity(0.07) : nil, hoverFill: .primary.opacity(0.07), lit: prominent ? .ink : nil) { _ in
            Text(button.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(prominent ? Color.onInk : waiting ? .faint : .primary)
                .padding(.horizontal, 15).frame(maxWidth: .infinity).frame(height: height)
        }
    }
}
