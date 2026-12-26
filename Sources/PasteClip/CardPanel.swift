import AppKit
import Combine
import PasteClipCore
import PasteClipSystem
import SwiftUI

/// Shows the card panel: at the pointer for a right click, over the card for ✦ and the A key, and
/// by the pointer for text selected in another app. It takes the keys while it's up.
final class CardPanelController {
    let panel = PreviewPanel()
    let model: CardPanelModel
    private let settings: AppSettings
    private let tone = GlowTone()
    private lazy var halo = GlowHalo(around: panel, kind: .panel, cornerRadius: CardPanelView.cornerRadius, tone: tone)
    private var keyMonitor: Any?
    private var clickMonitors: [Any] = []
    /// Called when it closes, to give the keys back to the window it opened from.
    private var onClose: () -> Void = {}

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
        guard panel.isVisible, model.selectedText != nil else { return }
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

    /// Over the shelf, for clips. `card` is the card on screen it opens above (or below, with the
    /// shelf at the top); without one it opens at the pointer.
    func show(_ items: [ClipItem], over card: NSRect?, above: Bool, typing: Bool, in shelf: NSPanel, onClose: @escaping () -> Void) {
        guard !items.isEmpty else { return }
        hide()
        model.open(items, text: nil, typing: typing)
        let size = CardPanelView.size(for: model)
        let origin: NSPoint
        if let card {
            origin = NSPoint(x: card.minX - 3, y: above ? card.maxY + 10 : card.minY - 10 - size.height)
        } else {
            origin = Self.origin(at: NSEvent.mouseLocation, size: size, in: shelf.screen)
        }
        present(NSRect(origin: origin, size: size), on: shelf.screen, parent: shelf, typing: typing, onClose: onClose)
    }

    /// For text selected in the app in front.
    func show(text: String, editing: Bool = false, canReplace: Bool? = nil, beside selection: CGRect? = nil) {
        hide()
        model.open([], text: text, typing: true, editing: editing, canReplace: canReplace)
        let mouse = NSEvent.mouseLocation
        let screen = selection.flatMap { place in NSScreen.screens.first { $0.frame.intersects(place) } } ?? NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        // Placed with room for the taller of its sides, so that it never moves.
        let size = CardPanelView.size(for: model), tallest = CardPanelView.tallest(for: model)
        var origin = Self.origin(at: NSPoint(x: mouse.x, y: mouse.y - 12), size: NSSize(width: size.width, height: tallest), in: screen)
        origin.y = max(origin.y, (screen?.frame.minY ?? 0) + 8) + tallest - size.height
        // Beside the text when the app tells where it is, else by the pointer, which is mostly at its end.
        if let selection, let beside = Self.origin(beside: selection, size: size, tallest: tallest) { origin = beside }
        opened = Date()
        present(NSRect(origin: origin, size: size), on: screen, parent: nil, typing: true, onClose: {})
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

    private func present(_ frame: NSRect, on screen: NSScreen?, parent: NSPanel?, typing: Bool, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let room = screen.map { NSRect(x: $0.frame.minX, y: $0.frame.minY, width: $0.frame.width,
                                       height: $0.visibleFrame.maxY - $0.frame.minY).insetBy(dx: 8, dy: 8) } ?? frame
        var frame = frame
        frame.origin.x = min(max(frame.minX, room.minX), room.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, room.minY), room.maxY - frame.height)
        panel.setFrame(frame, display: true)
        placed = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        panel.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
        panel.alphaValue = 0
        if let parent { parent.addChildWindow(panel, ordered: .above) }
        panel.makeKeyAndOrderFront(nil)
        // A window coming to the front gives its first field the cursor, and the letters would be
        // typed there instead of starting what they stand for.
        if !typing {
            panel.makeFirstResponder(nil)
            DispatchQueue.main.async { [panel] in panel.makeFirstResponder(nil) }
        }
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
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        halo.syncVisibility()
        let onClose = onClose
        self.onClose = {}
        onClose()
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
        if event.isARepeat, event.keyCode == 36 || event.keyCode == 76 { return true }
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
                if model.field.isEmpty || [.newPrompt, .newBoard, .style].contains(model.screen) { if !model.back() { hide() } } else { model.leaveField() }
                return true
            case 36, 76:
                model.submit()
                return true
            case 48 where model.showsSides:
                model.switchSide()
                return true
            case 125 where [.home, .more, .edit].contains(model.screen):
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
            if model.screen == .edit { model.submit() }
            if model.screen == .home { press(isHeld(settings.plainTextModifier, flags) ? "plain" : "paste", in: model.tiles) }
            return true
        default: break
        }

        if model.screen == .home {
            if event.keyCode == 49 { return press("preview", in: model.tiles) }
            if flags == .command {
                switch chars {
                case "c": return press("copy", in: model.tiles)
                case "e": return press("edit", in: model.tools)
                case "r": return press("rename", in: model.tools)
                default: if event.keyCode == 51, !event.isARepeat { return press("delete", in: model.tools) }
                }
            }
            if let combo = settings.activeFloatKey, Int(event.keyCode) == combo.keyCode, combo.matches(flags) { return press("float", in: model.tools) }
        }
        if flags.isEmpty, [.home, .more, .edit].contains(model.screen), model.showsAI, model.canAsk {
            if chars == "a" { model.focusField(); return true }
            if !event.isARepeat, let button = model.numbered(chars) { button.perform() }
        }
        // Nothing else is let through: it would beep, or reach the shelf behind.
        return !flags.contains(.command)
    }

    @discardableResult
    private func press(_ id: String, in buttons: [PanelButton]) -> Bool {
        buttons.first { $0.id == id }?.perform()
        return true
    }

    private func isHeld(_ key: ModifierKey, _ flags: NSEvent.ModifierFlags) -> Bool {
        switch key {
        case .command: return flags.contains(.command)
        case .option: return flags.contains(.option)
        case .control: return flags.contains(.control)
        case .shift: return flags.contains(.shift)
        }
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
    @Environment(\.colorScheme) private var colorScheme

    private enum Field { case first, second }
    static let cornerRadius: CGFloat = 22
    static let width: CGFloat = 364

    /// As tall as what the clip has to offer, and the same from then on: nothing moves when the
    /// answer takes the place of the buttons.
    static func size(for model: CardPanelModel) -> NSSize {
        guard model.selectedText == nil else { return NSSize(width: width, height: height(of: model.screen, for: model)) }
        var height: CGFloat = 20 + 58 + 38 + 58
        if model.showsAI { height += 92 }
        if !model.languages.isEmpty { height += 36 }
        // An answer or a translation needs room to be read.
        if model.showsAI { height = max(height, self.height(of: .more, for: model)) }
        return NSSize(width: width, height: model.languages.isEmpty ? height : max(height, 302))
    }

    /// For selected text: as tall as what is on it, added up from the pieces below.
    private static func height(of screen: CardPanelModel.Screen, for model: CardPanelModel) -> CGFloat {
        guard model.canAsk else { return 132 }
        let top: CGFloat = 20 + 26 + 8 + 32 + 8
        func rows(_ buttons: [PanelButton]) -> CGFloat { CGFloat((buttons.count + 1) / 2) * (cellHeight + 6) - 6 }
        switch screen {
        case .edit: return top + rows(model.edits) + (model.editLanguages.isEmpty ? 0 : rowHeight) + footHeight
        case .style: return 20 + 26 + 8 + 92 + 8 + 28 + 10 + 32 + footHeight
        case .newPrompt: return 258
        default:
            return top + rows(model.asks) + rowHeight + (model.hasSides ? footHeight : 0)
        }
    }

    static func tallest(for model: CardPanelModel) -> CGFloat { max(height(of: .more, for: model), model.hasSides ? height(of: .edit, for: model) : 0) }

    static let cellHeight: CGFloat = 36
    /// A row of pills under its name.
    private static let rowHeight: CGFloat = 62
    private static let footHeight: CGFloat = 26

    var body: some View {
        Group {
            switch model.screen {
            case .home: home
            case .more: more
            case .edit: edit
            case .style: style
            case .newPrompt: newPrompt
            case .newBoard: newBoard
            }
        }
        .transition(.opacity)
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Moved by whatever isn't a button or a field. Over the shelf it belongs to its card.
        .background { if model.selectedText != nil { WindowDragArea() } }
        // Read over whatever is behind it, cards most of the time: less see-through than the shelf.
        .background(PanelBacking())
        .lightRim(cornerRadius: Self.cornerRadius, tone: tone)
        .background(GlassBackground(cornerRadius: Self.cornerRadius))
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .glassEdge(cornerRadius: Self.cornerRadius)
        .animation(.easeOut(duration: 0.14), value: model.screen)
        // Asked for before the field is there when the panel opens: also once it appears.
        .onChange(of: model.focusRequest) { if model.takeFocus() { DispatchQueue.main.async { focus = .first } } }
        .onChange(of: model.blurRequest) { focus = nil }
    }

    // MARK: Screens

    private var home: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) { ForEach(model.tiles) { PanelTile(button: $0, prominent: $0.id == "paste", focus: model.focus) } }
            if model.showsAI { aiBox.padding(.top, 8) }
            if !model.languages.isEmpty { line("Translate", model.languages).padding(.top, 5) }
            line("Pin to", model.boards).padding(.top, model.languages.isEmpty ? 6 : 1)
            Spacer(minLength: 0)
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
            HStack(spacing: 0) { ForEach(model.tools) { PanelTool(button: $0, focus: model.focus) } }.padding(.top, 5)
        }
    }

    private var aiBox: some View {
        VStack(spacing: 7) {
            if model.canAsk {
                askField("Ask AI about \(model.noun)…", raised: true)
                HStack(spacing: 4) {
                    SnugRow(spacing: 2) { ForEach(model.chips.dropLast()) { PanelChip(button: $0, focus: model.focus) } }
                    // As a word beside the others it read as one more thing to ask.
                    if let more = model.chips.last { PanelMore(button: more, focus: model.focus) }
                }
                // Under the field's key.
                .padding(.trailing, 4)
            } else {
                setup.frame(height: 67)
            }
        }
        .padding(8)
        .aiRim(RoundedRectangle(cornerRadius: 16, style: .continuous), glow: focus == .first ? 0.38 : 0.16)
        .animation(.easeOut(duration: 0.18), value: focus)
    }

    private var setup: some View {
        HStack(spacing: 8) {
            AISymbol(size: 15)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.setup == .downloading ? "AI isn't ready yet" : "Set up AI").font(.system(size: 12.5, weight: .semibold))
                Text(setupDetail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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

    private var more: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("Ask AI", detail: "", back: model.selectedText == nil, choosing: model.canAsk).padding(.bottom, 8)
            if model.canAsk {
                askField(model.hasSides ? "Ask about this text…" : "Ask AI about \(model.noun)…").padding(.bottom, 8)
                cells(model.asks)
                row("My prompts", add: model.prompts.isEmpty ? nil : model.newPrompt) { PillRow(buttons: model.promptPills, focus: model.focus, typing: typing) }
                if model.hasSides { foot("The answer opens in a window", other: "Edit") }
            } else {
                setup.padding(.horizontal, 6).frame(maxHeight: .infinity)
            }
        }
    }

    /// The side that changes the selected text where it is.
    private var edit: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("Edit", detail: "", back: false, choosing: model.canAsk).padding(.bottom, 8)
            if model.canAsk {
                askField("Or say what to change…").padding(.bottom, 8)
                cells(model.edits)
                if !model.editLanguages.isEmpty {
                    row("Translate") {
                        // As wide as the panel when they fit.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) { ForEach(model.editLanguages) { PanelPill(button: $0, focus: model.focus, typing: typing, fills: true) } }.frame(height: 30)
                            PillRow(buttons: model.editLanguages, focus: model.focus, typing: typing)
                        }
                    }
                }
                foot(model.canReplace == true ? "Replaces the selected text" : model.canReplace == false ? "Can’t be replaced here, so it’s shown" : "Replaces the text, or shows the result first", other: "Ask")
            } else {
                setup.padding(.horizontal, 6).frame(maxHeight: .infinity)
            }
        }
    }

    /// Asked once, the first time My style is picked.
    private var style: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("How do you write?", detail: "").padding(.bottom, 8)
            TextField("Paste two or three messages you wrote, or describe it: “Short sentences. No emoji.”", text: $model.field, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1...4).focused($focus, equals: .first)
                .onAppear { DispatchQueue.main.async { focus = .first } }
                .padding(12).frame(maxWidth: .infinity).frame(height: 92, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.field))
                .contentShape(Rectangle()).onTapGesture { focus = .first }
            HStack(spacing: 5) {
                ForEach(WritingStyle.examples, id: \.self) { words in
                    PanelPill(button: PanelButton(id: "style-" + words, title: words) { model.field = WritingStyle.adding(words, to: model.field) }, focus: model.focus)
                }
            }
            .frame(height: 28).padding(.vertical, 8)
            finish("Save and Use", ready: !isBlank(model.field)).padding(.bottom, 2)
            Text("Also used when AI writes a reply. Change it in Settings → AI.").font(.system(size: 11)).foregroundStyle(.quiet)
                .padding(.leading, 5).frame(height: 24)
        }
    }

    private var newPrompt: some View {
        VStack(spacing: 8) {
            header("New prompt", detail: "")
            plainField("Name, such as “Reply to customer”", text: $model.field, field: .first)
            TextField("What to ask, such as “Write a friendly reply in Japanese, under 5 sentences.”", text: $model.secondField, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(5...8).focused($focus, equals: .second)
                .onSubmit { model.submit() }
                .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.field))
            finish("Save Prompt", ready: !isBlank(model.field) && !isBlank(model.secondField))
        }
    }

    private var newBoard: some View {
        VStack(spacing: 8) {
            header("New pinboard", detail: "")
            plainField("Name", text: $model.field, field: .first)
            Spacer(minLength: 0)
            finish("Create and Pin", ready: !isBlank(model.field))
        }
    }

    // MARK: Parts

    /// Ends a small form. Dimmed until it's filled in; pressing it before then does nothing.
    private func finish(_ title: String, ready: Bool) -> some View {
        PanelEnding(button: PanelButton(id: "finish", title: title) { model.submit() }, prominent: true, focus: model.focus).opacity(ready ? 1 : 0.5)
    }

    private func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func header(_ title: String, detail: String, back: Bool = true, choosing: Bool = false) -> some View {
        let sides = model.showsSides
        return HStack(spacing: 8) {
            if back {
                Button { model.back() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 10.5, weight: .bold))
                        .frame(width: 24, height: 24).background(RaisedFill(shape: Circle())).contentShape(Circle())
                }
                .buttonStyle(.plain).focusable(false).help("Back (Esc)").accessibilityLabel("Back")
            } else if !sides {
                AISymbol(size: 13).frame(width: 24, height: 24)
            }
            if sides { PanelSides(edits: model.screen == .edit) { model.switchSide() } } else { Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1) }
            Spacer(minLength: 8)
            if choosing, model.selectedText != nil, model.screen == .more {
                QuietButton(symbol: "bubble.left.and.bubble.right", help: "AI chats") { model.actions.openChats() }
            }
            if choosing { AIChooser(access: model.access, settings: settings, title: model.access.provider, openSettings: model.actions.openSettings) } else { Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1) }
        }
        .padding(.horizontal, sides ? 0 : 2)
        .frame(height: 26)
    }

    /// A number is then a letter like any other, and Return sends what is typed.
    private var typing: Bool { !isBlank(model.field) }

    /// What there is to pick, in two columns.
    private func cells(_ buttons: [PanelButton]) -> some View {
        VStack(spacing: 6) {
            ForEach(CardPanelModel.paired(buttons), id: \.first?.id) { pair in
                HStack(spacing: 6) { ForEach(pair) { PanelCell(button: $0, focus: model.focus, typing: typing, isWide: pair.count == 1) } }
            }
        }
    }

    /// A row of pills under its name, and what adds one at its end.
    private func row<Pills: View>(_ title: String, add: PanelButton? = nil, @ViewBuilder pills: () -> Pills) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.quiet).padding(.leading, 6)
                Spacer(minLength: 0)
                if let add {
                    PanelButtonBody(button: add, focus: model.focus, shape: Circle(), fill: .clear, hoverFill: .primary.opacity(0.08)) { _ in
                        Image(systemName: "plus").font(.system(size: 11, weight: .medium)).foregroundStyle(.quiet).frame(width: 22, height: 22)
                    }
                    .padding(.trailing, 2)
                }
            }
            .frame(height: 20)
            // In line with the buttons above: a row that scrolls keeps 2 pt for its shadows.
            pills().padding(.horizontal, title == "Translate" ? 0 : -2)
        }
        .padding(.top, 9).frame(height: Self.rowHeight, alignment: .top)
    }

    /// What becomes of the answer, and the key to the other side.
    private func foot(_ words: String, other: String) -> some View {
        HStack(spacing: 8) {
            // What was typed isn't lost by picking a button: nobody would guess that.
            Text(typing ? "Return sends it, a button takes it along" : words).lineLimit(1)
            Spacer(minLength: 0)
            Text("\(settings.aiHotKey?.display ?? "⇥") for \(other)").fontWeight(.medium)
        }
        .font(.system(size: 11)).foregroundStyle(.quiet)
        .padding(.horizontal, 5).frame(height: Self.footHeight, alignment: .bottom)
    }

    private func askField(_ prompt: String, raised: Bool = false) -> some View {
        HStack(spacing: 8) {
            AISymbol()
            TextField(prompt, text: $model.field).textFieldStyle(.plain).tint(.brand).font(.system(size: 13))
                .focused($focus, equals: .first)
                .onAppear { if model.takeFocus() { DispatchQueue.main.async { focus = .first } } }
            if isBlank(model.field) {
                KeyHint(keys: "A").opacity(focus == .first ? 0 : 1)
            } else {
                Button { model.submit() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 22, height: 22).background(Circle().fill(Color.brandFill))
                }
                .buttonStyle(.plain).focusable(false).accessibilityLabel("Ask")
            }
        }
        .padding(.leading, 12).padding(.trailing, 6)
        .frame(height: 32)
        .background(Capsule().fill(raised && colorScheme == .dark ? Color(nsColor: .textBackgroundColor).opacity(0.85) : .field))
        // On the first screen the box around it wears the colour.
        .aiRim(Capsule(), width: raised ? 0 : 1.05, glow: !raised && focus == .first && model.screen != .edit ? 0.38 : 0)
        .contentShape(Capsule())
        .onTapGesture { focus = .first }
    }

    private func plainField(_ prompt: String, text: Binding<String>, field: Field) -> some View {
        TextField(prompt, text: text).textFieldStyle(.plain).font(.system(size: 13)).focused($focus, equals: field)
            .padding(.horizontal, 14).frame(height: 34)
            .background(Capsule().fill(Color.field))
            .overlay(Capsule().strokeBorder(Color.accentColor.opacity(focus == field ? 0.7 : 0), lineWidth: 1.05))
            .onAppear {
                DispatchQueue.main.async {
                    focus = field
                    // After what was typed before, not with all of it selected: one key would take it away.
                    DispatchQueue.main.async { (NSApp.keyWindow?.firstResponder as? NSTextView).map { $0.setSelectedRange(NSRange(location: ($0.string as NSString).length, length: 0)) } }
                }
            }
    }

    private func line(_ title: String, _ buttons: [PanelButton]) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 58, alignment: .leading)
            PillRow(buttons: buttons, focus: model.focus)
        }
        .padding(.leading, 8)
        .frame(height: 32)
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
        ScrollView(.horizontal) {
            HStack(spacing: 5) { ForEach(buttons) { PanelPill(button: $0, focus: focus, typing: typing) } }.padding(2)
        }
        .scrollIndicators(.never)
        .frame(height: 30)
        // More to scroll to fades out at the edge rather than being cut through a word.
        .onScrollGeometryChange(for: [Bool].self) { [$0.contentOffset.x > 1, $0.contentSize.width - $0.contentOffset.x - $0.containerSize.width > 1] } action: { _, new in
            fades.value = new
        }
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(fades.value[0] ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing).frame(width: 26)
                Color.black
                LinearGradient(colors: [.black, .black.opacity(fades.value[1] ? 0 : 1)], startPoint: .leading, endPoint: .trailing).frame(width: 34)
            }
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
    @ViewBuilder let label: (Bool) -> Label
    @StateObject private var hovering = ViewState(false)

    var body: some View {
        Button(action: button.perform) {
            label(hovering.value)
                .background {
                    if let fill { shape.fill(hovering.value ? hoverFill : fill) } else { RaisedFill(shape: shape, hovering: hovering.value) }
                }
                .overlay(shape.strokeBorder(Color.accentColor, lineWidth: focus.highlighted == button.id ? 2 : 0))
                .overlay(alignment: .topTrailing) {
                    if focus.showsKeys, !button.showsKey, let key = button.key {
                        KeyCap(key, size: 16).offset(x: 3, y: -3).allowsHitTesting(false).transition(.opacity)
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering.value = inside } }
        .help([button.explained ?? button.title, button.key.map { "(\($0))" }].compactMap { $0 }.joined(separator: " "))
        .accessibilityLabel(button.title.isEmpty ? "New pinboard" : button.title)
        .accessibilityAddTraits(button.on ? .isSelected : [])
    }
}

struct PanelTile: View {
    let button: PanelButton
    let prominent: Bool
    let focus: PanelFocus

    var body: some View {
        PanelButtonBody(button: button, focus: focus, shape: RoundedRectangle(cornerRadius: 14, style: .continuous),
                        fill: prominent ? .ink : nil, hoverFill: .ink.opacity(0.85)) { _ in
            VStack(spacing: 5) {
                Image(systemName: button.symbol ?? "").font(.system(size: 15, weight: .medium)).frame(height: 18)
                Text(button.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(prominent ? Color.onInk : Color.primary)
            .frame(maxWidth: .infinity).frame(height: 58)
        }
    }
}

/// One row in which each piece is as wide as its words, with the room left shared evenly: in equal columns
/// a longer name was cut short beside short ones with room to spare. Too much for the row: the widest give way.
private struct SnugRow: Layout {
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

struct PanelChip: View {
    let button: PanelButton
    let focus: PanelFocus

    var body: some View {
        PanelButtonBody(button: button, focus: focus, shape: Capsule(), fill: .clear, hoverFill: AIColors.accent.opacity(0.18)) { _ in
            Text(button.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(button.color ?? .primary).lineLimit(1)
                .frame(maxWidth: .infinity).frame(height: 28)
        }
    }
}

/// The way to the rest of a row: a small round button with dots, not a word like those before it.
struct PanelMore: View {
    let button: PanelButton
    let focus: PanelFocus

    var body: some View {
        PanelButtonBody(button: button, focus: focus, shape: Circle()) { _ in
            Image(systemName: button.symbol ?? "ellipsis").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
        }
    }
}

/// The number key of a button, small and light beside its name, with a ↩ on the one Return stands for. Not there
/// while something is typed, when they do something else; its room stays.
private struct PanelKeys: View {
    let button: PanelButton
    let typing: Bool

    var body: some View {
        if button.showsKey, let key = button.key {
            HStack(spacing: 4) {
                if button.takesReturn { Image(systemName: "return").font(.system(size: 9, weight: .medium)) }
                Text(key).font(.system(size: 10)).monospacedDigit()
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
        PanelButtonBody(button: button, focus: focus, shape: Capsule(), fill: button.on ? button.color ?? .ink : nil,
                        hoverFill: (button.color ?? .ink).opacity(0.85)) { _ in
            HStack(spacing: 5) {
                if let symbol = button.symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)) }
                if let color = button.color { Circle().fill(button.on ? Color.white : color).frame(width: 7, height: 7) }
                if !button.title.isEmpty { Text(button.title).lineLimit(1).fixedSize() }
                PanelKeys(button: button, typing: typing)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(button.on ? button.color == nil ? Color.onInk : .white : .primary)
            .padding(.horizontal, 10).frame(maxWidth: fills ? .infinity : nil).frame(height: 26)
        }
    }
}

struct PanelTool: View {
    let button: PanelButton
    let focus: PanelFocus

    var body: some View {
        // Delete turns red only under the pointer: a red mark all the time would draw the eye first.
        PanelButtonBody(button: button, focus: focus, shape: RoundedRectangle(cornerRadius: 12, style: .continuous), fill: .clear,
                        hoverFill: button.color ?? .primary.opacity(0.08)) { hovering in
            VStack(spacing: 3) {
                Image(systemName: button.symbol ?? "").font(.system(size: 13, weight: .medium)).frame(height: 16)
                Text(button.title).font(.system(size: 10.5, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(hovering && button.color != nil ? Color.white : button.on || hovering ? .primary : .secondary)
            .frame(maxWidth: .infinity).frame(height: 44)
        }
    }
}

/// Something to ask or to change, on one line: its symbol, its name, its number. Names stand under each other, dark beside
/// quiet symbols: with the symbol over the name and the number in a corner, all as heavy, nothing was found at a glance.
struct PanelCell: View {
    let button: PanelButton
    let focus: PanelFocus
    let typing: Bool
    /// Has a row to itself, with room for a few words more.
    let isWide: Bool

    var body: some View {
        PanelButtonBody(button: button, focus: focus, shape: RoundedRectangle(cornerRadius: 12, style: .continuous)) { _ in
            HStack(spacing: 9) {
                Image(systemName: button.symbol ?? "").font(.system(size: 13, weight: .medium)).foregroundStyle(.quiet).frame(width: 18)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(button.title).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary)
                    if isWide, let detail = button.detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(.quiet) }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                PanelKeys(button: button, typing: typing)
            }
            .padding(.horizontal, 11).frame(maxWidth: .infinity).frame(height: CardPanelView.cellHeight)
        }
    }
}

/// The two sides of the panel for selected text.
private struct PanelSides: View {
    let edits: Bool
    let change: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            side("Ask", on: !edits) { AISymbol(size: 11) }
            side("Edit", on: edits) { Image(systemName: "pencil").font(.system(size: 11.5, weight: .semibold)) }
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
            .padding(.horizontal, 11).frame(height: 24)
            .background { if on { RaisedFill(shape: Capsule(), dark: 0.16) } }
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
    var height: CGFloat = 32
    let focus: PanelFocus

    var body: some View {
        PanelButtonBody(button: button, focus: focus, shape: Capsule(), fill: prominent ? .ink : nil,
                        hoverFill: .ink.opacity(0.85)) { _ in
            Text(button.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(prominent ? Color.onInk : Color.primary)
                .padding(.horizontal, 15).frame(maxWidth: .infinity).frame(height: height)
        }
    }
}
