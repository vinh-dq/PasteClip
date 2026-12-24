import AppKit
import PasteClipCore
import PasteClipSystem
import SwiftUI
import UserNotifications

/// What macOS has to allow, in the order it's asked for: the screen last, as PasteClip has to open again after it.
enum Permission: String, CaseIterable, Identifiable {
    case clipboard, paste, notifications, screen
    var id: String { rawValue }

    var title: String {
        switch self {
        case .clipboard: "Keep what you copy"
        case .paste: "Paste straight into apps"
        case .notifications: "Tell you when a timer ends"
        case .screen: "Screenshots and text from the screen"
        }
    }

    var words: String {
        switch self {
        case .clipboard: "Reads the clipboard without asking each time."
        case .paste: "Without it, clips are copied and you press ⌘V."
        case .notifications: "One notification for each timer, nothing else."
        case .screen: "Only when you press its shortcut. Kept on this Mac."
        }
    }

    var symbol: String {
        switch self {
        case .clipboard: "doc.on.clipboard"
        case .paste: "arrow.turn.down.left"
        case .notifications: "timer"
        case .screen: "camera.viewfinder"
        }
    }

    /// Notifications are told later, by `PermissionsModel`.
    var isOn: Bool {
        switch self {
        case .clipboard:
            guard #available(macOS 15.4, *) else { return true }
            return ![.ask, .alwaysDeny].contains(NSPasteboard.general.accessBehavior)
        case .paste: return Paster.isTrusted
        case .notifications: return true
        case .screen: return CGPreflightScreenCaptureAccess()
        }
    }

    /// Turned on in System Settings, though this run of PasteClip isn't told: only then do other apps'
    /// windows show their names.
    var needsReopening: Bool {
        guard self == .screen, !isOn else { return false }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { window in
            (window[kCGWindowOwnerPID as String] as? Int32) != getpid() && (window[kCGWindowLayer as String] as? Int) == 0
                && (window[kCGWindowName as String] as? String)?.isEmpty == false
        }
    }

    /// Has macOS ask, which also puts PasteClip in its list, and opens that list when macOS doesn't: turned
    /// off or refused not long ago, it says nothing at all, and the wait would never end.
    func request() {
        switch self {
        case .clipboard, .notifications: return openSettings()
        case .paste: Paster.requestTrust()
        case .screen: CGRequestScreenCaptureAccess()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if !isOn, !Self.macOSAsks { openSettings() }
        }
    }

    /// Whether macOS shows its question about a permission now.
    private static var macOSAsks: Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { ["universalAccessAuthWarn", "UserNotificationCenter"].contains($0[kCGWindowOwnerName as String] as? String) }
    }

    /// Its page in System Settings.
    func openSettings() {
        let page = switch self {
        case .clipboard: "com.apple.preference.security?Privacy_Pasteboard"
        case .paste: "com.apple.preference.security?Privacy_Accessibility"
        case .notifications: "com.apple.Notifications-Settings.extension"
        case .screen: "com.apple.preference.security?Privacy_ScreenCapture"
        }
        if let url = URL(string: "x-apple.systempreferences:" + page) { NSWorkspace.shared.open(url) }
    }

    /// A list the app can be dragged into when it isn't there.
    var hasList: Bool { self == .paste || self == .screen }

    /// Opens PasteClip again once this one has quit.
    static func reopen() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; open \"$2\"", "sh", "\(getpid())", Bundle.main.bundlePath]
        try? process.run()
        // From the run loop rather than from a task: a picture being marked up is saved before quitting,
        // which needs the main queue to go on meanwhile.
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
    }
}

/// Follows what's allowed while it's being asked for, and goes from one to the next.
final class PermissionsModel: ObservableObject {
    enum State { case on, off, waiting, reopen, refused }

    let shown: [Permission]
    @Published private(set) var states: [Permission: State] = [:]
    /// Being asked for one after another.
    @Published private(set) var isRunning = false
    /// Something was just turned on: the window comes back to the front.
    var onChange: (Permission) -> Void = { _ in }
    private var timer: Timer?
    /// Said no to before: only System Settings can turn notifications on, so a no there isn't news.
    private var notificationsInSettings = false

    init(_ shown: [Permission]) {
        self.shown = shown
        for permission in shown where permission != .notifications { states[permission] = permission.isOn ? .on : .off }
        if shown.contains(.notifications) { states[.notifications] = .off }
    }

    var left: [Permission] { shown.filter { [.off, .waiting].contains(states[$0]) } }
    /// Offered while waiting for the screen too: macOS doesn't always tell a running app.
    var waiting: Permission? { shown.first { states[$0] == .waiting } }
    var needsReopening: Bool { states[.screen] == .reopen || states[.screen] == .waiting }

    func watch() {
        look()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in self?.look() }
    }

    func stopWatching() {
        timer?.invalidate()
        timer = nil
        isRunning = false
    }

    private func look() {
        if shown.contains(.notifications), states[.notifications] != .on, Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
                let status = settings.authorizationStatus
                DispatchQueue.main.async {
                    guard let self else { return }
                    if status == .authorized || status == .provisional { self.found(.notifications, .on) }
                    else if status == .denied, !self.notificationsInSettings { self.found(.notifications, .refused) }
                }
            }
        }
        for permission in shown where permission != .notifications && states[permission] != .on {
            if permission.isOn { found(permission, .on) } else if permission.needsReopening { found(permission, .reopen) }
        }
    }

    private func found(_ permission: Permission, _ state: State) {
        guard states[permission] != state else { return }
        let was = states[permission]
        states[permission] = state
        guard was == .waiting else { return }
        onChange(permission)
        if isRunning { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.next() } }
    }

    func askAll() {
        isRunning = true
        next()
    }

    private func next() {
        guard isRunning, !states.values.contains(.waiting) else { return }
        guard let permission = shown.first(where: { states[$0] == .off }) else { return isRunning = false }
        ask(permission)
    }

    func ask(_ permission: Permission) {
        if permission == .notifications {
            if states[permission] == .refused {
                notificationsInSettings = true
                states[permission] = .waiting
                return permission.openSettings()
            }
            states[permission] = .waiting
            // Not asked again when the first timer is added.
            UserDefaults.standard.set(true, forKey: "timerNotificationsAsked")
            return UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
        }
        states[permission] = .waiting
        permission.request()
    }

    /// Not now: on to the next one.
    func skip(_ permission: Permission) {
        states[permission] = .refused
        if isRunning { next() }
    }
}

// MARK: - Windows

/// Glass without a title bar, moved by any empty space.
private final class PermissionsPanel: NSPanel {
    /// The card leaves the keys with the app in front, where ⌘V goes.
    private let floats: Bool

    init(floats: Bool) {
        self.floats = floats
        super.init(contentRect: .zero, styleMask: floats ? [.borderless, .nonactivatingPanel, .fullSizeContentView] : [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        level = floats ? NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1) : .normal
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
    }

    override var canBecomeKey: Bool { !floats }
}

/// The first time PasteClip opens: what it does, and everything macOS has to allow, one after the other.
final class WelcomeController {
    private let settings: AppSettings
    private let access: AIAccess
    private var panel: PermissionsPanel?
    private var model: PermissionsModel?
    private let tone = GlowTone()
    private var halo: GlowHalo?
    var openSettings: () -> Void = {}
    var isOpen: Bool { panel != nil }

    init(settings: AppSettings, access: AIAccess) {
        self.settings = settings
        self.access = access
    }

    /// At launch: until it was gone through once, unless everything is allowed already.
    func showIfNeeded(isNew: Bool) {
        guard !settings.welcomeDone else { return }
        if !isNew, Permission.allCases.allSatisfy(\.isOn) { return settings.welcomeDone = true }
        show()
    }

    func show() {
        if let panel { return bringUp(panel) }
        access.refresh()
        let model = PermissionsModel(Permission.allCases.filter { permission in
            switch permission {
            case .clipboard: !permission.isOn
            case .notifications: settings.timerEnabled
            default: true
            }
        })
        let panel = PermissionsPanel(floats: false)
        let view = HostingView(rootView: WelcomeView(model: model, settings: settings, access: access, tone: tone,
                                                     setUpAI: { [weak self] in self?.openSettings() }, close: { [weak self] in self?.close() }))
        panel.contentView = view
        let size = view.fittingSize, room = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        panel.setFrame(NSRect(x: room.midX - size.width / 2, y: room.midY - size.height / 2 + room.height * 0.08, width: size.width, height: size.height), display: true)
        halo = GlowHalo(around: panel, kind: .panel, cornerRadius: WelcomeView.cornerRadius, tone: tone)
        model.onChange = { [weak self] _ in if let panel = self?.panel { self?.bringUp(panel) } }
        self.panel = panel
        self.model = model
        bringUp(panel)
        model.watch()
    }

    private func bringUp(_ panel: NSPanel) {
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        halo?.syncVisibility()
    }

    private func close() {
        settings.welcomeDone = true
        model?.stopWatching()
        model = nil
        panel?.orderOut(nil)
        halo?.syncVisibility()
        halo = nil
        panel = nil
    }
}

/// Asked for in the middle of something: why, and then on with it. What was being done isn't lost.
final class PermissionCard {
    static let shared = PermissionCard()
    private var panel: PermissionsPanel?
    private var model: PermissionsModel?
    private let tone = GlowTone()
    private var halo: GlowHalo?
    var isOpen: Bool { panel != nil }
    /// A few words at the bottom of the screen.
    var say: (String) -> Void = { _ in }
    private var then: () -> Void = {}
    /// Said no since PasteClip opened: it isn't asked at every paste.
    private var declined: Set<Permission> = []

    /// Pastes what's on the clipboard, having asked for the permission first when it's missing. False if
    /// it wasn't given before and the user has to press ⌘V, which is said.
    @discardableResult
    func paste(after delay: TimeInterval) -> Bool {
        if Paster.isTrusted {
            Paster.pasteIntoFrontApp(after: delay)
            return true
        }
        let front = NSWorkspace.shared.frontmostApplication
        let change = NSPasteboard.general.changeCount, asked = Date()
        // Another one being answered in System Settings isn't taken away.
        guard !declined.contains(.paste), model?.shown == [.paste] || model?.states.values.contains(.waiting) != true else {
            say("Copied. Press ⌘V to paste")
            return false
        }
        keysBefore = Self.keysPressed
        show(.paste, title: "Copied. Press ⌘V to paste", words: "Or allow it once: PasteClip pastes this one, and every one after it.") {
            // Back to where it was going, unless something else was copied since, or ⌘V may have been pressed.
            guard let front, NSPasteboard.general.changeCount == change, Date().timeIntervalSince(asked) < 120, !Self.shared.typedMeanwhile else {
                return Self.shared.say("Done. PasteClip pastes for you from now on")
            }
            Self.bringBack(front) { back in
                if back { Paster.pasteIntoFrontApp(after: 0.1) } else { Self.shared.say("Allowed. Press ⌘V to paste this one") }
            }
        }
        return false
    }

    /// Any key pressed between the card and Allow: only how many were, not which.
    private var keysBefore: UInt32 = 0
    private var typedMeanwhile = false
    private static var keysPressed: UInt32 { CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown) }

    private static func bringBack(_ app: NSRunningApplication, then: @escaping (Bool) -> Void) {
        app.activate()
        func check(_ tries: Int) {
            let isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
            if isFront || tries == 0 || app.isTerminated { return then(isFront) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { check(tries - 1) }
        }
        check(12)
    }

    func askForScreen() {
        show(.screen, title: "Let PasteClip see the screen?", words: "It's read only when you press the shortcut, and what's read stays on this Mac.") {}
    }

    private func show(_ permission: Permission, title: String, words: String, then: @escaping () -> Void) {
        // Already asking for it: it goes on with what was done last. One being answered stays.
        if model?.shown == [permission] { self.then = then }
        if model?.shown == [permission] || model?.states.values.contains(.waiting) == true { return }
        self.then = then
        close()
        let model = PermissionsModel([permission]), panel = PermissionsPanel(floats: true)
        let view = HostingView(rootView: PermissionCardView(model: model, permission: permission, title: title, words: words, tone: tone, asked: { [weak self] in self?.typedMeanwhile = Self.keysPressed != self?.keysBefore }) { [weak self] in
            self?.declined.insert(permission)
            self?.close()
        })
        panel.contentView = view
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let size = view.fittingSize, room = screen.visibleFrame
        panel.setFrame(NSRect(x: room.midX - size.width / 2, y: room.minY + 90, width: size.width, height: size.height), display: true)
        halo = GlowHalo(around: panel, kind: .panel, cornerRadius: PermissionCardView.cornerRadius, tone: tone)
        model.onChange = { [weak self] _ in
            guard model.states[permission] == .on else { return }
            self?.close()
            self?.then()
        }
        self.panel = panel
        self.model = model
        // The keys stay with the app in front, where ⌘V may be pressed.
        panel.orderFrontRegardless()
        halo?.syncVisibility()
        model.watch()
        leave(model, permission)
    }

    /// Left alone, it goes by itself, and isn't shown at the next paste. Waiting for an answer it stays
    /// longer: macOS doesn't tell when it was a no.
    private func leave(_ model: PermissionsModel, _ permission: Permission, _ waited: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self, weak model] in
            guard let self, let model, self.model === model, model.states[permission] != .reopen else { return }
            if model.states[permission] == .waiting, waited < 10 { return self.leave(model, permission, waited + 1) }
            if let frame = self.panel?.frame, frame.contains(NSEvent.mouseLocation) { return self.leave(model, permission) }
            self.declined.insert(permission)
            self.close()
        }
    }

    private func close() {
        model?.stopWatching()
        model = nil
        panel?.orderOut(nil)
        halo?.syncVisibility()
        halo = nil
        panel = nil
    }
}

// MARK: - Views

private struct PermissionGlass: ViewModifier {
    let radius: CGFloat
    let tone: GlowTone
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background(WindowDragArea())
            .background(Color(nsColor: .windowBackgroundColor).opacity(TranslationView.backing(colorScheme)))
            .lightRim(cornerRadius: radius, tone: tone)
            .background(GlassBackground(cornerRadius: radius))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .glassEdge(cornerRadius: radius)
    }
}

struct WelcomeView: View {
    @ObservedObject var model: PermissionsModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var access: AIAccess
    let tone: GlowTone
    let setUpAI: () -> Void
    let close: () -> Void
    static let cornerRadius: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Welcome to PasteClip").font(.system(size: 21, weight: .semibold)).allowsHitTesting(false)
            Text("Copy as usual. \(settings.shelfHotKey.map { "Press \($0.display)" } ?? "Click its icon in the menu bar") to see everything you copied.")
                .font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 3).allowsHitTesting(false)
            VStack(spacing: 0) {
                ForEach(model.shown) { permission in
                    row(permission.symbol, permission.title, permission.words) { status(permission) }
                    Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
                }
                ai
            }
            .padding(.top, 14)
            // Room for two lines: the window keeps its size.
            footer.frame(height: 34).padding(.top, 14)
        }
        .padding(24)
        .frame(width: 540)
        .modifier(PermissionGlass(radius: Self.cornerRadius, tone: tone))
    }

    private func row(_ symbol: String, _ title: String, _ words: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 13) {
            Group {
                if symbol == AIColors.symbol { AISymbol(size: 15) } else { Image(systemName: symbol).font(.system(size: 14, weight: .medium)) }
            }
            .frame(width: 34, height: 34).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                Text(words).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .allowsHitTesting(false)
            Spacer(minLength: 8)
            trailing()
        }
        .frame(minHeight: 58)
    }

    @ViewBuilder private func status(_ permission: Permission) -> some View {
        switch model.states[permission] ?? .off {
        case .on: PermissionOn(words: "On")
        case .off: CapsuleButton(title: "Turn On") { model.ask(permission) }
        case .waiting: CapsuleButton(title: "Skip") { model.skip(permission) }
        case .refused: CapsuleButton(title: "Turn On") { model.ask(permission) }
        case .reopen: Text("On after reopening").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var ai: some View {
        if settings.aiEnabled {
            if access.canAsk {
                row(AIColors.symbol, "AI", access.usesKey() ? "Answers with your \(access.provider()) key." : "Apple Intelligence is ready on this Mac. No key needed.") { PermissionOn(words: "Ready") }
            } else {
                row(AIColors.symbol, "AI", "Works with Apple Intelligence, or a free Gemini key.") { CapsuleButton(title: "Set Up…", action: setUpAI) }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let waiting = model.waiting, waiting.hasList { PermissionDragIcon() }
            Text(model.waiting.map(PermissionWait.words) ?? (model.states[.screen] == .reopen ? "macOS needs PasteClip to open again for the screen." : model.left.isEmpty ? "Everything can be changed in Settings." : "macOS asks for each one, one after the other."))
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).allowsHitTesting(false)
            Spacer(minLength: 8)
            if let waiting = model.waiting {
                CapsuleButton(title: "Open Settings", prominent: waiting != .screen) { waiting.openSettings() }
                if waiting == .screen { CapsuleButton(title: "Reopen", prominent: true) { Permission.reopen() } }
            } else if model.needsReopening {
                CapsuleButton(title: "Later", action: close)
                CapsuleButton(title: "Reopen PasteClip", prominent: true) { Permission.reopen() }
            } else if model.left.isEmpty {
                CapsuleButton(title: "Start", prominent: true, action: close)
            } else {
                CapsuleButton(title: "Later", action: close)
                CapsuleButton(title: "Turn On All", prominent: true) { model.askAll() }.disabled(model.isRunning)
            }
        }
    }
}

enum PermissionWait {
    static func words(_ permission: Permission) -> String {
        switch permission {
        case .paste: "Turn on PasteClip in the list. Not there? Drag this icon into it."
        case .screen: "Turn on PasteClip in the list, then reopen it. Not there? Drag this icon into it."
        case .clipboard: "Turn on PasteClip in System Settings."
        case .notifications: "Click Allow where macOS asks, or turn it on in System Settings."
        }
    }
}

/// PasteClip itself, to drag into a list of System Settings it's missing from.
struct PermissionDragIcon: View {
    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)).resizable().frame(width: 32, height: 32)
            .onDrag { NSItemProvider(contentsOf: Bundle.main.bundleURL) ?? NSItemProvider() }
            .help("Drag into the list in System Settings").accessibilityLabel("PasteClip, to drag into System Settings")
    }
}

/// Settings → General → Permissions: the same, any time.
struct PermissionsGroup: View {
    @StateObject private var model: PermissionsModel

    init(settings: AppSettings) {
        _model = StateObject(wrappedValue: PermissionsModel(Permission.allCases.filter {
            switch $0 {
            case .clipboard: !$0.isOn
            case .notifications: settings.timerEnabled
            default: true
            }
        }))
    }

    var body: some View {
        SettingsGroup("Permissions") {
            ForEach(model.shown) { permission in
                let state = model.states[permission] ?? .off
                SettingRow(permission.title, state == .waiting ? PermissionWait.words(permission) : state == .reopen ? "On after PasteClip opens again." : permission.words) {
                    HStack(spacing: 8) {
                        switch state {
                        case .on: PermissionOn(words: "On")
                        case .off, .refused: Button("Turn On…") { model.ask(permission) }
                        case .waiting:
                            if permission.hasList { PermissionDragIcon() }
                            Button("Open System Settings") { permission.openSettings() }
                        case .reopen: EmptyView()
                        }
                        if permission == .screen, model.needsReopening { Button("Reopen PasteClip") { Permission.reopen() } }
                    }
                }
            }
        }
        .onAppear {
            // Back in front once it's on.
            model.onChange = { _ in NSApp.activate() }
            model.watch()
        }
        .onDisappear { model.stopWatching() }
    }
}

private struct PermissionOn: View {
    let words: String

    var body: some View {
        Label(words, systemImage: "checkmark.circle.fill").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.green).allowsHitTesting(false)
    }
}

struct PermissionCardView: View {
    @ObservedObject var model: PermissionsModel
    let permission: Permission
    let title: String
    let words: String
    let tone: GlowTone
    var asked: () -> Void = {}
    let decline: () -> Void
    static let cornerRadius: CGFloat = 20

    private var state: PermissionsModel.State { model.states[permission] ?? .off }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 14, weight: .semibold)).allowsHitTesting(false)
            Text(state == .waiting ? PermissionWait.words(permission)
                 : state == .reopen ? "It's on. macOS needs PasteClip to open again before it can see the screen." : words)
                .font(.system(size: 12.5)).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading).allowsHitTesting(false)
            HStack(spacing: 6) {
                if state == .waiting, permission.hasList { PermissionDragIcon() }
                Spacer(minLength: 0)
                CapsuleButton(title: "Not Now", action: decline)
                if state == .waiting {
                    CapsuleButton(title: "Open Settings", prominent: permission != .screen) { permission.openSettings() }
                    if permission == .screen { CapsuleButton(title: "Reopen", prominent: true) { Permission.reopen() } }
                } else if model.needsReopening {
                    CapsuleButton(title: "Reopen PasteClip", prominent: true) { Permission.reopen() }
                } else {
                    CapsuleButton(title: "Allow…", prominent: true) {
                        asked()
                        model.ask(permission)
                    }
                }
            }
            .padding(.top, 8)
        }
        .padding(16)
        .frame(width: 380)
        .modifier(PermissionGlass(radius: Self.cornerRadius, tone: tone))
    }
}
