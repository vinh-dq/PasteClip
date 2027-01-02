import AppKit
import Combine
import PasteClipCore
import SwiftUI
import UserNotifications

/// The timer widget on the screen's bottom edge, beside the Dock: its window, the once-a-second
/// tick, and what happens when a task falls due (sound, notification, the bar opening on it).
final class TimerController {
    let store: TimerStore
    let settings: AppSettings
    private let model = TimerModel()
    private var panel: NotesPanel?
    private var ticker: Timer?
    private var subscriptions = Set<AnyCancellable>()
    /// Tasks already announced, so a due task is told once; snoozing a task makes it eligible again.
    private var announced = Set<UUID>()
    private var clickMonitor: Any?
    private var pointerMonitors: [Any] = []
    private var shownMinutes: [UUID: Int] = [:]
    private var shownDue = Set<UUID>()
    private var appObserver: NSObjectProtocol?
    /// While the widget is dragged: where the pointer and the window were when it started.
    private var moveStart: (mouse: NSPoint, origin: NSPoint)?

    init(store: TimerStore, settings: AppSettings) {
        self.store = store
        self.settings = settings

        let layout: [AnyPublisher<Void, Never>] = [
            settings.$timerEnabled.map { _ in }.eraseToAnyPublisher(),
            settings.$hideDuringScreenSharing.map { _ in }.eraseToAnyPublisher(),
            settings.$timerScale.map { _ in }.eraseToAnyPublisher(),
            settings.$timerMaxVisible.map { _ in }.eraseToAnyPublisher(),
            settings.$timerVertical.map { _ in }.eraseToAnyPublisher(),
            settings.$timerPosition.map { _ in }.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).map { _ in }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(layout)
            .debounce(for: .milliseconds(60), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.sync() }
            .store(in: &subscriptions)
        // The window is as big as the widget, so the rest of the screen stays clickable.
        Publishers.MergeMany([
            store.$tasks.map { _ in }.eraseToAnyPublisher(),
            model.$open.map { _ in }.eraseToAnyPublisher(),
            model.$adding.map { _ in }.eraseToAnyPublisher(),
            model.$morePinned.map { _ in }.eraseToAnyPublisher(),
        ])
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in self?.refit(); self?.syncKeyboard(); self?.syncTicker(); self?.refreshTip() }
        .store(in: &subscriptions)
        model.$editingEnd.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncKeyboard() }
            .store(in: &subscriptions)
    }

    func start() { sync() }
    func flush() { store.flush() }

    // MARK: Window

    /// Over other apps and the Dock, but under the shelf and PasteClip's other panels: at their level
    /// the rings lay over the cards.
    private static let level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)

    private func sync() {
        guard settings.timerEnabled else {
            panel?.orderOut(nil)
            panel = nil
            ticker?.invalidate(); ticker = nil
            morePanel?.orderOut(nil)
            removeCollapseWatchers()
            return
        }
        installCollapseWatchers()
        loadAnchor()
        if panel == nil {
            let panel = NotesPanel(size: NSSize(width: 200, height: 120), allowsKey: false, fullScreen: false)
            panel.level = Self.level
            panel.hasShadow = false
            panel.onEscape = { [weak self] in self?.escape() }
            panel.contentView = HostingView(rootView: TimerRoot(store: store, model: model, settings: settings, actions: actions))
            NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: panel, queue: .main) { [weak self] _ in
                self?.model.windowKey = true
            }
            NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
                self?.model.windowKey = false
                self?.lostKeyboard()
            }
            self.panel = panel
        }
        panel?.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
        refit()
        panel?.orderFrontRegardless()
        syncTicker()
    }

    // MARK: Position

    /// Where the widget is held: the x of the edge it grows away from (its left edge, or its right edge
    /// when it sits on the right half of a screen and opens to the left), and the bottom y.
    private var anchor: NSPoint?
    private var anchorRight = false
    /// A vertical column hangs below its "+" (upper half of the screen) instead of standing on it. It is decided
    /// when the widget is placed and kept, so adding or finishing a task never flips the column.
    private var growDown = false

    private var scale: CGFloat { CGFloat(settings.timerScale) }
    private var vertical: Bool { settings.timerVertical }
    private let slot = TimerWidget.slot
    private let edgePad = TimerWidget.edgePad

    private func loadAnchor() {
        let p = settings.timerPosition
        guard p.count >= 2 else { anchor = nil; anchorRight = false; growDown = false; return }
        anchor = NSPoint(x: p[0], y: p[1])
        anchorRight = p.count > 2 && p[2] > 0
        if p.count > 3 {
            growDown = p[3] > 0
        } else {
            // A position saved before columns existed: the half of the screen the "+" is on decides.
            growDown = plusMidY(p[1]) > screen(containing: NSPoint(x: p[0] + (anchorRight ? -20 : 20), y: p[1] + 20)).frame.midY
        }
    }

    /// The anchor's y is the bottom of the "+" slot less the edge gap, in a row and in a column that grows up.
    private func plusMidY(_ y: CGFloat) -> CGFloat { y + (edgePad + slot / 2) * scale }

    private var layoutNow: (shown: [TimerTask], hidden: Int, rest: [TimerTask]) {
        TimerLayout.visible(store.tasks, limit: settings.timerMaxVisible, byRemaining: settings.timerSortByRemaining, pinned: model.open)
    }

    /// A column's height, "+" and chip included, and the room kept for the tallest one the limit allows
    /// (the window is that tall and never changes, whatever the number of tasks).
    private func columnHeight() -> CGFloat {
        let l = layoutNow
        return (edgePad + CGFloat(1 + l.shown.count + (l.hidden > 0 ? 1 : 0)) * slot) * scale
    }
    /// Not scaled, and a row to spare: the column is laid out at full size and only drawn smaller, so a window as
    /// tall as the scaled column would be shorter than the layout, and the rows at the "+" end would fall outside it.
    /// Drawn larger than full size, it needs that much more.
    private func columnRoom() -> CGFloat { (edgePad + CGFloat(settings.timerMaxVisible + 3) * slot) * max(1, scale) }
    /// Distance from the anchor's y to the "+" end when the column hangs down: the "+" slot plus both edge gaps.
    private var flip: CGFloat { (slot + edgePad * 2) * scale }

    /// The widget's own width (what shows, not the room the pill may be stretched into).
    private func widgetWidth(open: Bool) -> CGFloat {
        let ring = slot
        let layout = layoutNow
        var width: CGFloat = vertical ? ring : ring + CGFloat(layout.shown.count + (layout.hidden > 0 ? 1 : 0)) * ring
        if open {
            let due = !model.adding && (model.open.flatMap(store.task)?.isDue() ?? false)
            if due, !vertical {
                // The popup sits above the rings, so the widget is as wide as the wider of the two.
                width = max(width, TimerWidget.duePopupWidth + TimerWidget.ringPad)
            } else {
                width += (model.adding ? TimerWidget.pillWidthAdding : due ? TimerWidget.pillWidthDue : TimerWidget.pillWidth) + TimerWidget.ringPad
            }
        }
        return width * scale
    }

    /// Where the widget is on screen, for knowing when the pointer is on it. A column that has its pill open
    /// also has the pill's row (`hitRects`), so the empty rows beside the column never take a click.
    /// A row whose open task has run out shows its popup above the rings.
    private var duePopupOpen: Bool {
        !vertical && !model.adding && (model.open.flatMap(store.task)?.isDue() ?? false)
    }

    private var contentRect = NSRect.zero
    private var hitRects: [NSRect] = []

    /// A column's row `k` slots from its "+" (0 is the "+" itself), in screen coordinates.
    private func rowRect(_ k: Int) -> NSRect {
        let y = growDown ? contentRect.maxY - (edgePad + CGFloat(k + 1) * slot) * scale
                         : contentRect.minY + (edgePad + CGFloat(k) * slot) * scale
        return NSRect(x: contentRect.minX, y: y, width: contentRect.width, height: slot * scale)
    }

    /// The row the open pill sits in (the "+" while adding, else the open task's ring).
    private func pillRow() -> Int? {
        guard model.barVisible else { return nil }
        if model.adding { return 0 }
        guard let id = model.open, let i = layoutNow.shown.firstIndex(where: { $0.id == id }) else { return nil }
        return i + 1
    }

    private func screen(containing point: NSPoint) -> NSScreen {
        NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    /// The window is wide enough for the open bar and never changes size, so opening, folding, adding or
    /// removing a task can't make it flash; the widget sits at one side of it, and the window takes the mouse
    /// only while the pointer is on the widget (`updatePointer`).
    /// Room kept under the widget inside the window so the pill's shadow fades out fully before the window edge clips it.
    private var bottomRoom: CGFloat { vertical && growDown ? 0 : room }
    /// The same room on the side the widget is anchored to (and on top when the column hangs down).
    /// A row on the top half of the screen: its popup and tooltip open below it.
    private var top: Bool { !vertical && growDown }
    /// Where the rings' row starts: its bottom edge.
    private func rowBase(_ panel: NSPanel) -> CGFloat { top ? contentRect.minY : panel.frame.minY + bottomRoom }
    /// Lowest the row's bottom may be above the top edge: the rings and the gap above them.
    private var topLimit: CGFloat { (TimerWidget.slot + 2 * TimerWidget.edgePad) * scale }
    private var room: CGFloat { TimerWidget.shadowRoom * scale }

    private func refit() {
        // The main display, not `NSScreen.main`, which is the one with the window taking keys: a widget
        // never moved would jump to whichever screen was being worked on.
        guard let panel, let main = NSScreen.screens.first else { return }
        // A row has room above for the popup of a task that has run out; the window takes the mouse only where the widget is.
        let rowHeight = 76 * scale
        let popupRoom = (TimerWidget.barHeight + TimerWidget.duePopupGap) * scale
        let h = top ? (TimerWidget.edgePad + TimerWidget.slot + TimerWidget.duePopupGap + TimerWidget.barHeight + 2 * TimerWidget.shadowRoom) * scale
                    : (vertical ? columnRoom() : rowHeight + popupRoom) + room
        let content = widgetWidth(open: model.barVisible)
        let a = anchor ?? NSPoint(x: main.visibleFrame.minX + 12, y: main.visibleFrame.minY)
        let screen = screen(containing: NSPoint(x: a.x + (anchorRight ? -20 : 20), y: a.y + 20))
        let f = screen.frame
        var left = anchorRight ? a.x - content : a.x
        left = min(max(left, f.minX), max(f.minX, f.maxX - content))
        let y: CGFloat
        var windowY: CGFloat
        if vertical {
            let hc = columnHeight()
            y = clampColumnY(a.y, height: hc, down: growDown, screen: screen)
            // The window is the tallest column; it is held at the "+" end, which is also where the widget is aligned.
            windowY = growDown ? y + flip - h + room : y - room
            let colW = slot * scale
            let colLeft = anchorRight ? left + content - colW : left
            contentRect = NSRect(x: colLeft, y: growDown ? y + flip - hc : y, width: colW, height: hc)
            hitRects = [contentRect]
            if let k = pillRow() {
                var r = rowRect(k)
                r.size.width = content
                if anchorRight { r.origin.x = left }
                hitRects.append(r)
            }
        } else {
            // Only the rings have to fit under the top edge (4 pt apart, as at the bottom).
            y = min(max(a.y, f.minY), max(f.minY, screen.visibleFrame.maxY - topLimit))
            // On the top half the window hangs from the rings: its spare room is below them, for the popup.
            windowY = top ? y + (TimerWidget.slot + 2 * TimerWidget.edgePad + TimerWidget.shadowRoom) * scale - h : y - room
            contentRect = NSRect(x: left, y: y, width: content, height: rowHeight)
            hitRects = [contentRect]
            if duePopupOpen {
                hitRects.append(top ? NSRect(x: left, y: y - popupRoom, width: content, height: popupRoom)
                                    : NSRect(x: left, y: contentRect.maxY, width: content, height: popupRoom))
            }
        }
        if model.rightSide != anchorRight { model.rightSide = anchorRight }
        if model.growDown != growDown { model.growDown = growDown }
        let width = min(f.width, 1500)
        let frame = NSRect(x: anchorRight ? left + content + room - width - room : left - room, y: windowY, width: width + room, height: h)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        updatePointer()
        updateMore()
    }

    // MARK: Hidden timers

    private var morePanel: NotesPanel?
    private var moreOver = false
    private var moreHide: DispatchWorkItem?

    /// The pointer is on the "+N" chip or on its list. Leaving waits a beat, so crossing from one to the other doesn't blink it.
    private func hoverMore(_ on: Bool) {
        moreOver = on
        moreHide?.cancel()
        if on { updateMore(); return }
        let work = DispatchWorkItem { [weak self] in self?.updateMore() }
        moreHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func toggleMore() {
        model.open = nil
        model.adding = false
        model.morePinned.toggle()
    }

    /// Shows the list of the timers past the limit above the chip while it is pointed at or pinned open.
    private func updateMore() {
        let rest = layoutNow.hidden
        if rest == 0, model.morePinned { model.morePinned = false }
        guard let panel, settings.timerEnabled, rest > 0, moveStart == nil, model.morePinned || moreOver else {
            morePanel?.orderOut(nil)
            return
        }
        if morePanel == nil {
            let p = NotesPanel(size: NSSize(width: 312, height: 100), allowsKey: false, fullScreen: false)
            p.level = Self.level
            p.hasShadow = false
            p.contentView = HostingView(rootView: TimerMoreList(store: store, model: model, settings: settings, actions: actions))
            morePanel = p
        }
        guard let more = morePanel, let hosting = more.contentView else { return }
        more.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let ring = slot * scale
        let shown = min(store.tasks.count, settings.timerMaxVisible)
        if vertical {
            // Beside the chip's row, on the side the pill opens to; its own 10 pt margin overlaps the column's gap.
            let row = rowRect(shown + 1)
            let screen = screen(containing: NSPoint(x: row.midX, y: row.midY))
            let x = anchorRight ? row.minX + 4 - size.width : row.maxX - 4
            let vis = screen.visibleFrame
            let y = min(max(row.midY - size.height / 2, vis.minY + 4), max(vis.minY + 4, vis.maxY - size.height - 4))
            more.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
            more.orderFrontRegardless()
            return
        }
        // The chip is the widget's (shown + 1)th slot (after the "+" and the rings), counted from the edge it grows from.
        let offset = ring * CGFloat(shown + 1) + ring / 2
        let center = anchorRight ? contentRect.maxX - offset : contentRect.minX + offset
        let screen = screen(containing: NSPoint(x: center, y: panel.frame.minY))
        let x = min(max(center - size.width / 2, screen.frame.minX + 4), screen.frame.maxX - size.width - 4)
        // Below a row near the top of the screen, as its popup and tip are.
        let y = top ? max(contentRect.minY - 4 * scale - size.height, screen.frame.minY + 4)
                    : min(rowBase(panel) + 60 * scale, screen.visibleFrame.maxY - size.height)
        more.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        more.orderFrontRegardless()
    }

    /// Lets clicks through to what is under the empty part of the window; only the widget takes the mouse.
    private func updatePointer() {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        let inside = hitRects.contains { $0.insetBy(dx: -8, dy: -8).contains(mouse) }
        let busy = moveStart != nil || model.adding || model.editingEnd || (NSEvent.pressedMouseButtons != 0 && !panel.ignoresMouseEvents)
        let ignore = !(inside || busy)
        if panel.ignoresMouseEvents != ignore { panel.ignoresMouseEvents = ignore }
        if ignore, hoveredRing != nil { hoverRing(nil) }
    }

    private func moved() {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        if moveStart == nil {
            // The bar folds while the widget is carried, so it is the rings that are placed.
            collapse()
            let a = anchor ?? NSPoint(x: panel.frame.minX + room, y: panel.frame.minY + bottomRoom)
            moveStart = (mouse, a)
            if anchor == nil { anchor = a }
        }
        guard let start = moveStart else { return }
        let screen = screen(containing: mouse)
        let cw = widgetWidth(open: false)
        var a = NSPoint(x: start.origin.x + mouse.x - start.mouse.x, y: start.origin.y + mouse.y - start.mouse.y)
        if vertical {
            // The half of the screen the "+" is on decides the direction; if that side has no room for the column,
            // the other side does. The "+" stays where it is, so the flip moves nothing under the pointer.
            let hc = columnHeight()
            var down = plusMidY(a.y) > screen.frame.midY
            let fitsUp = a.y + hc <= screen.visibleFrame.maxY
            let fitsDown = a.y + flip - hc >= screen.frame.minY
            if down, !fitsDown, fitsUp { down = false } else if !down, !fitsUp, fitsDown { down = true }
            growDown = down
            a.y = clampColumnY(a.y, height: hc, down: down, screen: screen)
        } else {
            a.y = min(max(a.y, screen.frame.minY), screen.visibleFrame.maxY - topLimit)
            growDown = plusMidY(a.y) > screen.frame.midY
        }
        // Which half of the screen the rings are on decides which way it opens.
        let center = anchorRight ? a.x - cw / 2 : a.x + cw / 2
        let right = center > screen.frame.midX
        if right != anchorRight { a.x += right ? cw : -cw; moveStart = (mouse, a) }
        anchorRight = right
        anchor = a
        refit()
    }

    /// Keeps a column on its screen: standing on its "+" it needs room above, hanging from it, room below.
    private func clampColumnY(_ y: CGFloat, height: CGFloat, down: Bool, screen: NSScreen) -> CGFloat {
        let lo = down ? screen.frame.minY + height - flip : screen.frame.minY
        let hi = down ? screen.visibleFrame.maxY - flip : screen.visibleFrame.maxY - height
        return min(max(y, lo), max(lo, hi))
    }

    private func moveEnded() {
        guard moveStart != nil, let a = anchor else { return }
        moveStart = nil
        let f = screen(containing: NSEvent.mouseLocation).frame
        let x = min(max(a.x, f.minX), f.maxX)
        anchor = NSPoint(x: x, y: a.y)
        settings.timerPosition = [Double(x), Double(a.y), anchorRight ? 1 : 0, growDown ? 1 : 0]
    }

    // MARK: Name tip

    private var tipPanel: NotesPanel?
    private var tipHide: DispatchWorkItem?
    private var hoveredRing: UUID?

    /// The pill opening or closing on the ring under the pointer shows or hides its tip.
    private func refreshTip() {
        if let id = hoveredRing { hoverRing(id) }
    }

    /// The name and end time of the ring under the pointer, above it (beside it in a column), in a window that takes no mouse.
    private func hoverRing(_ id: UUID?) {
        tipHide?.cancel()
        hoveredRing = id
        guard let id, let task = store.task(id), let panel else {
            // A beat of grace, so crossing from one ring to the next moves the tip instead of blinking it.
            let work = DispatchWorkItem { [weak self] in self?.tipPanel?.orderOut(nil) }
            tipHide = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
            return
        }
        if tipPanel == nil {
            let tip = NotesPanel(size: NSSize(width: 200, height: 50), allowsKey: false, fullScreen: false)
            tip.level = Self.level
            tip.hasShadow = false
            tip.ignoresMouseEvents = true
            self.tipPanel = tip
        }
        guard let tip = tipPanel else { return }
        // In a column the pill opens beside its own ring and already says when it ends.
        if vertical, model.barVisible, !model.adding, model.open == id { tip.orderOut(nil); return }
        // In a row, the popup above the ring of a task that has run out already says its name.
        if duePopupOpen, model.open == id { tip.orderOut(nil); return }
        tip.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
        let hosting = NSHostingView(rootView: TimerTip(name: task.name, end: task.endsAt, light: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua))
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        tip.contentView = hosting
        let mouse = NSEvent.mouseLocation
        let screen = screen(containing: mouse)
        if vertical, let i = layoutNow.shown.firstIndex(where: { $0.id == id }) {
            // Beside the ring, on the side the pill opens to, centred on its row.
            let row = rowRect(i + 1)
            let x = anchorRight ? row.minX + 4 - size.width : row.maxX - 4
            let vis = screen.visibleFrame
            let y = min(max(row.midY - size.height / 2, vis.minY + 4), max(vis.minY + 4, vis.maxY - size.height - 4))
            tip.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
            tip.orderFrontRegardless()
            return
        }
        let x = min(max(mouse.x - size.width / 2, screen.frame.minX + 4), screen.frame.maxX - size.width - 4)
        let y = top ? max(contentRect.minY - 2 * scale - size.height, screen.frame.minY + 4)
                    : min(rowBase(panel) + 58 * scale, screen.frame.maxY - size.height)
        tip.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        tip.orderFrontRegardless()
    }

    // MARK: Folding

    /// Clicking in another app, or switching to one, folds the bar back to the rings, so it never
    /// stays over the work.
    private func installCollapseWatchers() {
        if pointerMonitors.isEmpty {
            let handler: (NSEvent) -> Void = { [weak self] _ in self?.updatePointer() }
            if let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved], handler: handler) { pointerMonitors.append(global) }
            if let local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { event in handler(event); return event }) {
                pointerMonitors.append(local)
            }
        }
        if clickMonitor == nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                self?.collapse()
            }
        }
        if appObserver == nil {
            appObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                    // A click on a timer's notification brings PasteClip itself to the front, and opens that timer.
                    if (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication) != .current { self?.collapse() }
                }
        }
    }

    private func removeCollapseWatchers() {
        pointerMonitors.forEach(NSEvent.removeMonitor)
        pointerMonitors = []
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let appObserver { NSWorkspace.shared.notificationCenter.removeObserver(appObserver) }
        clickMonitor = nil
        appObserver = nil
    }

    private func collapse() {
        guard model.barVisible || model.editingEnd || model.morePinned else { return }
        model.morePinned = false
        model.editingEnd = false
        model.adding = false
        model.draft = ""
        model.open = nil
    }

    // MARK: Keyboard

    /// The panel takes keys only while a name or a time is being typed, and without bringing PasteClip forward.
    private func syncKeyboard() {
        guard let panel else { return }
        let typing = model.adding || model.editingEnd
        panel.allowsKey = typing
        if typing { panel.makeKey() }
    }

    private func lostKeyboard() {
        if model.editingEnd { model.editingEnd = false }
        if model.adding, model.draft.trimmingCharacters(in: .whitespaces).isEmpty { model.adding = false }
    }

    private func escape() {
        if model.editingEnd { model.editingEnd = false } else if model.adding { model.adding = false } else { model.open = nil }
    }

    /// Opens the first task that has run out, as clicking its ring does.
    func openDue(_ id: String? = nil) {
        guard let task = store.tasks.first(where: { $0.isDue() && (id == nil || $0.id.uuidString == id) }) else { return }
        model.adding = false
        model.open = task.id
    }

    /// The shortcut: opens the bar ready for a new task.
    func beginAdd() {
        guard settings.timerEnabled else { return }
        sync()
        model.editingEnd = false
        model.draft = ""
        model.addMinutes = 1
        model.adding = true
    }

    // MARK: Actions

    private lazy var actions = TimerActions(
        add: { [weak self] in self?.addFromDraft() },
        finish: { [weak self] id, outcome in self?.finish(id, outcome) },
        snooze: { [weak self] id in
            self?.forget(id)
            self?.store.snooze(id)
        },
        setMinutes: { [weak self] id, minutes in
            self?.forget(id)
            self?.store.setRemaining(id, minutes: minutes)
        },
        setEnd: { [weak self] id, text in
            guard let self, let end = TimerMath.parseClock(text) else { return false }
            let ok = store.setEnd(id, to: end)
            if ok { forget(id) }
            return ok
        },
        moved: { [weak self] in self?.moved() },
        moveEnded: { [weak self] in self?.moveEnded() },
        hover: { [weak self] id in self?.hoverRing(id) },
        hoverMore: { [weak self] on in self?.hoverMore(on) },
        toggleMore: { [weak self] in self?.toggleMore() })

    private func addFromDraft() {
        let task = store.add(name: model.draft, minutes: model.addMinutes)
        model.adding = false
        model.draft = ""
        model.open = task.id
        requestNotificationsOnce()
    }

    private func finish(_ id: UUID, _ outcome: TimerOutcome) {
        store.finish(id, as: outcome)
        forget(id)
        if model.open == id { model.open = nil }
    }

    /// Answered: it may be told again, and its notification goes.
    private func forget(_ id: UUID) {
        announced.remove(id)
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id.uuidString])
    }

    // MARK: Ticking

    private func syncTicker() {
        guard settings.timerEnabled, !store.tasks.isEmpty else {
            ticker?.invalidate(); ticker = nil
            return
        }
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
        tick()
    }

    private func tick() {
        let now = Date()
        // The widget is redrawn only when something on it changes: a minute number, or any second of a task
        // that is under two minutes (it turns red at one), when a task falls due, or while a pill is open to show the end time.
        let minutes = Dictionary(uniqueKeysWithValues: store.tasks.map { ($0.id, $0.minutesLeft(at: now)) })
        let urgent = store.tasks.contains { (-1.5..<120).contains($0.remaining(at: now)) }
        // A task that fell due while the Mac slept jumps past the two-minute window without a tick inside it,
        // and `minutesLeft` is still 1, so the due state is compared too or the ring would stay on "1".
        let due = Set(store.tasks.filter { $0.isDue(at: now) }.map(\.id))
        if minutes != shownMinutes || urgent || due != shownDue {
            shownMinutes = minutes
            shownDue = due
            model.now = now
        }
        for task in store.tasks where task.isDue(at: now) && !announced.contains(task.id) {
            announced.insert(task.id)
            fallDue(task)
        }
    }

    /// A task is due: its ring turns into a beating red disc until it is clicked, a sound plays, and a notification is sent.
    private func fallDue(_ task: TimerTask) {
        model.seen.remove(task.id)
        if settings.timerSound { NSSound(named: "Glass")?.play() }
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "Time's up"
        content.body = task.name
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: task.id.uuidString, content: content, trigger: nil))
    }

    /// Notifications are asked for the first time a timer is added, which is the person's own action.
    private func requestNotificationsOnce() {
        let key = "timerNotificationsAsked"
        guard Bundle.main.bundleIdentifier != nil, !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }
}
