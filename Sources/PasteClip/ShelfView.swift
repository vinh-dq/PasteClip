import AppKit
import Combine
import PasteClipCore
import SwiftUI
import UniformTypeIdentifiers

/// An app that clips came from, for the filter menu.
struct SourceApp: Identifiable, Equatable {
    let id: String
    let name: String
}

/// Which card is selected. Separate from `ShelfState` so that selecting a card doesn't
/// redraw the whole shelf.
final class SelectionModel: ObservableObject {
    /// The card the keyboard is on.
    @Published var index = 0
    /// Clips picked with ⇧ or ⌘, by id. Empty when only the card at `index` is selected.
    @Published private(set) var picked: Set<UUID> = []
    /// Bumped when the row should scroll to the selection (keyboard moves, not clicks).
    @Published private(set) var scrollRequest = 0
    /// The row is there at once rather than scrolling: the shelf opens, or shows other clips.
    private(set) var jumps = false
    /// Where a ⇧ range starts: the last card selected without ⇧.
    private var anchor = 0

    /// Selects just this card.
    func select(_ index: Int, scroll: Bool) {
        if self.index != index { self.index = index }
        if !picked.isEmpty { picked = [] }
        anchor = index
        jumps = false
        if scroll { scrollRequest += 1 }
    }

    /// The first one, without scrolling there: what is shown is another list, or the shelf has just opened.
    func start() {
        select(0, scroll: false)
        jumps = true
        scrollRequest += 1
    }

    /// Brings the selected card into view, keeping what's picked.
    func reveal() { jumps = false; scrollRequest += 1 }

    /// The selected clip moved along the row (a new clip came in before it): goes with it.
    func follow(to index: Int) {
        if self.index != index { self.index = index }
        anchor = index
    }

    /// ⇧: selects every card from the anchor to this one.
    func extend(to index: Int, in items: [ClipItem], scroll: Bool) {
        guard items.indices.contains(index) else { return }
        let anchor = min(self.anchor, items.count - 1)
        picked = Set(items[min(anchor, index)...max(anchor, index)].map(\.id))
        if self.index != index { self.index = index }
        if scroll { scrollRequest += 1 }
    }

    /// ⌘: adds this card to the selection, or takes it out.
    func toggle(_ index: Int, in items: [ClipItem]) {
        guard items.indices.contains(index) else { return }
        if picked.isEmpty, items.indices.contains(self.index) { picked = [items[self.index].id] }
        let id = items[index].id
        if picked.contains(id) { picked.remove(id) } else { picked.insert(id) }
        if self.index != index { self.index = index }
        anchor = index
    }

    func selectAll(_ items: [ClipItem]) {
        picked = Set(items.map(\.id))
    }

    func clearPicks() {
        if !picked.isEmpty { picked = [] }
    }

    func isSelected(_ index: Int, id: UUID) -> Bool {
        picked.isEmpty ? index == self.index : picked.contains(id)
    }
}

/// Modifier keys held while the shelf is open, for what shows only then. Separate from
/// `ShelfState` so that pressing one redraws the numbers on the cards, not the shelf.
final class HeldKeys: ObservableObject {
    /// The quick-paste modifier (⌘ by default): the cards show their numbers.
    @Published var quickPaste = false
    /// Held a moment longer: the shelf's keys show too. Not at once, so a quick ⌘C doesn't flash them.
    @Published var showsKeys = false
    private var showWork: DispatchWorkItem?

    func update(_ held: Bool) {
        if quickPaste != held { quickPaste = held }
        showWork?.cancel()
        guard held else {
            if showsKeys { showsKeys = false }
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.showsKeys = true }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }
}

/// The card being dragged within the row and the card it is over. Separate from `ShelfState`
/// so that hovering over cards doesn't redraw the whole shelf.
final class ReorderModel: ObservableObject {
    @Published private(set) var dragging: UUID?
    @Published private(set) var target: UUID?
    private(set) var draggingIndex: Int?

    func start(_ id: UUID, at index: Int) {
        draggingIndex = index
        dragging = id
    }

    func hover(_ id: UUID) {
        if target != id { target = id }
    }

    func leave(_ id: UUID) {
        if target == id { target = nil }
    }

    func end() {
        draggingIndex = nil
        if dragging != nil { dragging = nil }
        if target != nil { target = nil }
    }
}

/// UI state for the shelf, shared with the panel controller for keyboard handling.
final class ShelfState: ObservableObject {
    /// The card under the pointer. Not published: only read when a drag starts.
    /// The card at a point of the shelf's window, or the one being pressed there. Asked when it's needed: cards move under a pointer that is still.
    var cardAt: (NSPoint) -> UUID? = { _ in nil }
    var pressedCard: () -> UUID? = { nil }
    var hoveredCardID: UUID?
    @Published var query = ClipQuery()
    @Published var focusToken = UUID()
    /// The frame is larger, over the cards.
    @Published private(set) var enlarged = false
    @Published var shortcutsShown = false
    /// The chosen clip's text is being changed in the frame.
    @Published var editing = false
    /// A new text clip is being written there.
    @Published var composing = false
    /// The clip whose name is being changed there. Keys go to its field meanwhile.
    @Published var renamingID: UUID?
    /// The cursor is in the field for AI.
    var typesQuestion = false
    /// A pinboard's name is being typed in its popover (new, edit or delete). Keys go there.
    var pinboardFormOpen = false
    /// Asks for a new pinboard, for the clips to go on once it's there.
    @Published var newBoardFor: [ClipItem]?
    /// Saves the text being changed or written; set while it is.
    var commitEdit: (() -> Void)?
    /// Clips matching the query. Recomputed only when the clips or the query change.
    @Published private(set) var visible: [ClipItem] = []
    /// Them by the day they were copied, in History; a pinboard keeps its own order, in one group.
    @Published private(set) var days: [Day] = []
    struct Day: Identifiable, Equatable {
        let date: Date?
        var clips: Range<Int>
        var id: Date { date ?? .distantPast }
    }
    /// How many cards lie side by side.
    @Published var columns = 3
    /// Apps that clips came from, sorted by name.
    @Published private(set) var sourceApps: [SourceApp] = []

    /// Sends true each time the shelf comes on screen. Kept for views made only after the first time.
    let opened = CurrentValueSubject<Bool, Never>(false)
    let heldKeys = HeldKeys()
    let reorder = ReorderModel()
    let selectionModel = SelectionModel()
    let store: ClipStore
    private let searchIndex = SearchIndex()
    let search = SearchText()
    private var searching: DispatchWorkItem?
    var onPaste: (ClipItem, Bool) -> Void = { _, _ in }
    var onOpenSettings: () -> Void = {}
    /// The AI window: about what the frame shows, the cards chosen, or anything.
    var onAskAI: () -> Void = {}
    /// With the clips to ask about, if any.
    var onOpenChats: ([ClipItem]) -> Void = { _ in }
    /// What was just done, for some seconds. Of its own, so that only its line redraws.
    let news = ViewState<ShelfNews.News?>(nil)
    var onUndoDelete: () -> Void = {}
    /// Says what was done, for a moment.
    var onTell: (String) -> Void = { _ in }
    /// The menu of the chosen cards.
    var onMenu: () -> Void = {}
    /// Something was asked about the clip or is being made of it, so it stays the chosen one.
    var isBusy: () -> Bool = { false }
    private var subscriptions = Set<AnyCancellable>()

    init(store: ClipStore) {
        self.store = store
        store.$items.combineLatest($query)
            .sink { [weak self] items, query in
                guard let self else { return }
                // A clip that was chosen, or is being read or changed, stays the chosen one when another comes in before it.
                // With nothing chosen yet the newest is: copied just before the shelf opened, it may come a moment after.
                let current = self.choseCard || self.enlarged || self.editing || self.isBusy() ? self.selectedItem?.id : nil
                let found = query.apply(items, index: self.searchIndex)
                // Another letter often finds the same clips: the row needn't be drawn again for it.
                if found != self.visible { self.visible = found }
                let days = Self.days(of: found, history: query.pinboardID == nil)
                if days != self.days { self.days = days }
                if let current, let i = self.visible.firstIndex(where: { $0.id == current }) { self.selectionModel.follow(to: i) }
            }
            .store(in: &subscriptions)
        // Set from elsewhere, such as when the shelf closes: the field says so too.
        $query.map(\.text).removeDuplicates()
            .sink { [weak self] text in
                guard let self, self.searching == nil, self.search.text != text else { return }
                self.search.text = text
            }
            .store(in: &subscriptions)
        // A new search, filter or tab starts a new selection.
        $query.removeDuplicates()
            // Here rather than once the view has seen it: by then another card may have been chosen (Undo, an arrow key).
            .dropFirst().sink { [weak self] _ in self?.selectionModel.start() }
            .store(in: &subscriptions)
        store.$items
            .sink { [weak self] items in
                self?.sourceApps = Self.apps(in: items)
                self?.searchIndex.prepare(items)
            }
            .store(in: &subscriptions)
    }

    /// Typed in the search field. The row follows a moment after the last letter, so typing never waits for it.
    func type(_ text: String) {
        search.text = text
        searching?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.applySearch() }
        searching = work
        if text.isEmpty { applySearch() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: work) }
    }

    /// Finds what is typed now: before a key that acts on what is found.
    func applySearch() {
        guard searching != nil else { return }
        searching?.cancel()
        if query.text != search.text { query.text = search.text }
        searching = nil
    }

    /// Everything again, without a search or a filter.
    func clearQuery() {
        searching?.cancel()
        searching = nil
        query = ClipQuery()
        if !search.text.isEmpty { search.text = "" }
    }

    private static func days(of items: [ClipItem], history: Bool) -> [Day] {
        guard history else { return items.isEmpty ? [] : [Day(date: nil, clips: items.indices)] }
        var days: [Day] = [], day: DateInterval?
        // Newest first: the calendar is asked once for each day, not for each of a thousand clips at every letter searched.
        for (i, item) in items.enumerated() {
            if let day, item.date >= day.start, item.date < day.end { days[days.count - 1].clips = days[days.count - 1].clips.lowerBound..<i + 1; continue }
            day = Calendar.current.dateInterval(of: .day, for: item.date)
            let start = day?.start ?? item.date
            // Out of order (a clock set back): the same day isn't headed twice.
            if let known = days.last, known.date == start || days.contains(where: { $0.date == start }) { days[days.count - 1].clips = known.clips.lowerBound..<i + 1 } else { days.append(Day(date: start, clips: i..<i + 1)) }
        }
        return days
    }

    private static func apps(in items: [ClipItem]) -> [SourceApp] {
        var seen = Set<String>()
        var apps: [SourceApp] = []
        for item in items {
            guard let id = item.sourceBundleID, seen.insert(id).inserted else { continue }
            apps.append(SourceApp(id: id, name: item.sourceName ?? id))
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var selection: Int {
        get { selectionModel.index }
        set { selectionModel.select(newValue, scroll: true) }
    }

    var selectedItem: ClipItem? {
        visible.indices.contains(selection) ? visible[selection] : nil
    }

    /// The clips picked with ⇧ or ⌘, in the row's order, or else the selected one.
    var selectedItems: [ClipItem] {
        let picked = selectionModel.picked
        let items = picked.isEmpty ? [] : visible.filter { picked.contains($0.id) }
        return items.isEmpty ? [selectedItem].compactMap { $0 } : items
    }

    /// ⇧← / ⇧→: grows or shrinks the selection one card at a time.
    func extend(_ delta: Int) {
        guard !visible.isEmpty else { return }
        choseCard = true
        selectionModel.extend(to: min(max(selection + delta, 0), visible.count - 1), in: visible, scroll: true)
    }

    /// The selected card was chosen, not just the first one, which always is when the shelf opens.
    private var choseCard = false
    /// The clips chosen with the mouse or the keys, if any were.
    var chosenItems: [ClipItem] { choseCard || !selectionModel.picked.isEmpty ? selectedItems : [] }

    func move(_ delta: Int) {
        choseCard = true
        let count = visible.count
        guard count > 0 else { return }
        selection = min(max(selection + delta, 0), count - 1)
    }

    /// ↑ ↓: the card a row up or down; `extending` the selection to it with ⇧.
    func moveRow(down: Bool, extending: Bool = false) {
        guard !visible.isEmpty else { return }
        choseCard = true
        let next = GridWalk.step(from: selection, down: down, groups: days.map(\.clips.count), columns: columns)
        if extending { selectionModel.extend(to: next, in: visible, scroll: true) } else { selection = next }
    }

    /// Selecting with the mouse: the card is already in view, so don't scroll.
    func click(_ index: Int) {
        choseCard = true
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            selectionModel.toggle(index, in: visible)
        } else if flags.contains(.shift) {
            selectionModel.extend(to: index, in: visible, scroll: false)
        } else {
            selectionModel.select(index, scroll: false)
        }
        // Assigning a @Published value notifies even when it doesn't change, which would
        // redraw the whole shelf on every click.
        if renamingID != nil, renamingID != visible[safe: index]?.id { renamingID = nil }
    }

    /// Changes the clip's name, in the frame.
    func startRenaming(_ index: Int) {
        guard let item = visible[safe: index], !editing, !composing else { return NSSound.beep() }
        selectionModel.select(index, scroll: false)
        renamingID = item.id
    }

    /// Steps through History and each pinboard.
    func cycleBoard(_ delta: Int) {
        let ids: [UUID?] = [nil] + store.pinboards.map(\.id)
        let current = ids.firstIndex(of: query.pinboardID) ?? 0
        query.pinboardID = ids[(current + delta + ids.count) % ids.count]
        selectionModel.start()
    }

    func select(board: UUID?) {
        query.pinboardID = board
        selectionModel.start()
        choseCard = false
    }

    /// Shows only images, or every type again.
    func toggleImagesOnly() {
        query.type = query.type == .image ? .all : .image
    }

    func enlarge(_ on: Bool) {
        guard on != enlarged, !on || selectedItem != nil || composing else { return }
        enlarged = on
    }

    func reset() {
        reorder.end()
        clearQuery()
        selectionModel.start()
        choseCard = false
        if enlarged { enlarged = false }
        if editing { editing = false }
        if composing { composing = false }
        if renamingID != nil { renamingID = nil }
        if newBoardFor != nil { newBoardFor = nil }
        news.value = nil
        commitEdit = nil
        typesQuestion = false
    }
}

/// What is typed in the search field, which only the field watches: the letter is there at once, and the row, slower to
/// draw anew, comes after it.
final class SearchText: ObservableObject {
    @Published fileprivate(set) var text = ""
}

private struct SearchField<Filters: View>: View {
    @ObservedObject var search: SearchText
    let focused: FocusState<Bool>.Binding
    let hasFilters: Bool
    let type: (String) -> Void
    @ViewBuilder let filters: Filters

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").foregroundStyle(.quiet)
            TextField("", text: Binding(get: { search.text }, set: { if $0 != search.text { type($0) } }))
                .textFieldStyle(.plain)
                .focused(focused)
                .accessibilityLabel("Search")
                // The field's own prompt keeps the system's grey, too faint here, whatever colour it's given.
                .overlay(alignment: .leading) {
                    if search.text.isEmpty { Text("Search").foregroundStyle(.quiet).allowsHitTesting(false).accessibilityHidden(true) }
                }
            if !search.text.isEmpty {
                Button { type("") } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.quiet)
            }
            filters
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        // Wider only once there's something to show, not on focus, so the tabs beside it stay put.
        .frame(width: !search.text.isEmpty || hasFilters ? 280 : 220, height: 32)
        .modifier(BarControl())
        .animation(.easeOut(duration: 0.15), value: search.text.isEmpty)
    }
}

/// How tall the shelf is and what there's room for on the screen it's on.
final class ShelfSize: ObservableObject {
    /// The usual one holds two whole rows of cards. Lower than the least the list for AI would lie over the bar.
    static let usual: CGFloat = 400, least: CGFloat = 340
    @Published var height = usual
    /// How tall the enlarged frame may be.
    @Published var frameRoom = ClipFrameView.tallest
    /// How tall the shelf may be dragged.
    var most: CGFloat = 640

    var frameHeight: CGFloat { height - 2 * ShelfView.edge - ShelfView.barHeight - ShelfView.gap }
    var largeHeight: CGFloat { max(frameRoom, frameHeight) }

    func set(_ wanted: CGFloat) {
        let new = min(max(wanted.rounded(), Self.least), most)
        if new != height { height = new }
    }
}

/// The shelf's free edge, dragged to make it taller or lower; a double click makes it as it was at first.
struct ResizeEdge: View {
    static let height: CGFloat = 9
    let size: ShelfSize
    let settings: AppSettings
    let atTop: Bool
    @StateObject private var active = ViewState(false)

    var body: some View {
        Handle(size: size, settings: settings, atTop: atTop, active: active).frame(height: Self.height)
            .overlay { Capsule().fill(Color.primary.opacity(0.32)).frame(width: 44, height: 4).opacity(active.value ? 1 : 0).animation(.easeOut(duration: 0.15), value: active.value).allowsHitTesting(false) }
            .padding(.horizontal, 26)
            .help("Drag to change the shelf's height. Double-click for the usual one")
    }

    fileprivate struct Handle: NSViewRepresentable {
        let size: ShelfSize, settings: AppSettings, atTop: Bool, active: ViewState<Bool>
        func makeNSView(context: Context) -> Grip { Grip() }
        func updateNSView(_ view: Grip, context: Context) { view.handle = self }
    }

    final class Grip: NSView {
        fileprivate var handle: Handle?
        private var start: (y: CGFloat, height: CGFloat)?
        private var isInside = false
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate], owner: self))
        }

        private func show(_ on: Bool) { if let handle, handle.active.value != on { handle.active.value = on } }
        private func point(_ event: NSEvent) {
            guard start != nil || isUnder(event) else { return }
            NSCursor.resizeUpDown.set()
            show(true)
        }
        override func cursorUpdate(with event: NSEvent) { point(event) }
        override func mouseMoved(with event: NSEvent) { point(event) }
        override func mouseEntered(with event: NSEvent) { isInside = true; point(event) }
        override func mouseExited(with event: NSEvent) {
            isInside = false
            guard start == nil else { return }
            NSCursor.arrow.set()
            show(false)
        }

        override func mouseDown(with event: NSEvent) {
            guard let handle else { return }
            if event.clickCount == 2 {
                handle.size.set(ShelfSize.usual)
                handle.settings.shelfHeight = ShelfSize.usual
                return
            }
            start = (event.locationInWindow.y, handle.size.height)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start, let handle else { return }
            NSCursor.resizeUpDown.set()
            handle.size.set(start.height + (event.locationInWindow.y - start.y) * (handle.atTop ? -1 : 1))
        }

        override func mouseUp(with event: NSEvent) {
            if let start, let handle, handle.size.height != start.height { handle.settings.shelfHeight = handle.size.height }
            start = nil
            if !isInside { NSCursor.arrow.set(); show(false) }
        }
    }
}

/// The frame in its place in the shelf's window, over the shelf: larger, it reaches past the shelf's own edge.
struct FrameLayer: View {
    static let width = ShelfView.edge + ClipFrameView.largeWidth + ShelfView.shadowRoom
    let frame: FrameModel
    let state: ShelfState
    let store: ClipStore
    @ObservedObject var settings: AppSettings
    let actions: FrameActions
    @ObservedObject var size: ShelfSize

    var body: some View {
        let atTop = settings.shelfEdge == .top
        ClipFrameView(frame: frame, ask: frame.ask, state: state, store: store, settings: settings, actions: actions, height: size.frameHeight, largeHeight: size.largeHeight)
            .padding(.leading, ShelfView.edge)
            .padding(atTop ? .top : .bottom, atTop ? ShelfView.edge + ShelfView.barHeight + ShelfView.gap : ShelfView.edge)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: atTop ? .topLeading : .bottomLeading)
    }
}

struct ShelfView: View {
    /// From the shelf's sides to what's in it.
    static let inset: CGFloat = 16
    /// From the shelf's edge to the frame, on the side of the screen's edge.
    static let edge: CGFloat = 12
    static let barHeight: CGFloat = 32, gap: CGFloat = 10
    /// Around the enlarged frame, for its shadow to fade out in.
    static let shadowRoom: CGFloat = 44
    @ObservedObject var state: ShelfState
    @ObservedObject var store: ClipStore
    @ObservedObject var settings: AppSettings
    let frame: FrameModel
    let tone: GlowTone
    @ObservedObject var size: ShelfSize
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var searchFocused: Bool
    @StateObject private var newBoardShown = ViewState(false)
    @StateObject private var editingBoard = ViewState<Pinboard?>(nil)
    /// The pinboard asked to be deleted, waiting for its confirmation.
    @StateObject private var deletingBoard = ViewState<Pinboard?>(nil)
    @StateObject private var askHovering = ViewState(false)
    /// Tab a card is being dragged over: "history" or a pinboard id.
    @StateObject private var dropTarget = ViewState<String?>(nil)

    var body: some View {
        let atTop = settings.shelfEdge == .top
        shelf
            .frame(height: size.height)
            .overlay(alignment: atTop ? .bottom : .top) { ResizeEdge(size: size, settings: settings, atTop: atTop) }
            // Over the cards: the frame, larger, lies over the shelf's middle.
            .overlay(alignment: .bottom) { ShelfNews(news: state.news) { state.onUndoDelete() }.padding(.bottom, 14).padding(.leading, Self.edge + ClipFrameView.width) }
            .frame(maxHeight: .infinity, alignment: atTop ? .top : .bottom)
            .onChange(of: state.focusToken) { searchFocused = true }
            .onChange(of: newBoardShown.value) { syncPinboardForm() }
            .onChange(of: editingBoard.value?.id) { syncPinboardForm() }
            .onChange(of: deletingBoard.value?.id) { syncPinboardForm() }
            .onChange(of: state.newBoardFor?.count) { if state.newBoardFor != nil { newBoardShown.value = true } }
            .onChange(of: dropTarget.value) { CardDragMonitor.shared.hint.show(dropHint) }
    }

    private var shelf: some View {
        VStack(spacing: 0) {
            topBar
                // Over the bar's end (its actions and the last tabs) rather than over the cards.
                .overlay(alignment: .trailing) { ShelfKeysHint(keys: state.heldKeys, translateKey: settings.activeTranslateKey?.display) }
                .padding(.horizontal, Self.inset)
            // Cards run on to the shelf's own edge, whose corners cut them; at the bar they fade.
            CardsGrid(state: state, store: store, settings: settings, marks: frame.marks)
                .padding(.leading, Self.edge + ClipFrameView.width + 5).padding(.trailing, Self.edge - 4)
        }
        .padding(.top, Self.edge)
        .lightRim(cornerRadius: 26, tone: tone)
        .background(ShelfTint())
        .background(GlassBackground(cornerRadius: 26))
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .glassEdge(cornerRadius: 26)
    }

    /// What letting go of the dragged clip here does; nil where it changes nothing.
    private var dropHint: String? {
        guard let target = dropTarget.value, let clip = CardDragMonitor.shared.dragged else { return nil }
        if target == "ai" { return "Ask AI about this" }
        let board = store.pinboards.first { $0.id == clip.pinboardID }
        if target == "history" { return board.map { "Unpin from \($0.name)" } }
        return store.pinboards.first { $0.id.uuidString == target && $0.id != board?.id }.map { "Pin to \($0.name)" }
    }

    // MARK: - Top bar

    /// Ask AI, images and search (with its filters) first, then the pinboard tabs, then actions, bare
    /// symbols until the pointer is over them.
    private var topBar: some View {
        HStack(spacing: 8) {
            if settings.aiEnabled { chatsButton }
            imagesToggle
            searchField
            boardTabs
            Spacer(minLength: 4)
            if store.paused { pausedNote }
            if store.stackMode {
                Label("\(store.stack.count)", systemImage: "square.stack.3d.up.fill")
                    .foregroundStyle(Color.accentColor)
                    .help("Paste stack")
            }
            HStack(spacing: 2) {
                if !store.paused { pauseButton }
                newBoardButton
                shortcutsButton
                appearanceButton
                moreMenu
            }
        }
        .font(.system(size: 13))
        .frame(height: 32)
    }

    private var searchField: some View {
        SearchField(search: state.search, focused: $searchFocused, hasFilters: state.query.hasFilters, type: state.type) { filterMenu }
    }

    private var boardTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                tab(title: "History", icon: "clock.arrow.circlepath", color: nil, tint: .accentColor,
                    selected: state.query.pinboardID == nil, dropOnto: nil) {
                    state.select(board: nil)
                }
                ForEach(store.pinboards) { board in
                    tab(title: board.name, icon: nil, color: board.color, tint: board.color,
                        selected: state.query.pinboardID == board.id, dropOnto: board) {
                        state.select(board: board.id)
                    }
                    .onDrag { PinboardDrag.provider(for: board) }
                    .contextMenu {
                        Button("Edit Pinboard…") { editingBoard.value = board }
                        Button("Delete Pinboard…", role: .destructive) { deletingBoard.value = board }
                    }
                    .popover(isPresented: Binding(get: { editingBoard.value?.id == board.id },
                                                  set: { if !$0 { editingBoard.value = nil } })) {
                        PinboardEditor(board: board) { name, color in
                            var updated = board
                            updated.name = name
                            updated.colorIndex = color
                            store.updatePinboard(updated)
                            editingBoard.value = nil
                        }
                    }
                    .popover(isPresented: Binding(get: { deletingBoard.value?.id == board.id },
                                                  set: { if !$0 { deletingBoard.value = nil } })) {
                        deleteConfirmation(board)
                    }
                }
            }
            .slidingFill(state.query.pinboardID) { FlatFill(shape: Capsule()) }
            // One track for all of them, which holds the picked one.
            .padding(2)
            // A little sunk, so that what stands on the bar and what lies in it differ.
            .background(Capsule().fill(colorScheme == .dark ? Color.white.opacity(0.07) : .shade.opacity(0.07)))
        }
        // More tabs than fit: the track ends round there too, not cut straight through.
        .clipShape(Capsule())
    }

    /// Asks before a pinboard goes: its name, colour and order of clips are lost, its clips stay.
    private func deleteConfirmation(_ board: Pinboard) -> some View {
        let count = store.items.filter { $0.pinboardID == board.id }.count
        return VStack(alignment: .leading, spacing: 10) {
            Text("Delete “\(board.name)”?").font(.system(size: 13, weight: .semibold))
            Text(count == 0 ? "It has no clips." : "Its \(count) clip\(count == 1 ? "" : "s") stay in History.")
                .font(.system(size: 12)).foregroundStyle(.quiet)
            HStack(spacing: 6) {
                Spacer()
                CapsuleButton(title: "Cancel", key: "esc") { deletingBoard.value = nil }
                    .keyboardShortcut(.cancelAction)
                CapsuleButton(title: "Delete", prominent: true) {
                    deletingBoard.value = nil
                    if state.query.pinboardID == board.id { state.select(board: nil) }
                    store.deletePinboard(board)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 260)
    }

    /// While a pinboard popover is open, the shelf lets its keys through (Space, Return…).
    private func syncPinboardForm() {
        if !newBoardShown.value, state.newBoardFor != nil { state.newBoardFor = nil }
        state.pinboardFormOpen = newBoardShown.value || editingBoard.value != nil || deletingBoard.value != nil
    }

    /// The AI window: a new chat, and the earlier ones. First in the bar and named, in the colour of
    /// AI: small among the quiet buttons at the other end it was missed.
    private var chatsButton: some View {
        Button { state.onAskAI() } label: {
            HStack(spacing: 6) {
                AITwinkle(size: 12.5, hovering: askHovering.value, opened: state.opened)
                Text("Ask AI").font(.system(size: 12.5, weight: .semibold))
                if let key = settings.aiHotKey { KeyHint(keys: key.display) }
            }
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: 32)
            .contentShape(Capsule())
            .background(Capsule().fill(Color.brand.opacity(dropTarget.value == "ai" ? 0.24 : 0)))
            .modifier(BarControl())
            .aiFlow(opened: state.opened)
        }
        .buttonStyle(.plain)
        .onHover { askHovering.value = $0 }
        .scaleEffect(dropTarget.value == "ai" ? 1.08 : 1)
        .animation(.spring(response: 0.2, dampingFraction: 0.7), value: dropTarget.value == "ai")
        .help("Ask AI about the cards you chose, or anything\(settings.aiHotKey.map { " (\($0.display))" } ?? ""). Cards can be dropped here")
        .onDrop(of: [ClipDrag.type], isTargeted: Binding(get: { dropTarget.value == "ai" }, set: { dropTarget.value = $0 ? "ai" : (dropTarget.value == "ai" ? nil : dropTarget.value) })) { providers in
            ClipDrag.receive(providers) { id in
                // One of several picked brings them all.
                let picked = state.selectedItems
                state.onOpenChats(picked.contains { $0.id == id } ? picked : [store.item(withID: id)].compactMap { $0 })
            }
        }
    }

    /// Every shortcut at once, as set in Settings; also ? in the shelf.
    private var shortcutsButton: some View {
        Button { state.shortcutsShown.toggle() } label: {
            Image(systemName: "questionmark")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 30, height: 30)
                .modifier(BarControl(plain: true))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.onGlass)
        .help("Shortcuts (?)")
    }

    /// Light ↔ dark for all of PasteClip, the other way from how it looks now.
    private var appearanceButton: some View {
        let dark = colorScheme == .dark
        return Button { settings.appearance = dark ? .light : .dark } label: {
            Image(systemName: dark ? "sun.max" : "moon")
                .frame(width: 30, height: 30)
                .modifier(BarControl(plain: true))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.onGlass)
        .help(dark ? "Light appearance" : "Dark appearance")
    }

    private var pauseButton: some View {
        Button { store.pause() } label: {
            Image(systemName: "pause")
                .frame(width: 30, height: 30)
                .modifier(BarControl(plain: true))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.onGlass)
        .help("Pause Saving" + (settings.pauseHotKey.map { " (\($0.display))" } ?? ""))
        .accessibilityLabel("Pause Saving")
    }

    /// In the place of the pause button: that nothing is saved, for how long still, and the way back.
    private var pausedNote: some View {
        HStack(spacing: 9) {
            TimelineView(.periodic(from: .now, by: 5)) { _ in
                Text(store.pauseLeft.map { "Paused, \($0) min left" } ?? "Paused").font(.system(size: 12.5)).monospacedDigit().foregroundStyle(.onGlass)
            }
            Button { store.resume() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "play.fill").font(.system(size: 10))
                    Text("Resume").font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(.onInk).padding(.horizontal, 13).frame(height: 28)
                .background(FlatFill(shape: Capsule()))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Resume Saving" + (settings.pauseHotKey.map { " (\($0.display))" } ?? ""))
        }
        .lineLimit(1).fixedSize()
        .transition(.opacity)
    }

    private var newBoardButton: some View {
        Button { newBoardShown.value = true } label: {
            Image(systemName: "plus")
                .frame(width: 30, height: 30)
                .modifier(BarControl(plain: true))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.onGlass)
        .help("New Pinboard")
        .popover(isPresented: $newBoardShown.value) {
            PinboardEditor(board: nil) { name, color in
                let board = store.createPinboard(name: name, colorIndex: color)
                if let clips = state.newBoardFor {
                    // Asked for from a clip's menu: the clip goes there, and stays in sight here.
                    clips.compactMap { store.item(withID: $0.id) }.forEach { store.setPinboard($0, board) }
                    state.onTell("Pinned to \(name)")
                } else { state.select(board: board.id) }
                newBoardShown.value = false
            }
        }
    }

    /// A tab. Dropping a card on a pinboard tab moves the clip there; dropping it on History
    /// (`dropOnto` nil) takes it off its pinboard. Dropping a pinboard tab on another moves it there.
    private func tab(title: String, icon: String?, color: Color?, tint: Color, selected: Bool,
                     dropOnto board: Pinboard?, action: @escaping () -> Void) -> some View {
        let key = board?.id.uuidString ?? "history"
        let targeted = dropTarget.value == key
        // Not a Button: a button keeps the mouse-down to itself, so the tab couldn't be dragged.
        return HStack(spacing: 6) {
            if let icon { Image(systemName: icon) }
            if let color {
                // White while a card is over the tab, whose fill is this colour then.
                Circle().fill(targeted ? Color.white : color).frame(width: 8, height: 8)
                    .overlay(Circle().strokeBorder(Color.black.opacity(targeted ? 0 : 0.14), lineWidth: 0.5))
            }
            Text(title).lineLimit(1)
        }
        .padding(.horizontal, 13)
        .frame(height: 28)
        .contentShape(Capsule())
        // Charcoal, as the filled buttons: a blue one drew the eye from the selected card, blue too.
        .foregroundStyle(targeted ? .white : selected ? .onInk : .onGlass)
        .background { if targeted { Capsule().fill(tint) } }
        .slidesWhenPicked(selected)
        .onTapGesture(perform: action)
        .fontWeight(selected ? .semibold : .medium)
        .scaleEffect(targeted ? 1.1 : 1)
        .animation(.spring(response: 0.2, dampingFraction: 0.7), value: targeted)
        .onDrop(of: [ClipDrag.type, PinboardDrag.type], isTargeted: Binding(
            get: { targeted },
            set: { dropTarget.value = $0 ? key : (dropTarget.value == key ? nil : dropTarget.value) }
        )) { providers in
            if PinboardDrag.receive(providers, { id in
                guard let board, let to = store.pinboards.firstIndex(where: { $0.id == board.id }) else { return }
                withAnimation(.snappy(duration: 0.2)) { store.movePinboard(id, to: to) }
            }) { return board != nil }
            state.reorder.end()
            return ClipDrag.receive(providers) { id in
                guard let item = store.item(withID: id) else { return }
                store.setPinboard(item, board)
            }
        }
    }

    private var filterMenu: some View {
        Menu {
            Picker("Type", selection: $state.query.type) {
                ForEach(TypeFilter.allCases) { Text($0.title).tag($0) }
            }
            Picker("App", selection: $state.query.sourceBundleID) {
                Text("All Apps").tag(String?.none)
                ForEach(state.sourceApps) { Text($0.name).tag(String?.some($0.id)) }
            }
            Picker("Date", selection: $state.query.dateRange) {
                ForEach(DateRange.allCases) { Text($0.title).tag($0) }
            }
            if state.query.hasFilters {
                Divider()
                Button("Reset Filters") {
                    state.query.type = .all
                    state.query.sourceBundleID = nil
                    state.query.dateRange = .any
                }
            }
        } label: {
            if state.query.hasFilters {
                Text(filterSummary)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.onInk)
            } else {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.quiet)
                    .frame(width: 22, height: 22)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        // Outside: a menu's label is drawn without its padding and background, which left white words on white.
        .padding(.horizontal, state.query.hasFilters ? 9 : 0)
        .frame(height: 22)
        .background { if state.query.hasFilters { Capsule().fill(.ink) } }
        .help("Filter by type, app or date")
    }

    /// One click (or ⌘I) for images only, and again for everything.
    private var imagesToggle: some View {
        let on = state.query.type == .image
        return Button { state.toggleImagesOnly() } label: {
            HStack(spacing: 6) {
                Image(systemName: on ? "photo.fill" : "photo")
                Text("Images").font(.system(size: 12.5, weight: .medium))
                KeyHint(keys: "⌘I", color: on ? .onInk.opacity(0.75) : .quiet)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .foregroundStyle(on ? Color.onInk : Color.primary)
            .background { if on { Capsule().fill(.ink) } }
            .modifier(BarControl(plain: on))
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: on)
        .help(on ? "Show every type (⌘I)" : "Show only images (⌘I)")
    }

    private var filterSummary: String {
        var parts: [String] = []
        if state.query.type != .all { parts.append(state.query.type.title) }
        if let id = state.query.sourceBundleID { parts.append(state.sourceApps.first { $0.id == id }?.name ?? id) }
        if state.query.dateRange != .any { parts.append(state.query.dateRange.title) }
        return parts.isEmpty ? "Filter" : parts.joined(separator: " · ")
    }

    private var moreMenu: some View {
        Menu {
            Button("New Text Item") { frame.compose() }
                .keyboardShortcut("n")
            if settings.stackEnabled {
                Button(store.stackMode ? "Stop Paste Stack" : "Start Paste Stack") { store.stackMode.toggle() }.disabled(store.paused && !store.stackMode)
            }
            Divider()
            Button("Settings…") { state.onOpenSettings() }
                .keyboardShortcut(",")
            Divider()
            Button("Quit PasteClip") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold))
                .frame(width: 30, height: 30)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(.onGlass)
        // Outside: a menu's own label isn't told of the pointer.
        .modifier(BarControl(plain: true))
    }

}

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
