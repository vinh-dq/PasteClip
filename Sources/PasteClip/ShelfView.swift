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

/// Frame of the selected card while the preview popup is open. Kept outside `ShelfState`
/// so that scrolling doesn't redraw the whole shelf.
final class CardFrameTracker: ObservableObject {
    @Published var frame: CGRect?
}

/// Which card is selected. Separate from `ShelfState` so that selecting a card only
/// redraws the card row, not the whole shelf.
final class SelectionModel: ObservableObject {
    /// The card the keyboard is on.
    @Published var index = 0
    /// Clips picked with ⇧ or ⌘, by id. Empty when only the card at `index` is selected.
    @Published private(set) var picked: Set<UUID> = []
    /// Bumped when the row should scroll to the selection (keyboard moves, not clicks).
    @Published private(set) var scrollRequest = 0
    /// Where a ⇧ range starts: the last card selected without ⇧.
    private var anchor = 0

    /// Selects just this card.
    func select(_ index: Int, scroll: Bool) {
        if self.index != index { self.index = index }
        if !picked.isEmpty { picked = [] }
        anchor = index
        if scroll { scrollRequest += 1 }
    }

    /// Brings the selected card into view, keeping what's picked.
    func reveal() { scrollRequest += 1 }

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
    var hoveredCardID: UUID?
    @Published var query = ClipQuery()
    @Published var focusToken = UUID()
    @Published var previewing = false
    @Published var shortcutsShown = false
    @Published var editing = false
    /// Writing a new text clip.
    @Published var composing = false
    /// A text field inside the preview or composer has focus, so typing should reach it.
    @Published var textInputActive = false
    /// The clip whose title is being edited on its card. Keys go to the title field meanwhile.
    @Published var renamingID: UUID?
    /// A pinboard's name is being typed in its popover (new, edit or delete). Keys go there.
    var pinboardFormOpen = false
    /// Saves the text being edited in the popup; set while editing.
    var commitEdit: (() -> Void)?
    /// Moves to the previous (-1) or next (1) file of a clip with several files; set while its
    /// preview shows one.
    var stepFile: ((Int) -> Void)?
    /// Clips matching the query. Recomputed only when the clips or the query change.
    @Published private(set) var visible: [ClipItem] = []
    /// Apps that clips came from, sorted by name.
    @Published private(set) var sourceApps: [SourceApp] = []

    let cardFrame = CardFrameTracker()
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
    /// Copies a clip and closes the shelf, as ⌘C does.
    var onCopy: (ClipItem) -> Void = { _ in }
    /// Pastes several clips together.
    var onPasteMany: ([ClipItem], Bool) -> Void = { _, _ in }
    /// Translates a clip, into the given language or the first one it isn't in.
    var onTranslate: (ClipItem, String?) -> Void = { _, _ in }
    var onOpenSettings: () -> Void = {}
    /// With the clips to ask about, if any.
    var onOpenChats: ([ClipItem]) -> Void = { _ in }
    /// Opens an image clip in the image editor.
    var onEditImage: (ClipItem) -> Void = { _ in }
    /// Floats image clips on the screen.
    var onFloatImages: ([ClipItem]) -> Void = { _ in }
    /// Floats images with their text translated where it is.
    var onTranslateImages: ([ClipItem]) -> Void = { _ in }
    /// Makes a note of the text of clips.
    var onSaveAsNote: ([ClipItem]) -> Void = { _ in }
    /// Opens the card panel over the selected card, with the cursor in its AI field.
    var onAskAI: () -> Void = {}
    /// The card panel is about to open over the selected card, once the card says where it is.
    @Published var panelPending = false
    /// ✦ on the selected card says what it is. Settled when the shelf opens: the words going while
    /// it's open would slide the button beside it under the pointer.
    @Published var showsAIHint = false
    /// How many clips were just deleted, while Undo is offered. Of its own, so only the hint redraws.
    let deletedHint = ViewState(0)
    var onUndoDelete: () -> Void = {}
    /// The card panel is up, about the selected clips.
    var panelOpen = false
    /// The card's translate button: an image is translated where its text is, anything else in the translation panel.
    var onTranslateClip: (ClipItem) -> Void = { _ in }
    private var subscriptions = Set<AnyCancellable>()

    init(store: ClipStore) {
        self.store = store
        store.$items.combineLatest($query)
            .sink { [weak self] items, query in
                guard let self else { return }
                // A clip being read or edited stays the selected one when the row changes: copying
                // from its text adds a clip in front of it, and the edit went with the popup. So does
                // saving an answer from the card panel.
                let current = self.panelOpen || (self.previewing && !self.composing) ? self.selectedItem?.id : nil
                let found = query.apply(items, index: self.searchIndex)
                // Another letter often finds the same clips: the row needn't be drawn again for it.
                if found != self.visible { self.visible = found }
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
            .sink { [weak self] _ in self?.selectionModel.clearPicks() }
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
        selectionModel.extend(to: min(max(selection + delta, 0), visible.count - 1), in: visible, scroll: true)
        if editing { editing = false }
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
        if editing { editing = false }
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
        if editing { editing = false }
        if renamingID != nil, renamingID != visible[safe: index]?.id { renamingID = nil }
    }

    /// Edits the title on the card itself.
    func startRenaming(_ index: Int) {
        guard let item = visible[safe: index] else { return }
        if previewing { closePreview() }
        selectionModel.select(index, scroll: false)
        renamingID = item.id
    }

    /// Steps through History and each pinboard.
    func cycleBoard(_ delta: Int) {
        let ids: [UUID?] = [nil] + store.pinboards.map(\.id)
        let current = ids.firstIndex(of: query.pinboardID) ?? 0
        query.pinboardID = ids[(current + delta + ids.count) % ids.count]
        selection = 0
    }

    func select(board: UUID?) {
        query.pinboardID = board
        selection = 0
        choseCard = false
    }

    /// Shows only images, or every type again.
    func toggleImagesOnly() {
        query.type = query.type == .image ? .all : .image
    }

    func togglePreview() {
        if previewing { closePreview() } else if selectedItem != nil { previewing = true }
    }

    func startComposing() {
        previewing = false
        editing = false
        composing = true
    }

    func closePreview() {
        cardFrame.frame = nil
        previewing = false
        editing = false
        composing = false
        textInputActive = false
        renamingID = nil
        commitEdit = nil
    }

    func reset() {
        reorder.end()
        clearQuery()
        selection = 0
        choseCard = false
        closePreview()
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

struct ShelfView: View {
    /// From the shelf's sides to what's in it.
    static let inset: CGFloat = 22
    @ObservedObject var state: ShelfState
    @ObservedObject var store: ClipStore
    @ObservedObject var settings: AppSettings
    let tone: GlowTone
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
        VStack(spacing: 12) {
            topBar
                // Over the bar's end (its actions and the last tabs) rather than over the cards.
                .overlay(alignment: .trailing) {
                    ShelfKeysHint(keys: state.heldKeys, selection: state.selectionModel,
                                  translateKey: settings.activeTranslateKey?.display)
                }
            Group {
                if state.composing {
                    ComposeView(state: state, store: store)
                } else {
                    CardsRow(state: state, selection: state.selectionModel, store: store, settings: settings)
                        .overlay(alignment: .bottom) {
                            DeletedHint(count: state.deletedHint, selection: state.selectionModel, undo: { state.onUndoDelete() })
                        }
                }
            }
            .transition(.opacity)
        }
        .padding(.horizontal, Self.inset)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .lightRim(cornerRadius: 26, tone: tone)
        .background(ShelfTint())
        .background(GlassBackground(cornerRadius: 26).ignoresSafeArea())
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .glassEdge(cornerRadius: 26)
        .onChange(of: state.focusToken) { searchFocused = true }
        .onChange(of: newBoardShown.value) { syncPinboardForm() }
        .onChange(of: editingBoard.value?.id) { syncPinboardForm() }
        .onChange(of: deletingBoard.value?.id) { syncPinboardForm() }
        .onChange(of: state.query) { state.selection = 0 }
        .onChange(of: dropTarget.value) { CardDragMonitor.shared.hint.show(dropHint) }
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
            if store.paused {
                Label("Paused", systemImage: "pause.circle.fill").foregroundStyle(.orange)
            }
            if store.stackMode {
                Label("\(store.stack.count)", systemImage: "square.stack.3d.up.fill")
                    .foregroundStyle(Color.accentColor)
                    .help("Paste stack")
            }
            HStack(spacing: 2) {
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
        state.pinboardFormOpen = newBoardShown.value || editingBoard.value != nil || deletingBoard.value != nil
    }

    /// The AI window: a new chat, and the earlier ones. First in the bar and named, in the colour of
    /// AI: small among the quiet buttons at the other end it was missed.
    private var chatsButton: some View {
        Button { state.onOpenChats(state.chosenItems) } label: {
            HStack(spacing: 6) {
                AITwinkle(size: 12.5, hovering: askHovering.value, opened: state.opened)
                Text("Ask AI").font(.system(size: 12.5, weight: .semibold))
                if let key = settings.aiHotKey { KeyHint(keys: key.display) }
            }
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
                state.select(board: board.id)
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
            Button("New Text Item") { state.startComposing() }
                .keyboardShortcut("n")
            if settings.stackEnabled { Button(store.stackMode ? "Stop Paste Stack" : "Start Paste Stack") { store.stackMode.toggle() } }
            Divider()
            Button(store.paused ? "Resume Capturing" : "Pause Capturing") { store.paused.toggle() }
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

/// Writes a new text clip. It lands in the current pinboard when one is selected. Looks like the
/// preview while editing: the text on a soft sheet ringed in the accent colour, the name in a capsule.
struct ComposeView: View {
    @ObservedObject var state: ShelfState
    let store: ClipStore
    @FocusState private var focused: Bool
    @StateObject private var title = ViewState("")
    @StateObject private var text = ViewState("")

    private var isEmpty: Bool { text.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(spacing: 14) {
            TextEditor(text: $text.value)
                .font(.system(size: 13))
                .lineSpacing(2)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .padding(12)
                .focused($focused)
                .background(Color(nsColor: .textBackgroundColor).opacity(0.72))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 1.4))
            VStack(alignment: .leading, spacing: 10) {
                TextField("Name this clip", text: $title.value)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Capsule().fill(Color(nsColor: .windowBackgroundColor).opacity(0.7)))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
                Text(destination)
                    .font(.system(size: 11))
                    .foregroundStyle(.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                HStack(spacing: 6) {
                    CapsuleButton(title: "Discard", key: "⌥esc", help: "Discard (⌥Esc)") { state.closePreview() }
                    Spacer()
                    CapsuleButton(title: "Save", key: "esc", prominent: true, help: "Save (Esc or ⌘S)", action: save)
                        .keyboardShortcut("s", modifiers: .command)
                        .disabled(isEmpty)
                }
            }
            .frame(width: 250)
        }
        .onAppear {
            focused = true
            state.textInputActive = true
            state.commitEdit = save
        }
    }

    private var destination: String {
        if let id = state.query.pinboardID, let board = store.pinboard(withID: id) { return "Saved to \(board.name)." }
        return "Saved to History, ready to paste like anything you copied."
    }

    /// Saves the clip, or just closes when nothing was written.
    private func save() {
        guard !isEmpty else { return state.closePreview() }
        let t = title.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let item = store.addText(text.value, title: t.isEmpty ? nil : t) else { return }
        if let id = state.query.pinboardID, let board = store.pinboard(withID: id) {
            store.setPinboard(item, board)
        }
        state.closePreview()
        state.selection = 0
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
