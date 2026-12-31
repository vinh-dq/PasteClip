import AppKit
import PasteClipCore
@preconcurrency import ScreenCaptureKit
import SwiftUI

enum PickMode: CaseIterable {
    case area, scroll, window

    var title: String {
        switch self {
        case .area: "Area"
        case .scroll: "Scroll"
        case .window: "Window"
        }
    }

    var symbol: String {
        switch self {
        case .area: "rectangle.dashed"
        case .scroll: "arrow.down.to.line"
        case .window: "macwindow"
        }
    }

    var hint: String {
        switch self {
        case .area: "Drag an area  ·  Space switches  ·  Esc cancels"
        case .scroll: "Drag a region, then scroll it yourself  ·  Space switches  ·  Esc cancels"
        case .window: "Click a window or popup  ·  Space switches  ·  Esc cancels"
        }
    }

    /// The keys of 1, 2 and 3, above the letters and on the number pad.
    init?(keyCode: UInt16) {
        switch keyCode {
        case 18, 83: self = .area
        case 19, 84: self = .scroll
        case 20, 85: self = .window
        default: return nil
        }
    }

    /// What Space switches to.
    var next: PickMode {
        switch self {
        case .area: .scroll
        case .scroll: .window
        case .window: .area
        }
    }
}

final class PickModel: ObservableObject {
    @Published var mode = PickMode.area
    /// Where the switch is: how far along the room there is for it, 0 to 1 from the left and the top, so that it fits every screen.
    @Published var place = PickModel.start
    static let start = CGPoint(x: 0.5, y: 0.05)
}

/// A screenshot, and where on screen it was taken when that is the area dragged.
struct PickedScreenshot {
    let image: CGImage
    let scale: CGFloat
    let frame: NSRect?
}

/// PasteClip's own picker for ⇧⌘1, in place of the system's: the screen dims, and Area (drag),
/// Scroll (drag a region, then scroll it by hand) or Window (click one) is chosen at the top, with 1, 2, 3 or Space.
/// Esc cancels. It starts in Area, as the system's does.
final class ScreenPicker: @unchecked Sendable {
    private let model = PickModel()
    private var windows: [PickWindow] = []
    private var completion: ((PickedScreenshot?) -> Void)?
    private var dragStart: NSPoint?
    private var dragCurrent: NSPoint?
    private var hovered: ScreenWindow?
    private var shareable: [CGWindowID: SCWindow] = [:]
    /// What could be picked when the shortcut was pressed, front to back. A popup or menu that has
    /// closed since, as the picker took the keyboard, is still in the frozen picture.
    private var pickable: [ScreenWindow] = []
    /// PasteClip's windows on screen when the shortcut was pressed, which a scroll capture keeps.
    private var ownShown: Set<CGWindowID> = []
    /// Told apart from an earlier one, whose popups may still be being looked at.
    private var session = 0
    private var scrollCapture: ScrollCapture?
    private var frontApp: NSRunningApplication?
    /// Each screen as it was when the shortcut was pressed; Area and Window cut their picture from
    /// these, so what moved on screen since doesn't matter. Scroll needs the live screen and ignores them.
    private var frozen: [(frame: NSRect, scale: CGFloat, image: CGImage)] = []
    var sharingType = NSWindow.SharingType.readOnly

    var mode: PickMode { model.mode }
    /// Where the user left the switch, kept by who has the settings.
    var switchPlace: CGPoint {
        get { model.place }
        set { model.place = newValue }
    }
    var onSwitchMoved: (CGPoint) -> Void = { _ in }

    /// `hiding` stay out of the pictures (the card about the last screenshot). `frozen` is called
    /// once the screens are pictured, just before the picker covers them.
    func start(hiding hidden: Set<CGWindowID> = [], frozen onFrozen: @escaping () -> Void = {},
               _ completion: @escaping (PickedScreenshot?) -> Void) {
        self.completion = completion
        model.mode = .area
        frontApp = NSWorkspace.shared.frontmostApplication
        frozen = []
        session += 1
        let session = session
        let screens = NSScreen.screens
        let own = NSApp.windows.filter(\.isVisible)
        ownShown = Set(own.compactMap(\.cgWindowID)).subtracting(hidden)
        // Its glows aren't something to pick. (Letting the pointer through tells nothing: the timers
        // and notes do that whenever it isn't over them.)
        let ownPickable = Set(own.filter { !($0 is HaloWindow) }.compactMap(\.cgWindowID)).subtracting(hidden)
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        pickable = ScreenWindow.pickable(from: list, own: getpid(), ownShown: ownPickable, screens: screens.map { Self.flipped($0.frame) })
        let popups = pickable.filter { $0.layer > 0 }
        Task {
            // Freeze every screen first, before anything of the picker's is on it.
            let content = await ScreenGrabber.content()
            var shots: [(frame: NSRect, scale: CGFloat, image: CGImage)] = []
            for screen in screens {
                if let image = await ScreenGrabber.region(screen.frame, hiding: .windows(hidden), in: content)?.grab() {
                    shots.append((screen.frame, screen.backingScaleFactor, image))
                }
            }
            let windows = Dictionary(content?.windows.map { ($0.windowID, $0) } ?? [], uniquingKeysWith: { a, _ in a })
            DispatchQueue.main.async {
                self.shareable = windows
                self.frozen = shots
                onFrozen()
                self.present()
            }
            await self.outline(popups, windows, session: session)
        }
    }

    /// Finds what shows of each popup, a picture of each at a time: many keep see-through room
    /// around themselves, which isn't to be picked. Until it's known, a popup's frame stands in.
    private func outline(_ popups: [ScreenWindow], _ windows: [CGWindowID: SCWindow], session: Int) async {
        for popup in popups {
            guard let window = windows[popup.id], let image = await ScreenGrabber.window(window, scale: 1).grab() else { continue }
            let shape = WindowShape(image)
            // Nothing to see of one that's closing or fading out as the picker comes up says
            // nothing about the frozen picture, where it was still whole: its frame stands.
            if shape == nil, !Self.isFullyShown(popup.id) { continue }
            DispatchQueue.main.async {
                guard session == self.session, let i = self.pickable.firstIndex(where: { $0.id == popup.id }) else { return }
                if let shape { self.pickable[i].shape = shape } else { self.pickable.remove(at: i) }
                if self.mode == .window { self.hover(at: NSEvent.mouseLocation) }
            }
        }
    }

    private static func isFullyShown(_ id: CGWindowID) -> Bool {
        let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
        return info?[kCGWindowIsOnscreen as String] as? Bool == true && info?[kCGWindowAlpha as String] as? Double ?? 0 > 0.99
    }

    /// Between AppKit's coordinates (from the bottom left of the main screen) and Quartz's (from
    /// its top left); the same sum either way.
    private static func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: (NSScreen.screens.first?.frame.height ?? 0) - rect.maxY, width: rect.width, height: rect.height)
    }

    private func present() {
        windows = NSScreen.screens.map { PickWindow(screen: $0, picker: self, model: model, sharingType: sharingType) }
        NSApp.activate()
        windows.forEach { $0.orderFrontRegardless() }
        let current = windows.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? windows.first
        current?.makeKey()
        current?.makeFirstResponder(current?.contentView)
    }

    /// The frozen picture of the screen at `frame`, shown behind the dimming in Area and Window.
    func backdrop(for frame: NSRect) -> CGImage? {
        mode == .scroll ? nil : frozen.first { $0.frame == frame }?.image
    }

    /// `rect` (screen coordinates) cut out of the frozen screen it lies on.
    private func crop(_ rect: NSRect) -> (image: CGImage, scale: CGFloat)? {
        guard let shot = frozen.first(where: { NSMouseInRect(NSPoint(x: rect.midX, y: rect.midY), $0.frame, false) }) else { return nil }
        let box = NSRect(x: rect.minX - shot.frame.minX, y: shot.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
            .applying(CGAffineTransform(scaleX: shot.scale, y: shot.scale))
            .intersection(CGRect(x: 0, y: 0, width: shot.image.width, height: shot.image.height))
        guard !box.isEmpty, let image = shot.image.cropping(to: box.integral) else { return nil }
        return (image, shot.scale)
    }

    // MARK: - What the views draw

    /// The part left undimmed: the area being dragged, or the window under the pointer.
    var hole: NSRect? { selection ?? (mode == .window ? hovered.map { Self.flipped($0.visibleFrame) } : nil) }
    var holeLabel: String? {
        if let selection { return "\(Int(selection.width)) × \(Int(selection.height))" }
        if mode == .window, let hovered { return hovered.owner }
        return nil
    }
    var isDragging: Bool { selection != nil }

    private var selection: NSRect? {
        guard let a = dragStart, let b = dragCurrent else { return nil }
        return NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    private func redraw() { windows.forEach { $0.contentView?.needsDisplay = true } }

    // MARK: - Input

    func key(_ event: NSEvent) {
        switch event.keyCode {
        case 53: finish(nil)
        case 49: if !event.isARepeat { switchTo(mode.next) }
        default: if let mode = PickMode(keyCode: event.keyCode) { switchTo(mode) }
        }
    }

    func switchTo(_ mode: PickMode) {
        // The keys stay with the picker after a press on the switch.
        if let window = NSApp.keyWindow, windows.contains(where: { $0 === window }) { window.makeFirstResponder(window.contentView) }
        guard mode != self.mode, dragStart == nil else { return }
        model.mode = mode
        hovered = nil
        if mode == .window, !isOverSwitch(NSEvent.mouseLocation) { hovered = window(at: NSEvent.mouseLocation) }
        windows.forEach { $0.invalidateCursorRects(for: $0.contentView!) }
        redraw()
    }

    /// On the switch at the top nothing under it is meant.
    private func isOverSwitch(_ point: NSPoint) -> Bool {
        windows.contains { ($0.contentView as? PickView)?.switchPlace.contains($0.convertPoint(fromScreen: point)) == true && NSMouseInRect(point, $0.frame, false) }
    }

    func mouseDown(_ point: NSPoint) {
        guard mode != .window else { return }
        dragStart = point
        dragCurrent = point
        redraw()
    }

    func mouseDragged(_ point: NSPoint) {
        guard let start = dragStart else { return }
        // Stays on the screen it began on.
        let frame = NSScreen.screens.first { NSMouseInRect(start, $0.frame, false) }?.frame ?? .infinite
        dragCurrent = NSPoint(x: min(max(point.x, frame.minX), frame.maxX), y: min(max(point.y, frame.minY), frame.maxY))
        redraw()
    }

    func mouseMoved(_ point: NSPoint) {
        guard mode == .window else { return }
        if isOverSwitch(point) { if hovered != nil { hovered = nil; redraw() } } else { hover(at: point) }
    }

    private func hover(at point: NSPoint) {
        let found = window(at: point)
        if found != hovered { hovered = found; redraw() }
    }

    func mouseUp(_ point: NSPoint) {
        if mode == .window {
            if let hovered { capture(window: hovered) }
            return
        }
        guard let rect = selection?.integral, rect.width >= 8, rect.height >= 8 else {
            dragStart = nil
            dragCurrent = nil
            return redraw()
        }
        if mode == .area { capture(area: rect) } else { scroll(rect) }
    }

    /// The front-most window or popup that shows under `point`.
    private func window(at point: NSPoint) -> ScreenWindow? {
        let spot = Self.flipped(CGRect(origin: point, size: .zero)).origin
        return pickable.first { $0.shows(at: spot) }
    }

    // MARK: - Taking the picture

    private func capture(area rect: NSRect) {
        closeWindows()
        if let cut = crop(rect) {
            return finish(PickedScreenshot(image: cut.image, scale: cut.scale, frame: rect))
        }
        Task {
            // A moment for the dimming to leave the screen.
            try? await Task.sleep(nanoseconds: 80_000_000)
            let grabber = await ScreenGrabber.region(rect)
            let image = await grabber?.grab()
            DispatchQueue.main.async {
                self.finish(image.map { PickedScreenshot(image: $0, scale: grabber?.scale ?? 2, frame: rect) })
            }
        }
    }

    private func capture(window info: ScreenWindow) {
        closeWindows()
        let frame = Self.flipped(info.visibleFrame)
        let scale = NSScreen.screens.first { NSMouseInRect(NSPoint(x: frame.midX, y: frame.midY), $0.frame, false) }?.backingScaleFactor ?? 2
        if let cut = crop(frame) {
            return finish(PickedScreenshot(image: cut.image, scale: cut.scale, frame: nil))
        }
        Task {
            try? await Task.sleep(nanoseconds: 80_000_000)
            var image: CGImage?
            if let window = shareable[info.id] { image = await ScreenGrabber.window(window, scale: scale).grab() }
            DispatchQueue.main.async { self.finish(image.map { PickedScreenshot(image: $0, scale: scale, frame: nil) }) }
        }
    }

    private func scroll(_ rect: NSRect) {
        closeWindows()
        // PasteClip stays the active app while scrolling, so the panel beside the region has the
        // keyboard from the start (Space, ↩, Esc); the wheel still scrolls whatever is under it.
        let capture = ScrollCapture(rect: rect, frontApp: frontApp, ownShown: ownShown)
        capture.sharingType = sharingType
        capture.onFinish = { [weak self] image, scale in
            self?.scrollCapture = nil
            self?.finish(image.map { PickedScreenshot(image: $0, scale: scale, frame: nil) })
        }
        scrollCapture = capture
        capture.start()
    }

    private func closeWindows() {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        dragStart = nil
        dragCurrent = nil
        hovered = nil
    }

    private func finish(_ shot: PickedScreenshot?) {
        closeWindows()
        // Full-screen pictures: not kept until the next one.
        frozen = []
        pickable = []
        shareable = [:]
        session += 1
        // Back to the app that was in front, so typing carries on there.
        if scrollCapture == nil { frontApp?.activate() }
        let done = completion
        completion = nil
        done?(shot)
    }
}

// MARK: - Windows and views

private final class PickWindow: NSWindow {
    init(screen: NSScreen, picker: ScreenPicker, model: PickModel, sharingType: NSWindow.SharingType) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        self.sharingType = sharingType
        let view = PickView(picker: picker)
        view.frame = NSRect(origin: .zero, size: screen.frame.size)
        contentView = view
        let chrome = SwitchHostingView(rootView: PickerChrome(model: model, pick: { [weak picker] in picker?.switchTo($0) }, left: { [weak picker] in picker?.onSwitchMoved($0) }, moved: { [weak view] place in
            guard let view else { return }
            view.switchPlace = NSRect(x: place.minX, y: view.bounds.height - place.maxY, width: place.width, height: place.height)
        }))
        chrome.frame = view.bounds
        chrome.autoresizingMask = [.width, .height]
        view.addSubview(chrome)
    }

    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// The pointer passes through all of it but the switch.
private final class SwitchHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { (superview as? PickView)?.switchPlace.contains(point) == true ? super.hitTest(point) : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class PickView: NSView {
    private unowned let picker: ScreenPicker
    /// Where the switch is, from the bottom left.
    var switchPlace = NSRect.zero { didSet { if switchPlace != oldValue { window?.invalidateCursorRects(for: self) } } }

    init(picker: ScreenPicker) {
        self.picker = picker
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func global(_ event: NSEvent) -> NSPoint { window!.convertPoint(toScreen: event.locationInWindow) }
    override func mouseDown(with event: NSEvent) { picker.mouseDown(global(event)) }
    override func mouseDragged(with event: NSEvent) { picker.mouseDragged(global(event)) }
    override func mouseMoved(with event: NSEvent) { picker.mouseMoved(global(event)) }
    override func mouseUp(with event: NSEvent) { picker.mouseUp(global(event)) }
    override func keyDown(with event: NSEvent) { picker.key(event) }
    override func cancelOperation(_ sender: Any?) { picker.key(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53)!) }

    override func resetCursorRects() {
        let cursor = picker.mode == .window ? NSCursor.arrow : .crosshair, hole = switchPlace
        // All around the switch, whose buttons have the arrow.
        addCursorRect(NSRect(x: 0, y: hole.maxY, width: bounds.width, height: bounds.height - hole.maxY), cursor: cursor)
        addCursorRect(NSRect(x: 0, y: 0, width: bounds.width, height: hole.minY), cursor: cursor)
        addCursorRect(NSRect(x: 0, y: hole.minY, width: hole.minX, height: hole.height), cursor: cursor)
        addCursorRect(NSRect(x: hole.maxX, y: hole.minY, width: bounds.width - hole.maxX, height: hole.height), cursor: cursor)
        addCursorRect(hole, cursor: .arrow)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let window else { return }
        let origin = window.frame.origin
        let hole = picker.hole.map { NSRect(x: $0.minX - origin.x, y: $0.minY - origin.y, width: $0.width, height: $0.height) }
        if let backdrop = picker.backdrop(for: window.frame), let context = NSGraphicsContext.current?.cgContext {
            context.draw(backdrop, in: bounds)
        }
        let dim = NSBezierPath(rect: bounds)
        if let hole { dim.append(NSBezierPath(roundedRect: hole, xRadius: 6, yRadius: 6)) }
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(hole == nil ? 0.3 : 0.42).setFill()
        dim.fill()
        guard let hole, bounds.intersects(hole) else { return }

        let line = NSBezierPath(roundedRect: hole, xRadius: 6, yRadius: 6)
        line.lineWidth = picker.isDragging ? 1.5 : 2.5
        (picker.isDragging ? NSColor.white : NSColor.controlAccentColor).setStroke()
        line.stroke()

        if let label = picker.holeLabel { drawLabel(label, near: hole) }
    }

    /// A small dark pill with the size, or the window's app, just under the hole (inside it when there's no room).
    private func drawLabel(_ text: String, near hole: NSRect) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attributes)
        let pill = NSSize(width: size.width + 16, height: size.height + 6)
        var y = hole.minY - pill.height - 8
        if y < 6 { y = hole.minY + 8 }
        let rect = NSRect(x: min(max(hole.minX, 6), bounds.maxX - pill.width - 6), y: y, width: pill.width, height: pill.height)
        NSColor.black.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: rect, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        (text as NSString).draw(at: NSPoint(x: rect.minX + 8, y: rect.minY + 3), withAttributes: attributes)
    }
}

/// The switch between the modes, and beside it what to do: at the bottom of the screen nobody saw it. It starts at the top, and
/// is dragged away from what is to be in the picture.
private struct PickerChrome: View {
    @ObservedObject var model: PickModel
    let pick: (PickMode) -> Void
    /// The switch was let go there.
    let left: (CGPoint) -> Void
    /// Where the switch is, from the top left.
    let moved: (CGRect) -> Void
    @StateObject private var tone = GlowTone()
    @StateObject private var size = ViewState(CGSize(width: 330, height: 42))
    @StateObject private var hintSize = ViewState(CGSize(width: 300, height: 30))
    /// Where it was as the drag began.
    @StateObject private var grabbed = ViewState<CGPoint?>(nil)
    private static let edge: CGFloat = 12, gap: CGFloat = 10

    var body: some View {
        GeometryReader { screen in
            let room = Self.room(in: screen, for: size.value)
            let bar = CGRect(origin: CGPoint(x: room.minX + room.width * model.place.x, y: room.minY + room.height * model.place.y), size: size.value)
            // Under it, or over it at the bottom of the screen; never past a side.
            let isAbove = bar.maxY + Self.gap + hintSize.value.height > screen.size.height - Self.edge
            let half = hintSize.value.width / 2, middle = min(max(bar.midX, Self.edge + half), screen.size.width - Self.edge - half)
            hint.position(x: middle, y: isAbove ? bar.minY - Self.gap - hintSize.value.height / 2 : bar.maxY + Self.gap + hintSize.value.height / 2)
            modes
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size.value = $0 }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { moved($0) }
                // A press picks a mode; once it moves it's the switch that is held, also by one of its buttons.
                .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .onChanged { drag in
                        let from = grabbed.value ?? bar.origin
                        if grabbed.value == nil { grabbed.value = from }
                        model.place = Self.place(of: CGPoint(x: from.x + drag.translation.width, y: from.y + drag.translation.height), in: room)
                    }
                    .onEnded { _ in
                        grabbed.value = nil
                        left(model.place)
                    })
                .position(x: bar.midX, y: bar.midY)
        }
        .ignoresSafeArea()
    }

    /// Where its top left corner can be: not behind the notch.
    private static func room(in screen: GeometryProxy, for size: CGSize) -> CGRect {
        let top = max(edge, screen.safeAreaInsets.top)
        return CGRect(x: edge, y: top, width: max(1, screen.size.width - 2 * edge - size.width), height: max(1, screen.size.height - top - edge - size.height))
    }

    private static func place(of corner: CGPoint, in room: CGRect) -> CGPoint {
        CGPoint(x: min(max((corner.x - room.minX) / room.width, 0), 1), y: min(max((corner.y - room.minY) / room.height, 0), 1))
    }

    private var modes: some View {
        HStack(spacing: 4) {
            // The grip.
            HStack(spacing: 3.5) {
                ForEach(0..<2, id: \.self) { _ in VStack(spacing: 3.5) { ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.quiet).frame(width: 2.5, height: 2.5) } } }
            }
            .opacity(0.75).frame(width: 20, height: 32).padding(.leading, 5).accessibilityHidden(true)
            ForEach(Array(PickMode.allCases.enumerated()), id: \.element) { i, mode in
                ModeButton(mode: mode, key: "\(i + 1)", isPicked: model.mode == mode) { pick(mode) }
            }
        }
        .padding(5)
        .fixedSize()
        .lightRim(cornerRadius: 21, tone: tone)
        // Nearly solid: over a dark screen dark words on clear glass can't be read.
        .background(PanelBacking().clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous)))
        .background(GlassBackground(cornerRadius: 21))
        .contentShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
        .help("Drag to move it out of the way")
        .animation(.easeOut(duration: 0.15), value: model.mode)
    }

    private var hint: some View {
        Text(model.mode.hint)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .fixedSize()
            .lightRim(cornerRadius: 15, tone: tone)
            .background(PanelBacking().clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous)))
            .background(GlassBackground(cornerRadius: 15))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { hintSize.value = $0 }
    }
}

private struct ModeButton: View {
    let mode: PickMode
    let key: String
    let isPicked: Bool
    let press: () -> Void
    @StateObject private var hovering = ViewState(false)

    var body: some View {
        Button(action: press) {
            HStack(spacing: 6) {
                Image(systemName: mode.symbol).font(.system(size: 11, weight: .medium))
                Text(mode.title).font(.system(size: 12.5, weight: .semibold))
                Text(key).font(.system(size: 11, weight: .medium, design: .rounded)).opacity(0.65)
            }
            .foregroundStyle(isPicked ? Color.onInk : .primary)
            .padding(.horizontal, 13).frame(height: 32)
            .background(Capsule().fill(isPicked ? Color.ink : Color.primary.opacity(hovering.value ? 0.1 : 0)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hovering.value = $0 }
        .accessibilityLabel(mode.title).accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

#if DEBUG
extension ScreenPicker {
    /// For `Walkthrough`: over nothing but the desktop's own picture, out of the user's way.
    func tryOut(over picture: CGImage) -> NSWindow? {
        guard let screen = NSScreen.screens.first else { return nil }
        model.mode = .area
        frozen = [(screen.frame, screen.backingScaleFactor, picture)]
        let window = PickWindow(screen: screen, picker: self, model: model, sharingType: .readOnly)
        window.level = .init(Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        windows = [window]
        window.orderFront(nil)
        window.makeFirstResponder(window.contentView)
        return window
    }
    var isOpen: Bool { !windows.isEmpty }
    /// From the screen's top left.
    func switchFrame(from screen: NSScreen) -> CGRect {
        guard let place = (windows.first?.contentView as? PickView)?.switchPlace else { return .zero }
        return CGRect(x: place.minX, y: screen.frame.height - place.maxY, width: place.width, height: place.height)
    }
}
#endif
