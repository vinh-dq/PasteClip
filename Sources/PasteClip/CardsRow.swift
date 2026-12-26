import AppKit
import PasteClipCore
import SwiftUI

/// The scrolling row of cards. The row itself doesn't watch the selection: each card's
/// `SelectionRing` does, and each card is `Equatable`, so moving the selection only redraws
/// two rings instead of rebuilding every card.
struct CardsRow: View {
    @ObservedObject var state: ShelfState
    let selection: SelectionModel
    @ObservedObject var store: ClipStore
    @ObservedObject var settings: AppSettings

    var body: some View {
        let items = state.visible
        if items.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: state.query.pinboardID == nil ? "tray" : "pin").font(.system(size: 32))
                Text(emptyMessage)
            }
            .foregroundStyle(.quiet)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let stack = Set(store.stack)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 14) {
                        // Each day label is a child of the row of its own, beside the cards.
                        ForEach(entries(items)) { entry in
                            switch entry {
                            case .day(let date): DayLabel(date: date)
                            case .card(let index, let item): card(item, index: index, inStack: stack.contains(item.id))
                            }
                        }
                    }
                    // Room for the selected card's ring and the cards' shadow.
                    .padding(.vertical, 12)
                    // Room for the reorder bar beside the first and last cards, in line with the bar above.
                    .padding(.horizontal, 12 + ShelfView.inset)
                    // The row's very ends, scrolled to for the first and last cards so that room
                    // shows too; scrolling to the card itself leaves its edge flush and cut.
                    .background(alignment: .leading) { Color.clear.frame(width: 1).id(RowEnd.start) }
                    .background(alignment: .trailing) { Color.clear.frame(width: 1).id(RowEnd.end) }
                }
                // Every kind of scrolling says so here, a wheel without phases included.
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, _ in RowMotion.shared.moved() }
                .background { ScrollFollower(selection: selection, items: items, proxy: proxy) }
                // Cards run on to the shelf's own edge, whose corners cut them: stopping short of
                // it, the last one was sliced off in the middle of the glass.
                .padding(.horizontal, -ShelfView.inset)
            }
            .overlay(alignment: .bottom) { SelectionHint(selection: selection) }
        }
    }

    private func card(_ item: ClipItem, index: Int, inStack: Bool) -> some View {
        ClipCard(item: item, store: store, index: index,
                        board: item.pinboardID.flatMap(store.pinboard(withID:)),
                        inStack: inStack,
                        showLinkPreview: settings.linkPreviews,
                        renaming: state.renamingID == item.id,
                        onEndRenaming: { if state.renamingID == item.id { state.renamingID = nil } })
            .equatable()
            .modifier(QuickPasteNumber(keys: state.heldKeys, index: index, symbol: settings.quickPasteModifier.symbol))
            .modifier(CardCorner(keys: state.heldKeys, selection: selection, item: item, index: index, renaming: state.renamingID == item.id, hint: state.showsAIHint,
                                 translate: { state.onTranslateClip(item) },
                                 ask: { state.click(index); state.onAskAI() }, settings: settings))
            .modifier(HoverLift())
            .modifier(SelectionRing(selection: selection, index: index, id: item.id,
                                    cardFrame: state.previewing || state.panelPending ? state.cardFrame : nil))
            .id(item.id)
            .modifier(ReorderBar(reorder: state.reorder, id: item.id, index: index))
            // Dragging a card out is native, see CardDragMonitor; it needs to know which card the
            // pointer is on.
            .onHover { inside in
                if inside { state.hoveredCardID = item.id } else if state.hoveredCardID == item.id { state.hoveredCardID = nil }
            }
            .onDrop(of: [ClipDrag.type], delegate: ReorderDropDelegate(target: item, index: index, state: state, store: store))
            // A single click selects at once; the double-click is recognised alongside it
            // instead of making every click wait to see whether a second one follows.
            // Double-clicking its label renames the clip; anywhere else pastes it.
            .gesture(TapGesture().onEnded { state.click(index) })
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { tap in
                if tap.location.y < ClipCard.labelHeight {
                    state.startRenaming(index)
                } else {
                    state.onPaste(item, Self.isHeld(settings.plainTextModifier))
                }
            })
            // The right click itself is ShelfController's: it opens the card panel, not a menu.
            .accessibilityAction(named: "Actions") {
                state.click(index)
                state.onAskAI()
            }
    }

    private static func isHeld(_ key: ModifierKey) -> Bool {
        let flags = NSEvent.modifierFlags
        switch key {
        case .command: return flags.contains(.command)
        case .option: return flags.contains(.option)
        case .control: return flags.contains(.control)
        case .shift: return flags.contains(.shift)
        }
    }

    /// The cards, and in History (newest first) a day's label before the first card of each
    /// day. Pinboards keep their own order, so they go without.
    private func entries(_ items: [ClipItem]) -> [RowEntry] {
        let history = state.query.pinboardID == nil
        var entries: [RowEntry] = []
        entries.reserveCapacity(items.count + 8)
        // Newest first: the calendar is asked once for each day, not for each of a thousand clips at every letter searched.
        var day: DateInterval?
        for (index, item) in items.enumerated() {
            if history, day.map({ item.date < $0.start || item.date >= $0.end }) ?? true {
                entries.append(.day(item.date))
                day = Calendar.current.dateInterval(of: .day, for: item.date)
            }
            entries.append(.card(index, item))
        }
        return entries
    }

    private var emptyMessage: String {
        if !state.query.text.isEmpty || state.query.hasFilters { return "No matches" }
        if state.query.pinboardID != nil { return "This pinboard is empty. Drag a clip onto its tab to add it." }
        return "Nothing copied yet"
    }

}

/// The ring on the selected card, which stays in line with the others: grown and raised, it looked out of place and its text soft. Each card watches the selection on its own,
/// so a move redraws this small view on each card rather than the whole row.
private struct SelectionRing: ViewModifier {
    @ObservedObject var selection: SelectionModel
    let index: Int
    let id: UUID
    /// Set while the preview is open, to report where the selected card is.
    let cardFrame: CardFrameTracker?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let selected = selection.isSelected(index, id: id)
        let focused = index == selection.index
        let several = selected && selection.picked.count > 1
        content
            .overlay(
                // A sliver of the shelf shows between it and the card.
                RoundedRectangle(cornerRadius: ClipCard.cornerRadius + 4, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2.5)
                    // A breath of the same colour outside it, so that it looks lit rather than drawn.
                    .background(RoundedRectangle(cornerRadius: ClipCard.cornerRadius + 7, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.16), lineWidth: 3).padding(-3))
                    .padding(-4)
                    .opacity(selected ? 1 : 0)
                    .animation(.easeOut(duration: 0.12), value: selected)
            )
            // Several selected: a tick on each, as in Photos.
            .overlay(alignment: .topTrailing) {
                if several {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.accentColor))
                        .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                        .padding(7)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.7), value: several)
            .background { if focused, let cardFrame { frameReporter(cardFrame) } }
    }

    /// Reports where the selected card is while the preview is open, including while the row scrolls.
    private func frameReporter(_ tracker: CardFrameTracker) -> some View {
        GeometryReader { g in
            Color.clear
                .onAppear { tracker.frame = g.frame(in: .global) }
                .onChange(of: g.frame(in: .global)) { _, frame in tracker.frame = frame }
        }
    }
}

/// One child of the card row: a card, or the label of the day the cards after it were copied.
private enum RowEntry: Identifiable {
    case day(Date)
    case card(Int, ClipItem)

    enum ID: Hashable { case day(Date), card(UUID) }

    var id: ID {
        switch self {
        case .day(let date): return .day(Calendar.current.startOfDay(for: date))
        case .card(_, let item): return .card(item.id)
        }
    }
}

/// A card rises a little under the pointer. Each card watches its own hover, so moving over
/// the row redraws only the cards entered and left.
private struct HoverLift: ViewModifier {
    @StateObject private var hovering = ViewState(false)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content
                .offset(y: hovering.value ? -2 : 0)
                .animation(.spring(response: 0.28, dampingFraction: 0.75), value: hovering.value)
                .onRestingHover { hovering.value = $0 }
        }
    }
}

/// Whether the row of cards is moving. Cards passing under a still pointer aren't pointed at:
/// lifting each one, with its spring and its buttons, cost frames just when they were needed. The
/// one under the pointer when the row stops lifts then.
final class RowMotion {
    static let shared = RowMotion()
    private(set) var isMoving = false
    private var lastMove = 0.0
    fileprivate var waiting: [ObjectIdentifier: () -> Void] = [:]

    func moved() {
        lastMove = CACurrentMediaTime()
        guard !isMoving else { return }
        isMoving = true
        check(after: 0.12)
    }

    /// One timer for a whole swipe, rather than one made anew for each frame of it.
    private func check(after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            let rest = CACurrentMediaTime() - self.lastMove
            if rest < 0.1 { return self.check(after: 0.12 - rest) }
            self.isMoving = false
            let entered = self.waiting.values
            self.waiting = [:]
            entered.forEach { $0() }
        }
    }
}

private struct RestingHover: ViewModifier {
    let changed: (Bool) -> Void
    @StateObject private var key = ViewState(false)

    func body(content: Content) -> some View {
        content.onHover { inside in
            let motion = RowMotion.shared, id = ObjectIdentifier(key)
            if inside, motion.isMoving {
                motion.waiting[id] = { changed(true) }
            } else {
                motion.waiting[id] = nil
                changed(inside)
            }
        }
    }
}

extension View {
    /// `onHover` for the cards: said only once the row is still.
    func onRestingHover(_ changed: @escaping (Bool) -> Void) -> some View { modifier(RestingHover(changed: changed)) }
}

/// A small round button on a card: a glyph that is filled (charcoal, orange for AI) and grows a
/// little under the pointer, so it reads as a button.
private struct CardGlyph: View {
    let symbol: String
    var tint = Color.primary
    /// Said beside the glyph, for a button nobody has met yet.
    var words: String?
    let action: () -> Void
    @StateObject private var hovering = ViewState(false)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var isAI: Bool { symbol == AIColors.symbol }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if isAI, !hovering.value { AISymbol() } else { Image(systemName: symbol).font(.system(size: 12, weight: .semibold)) }
                if let words { Text(words).font(.system(size: 11.5, weight: .semibold)).fixedSize() }
            }
            .foregroundStyle(!hovering.value ? tint : isAI ? .white : .onInk)
            .padding(.horizontal, words == nil ? 0 : 9)
            .frame(minWidth: 26, minHeight: 26, maxHeight: 26)
            // Drawn rather than real glass, which is worked out again for every frame the row moves.
            .background(Capsule().fill(hovering.value ? isAI ? .brandFill : .ink : Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.1), radius: 2, y: 1))
            .overlay {
                if isAI {
                    Capsule().strokeBorder(AIColors.edge, lineWidth: 1)
                } else {
                    Capsule().strokeBorder(Color.primary.opacity(hovering.value ? 0 : 0.1), lineWidth: 0.5)
                }
            }
            .contentShape(Capsule())
            .scaleEffect(hovering.value && !reduceMotion ? 1.1 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hovering.value = $0 }
        .animation(.spring(response: 0.22, dampingFraction: 0.7), value: hovering.value)
    }
}

/// The card's bottom-right corner: when it was copied, and in its place on the selected card and
/// the one under the pointer, Translate and Ask AI, for whoever doesn't know the keys. One card is
/// always selected, so the buttons are there to be seen as soon as the shelf opens. The
/// quick-paste number takes the corner while its modifier is held.
private struct CardCorner: ViewModifier {
    @ObservedObject var keys: HeldKeys
    @ObservedObject var selection: SelectionModel
    let item: ClipItem
    let index: Int
    let renaming: Bool
    let hint: Bool
    let translate: () -> Void
    let ask: () -> Void
    @ObservedObject var settings: AppSettings
    @StateObject private var hovering = ViewState(false)

    private var translatable: Bool { settings.translationEnabled && (item.isImage || item.translatableText?.isEmpty == false) }
    private var asks: Bool { settings.aiEnabled && AIAccess.canAsk(about: [item]) }

    func body(content: Content) -> some View {
        let selected = selection.isSelected(index, id: item.id) && selection.picked.count < 2
        let shows = (hovering.value || selected) && !keys.quickPaste && !renaming && (translatable || asks)
        content
            .overlay(alignment: .bottomTrailing) {
                if item.kind != .color {
                    Text(item.date, format: .relative(presentation: .named, unitsStyle: .abbreviated)).lineLimit(1).fixedSize()
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.quiet)
                        .padding(.trailing, 14).padding(.bottom, 10)
                        .opacity(shows || keys.quickPaste ? 0 : 1)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                // Only on the card that shows them: hidden ones on every card slowed the row down.
                if shows {
                HStack(spacing: 5) {
                    if translatable {
                        CardGlyph(symbol: "translate", action: translate)
                            .help("Translate" + (settings.translateHotKey.map { " (\($0.display))" } ?? ""))
                            .accessibilityLabel("Translate")
                    }
                    if asks {
                        // Until AI has been opened once, the button on the selected card says what it is.
                        CardGlyph(symbol: AIColors.symbol, tint: .primary, words: selected && hint ? "Ask AI" : nil, action: ask)
                            .help("Ask AI (A)")
                            .accessibilityLabel("Ask AI")
                    }
                }
                .padding(7)
                .transition(.opacity)
                }
            }
            // At once when the number takes their place: fading, they showed through beside it.
            .animation(keys.quickPaste ? nil : .easeOut(duration: 0.15), value: shows)
            .onRestingHover { hovering.value = $0 }
    }
}

/// The card's quick-paste key (⌘1…⌘9), only while that modifier is held, so the cards stay
/// clear otherwise.
private struct QuickPasteNumber: ViewModifier {
    @ObservedObject var keys: HeldKeys
    let index: Int
    let symbol: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottomTrailing) {
            if index < 9, keys.quickPaste {
                Text("\(symbol)\(index + 1)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.onInk)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Capsule().fill(.ink))
                    .padding(9)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.7).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.22, dampingFraction: 0.7), value: keys.quickPaste)
    }
}

/// The day the cards after it were copied, written up the side between two cards.
private struct DayLabel: View {
    let date: Date

    var body: some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(1)
            .textCase(.uppercase)
            .foregroundStyle(.onGlass)
            .lineLimit(1)
            .fixedSize()
            .rotationEffect(.degrees(-90))
            .frame(width: 12, height: ClipCard.size.height)
    }

    private var title: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: Date())).day,
           days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// Scrolls the row to follow keyboard moves; clicks leave the row where it is.
/// "3 clips selected" and what can be done with them, while several are selected.
private struct SelectionHint: View {
    @ObservedObject var selection: SelectionModel

    var body: some View {
        let count = selection.picked.count
        if count > 1 {
            HStack(spacing: 14) {
                Text("\(count) clips selected").fontWeight(.semibold)
                Text("Return  Paste").foregroundStyle(.quiet)
                Text("⌘C  Copy").foregroundStyle(.quiet)
                Text("⌘⌫  Delete").foregroundStyle(.quiet)
                Text("Esc  Clear").foregroundStyle(.quiet)
            }
            .font(.system(size: 11.5))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .glassCapsule()
            .padding(.bottom, 2)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }
}

/// "Clip deleted" with Undo, for some seconds, where the hint for several selected clips is.
struct DeletedHint: View {
    @ObservedObject var count: ViewState<Int>
    @ObservedObject var selection: SelectionModel
    let undo: () -> Void

    var body: some View {
        ZStack {
            if count.value > 0, selection.picked.count <= 1 {
                HStack(spacing: 10) {
                    Text(count.value == 1 ? "Clip deleted" : "\(count.value) clips deleted").font(.system(size: 12.5, weight: .medium))
                    CapsuleButton(title: "Undo", key: "⌘Z", help: "Bring back what was deleted (⌘Z)", action: undo)
                }
                .padding(.leading, 16)
                .padding(.trailing, 6)
                .frame(height: 40)
                .glassCapsule()
                .padding(.bottom, 2)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: count.value > 0)
    }
}

/// The shelf's keys, shown in its top bar while the quick-paste modifier is held a moment, as
/// the cards show their numbers: there to find without cluttering the shelf the rest of the time.
struct ShelfKeysHint: View {
    @ObservedObject var keys: HeldKeys
    @ObservedObject var selection: SelectionModel
    let translateKey: String?

    var body: some View {
        if keys.showsKeys, selection.picked.count <= 1 {
            HStack(spacing: 12) {
                hint("Space", "Preview")
                hint("⌘E", "Edit")
                hint("⌘R", "Rename")
                if let translateKey { hint(translateKey, "Translate") }
                hint("⌘C", "Copy")
                hint("⌘⌫", "Delete")
                hint("Tab", "Pinboards")
                hint("⌘F", "Search")
            }
            .font(.system(size: 11.5))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .glassCapsule()
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private func hint(_ key: String, _ title: String) -> some View {
        HStack(spacing: 5) {
            KeyHint(keys: key, color: .primary)
            Text(title).foregroundStyle(.quiet)
        }
    }
}

private enum RowEnd: Hashable { case start, end }

private struct ScrollFollower: View {
    @ObservedObject var selection: SelectionModel
    let items: [ClipItem]
    let proxy: ScrollViewProxy
    @StateObject private var lastMove = ViewState(Date.distantPast)

    var body: some View {
        Color.clear.onChange(of: selection.scrollRequest) {
            guard items.indices.contains(selection.index) else { return }
            let id = items[selection.index].id
            // A held arrow key repeats faster than the animation runs; animating every step
            // re-lays out the row on each frame and falls behind, so repeats just jump.
            let repeating = Date().timeIntervalSince(lastMove.value) < 0.15
            lastMove.value = Date()
            let scroll = {
                switch selection.index {
                case 0: proxy.scrollTo(RowEnd.start, anchor: .leading)
                case items.count - 1: proxy.scrollTo(RowEnd.end, anchor: .trailing)
                default: proxy.scrollTo(id)
                }
            }
            if repeating {
                scroll()
            } else {
                withAnimation(.easeOut(duration: 0.12)) { scroll() }
            }
        }
    }
}

/// The insertion bar beside a card while another card is dragged over it. It watches the drag
/// on its own, so hovering over cards redraws these bars rather than the shelf.
private struct ReorderBar: ViewModifier {
    @ObservedObject var reorder: ReorderModel
    let id: UUID
    let index: Int

    func body(content: Content) -> some View {
        // A dragged card takes the target's place: before it when coming from the right, after it
        // when coming from the left. The bar shows on that side.
        let edge: Alignment = (reorder.draggingIndex ?? Int.max) > index ? .leading : .trailing
        content.overlay(alignment: edge) {
            if reorder.target == id, reorder.dragging != id {
                Capsule().fill(Color.accentColor).frame(width: 4).padding(.vertical, 6)
                    .offset(x: edge == .leading ? -10 : 10)
            }
        }
    }
}

/// Dropping a card on another card of the same pinboard moves it there. History keeps its order.
private struct ReorderDropDelegate: DropDelegate {
    let target: ClipItem
    let index: Int
    let state: ShelfState
    let store: ClipStore

    func validateDrop(info: DropInfo) -> Bool {
        state.query.pinboardID != nil && info.hasItemsConforming(to: [ClipDrag.type])
    }

    func dropEntered(info: DropInfo) { state.reorder.hover(target.id) }

    func dropExited(info: DropInfo) { state.reorder.leave(target.id) }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        // A card dragged within the shelf is known already; moving it now, rather than after the
        // item provider has loaded its id, keeps the card from jumping once the drop has settled.
        if let id = state.reorder.dragging {
            state.reorder.end()
            withAnimation(.snappy(duration: 0.22)) { store.moveClip(id, to: target.id) }
            return true
        }
        state.reorder.end()
        return ClipDrag.receive(info.itemProviders(for: [ClipDrag.type])) { [store, target] id in
            withAnimation(.snappy(duration: 0.22)) { store.moveClip(id, to: target.id) }
        }
    }
}
