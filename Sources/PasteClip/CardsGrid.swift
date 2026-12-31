import AppKit
import Combine
import PasteClipCore
import SwiftUI

/// The cards, in rows that scroll up and down, the days of History under headings. AppKit's, with a picture for each card painted
/// away from the main thread: made of SwiftUI's views, each row that came in sight held the main thread for two frames, half of it
/// for the gestures and hover of its cards, and scrolling stuttered.
struct CardsGrid: NSViewRepresentable {
    let state: ShelfState
    let store: ClipStore
    let settings: AppSettings
    let marks: ViewState<Set<UUID>>

    func makeNSView(context: Context) -> CardsScroll { CardsScroll(CardsDocument(state: state, store: store, settings: settings, marks: marks)) }
    func updateNSView(_ view: CardsScroll, context: Context) {}
}

/// Faded where the cards go under the shelf's bar.
final class CardsScroll: NSView {
    let scroll = NSScrollView()
    let cards: CardsDocument
    private let fade = CAGradientLayer()

    init(_ cards: CardsDocument) {
        self.cards = cards
        super.init(frame: .zero)
        wantsLayer = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.horizontalScrollElasticity = .none
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = cards
        scroll.contentView.postsBoundsChangedNotifications = true
        addSubview(scroll)
        (fade.startPoint, fade.endPoint) = (CGPoint(x: 0.5, y: 1), CGPoint(x: 0.5, y: 0))
        fade.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor]
        layer?.mask = fade
        cards.watch(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fade.frame = bounds
        fade.locations = [0, NSNumber(value: ShelfView.gap / max(bounds.height, 1)), 1]
        CATransaction.commit()
        cards.resized()
    }
}

final class CardsDocument: NSView {
    private let state: ShelfState, store: ClipStore, settings: AppSettings, marks: ViewState<Set<UUID>>
    private weak var scroll: NSScrollView?
    private var subscriptions = Set<AnyCancellable>()
    private(set) var plan = GridPlan(groups: [], width: 1, cardHeight: ClipCard.height, leastWidth: ClipCard.leastWidth)
    private var items: [ClipItem] = []
    private var days: [ShelfState.Day] = []

    init(state: ShelfState, store: ClipStore, settings: AppSettings, marks: ViewState<Set<UUID>>) {
        (self.state, self.store, self.settings, self.marks) = (state, store, settings, marks)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        state.cardAt = { [weak self] place in self.flatMap { grid in grid.visible.contains(grid.convert(place, from: nil)) ? grid.plan.index(at: grid.convert(place, from: nil)).flatMap { grid.items[safe: $0]?.id } : nil } }
        state.pressedCard = { [weak self] in self?.pressed?.id }
        registerForDraggedTypes([.init(ClipDrag.type.identifier)])
        // Said before they change: looked at once they have.
        let changes: [AnyPublisher<Void, Never>] = [state.$visible.map { _ in }.eraseToAnyPublisher(), state.$days.map { _ in }.eraseToAnyPublisher(), store.$pinboards.map { _ in }.eraseToAnyPublisher(),
                                                    store.$stack.map { _ in }.eraseToAnyPublisher(), marks.objectWillChange.eraseToAnyPublisher(), settings.$linkPreviews.map { _ in }.eraseToAnyPublisher(), state.opened.map { _ in }.eraseToAnyPublisher()]
        Publishers.MergeMany(changes).receive(on: DispatchQueue.main).sink { [weak self] in self?.reloadSoon() }.store(in: &subscriptions)
        state.selectionModel.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.showSelection() }.store(in: &subscriptions)
        state.selectionModel.$scrollRequest.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.reveal() }.store(in: &subscriptions)
        state.heldKeys.$quickPaste.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.showNumbers() }.store(in: &subscriptions)
        state.reorder.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.showBar() }.store(in: &subscriptions)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Laying out

    fileprivate func watch(_ scroll: NSScrollView) {
        self.scroll = scroll
        NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification, object: scroll.contentView).sink { [weak self] _ in self?.scrolled() }.store(in: &subscriptions)
    }

    private var isDark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    private var scale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }
    /// Of the screen it's on, when a picture can be made in it.
    private var space: CGColorSpace? { (window?.screen ?? NSScreen.main)?.colorSpace?.cgColorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } }
    private var visible: CGRect { scroll?.contentView.bounds ?? .zero }

    private var reloads = false
    /// Several things change together: once for all of them.
    private func reloadSoon() {
        guard !reloads else { return }
        reloads = true
        DispatchQueue.main.async { [weak self] in self?.reload() }
    }

    func reload() {
        reloads = false
        guard let scroll, scroll.contentView.bounds.width > 20 else { return }
        let old = items, width = scroll.contentView.bounds.width
        (items, days, laidWidth) = (state.visible, state.days, width)
        // The same clips in another order (moved on a pinboard) glide to their places.
        let moved = window?.isVisible == true && old.count == items.count && old.map(\.id) != items.map(\.id) && state.query.pinboardID != nil && Set(old.map(\.id)) == Set(items.map(\.id))
        plan = GridPlan(groups: days.map { ($0.clips.count, $0.date != nil) }, width: width, cardHeight: ClipCard.height, leastWidth: ClipCard.leastWidth)
        if state.columns != plan.columns { let columns = plan.columns; DispatchQueue.main.async { [state] in if state.columns != columns { state.columns = columns } } }
        let size = CGSize(width: width, height: max(plan.height, scroll.contentView.bounds.height))
        if frame.size != size { setFrameSize(size) }
        CATransaction.begin()
        if moved { CATransaction.setAnimationDuration(0.22); CATransaction.setAnimationTimingFunction(.init(name: .easeOut)) } else { CATransaction.setDisableActions(true) }
        place(anew: true)
        CATransaction.commit()
        showSelection(); showNumbers()
        // Others may lie under a pointer that hasn't moved.
        DispatchQueue.main.async { [weak self] in self?.pointNow() }
    }

    /// Only as high as before or not: the cards stay as they are.
    fileprivate func resized() {
        guard let scroll, abs(scroll.contentView.bounds.width - laidWidth) < 0.5, !items.isEmpty else { return reload() }
        let size = CGSize(width: laidWidth, height: max(plan.height, scroll.contentView.bounds.height))
        if frame.size != size { setFrameSize(size) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        place(anew: false)
        CATransaction.commit()
    }
    private var laidWidth: CGFloat = 0

    // MARK: - Tiles

    /// One card on screen: its picture, and what lies over it.
    private final class Tile: CALayer {
        var item: ClipItem?
        var index = 0
        /// What was painted, or is being.
        var key = ""
        var waits: Set<AnyCancellable> = []
        var ring: CAShapeLayer?, tick: CALayer?, number: CALayer?
        var work: Operation?
    }
    private var tiles: [UUID: Tile] = [:]
    private var headings: [Int: CALayer] = [:]
    private var painted: [String: CGImage] = [:]
    private var order: [String] = []
    private static let painting: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private func scrolled() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        place(anew: false)
        CATransaction.commit()
        // Cards passing under a still pointer aren't pointed at; the one there when they stop is.
        point(at: nil)
        resting?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.pointNow() }
        resting = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }
    private var resting: DispatchWorkItem?

    /// Puts up the cards in sight and those a little way off, painted before they're scrolled to, and takes down the rest.
    private func place(anew: Bool) {
        let seen = visible, near = plan.cards(from: seen.minY - seen.height * 0.9, to: seen.maxY + seen.height * 0.9).clamped(to: 0..<items.count)
        let kept = Set(near.map { items[$0].id })
        for (id, tile) in tiles where !kept.contains(id) {
            tile.work?.cancel(); tile.removeFromSuperlayer()
            tiles[id] = nil
        }
        let boards = Dictionary(store.pinboards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), stack = Set(store.stack)
        for i in near {
            let item = items[i], isNew = tiles[item.id] == nil
            guard anew || isNew, let place = plan.frame(of: i) else { continue }
            let tile = tiles[item.id] ?? {
                let made = Tile()
                (made.contentsGravity, made.contentsScale) = (.resize, scale)
                tiles[item.id] = made
                layer?.addSublayer(made)
                return made
            }()
            (tile.item, tile.index) = (item, i)
            // Not its frame, which is a point off while it's lifted under the pointer.
            let outer = place.insetBy(dx: -CardLook.room, dy: -CardLook.room), middle = CGPoint(x: outer.midX, y: outer.midY)
            if isNew { CATransaction.begin(); CATransaction.setDisableActions(true); (tile.bounds.size, tile.position) = (outer.size, middle); CATransaction.commit() } else if tile.bounds.size != outer.size || tile.position != middle { (tile.bounds.size, tile.position) = (outer.size, middle) }
            paint(tile, board: item.pinboardID.flatMap { boards[$0] }, inStack: stack.contains(item.id))
            if isNew { dress(tile) }
        }
        if anew { placeHeadings() }
    }

    private func paint(_ tile: Tile, board: Pinboard?, inStack: Bool) {
        guard let item = tile.item else { return }
        var look = CardLook.of(item, store: store, board: board, inStack: inStack, previews: settings.linkPreviews, isMarked: marks.value.contains(item.id), searched: state.query.text, size: plan.card, scale: scale, dark: isDark)
        look.space = space
        let key = Self.key(item, look)
        guard key != tile.key else { return }
        tile.key = key
        tile.work?.cancel()
        // Something still on its way: painted again when it's there.
        tile.waits = []
        for one in CardLook.awaited(item, store: store, previews: settings.linkPreviews) {
            one.receive(on: DispatchQueue.main).sink { [weak self, weak tile] _ in
                guard let self, let tile, let item = tile.item, self.tiles[item.id] === tile else { return }
                self.paint(tile, board: item.pinboardID.flatMap(self.store.pinboard(withID:)), inStack: self.store.stack.contains(item.id))
            }.store(in: &tile.waits)
        }
        if let known = painted[key] { return tile.contents = known }
        if tile.contents == nil { tile.contents = blank }
        let work = BlockOperation()
        work.addExecutionBlock { [weak self, weak work, weak tile] in
            guard work?.isCancelled == false, let image = look.painted() else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.keep(image, key)
                guard let tile, tile.key == key else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                tile.contents = image
                CATransaction.commit()
            }
        }
        // Those in sight first.
        if let place = plan.frame(of: tile.index), place.intersects(visible) { work.queuePriority = .high }
        tile.work = work
        Self.painting.addOperation(work)
    }

    /// All that makes it look different.
    private static func key(_ item: ClipItem, _ look: CardLook) -> String {
        var arrived = ""
        switch look.content {
        case .words(let words, let found, _): arrived = "\(words.hashValue)|\(found.hashValue)"
        case .link(let title, _, _, let icon): arrived = "\(title)|\(icon.map { "\($0.width)" } ?? "")"
        case .picture(let image, _): arrived = image == nil ? "-" : "+"
        case .files(let images, _, _): arrived = images.map { $0.map { "\($0.width)x\($0.height)" } ?? "-" }.joined(separator: ",")
        case .colour(let hex): arrived = hex
        }
        return "\(item.id)|\(look.title)|\(look.time)|\(look.size.width)|\(look.scale)|\(look.dark)|\(look.space.map { $0.hashValue } ?? 0)|\(look.stack != nil)|\(look.mark != nil)|\(look.board?.description ?? "")|\(arrived)"
    }

    private func keep(_ image: CGImage, _ key: String) {
        if painted.updateValue(image, forKey: key) == nil { order.append(key) }
        while order.count > 90 { painted[order.removeFirst()] = nil }
    }

    /// An empty card, until its own is painted.
    private var blank: CGImage? {
        let key = "\(plan.card.width)|\(scale)|\(isDark)"
        if blankKey != key {
            var look = CardLook(palette: CardArt.palette(dark: isDark))
            (look.size, look.scale, look.dark, look.space) = (plan.card, scale, isDark, space)
            (blankKey, blankImage) = (key, look.painted())
        }
        return blankImage
    }
    private var blankKey = "", blankImage: CGImage?

    private func placeHeadings() {
        headings.values.forEach { $0.removeFromSuperlayer() }
        headings = [:]
        for (i, group) in plan.groups.enumerated() {
            guard let y = group.heading, let date = days.filter({ !$0.clips.isEmpty })[safe: i]?.date else { continue }
            let text = CATextLayer()
            text.contentsScale = scale
            var color = NSColor.onGlass.cgColor
            effectiveAppearance.performAsCurrentDrawingAppearance { color = NSColor.onGlass.cgColor }
            text.string = NSAttributedString(string: DayName.of(date).uppercased(), attributes: [.font: NSFont.systemFont(ofSize: 10.5, weight: .semibold), .kern: 0.8, .foregroundColor: NSColor(cgColor: color) ?? .labelColor])
            CATransaction.begin(); CATransaction.setDisableActions(true)
            text.frame = CGRect(x: 9, y: y, width: 300, height: 14)
            layer?.addSublayer(text)
            CATransaction.commit()
            headings[i] = text
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        reloadSoon()
        tiles.values.forEach { $0.ring?.strokeColor = nil }
        DispatchQueue.main.async { [weak self] in self?.showSelection() }
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); tiles.values.forEach { $0.contentsScale = scale }; reloadSoon() }

    // MARK: - Over the cards

    private func dress(_ tile: Tile) { ring(tile, animated: false); number(tile) }

    private func showSelection() { tiles.values.forEach { ring($0, animated: true) } }

    private var accent: CGColor {
        var color = NSColor.controlAccentColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { color = NSColor.controlAccentColor.cgColor }
        return color
    }

    /// The ring round a chosen card, and a tick on each of several.
    private func ring(_ tile: Tile, animated: Bool) {
        guard let item = tile.item else { return }
        let model = state.selectionModel, chosen = model.isSelected(tile.index, id: item.id), several = chosen && model.picked.count > 1
        guard chosen || tile.ring != nil else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.1)
        if !animated { CATransaction.setDisableActions(true) }
        let ring = tile.ring ?? {
            let made = CAShapeLayer()
            (made.fillColor, made.lineWidth, made.opacity) = (nil, 2.5, 0)
            tile.ring = made
            tile.addSublayer(made)
            return made
        }()
        let place = CGRect(origin: .zero, size: tile.bounds.size).insetBy(dx: CardLook.room - 1.75, dy: CardLook.room - 1.75)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ring.path = RoundedRectangle(cornerRadius: ClipCard.cornerRadius + 1.75, style: .continuous).path(in: place).cgPath
        ring.strokeColor = accent
        CATransaction.commit()
        ring.opacity = chosen ? 1 : 0
        if several, tile.tick == nil { tile.tick = badge("tick", on: tile) { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white).frame(width: 20, height: 20).background(Circle().fill(Color.accentColor)).overlay(Circle().strokeBorder(.white, lineWidth: 1.5)) } }
        tile.tick?.opacity = several ? 1 : 0
        CATransaction.commit()
    }

    private func badge(_ key: String, on tile: Tile, @ViewBuilder _ view: () -> some View) -> CALayer? {
        guard let image = CardArt.snapshot("\(key)|\(isDark)", scale: scale, view().environment(\.colorScheme, isDark ? .dark : .light)) else { return nil }
        let made = CALayer(), size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        made.contents = image
        made.frame = CGRect(x: tile.bounds.width - CardLook.room - 7 - size.width, y: tile.bounds.height - CardLook.room - 7 - size.height, width: size.width, height: size.height)
        made.opacity = 0
        tile.addSublayer(made)
        return made
    }

    private func showNumbers() { tiles.values.forEach(number) }

    /// The card's quick-paste key (⌘1…⌘9), only while that modifier is held, so the cards stay clear otherwise.
    private func number(_ tile: Tile) {
        let shows = state.heldKeys.quickPaste && tile.index < 9
        tile.number?.removeFromSuperlayer()
        tile.number = nil
        guard shows else { return }
        let words = "\(settings.quickPasteModifier.symbol)\(tile.index + 1)"
        tile.number = badge("number \(words)", on: tile) {
            Text(words).font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(.onInk).padding(.horizontal, 8).frame(height: 20).background(Capsule().fill(.ink))
        }
        tile.number?.opacity = 1
    }

    // MARK: - Scrolling to the chosen one

    private func reveal() {
        // What is shown may have changed along with it.
        if reloads || items != state.visible { reload() }
        guard let scroll, let place = plan.frame(of: state.selection) else { return }
        let seen = visible, room = max(plan.height - seen.height, 0)
        var y = seen.minY
        if state.selection < min(plan.columns, plan.groups.first?.count ?? 0) { y = 0 } else if place.minY - 14 < y { y = place.minY - 14 } else if place.maxY + 16 > y + seen.height { y = place.maxY + 16 - seen.height }
        y = min(max(y, 0), room)
        guard abs(y - seen.minY) > 0.5 else { return }
        // A held arrow key repeats faster than the animation runs: repeats just jump.
        let repeating = CACurrentMediaTime() - lastMove < 0.15
        lastMove = CACurrentMediaTime()
        let to = NSPoint(x: 0, y: y)
        if state.selectionModel.jumps || repeating || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            scroll.contentView.scroll(to: to)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                (context.duration, context.timingFunction) = (0.14, CAMediaTimingFunction(name: .easeOut))
                scroll.contentView.animator().setBoundsOrigin(to)
            }
        }
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    private var lastMove = 0.0

    // MARK: - The pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited], owner: self))
    }
    override func mouseMoved(with event: NSEvent) { point(at: isUnder(event) ? plan.index(at: convert(event.locationInWindow, from: nil)) : nil) }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { point(at: nil) }

    private func pointNow() {
        guard let window, window.isVisible, let root = window.contentView, CGRect(origin: .zero, size: window.frame.size).contains(window.mouseLocationOutsideOfEventStream) else { return }
        let place = window.mouseLocationOutsideOfEventStream, hit = root.hitTest(root.superview?.convert(place, from: nil) ?? place)
        point(at: hit === self ? plan.index(at: convert(place, from: nil)) : nil)
    }

    private var pointed: UUID?
    /// The card under the pointer rises a little; a drag and the menu are about it.
    private func point(at index: Int?) {
        let id = index.flatMap { items[safe: $0]?.id }
        guard id != pointed else { return }
        lift(pointed, false)
        pointed = id
        lift(id, true)
        state.hoveredCardID = id
        toolTip = index.flatMap { items[safe: $0]?.pinboardID }.flatMap(store.pinboard(withID:)).map { "On \($0.name)" }
    }

    private func lift(_ id: UUID?, _ up: Bool) {
        guard let tile = id.flatMap({ tiles[$0] }), !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        CATransaction.begin(); CATransaction.setAnimationDuration(0.16)
        tile.transform = up ? CATransform3DMakeTranslation(0, -1, 0) : CATransform3DIdentity
        CATransaction.commit()
    }

    private var pressed: (id: UUID, place: NSPoint)?
    override func mouseDown(with event: NSEvent) { pressed = plan.index(at: convert(event.locationInWindow, from: nil)).flatMap { items[safe: $0]?.id }.map { ($0, event.locationInWindow) } }

    /// A single click selects at once; the second of two pastes, without the first having waited for it.
    override func mouseUp(with event: NSEvent) {
        guard let pressed, abs(event.locationInWindow.x - pressed.place.x) + abs(event.locationInWindow.y - pressed.place.y) < 6 else { return self.pressed = nil }
        self.pressed = nil
        // The one that was pressed, wherever it is now: a clip may have come in since.
        guard let item = state.visible.first(where: { $0.id == pressed.id }) else { return }
        if event.clickCount == 2 { return state.onPaste(item, Self.isHeld(settings.plainTextModifier)) }
        if let index = state.visible.firstIndex(where: { $0.id == item.id }) { state.click(index) }
    }

    private static func isHeld(_ key: ModifierKey) -> Bool {
        let flags = NSEvent.modifierFlags
        return switch key { case .command: flags.contains(.command); case .option: flags.contains(.option); case .control: flags.contains(.control); case .shift: flags.contains(.shift) }
    }

    // MARK: - Reordering a pinboard

    private let bar = CALayer()
    /// The insertion bar beside a card while another is dragged over it: on the side the dragged one will take.
    private func showBar() {
        let model = state.reorder
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let target = model.target, model.dragging != target, let index = items.firstIndex(where: { $0.id == target }), let place = plan.frame(of: index) else { return bar.removeFromSuperlayer() }
        let before = (model.draggingIndex ?? Int.max) > index
        (bar.backgroundColor, bar.cornerRadius, bar.zPosition) = (accent, 2, 1)
        bar.frame = CGRect(x: before ? place.minX - 7 : place.maxX + 3, y: place.minY + 6, width: 4, height: place.height - 12)
        if bar.superlayer == nil { layer?.addSublayer(bar) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    /// Only on a pinboard: History keeps its order.
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard state.query.pinboardID != nil, let index = plan.index(at: convert(sender.draggingLocation, from: nil)), let target = items[safe: index]?.id else {
            if let target = state.reorder.target { state.reorder.leave(target) }
            return []
        }
        state.reorder.hover(target)
        return sender.draggingSourceOperationMask.contains(.move) ? .move : sender.draggingSourceOperationMask.contains(.copy) ? .copy : .generic
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { if let target = state.reorder.target { state.reorder.leave(target) } }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let target = state.reorder.target, known = state.reorder.dragging
        state.reorder.end()
        let type = NSPasteboard.PasteboardType(ClipDrag.type.identifier)
        guard let target, let id = known ?? sender.draggingPasteboard.data(forType: type).flatMap({ UUID(uuidString: String(decoding: $0, as: UTF8.self)) }) else { return false }
        store.moveClip(id, to: target)
        return true
    }

    // MARK: - VoiceOver

    private final class Element: NSAccessibilityElement {
        var press: () -> Void = {}
        override func accessibilityPerformPress() -> Bool { press(); return true }
    }

    private func choose(_ id: UUID) { if let index = state.visible.firstIndex(where: { $0.id == id }) { state.click(index); reveal() } }

    override func isAccessibilityElement() -> Bool { false }
    /// The same one for a card each time it's asked, or VoiceOver would lose its place.
    private var elements: [UUID: Element] = [:]
    override func accessibilityChildren() -> [Any]? {
        let old = elements
        elements = [:]
        return items.indices.map { i in
            let item = items[i], element = old[item.id] ?? Element()
            elements[item.id] = element
            element.setAccessibilityRole(.button)
            element.setAccessibilityParent(self)
            element.setAccessibilityLabel([item.title ?? item.secret ?? item.sourceName ?? item.kind.label, item.shownText.map { String($0.prefix(200)) } ?? item.filePaths?.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") ?? "", item.date.formatted(.relative(presentation: .named))].filter { !$0.isEmpty }.joined(separator: ", "))
            element.setAccessibilitySelected(state.selectionModel.isSelected(i, id: item.id))
            if let place = plan.frame(of: i), let window { element.setAccessibilityFrame(window.convertToScreen(convert(place, to: nil))) }
            element.press = { [weak self] in self?.choose(item.id) }
            element.setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Paste") { [weak self] in self?.state.onPaste(item, false); return true },
                                                      NSAccessibilityCustomAction(name: "Actions") { [weak self] in self?.choose(item.id); self?.state.onMenu(); return true }])
            return element
        }
    }
}

private extension Range where Bound == Int {
    func clamped(to limits: Range<Int>) -> Range<Int> { let low = Swift.min(Swift.max(lowerBound, limits.lowerBound), limits.upperBound); return low..<Swift.max(low, Swift.min(upperBound, limits.upperBound)) }
}

/// The day the cards under it were copied.
enum DayName {
    static func of(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: Date())).day, days < 7 { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
