import AppKit
import PasteClipCore
import SwiftUI

/// What the widget shows and what the person is doing in it. The controller changes it for the
/// things that come from outside (a task falling due, the shortcut).
/// The pill's drag: how far it is pulled, and the minutes it started from.
final class PillDrag: ObservableObject {
    @Published var pull: CGFloat = 0
    @Published var dragging = false
    var start = 0
    var last = 0
}

final class TimerModel: ObservableObject {
    @Published var now = Date()
    /// The task whose bar is open beside the rings.
    @Published var open: UUID? {
        didSet { if let id = open { seen.insert(id) } }
    }
    /// Due tasks the person has opened: their ring stops beating and settles into a calm red edge.
    @Published var seen = Set<UUID>()
    @Published var adding = false
    /// The widget's window is the key window. It stays key after typing ends (until another window is clicked), and
    /// a key window draws Liquid Glass lighter, so the glass follows this, not whether a name is being typed.
    @Published var windowKey = false
    @Published var addMinutes = 1
    @Published var draft = ""
    @Published var editingEnd = false
    @Published var endText = ""
    @Published var endInvalid = false
    /// The widget sits on the right half of a screen, so it opens to the left (everything mirrored).
    @Published var rightSide = false
    /// A vertical column grows down from its "+" (the "+" is on the upper half of the screen) instead of up.
    @Published var growDown = false
    /// The "+N" list is held open by a click on the chip.
    @Published var morePinned = false

    var barVisible: Bool { adding || open != nil }
}

struct TimerActions {
    var add: () -> Void
    var finish: (UUID, TimerOutcome) -> Void
    var snooze: (UUID) -> Void
    var setMinutes: (UUID, Int) -> Void
    /// False when the text isn't a time between a minute and a day away.
    var setEnd: (UUID, String) -> Bool
    /// The widget is dragged by its "+" or a ring: the controller follows the pointer.
    var moved: () -> Void
    var moveEnded: () -> Void
    /// The pointer is on a ring (or has left it): the name shows in a small window of its own.
    var hover: (UUID?) -> Void
    /// The pointer is on the "+N" chip or its list; a click on the chip keeps the list open.
    var hoverMore: (Bool) -> Void
    var toggleMore: () -> Void
}

/// The pill: both ends keep their height, the middle narrows as it is pulled long, like clay.
struct ClayShape: Shape {
    var pull: CGFloat

    var animatableData: CGFloat {
        get { pull }
        set { pull = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height, r = h / 2
        let waist = min(1, max(0, pull / 150)) * 7
        var p = Path()
        p.move(to: CGPoint(x: r, y: 0))
        p.addQuadCurve(to: CGPoint(x: w - r, y: 0), control: CGPoint(x: w / 2, y: 2 * waist))
        p.addArc(center: CGPoint(x: w - r, y: r), radius: r, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        p.addQuadCurve(to: CGPoint(x: r, y: h), control: CGPoint(x: w / 2, y: h - 2 * waist))
        p.addArc(center: CGPoint(x: r, y: r), radius: r, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// True while the widget's window is the key window.
private struct TimerKeyedKey: EnvironmentKey { static let defaultValue = false }

private extension EnvironmentValues {
    var timerKeyed: Bool {
        get { self[TimerKeyedKey.self] }
        set { self[TimerKeyedKey.self] = newValue }
    }
}

/// The root of the widget: its own look (Settings → Timer → Look), and it tells the glass when the window is key.
struct TimerRoot: View {
    @ObservedObject var store: TimerStore
    @ObservedObject var model: TimerModel
    @ObservedObject var settings: AppSettings
    let actions: TimerActions
    @Environment(\.colorScheme) private var system

    var body: some View {
        let scheme: ColorScheme = switch settings.timerAppearance {
        case .system: system
        case .light: .light
        case .dark: .dark
        }
        TimerWidget(store: store, model: model, settings: settings, actions: actions)
            .environment(\.colorScheme, scheme)
            .environment(\.timerKeyed, model.windowKey)
    }
}

/// Liquid Glass in a shape, lit from above like the app's other glass; a blur before macOS 26.
private struct TimerGlass<S: Shape>: ViewModifier {
    let shape: S
    let light: Bool
    @Environment(\.timerKeyed) private var keyed

    @ViewBuilder
    func body(content: Content) -> some View {
        let rim = LinearGradient(gradient: TopLight.rim(light: light), startPoint: .top, endPoint: .bottom)
        // Light: regular glass over a faint white shade, which keeps the rings readable on any desktop.
        // Dark: clear glass, because the regular one frosts what is behind it, over a faint dark shade. A key window draws
        // Liquid Glass much lighter, so while the window is key that shade is deeper to keep the widget as grey as it was.
        let under = shape.fill(light ? Color.white.opacity(0.15) : Color.black.opacity(keyed ? 0.30 : 0.08))
        if #available(macOS 26.0, *) {
            // `.identity`: the glass keeps no transition of its own (by default it morphs from a neighbouring glass), so the
            // view's fade is the only thing that shows when the pill or popup opens.
            content.background(under).glassEffect(light ? Glass.regular : Glass.clear, in: shape)
                .glassEffectTransition(.identity)
                .overlay(shape.stroke(rim, lineWidth: 1).allowsHitTesting(false))
        } else {
            content.background(under).background(shape.fill(.ultraThinMaterial)).overlay(shape.stroke(rim, lineWidth: 1).allowsHitTesting(false))
        }
    }
}

/// The main button's fill (Done): clear glass tinted a deep, bright blue, with a light edge on top; a plain gradient before macOS 26.
private struct TimerPrimaryFill: ViewModifier {
    static let top = Color(red: 0.20, green: 0.55, blue: 1.0)
    static let bottom = Color(red: 0.0, green: 0.38, blue: 0.98)

    @ViewBuilder
    func body(content: Content) -> some View {
        let rim = LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0.08), .clear], startPoint: .top, endPoint: .bottom)
        if #available(macOS 26.0, *) {
            content
                .background(Capsule().fill(LinearGradient(colors: [Self.top.opacity(0.55), Self.bottom.opacity(0.75)], startPoint: .top, endPoint: .bottom)))
                .glassEffect(Glass.clear.tint(Self.bottom.opacity(0.5)), in: Capsule())
                .overlay(Capsule().strokeBorder(rim, lineWidth: 1).allowsHitTesting(false))
        } else {
            content
                .background(Capsule().fill(LinearGradient(colors: [Self.top, Self.bottom], startPoint: .top, endPoint: .bottom)))
                .overlay(Capsule().strokeBorder(rim, lineWidth: 1).allowsHitTesting(false))
        }
    }
}

/// A pill button's background: the blue glass for the main one, a faint grey for the other.
private struct PillButtonFill: ViewModifier {
    let prominent: Bool
    @ViewBuilder
    func body(content: Content) -> some View {
        if prominent { content.timerPrimaryFill() } else { content.background(Capsule().fill(Color.primary.opacity(0.1))) }
    }
}

private extension View {
    /// A soft dark shadow under a ring or the "+", as in the mockup, so it stands off the desktop. It stays inside the
    /// 9 pt the window keeps below and around each one.
    func timerLift() -> some View { shadow(color: .black.opacity(0.22), radius: 7, y: 3) }
    func timerPrimaryFill() -> some View { modifier(TimerPrimaryFill()) }
    func timerGlass<S: Shape>(_ shape: S, light: Bool) -> some View { modifier(TimerGlass(shape: shape, light: light)) }
}

enum TimerHaptics {
    static func tick(strong: Bool = false) {
        NSHapticFeedbackManager.defaultPerformer.perform(strong ? .levelChange : .alignment, performanceTime: .now)
    }
}

/// The widget at the screen's bottom edge: a "+" to add, a ring per task, and, for the task that was
/// clicked (or while adding), a pill to set its time.
struct TimerWidget: View {
    /// One size for rings and the "+", so opening the bar changes nothing but the pill and nothing is resized.
    static let ringSize: CGFloat = 50
    /// The one red of the widget: the last fifth of a ring and a task that has run out. A shade under the
    /// system's red (1.0, 0.23, 0.19), which glared, and well over 0.80, which looked dull beside the bright green and yellow; on dark glass a little lighter, to be read.
    static let alert = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 0.97, green: 0.30, blue: 0.27, alpha: 1)
            : NSColor(srgbRed: 0.92, green: 0.20, blue: 0.18, alpha: 1)
    })
    static let ringPad: CGFloat = 5
    /// One ring or "+" with its padding: the step of the row or column.
    static let slot: CGFloat = ringSize + ringPad * 2
    /// The gap between the widget and the screen edge it sits on.
    static let edgePad: CGFloat = 4
    static let barHeight: CGFloat = 52
    /// What opens or closes (the pill, the popup) only fades, in place; nothing slides in from elsewhere.
    static let fade = Animation.easeOut(duration: 0.18)
    /// Room under the widget inside its window: the pill's shadow (radius 14, 8 down) must fade to nothing before the window clips it.
    static let shadowRoom: CGFloat = 26
    static let pillWidth: CGFloat = 284
    static let pillWidthAdding: CGFloat = 380
    /// Wide enough for Snooze and Done.
    static let pillWidthDue: CGFloat = 352
    /// The popup of a task that has run out, above the rings: name and time on the left, Snooze and Done on the right.
    static let duePopupWidth: CGFloat = 330
    static let duePopupGap: CGFloat = 8
    /// Room the pill may be pulled into.
    static let stretch: CGFloat = 190

    @ObservedObject var store: TimerStore
    @ObservedObject var model: TimerModel
    @ObservedObject var settings: AppSettings
    let actions: TimerActions
    @Environment(\.colorScheme) private var scheme
    private var light: Bool { scheme == .light }

    private var layout: (shown: [TimerTask], hidden: Int, rest: [TimerTask]) {
        TimerLayout.visible(store.tasks, limit: settings.timerMaxVisible, byRemaining: settings.timerSortByRemaining,
                            pinned: model.open, now: model.now)
    }

    var body: some View {
        let vertical = settings.timerVertical
        let down = model.growDown
        let corner: Alignment = down ? .topLeading : .bottomLeading
        Group {
            if vertical { column } else { row }
        }
        .padding(down ? .top : .bottom, Self.edgePad + Self.shadowRoom)
        .padding(.leading, Self.shadowRoom)
        // The corner flips with the layout direction, so it is the widget's outer edge on either side.
        .scaleEffect(CGFloat(settings.timerScale), anchor: corner == .topLeading ? .topLeading : .bottomLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: corner)
        .environment(\.layoutDirection, model.rightSide ? .rightToLeft : .leftToRight)
        // No animation on the whole widget: a blanket animation also moved views whose place changed with the
        // window (corner, side), and they flew in from the middle of the screen. Only what fades has its own (see `fade`).
    }

    private func ring(_ task: TimerTask) -> some View {
        TimerRing(task: task, now: model.now, barOpen: model.barVisible, selected: model.open == task.id && !model.adding,
                  seen: model.seen.contains(task.id),
                  light: scheme == .light,
                  onTap: { toggle(task.id) },
                  onHover: { actions.hover($0 ? task.id : nil) },
                  onFinish: { actions.finish(task.id, $0) },
                  onMove: actions.moved, onMoveEnd: actions.moveEnded)
            .animation(Self.fade, value: model.barVisible)
    }

    /// The room for the pill is always there, so opening it moves nothing, on either side: it only fades in.
    private var pillZone: some View {
        ZStack(alignment: .leading) {
            if model.barVisible, let due = dueOpen {
                // A row shows the popup above its rings (see `row`); a column has no room above, so it opens it here.
                if settings.timerVertical {
                    DuePopup(task: due, light: light,
                             onSnooze: { actions.snooze(due.id) }, onDone: { actions.finish(due.id, .done) })
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.opacity)
                }
            } else if model.barVisible {
                TimerPill(store: store, model: model, actions: actions, light: scheme == .light)
                    .transition(.opacity)
            }
        }
        .animation(Self.fade, value: model.barVisible)
        .frame(width: Self.pillWidthDue + Self.stretch, height: Self.barHeight, alignment: .leading)
        .padding(.leading, Self.ringPad)
        .allowsHitTesting(model.barVisible)
    }

    /// The open task, when it has run out: its popup sits above the rings (see `DuePopup`) instead of beside them.
    private var dueOpen: TimerTask? {
        guard !model.adding, let task = model.open.flatMap(store.task), task.isDue(at: model.now) else { return nil }
        return task
    }

    /// The row never changes size or place: the popup of a task that has run out floats over its edge (above the
    /// rings, below them on the top half of the screen) and only fades, so nothing is pushed or flies in.
    private var row: some View {
        let due = dueOpen
        let below = model.growDown
        let step = Self.barHeight + Self.duePopupGap
        return HStack(spacing: 0) {
            plusButton
            let layout = layout
            ForEach(layout.shown) { ring($0) }
            if layout.hidden > 0 { overflowChip(layout.hidden) }
            pillZone
        }
        .overlay(alignment: below ? .bottomLeading : .topLeading) {
            Group { if let due { duePopup(due).offset(y: below ? step : -step) } }
                .animation(Self.fade, value: due?.id)
        }
    }

    private func duePopup(_ due: TimerTask) -> some View {
        DuePopup(task: due, light: scheme == .light,
                 onSnooze: { actions.snooze(due.id) }, onDone: { actions.finish(due.id, .done) })
            .padding(.leading, Self.ringPad)
            .transition(.opacity)
    }

    private enum Slot: Identifiable {
        case plus, ring(TimerTask), chip(Int)
        var id: String {
            switch self {
            case .plus: return "plus"
            case .ring(let task): return task.id.uuidString
            case .chip: return "chip"
            }
        }
    }

    /// The same widget stacked: the "+" at the end it grows from, then the rings, then the chip. The pill opens
    /// beside the row of the ring (or the "+") it belongs to, so no row moves when it opens.
    private var column: some View {
        let layout = layout
        var slots: [Slot] = [.plus] + layout.shown.map(Slot.ring)
        if layout.hidden > 0 { slots.append(.chip(layout.hidden)) }
        if !model.growDown { slots.reverse() }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(slots) { slot in
                HStack(spacing: 0) {
                    switch slot {
                    case .plus: plusButton
                    case .ring(let task): ring(task)
                    case .chip(let count): overflowChip(count)
                    }
                    if hasPill(slot) { pillZone }
                }
            }
        }
    }

    private func hasPill(_ slot: Slot) -> Bool {
        switch slot {
        case .plus: return model.adding
        case .ring(let task): return !model.adding && model.open == task.id
        case .chip: return false
        }
    }

    /// Dragging a ring or the "+" moves the whole widget; a click still opens or adds.
    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { _ in actions.moved() }
            .onEnded { _ in actions.moveEnded() }
    }

    /// The tasks past the limit are still running; they take a ring's place as others finish.
    private func overflowChip(_ count: Int) -> some View {
        Text(verbatim: "+\(count)")
            .font(.system(size: 14, weight: .semibold, design: .rounded)).monospacedDigit()
            .foregroundStyle(Color.primary.opacity(0.7))
            .frame(width: Self.ringSize, height: Self.ringSize)
            .timerGlass(Circle(), light: light)
            .timerLift()
            .overlay(Circle().strokeBorder(Color.accentColor.opacity(model.morePinned ? 0.8 : 0), lineWidth: 1.25))
            .contentShape(Circle())
            .onTapGesture { actions.toggleMore() }
            .onHover { actions.hoverMore($0) }
            .padding(Self.ringPad)
    }

    private func toggle(_ id: UUID) {
        if model.adding { model.adding = false }
        model.morePinned = false
        model.editingEnd = false
        model.open = model.open == id ? nil : id
    }

    private var plusButton: some View {
        Button {
            model.editingEnd = false
            if model.adding { model.adding = false } else {
                model.draft = ""
                model.addMinutes = 1
                model.adding = true
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 17, weight: .medium))
                .rotationEffect(.degrees(model.adding ? 45 : 0))
                .frame(width: Self.ringSize, height: Self.ringSize)
                .timerGlass(Circle(), light: light)
                .timerLift()
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .simultaneousGesture(moveGesture)
        .padding(Self.ringPad)
        .help(model.adding ? "Cancel" : "New timer")
        .animation(.easeOut(duration: 0.18), value: model.adding)
    }
}

/// The halo of a task that just fell due: a soft red glow just outside the glass that breathes slowly until the
/// task is clicked. The glass and its red ring are drawn by the ring itself, and stay still.
///
/// A Core Animation layer: a task can wait to be clicked for hours, and SwiftUI draws every frame of a repeating
/// animation in the app (13% of a core all that time), while layers are animated by macOS's window server.
private struct DueHalo: View {
    var body: some View {
        Breath().padding(-Breath.room).allowsHitTesting(false)
    }

    private struct Breath: NSViewRepresentable {
        /// Room for the glow to fade out.
        static let room: CGFloat = 24
        func makeNSView(context: Context) -> BreathView { BreathView() }
        func updateNSView(_ view: BreathView, context: Context) {}
    }

    private final class BreathView: NSView {
        private let glow = CALayer(), outside = CAShapeLayer()

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = false
            // A shadow of the glass's outline, kept to the part outside it, so the glass stays see-through.
            glow.shadowColor = NSColor(TimerWidget.alert).cgColor
            glow.shadowOpacity = 1
            glow.shadowOffset = .zero
            glow.shadowRadius = 6
            glow.opacity = 0.7
            outside.fillRule = .evenOdd
            glow.mask = outside
            layer?.addSublayer(glow)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            let disc = bounds.insetBy(dx: Breath.room, dy: Breath.room)
            guard disc.width > 4 else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for layer in [glow, outside] { layer.frame = bounds; layer.contentsScale = window?.backingScaleFactor ?? 2 }
            glow.shadowPath = CGPath(ellipseIn: disc, transform: nil).copy(strokingWithWidth: 5, lineCap: .butt, lineJoin: .round, miterLimit: 10)
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addEllipse(in: disc)
            outside.path = path
            CATransaction.commit()
            breathe()
        }

        // Taking a view out of its window drops its layers' animations.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { breathe() }
        }

        private func breathe() {
            // With Reduce Motion the glow alone marks it, still.
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, glow.animation(forKey: "breath") == nil else { return }
            let breath = CABasicAnimation(keyPath: "opacity")
            breath.fromValue = 0.25
            breath.toValue = 0.95
            breath.duration = 1
            breath.autoreverses = true
            breath.repeatCount = .infinity
            breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            breath.isRemovedOnCompletion = false
            glow.add(breath, forKey: "breath")
        }
    }
}

/// A running ring's progress arc: one flat colour in three steps (green, yellow, red by the share of time left),
/// with round ends. It sits well inside the glass, as in the approved mockup (a 60 pt disc, 50 pt arc box, 5.3 pt line),
/// scaled to the 50 pt ring.
private struct RingArc: View {
    let progress: Double
    let color: Color
    static let lineWidth: CGFloat = 4.4
    /// The gap between the ring's outer edge and the glass edge.
    static let inset: CGFloat = 5.3

    var body: some View {
        let shown = max(progress, 0.012)
        ZStack {
            Circle().inset(by: Self.lineWidth / 2).stroke(Color.primary.opacity(0.13), lineWidth: Self.lineWidth)
            Circle().inset(by: Self.lineWidth / 2).trim(from: 0, to: shown)
                .stroke(color, style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

/// The full red ring of a task that has run out.
private struct DueRing: View {
    var body: some View {
        Circle().inset(by: RingArc.lineWidth / 2).stroke(TimerWidget.alert, lineWidth: RingArc.lineWidth)
    }
}

/// One task's ring: minutes left in the middle. The pointer on it shows the name and the time it ends,
/// and, with the bar open, a small ✕ (cancel) and ✓ (done) on its corners.
private struct TimerRing: View {
    let task: TimerTask
    let now: Date
    let barOpen: Bool
    let selected: Bool
    /// A due task that has been opened: the beating disc settles into glass with a red edge.
    let seen: Bool
    let light: Bool
    let onTap: () -> Void
    let onHover: (Bool) -> Void
    let onFinish: (TimerOutcome) -> Void
    let onMove: () -> Void
    let onMoveEnd: () -> Void
    @StateObject private var hoverState = ViewState(false)
    private var hover: Bool { hoverState.value }

    var body: some View {
        let size = TimerWidget.ringSize
        let due = task.isDue(at: now)
        ring(size: size, due: due)
    }

    private func ring(size: CGFloat, due: Bool) -> some View {
        let progress = due ? 1 : task.progress(at: now)
        let tone: Color = switch TimerMath.tone(progress: progress) {
        case .green: Color(nsColor: .systemGreen)
        case .yellow: Color(nsColor: .systemYellow)
        case .red: TimerWidget.alert
        }
        return ZStack {
            if due { DueRing() } else { RingArc(progress: progress, color: tone) }
            // Fell due and not yet looked at: "!"; opened but not finished: "0".
            Text(verbatim: due ? (seen ? "0" : "!") : TimerMath.ringLabel(minutes: task.minutesLeft(at: now)))
                .font(.system(size: due ? 18 : 15, weight: .semibold, design: .rounded)).monospacedDigit()
                // The last minute reads like any other: only a task that has run out turns red.
                .foregroundStyle(due ? TimerWidget.alert : Color.primary.opacity(0.92))
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        // The ring sits just inside the glass edge; a three-digit number still has room in it.
        .padding(RingArc.inset)
        .frame(width: size, height: size)
        .timerGlass(Circle(), light: light)
        .timerLift()
        // Only a task that just fell due has a halo; a running ring has none, and an opened one is a still red ring.
        .overlay { if due && !seen { DueHalo() } }
        .overlay(Circle().strokeBorder(Color.accentColor.opacity(selected ? 0.8 : 0), lineWidth: 1.25))
        .contentShape(Circle())
        .onTapGesture(perform: onTap)
        .simultaneousGesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { _ in onMove() }.onEnded { _ in onMoveEnd() })
        .padding(TimerWidget.ringPad + 4)
        .overlay(alignment: .topTrailing) { if hover && barOpen { badge("xmark", .primary, "Cancel timer") { onFinish(.cancelled) } } }
        .overlay(alignment: .bottomTrailing) { if hover && barOpen { badge("checkmark", .green, "Done") { onFinish(.done) } } }
        .padding(-4)
        .onHover { hoverState.value = $0; onHover($0) }
        .animation(.easeOut(duration: 0.12), value: hover)
        .accessibilityLabel("\(task.name), \(task.minutesLeft(at: now)) minutes left")
    }

    private func badge(_ symbol: String, _ color: Color, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9.5, weight: .bold)).foregroundStyle(color)
                .frame(width: 20, height: 20)
                .timerGlass(Circle(), light: light)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .transition(.opacity.combined(with: .scale(scale: 0.7)))
    }
}

/// The pill beside the rings. Running: the minutes left and when it ends (click the time to type another),
/// with a handle to drag the length. Adding: the length, a name, and a send arrow. Due: Snooze and Done.
private struct TimerPill: View {
    @ObservedObject var store: TimerStore
    @ObservedObject var model: TimerModel
    let actions: TimerActions
    let light: Bool

    @StateObject private var drag = PillDrag()
    @FocusState private var focus: Field?
    private enum Field { case name, end }

    private var task: TimerTask? { model.open.flatMap(store.task) }
    private var due: Bool { !model.adding && (task?.isDue(at: model.now) ?? false) }
    private var minutes: Int { model.adding ? model.addMinutes : (task?.minutesLeft(at: model.now) ?? 1) }
    private var base: CGFloat { model.adding ? TimerWidget.pillWidthAdding : due ? TimerWidget.pillWidthDue : TimerWidget.pillWidth }

    var body: some View {
        let pull = drag.pull
        let shape = ClayShape(pull: pull)
        HStack(spacing: 12) {
            durationCapsule
            if due {
                Spacer(minLength: 0)
                capsule("Snooze +\(TimerMath.snoozeMinutes)") { if let id = task?.id { actions.snooze(id) } }
                capsule("Done", prominent: true) { if let id = task?.id { actions.finish(id, .done) } }
            } else if model.adding {
                // Own colours and own placeholder: the native field took its colours from the window's
                // appearance, so "Task name" flipped between black and white when the pill was dragged.
                let ink: Color = light ? .black : .white
                // The pill is laid out right to left on the right side; the field keeps its own direction.
                ZStack(alignment: .leading) {
                    if model.draft.isEmpty {
                        Text("Task name").font(.system(size: 17, weight: .medium)).foregroundStyle(ink.opacity(0.62))
                            .allowsHitTesting(false)
                    }
                    TextField("", text: $model.draft)
                        .environment(\.layoutDirection, .leftToRight)
                        .textFieldStyle(.plain).font(.system(size: 17, weight: .medium))
                        .foregroundStyle(ink).tint(ink)
                        .focused($focus, equals: .name)
                        .onSubmit(actions.add)
                }
                .environment(\.layoutDirection, .leftToRight)
                Button(action: actions.add) {
                    Image(systemName: "arrow.up").font(.system(size: 14, weight: .bold))
                        .foregroundStyle(model.draft.trimmingCharacters(in: .whitespaces).isEmpty ? .secondary : .primary)
                }
                .buttonStyle(.plain).focusable(false).help("Add timer (Return)")
                handle
            } else {
                endLabel
                Spacer(minLength: 0)
                handle
            }
        }
        .padding(.leading, 8).padding(.trailing, 18)
        .frame(width: base + pull, height: TimerWidget.barHeight)
        .timerGlass(shape, light: light)
        .shadow(color: .black.opacity(0.207), radius: 14, y: 8)
        .frame(width: TimerWidget.pillWidthDue + TimerWidget.stretch, height: TimerWidget.barHeight, alignment: .leading)
        .animation(.easeOut(duration: 0.18), value: model.adding)
        .onChange(of: model.adding) { _, adding in if adding { focusLater(.name) } }
        .onChange(of: model.editingEnd) { _, editing in if editing { focusLater(.end) } }
        .onAppear { if model.adding { focusLater(.name) } }
    }

    private func focusLater(_ field: Field) { DispatchQueue.main.async { focus = field } }

    // MARK: Pieces

    private var durationCapsule: some View {
        HStack(spacing: 8) {
            Image(systemName: due ? "bell.fill" : "timer").font(.system(size: 14)).foregroundStyle(due ? TimerWidget.alert : Color.secondary)
            Text(due ? "Time's up" : TimerMath.label(minutes: minutes))
                .font(.system(size: 17, weight: .semibold)).monospacedDigit().lineLimit(1)
        }
        .padding(.horizontal, 14).frame(height: 36)
        .fixedSize()
        .background(Capsule().fill(Color.primary.opacity(0.1)))
        .scaleEffect(x: 1, y: 1 - min(1, max(0, drag.pull / 150)) * 0.1)
        .contentShape(Capsule())
        .gesture(dragGesture)
        .help("Drag to set the time")
    }

    @ViewBuilder
    private var endLabel: some View {
        if model.editingEnd {
            // Opens with the current end time filled in, so it can be nudged instead of typed again.
            TextField(task?.endsAt.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) ?? "hh:mm", text: $model.endText)
                .textFieldStyle(.plain).font(.system(size: 16, weight: .medium)).monospacedDigit()
                .frame(width: 58)
                .environment(\.layoutDirection, .leftToRight)
                .focused($focus, equals: .end)
                .foregroundStyle(model.endInvalid ? Color.red : Color.primary)
                .onChange(of: model.endText) { _, _ in model.endInvalid = false }
                .onSubmit {
                    guard let id = task?.id else { return }
                    if model.endText.trimmingCharacters(in: .whitespaces).isEmpty { model.editingEnd = false; return }
                    if actions.setEnd(id, model.endText) { model.editingEnd = false } else { model.endInvalid = true }
                }
        } else if let task {
            Button {
                model.endText = task.endsAt.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                model.endInvalid = false
                model.editingEnd = true
            } label: {
                Text(task.endsAt.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 16, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
            }
            .buttonStyle(.plain).focusable(false)
            .help("Click to type the time it ends, such as 16:30")
        }
    }

    private var handle: some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { _ in
                Capsule().fill(Color.primary.opacity(drag.dragging ? 0.9 : 0.5)).frame(width: 3, height: drag.dragging ? 21 : 17)
            }
        }
        .frame(width: 26, height: 36)
        .contentShape(Rectangle())
        .gesture(dragGesture)
        .help("Drag to set the time")
    }

    private func capsule(_ title: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).fixedSize()
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .padding(.horizontal, 12).frame(height: 30)
                .modifier(PillButtonFill(prominent: prominent))
        }
        .buttonStyle(.plain).focusable(false)
    }

    // MARK: Dragging

    /// Dragging the length: the pill stretches after the pointer and springs back when let go, and the
    /// trackpad gives a tick for every minute. Measured on screen, since the handle moves with the pill.
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                if !drag.dragging {
                    drag.dragging = true
                    drag.start = minutes
                    drag.last = minutes
                    model.editingEnd = false
                }
                // Mirrored on the right half, where the pill opens to the left: pulling left lengthens.
                let dx = value.translation.width * (model.rightSide ? -1 : 1)
                withAnimation(.interactiveSpring(response: 0.14, dampingFraction: 0.86)) { drag.pull = min(170, max(-8, dx * 0.7)) }
                let m = TimerMath.clampMinutes(drag.start + TimerMath.dragMinutes(distance: dx))
                guard m != drag.last else { return }
                drag.last = m
                TimerHaptics.tick(strong: m % 60 == 0)
                if model.adding { model.addMinutes = m } else if let id = task?.id { actions.setMinutes(id, m) }
            }
            .onEnded { _ in
                drag.dragging = false
                withAnimation(.spring(response: 0.5, dampingFraction: 0.42)) { drag.pull = 0 }
                // A name already typed, then the time pulled: that is the whole request, so add it now.
                if model.adding, !model.draft.trimmingCharacters(in: .whitespaces).isEmpty { actions.add() }
            }
    }
}

/// A task that has run out, opened: its name and "Time's up" with Snooze and Done, in one glass pill above the
/// rings, so the buttons are one short move from the ring that was clicked.
private struct DuePopup: View {
    let task: TimerTask
    let light: Bool
    let onSnooze: () -> Void
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(task.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.92)).lineLimit(1)
                Text(verbatim: "Time's up · " + task.endsAt.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                    .font(.system(size: 11.5, weight: .medium)).monospacedDigit().foregroundStyle(Color.primary.opacity(0.62)).lineLimit(1)
            }
            Spacer(minLength: 6)
            Button(action: onSnooze) {
                Text(verbatim: "+\(TimerMath.snoozeMinutes) min").font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(Color.primary.opacity(0.92))
                    .padding(.horizontal, 12).frame(height: 36)
                    .background(Capsule().fill(Color.primary.opacity(light ? 0.10 : 0.20)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain).focusable(false)
            .help("Snooze \(TimerMath.snoozeMinutes) minutes").accessibilityLabel("Snooze \(TimerMath.snoozeMinutes) minutes")
            Button(action: onDone) {
                Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 36, height: 36).background(Circle().fill(Color.accentColor))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain).focusable(false)
            .help("Done").accessibilityLabel("Done")
        }
        .padding(.leading, 20).padding(.trailing, 8)
        // Read left to right on the mirrored side too, its margins included.
        .environment(\.layoutDirection, .leftToRight)
        .frame(width: TimerWidget.duePopupWidth, height: TimerWidget.barHeight)
        .timerGlass(RoundedRectangle(cornerRadius: TimerWidget.barHeight / 2, style: .continuous), light: light)
        .shadow(color: .black.opacity(0.207), radius: 14, y: 8)
    }
}

/// What the pointer on the Timer tab shows: the finished tasks, newest first.
struct TimerHistoryPreview: View {
    static let width: CGFloat = 300
    static let cornerRadius: CGFloat = 22
    static let rows = 12
    @ObservedObject var store: TimerStore
    let tone: GlowTone

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Timer history").font(.system(size: 14, weight: .semibold))
            if store.history.isEmpty {
                Text("Finished timers show up here.").font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            ForEach(store.history.prefix(Self.rows)) { record in
                HStack(spacing: 8) {
                    Image(systemName: record.outcome == .done ? "checkmark" : "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(record.outcome == .done ? Color.green : Color.orange)
                        .frame(width: 14)
                    Text(record.name).font(.system(size: 13)).lineLimit(1)
                    Text(TimerMath.label(minutes: record.minutes)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(Self.time(record.finishedAt)).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .frame(width: Self.width, alignment: .topLeading)
        .background(NoteGlassPlain(cornerRadius: Self.cornerRadius, tone: tone))
    }

    private static func time(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}

/// The window opened by clicking the Timer tab: every finished task, each with a button to delete it.
struct TimerHistoryList: View {
    static let size = NSSize(width: 360, height: 440)
    static let cornerRadius: CGFloat = 22
    @ObservedObject var store: TimerStore
    let tone: GlowTone
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Timer history").font(.system(size: 14, weight: .semibold))
                Text("\(store.history.count)").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                if !store.history.isEmpty {
                    Button("Clear All") { store.clearHistory() }
                        .buttonStyle(.plain).focusable(false)
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).frame(height: 26).glassCapsule()
                }
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 10.5, weight: .bold)).frame(width: 26, height: 26).glassCircle()
                }
                .buttonStyle(.plain).focusable(false).help("Close (Esc)")
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
            if store.history.isEmpty {
                Spacer()
                Text("Finished timers show up here.").font(.system(size: 13)).foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(store.history) { record in
                            TimerHistoryRow(record: record) { store.deleteRecord(record.id) }
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 10)
                }
                .scrollIndicators(.never)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(NoteGlassPlain(cornerRadius: Self.cornerRadius, tone: tone))
    }
}

private struct TimerHistoryRow: View {
    let record: TimerRecord
    let onDelete: () -> Void
    @StateObject private var hover = ViewState(false)

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: record.outcome == .done ? "checkmark" : "xmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(record.outcome == .done ? Color.green : Color.orange)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                // Under the pointer the whole name opens over as many lines as it needs; otherwise one line.
                Text(record.name).font(.system(size: 13.5, weight: .medium)).lineLimit(hover.value ? nil : 1)
                    .fixedSize(horizontal: false, vertical: hover.value)
                Text(TimerMath.label(minutes: record.minutes) + (record.outcome == .cancelled ? " · cancelled" : ""))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            Text(Self.time(record.finishedAt)).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(.secondary)
            Button(action: onDelete) {
                Image(systemName: "trash").font(.system(size: 11.5)).foregroundStyle(.secondary).frame(width: 24, height: 24)
            }
            .buttonStyle(.plain).focusable(false).help("Delete")
            .opacity(hover.value ? 1 : 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(hover.value ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onHover { hover.value = $0 }
        .animation(.easeOut(duration: 0.12), value: hover.value)
    }

    private static func time(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}


/// The name (in full, over a few lines) and the time it ends, of the ring the pointer is on, in a small window of
/// its own so that the widget's window never changes.
struct TimerTip: View {
    let name: String
    let end: Date
    let light: Bool

    static let maxTextWidth: CGFloat = 320
    private static let nameFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    private static let endFont = NSFont.systemFont(ofSize: 12)

    private var endText: String {
        let time = Calendar.current.isDateInToday(end)
            ? end.formatted(date: .omitted, time: .shortened)
            : end.formatted(.dateTime.day().month(.abbreviated).hour().minute())
        return "Ends at " + time
    }

    /// Measured here, so a long name wraps at a fixed width and the window can be sized from the view.
    private var textWidth: CGFloat {
        let n = (name as NSString).size(withAttributes: [.font: Self.nameFont]).width
        let e = (endText as NSString).size(withAttributes: [.font: Self.endFont]).width
        // Digits are monospaced in the view, so they come out wider than measured: leave room, and keep the time on one line.
        return min(Self.maxTextWidth, ceil(max(n, e + 8)) + 6)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.system(size: 12.5, weight: .semibold)).lineLimit(3)
            Text(endText).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
        }
        .frame(width: textWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .timerGlass(RoundedRectangle(cornerRadius: 16, style: .continuous), light: light)
        .padding(10)
    }
}


/// The timers past the widget's limit, in a glass list above the "+N" chip: point to peek, click the chip
/// to keep it open. A row opens that timer's pill (it takes a ring's place); on hover it offers cancel and done.
struct TimerMoreList: View {
    @ObservedObject var store: TimerStore
    @ObservedObject var model: TimerModel
    @ObservedObject var settings: AppSettings
    let actions: TimerActions
    @Environment(\.colorScheme) private var scheme

    static let rowHeight: CGFloat = 42
    static let maxRows = 8

    var body: some View {
        let rest = TimerLayout.visible(store.tasks, limit: settings.timerMaxVisible, byRemaining: settings.timerSortByRemaining,
                                       pinned: model.open, now: model.now).rest
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "\(rest.count) MORE RUNNING")
                .font(.system(size: 10.5, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 4)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(rest) { task in
                        TimerMoreRow(task: task, now: model.now, light: scheme == .light,
                                     onOpen: { model.open = task.id; model.morePinned = false; actions.hoverMore(false) },
                                     onFinish: { actions.finish(task.id, $0) })
                    }
                }
            }
            .frame(height: CGFloat(min(rest.count, Self.maxRows)) * Self.rowHeight)
        }
        .padding(6)
        .frame(width: 292)
        .timerGlass(RoundedRectangle(cornerRadius: 20, style: .continuous), light: scheme == .light)
        .padding(10)
        .onHover { actions.hoverMore($0) }
    }
}

private struct TimerMoreRow: View {
    let task: TimerTask
    let now: Date
    let light: Bool
    let onOpen: () -> Void
    let onFinish: (TimerOutcome) -> Void
    @StateObject private var hoverState = ViewState(false)
    private var hover: Bool { hoverState.value }

    var body: some View {
        let due = task.isDue(at: now)
        let tint = due ? TimerWidget.alert : Color.primary
        HStack(spacing: 10) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.13), lineWidth: 2.2)
                Circle().trim(from: 0, to: due ? 1 : task.progress(at: now))
                    .stroke(tint, style: StrokeStyle(lineWidth: 2.2, lineCap: .round)).rotationEffect(.degrees(-90))
                Text(verbatim: due ? "!" : TimerMath.ringLabel(minutes: task.minutesLeft(at: now)))
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.5)
            }
            .frame(width: 28, height: 28)
            Text(task.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
            Spacer(minLength: 4)
            if hover {
                HStack(spacing: 4) {
                    button("xmark", .primary, "Cancel timer") { onFinish(.cancelled) }
                    button("checkmark", .green, "Done") { onFinish(.done) }
                }
            } else {
                Text(verbatim: due ? "Due" : TimerMath.label(minutes: task.minutesLeft(at: now)))
                    .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(.horizontal, 8)
        .frame(height: TimerMoreList.rowHeight)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(hover ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .onHover { hoverState.value = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }

    private func button(_ symbol: String, _ color: Color, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9.5, weight: .bold)).foregroundStyle(color)
                .frame(width: 22, height: 22)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
