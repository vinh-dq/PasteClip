import AppKit
import PasteClipCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

final class SettingsWindowController {
    private var window: NSWindow?
    private let settings: AppSettings
    private let store: ClipStore
    private let keys: APIKeys
    private let notes: NoteStore
    private let page = ViewState(SettingsPage.general)
    private let place = ViewState(SettingsPlace?.none)

    init(settings: AppSettings, store: ClipStore, keys: APIKeys, notes: NoteStore) {
        self.settings = settings
        self.store = store
        self.keys = keys
        self.notes = notes
    }

    func show(_ initialPage: SettingsPage? = nil, at place: SettingsPlace? = nil) {
        self.place.value = place
        // The page of something turned off: where it can be turned on.
        if let initialPage { page.value = initialPage.isShown(settings) ? initialPage : .features }
        if window == nil {
            let root = SettingsView(settings: settings, store: store, keys: keys, notes: notes, page: page, place: self.place)
            let window = NSWindow(contentViewController: NSHostingController(rootView: root))
            window.title = "PasteClip Settings"
            window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            // An empty toolbar gives the window its larger corners, with the traffic lights set in from them.
            window.toolbar = NSToolbar()
            window.toolbarStyle = .unified
            window.titlebarSeparatorStyle = .none
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        // PasteClip has no Dock icon, so macOS often ignores a plain activate() sent while the
        // menu bar menu is still closing: the window stayed behind until the next click. Asking
        // after the menu is gone, and ordering the window front by force, makes the first click work.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            self?.window?.makeKeyAndOrderFront(nil)
        }
    }
}

/// The parts of the app that belong together, the same in Settings, the menu and the list of shortcuts.
enum FeatureGroup: CaseIterable {
    case clipboard, screen, text, extras

    var title: String {
        switch self {
        case .clipboard: "Clipboard"
        case .screen: "Screen"
        case .text: "Text & AI"
        case .extras: "Extras"
        }
    }

    var words: String {
        switch self {
        case .clipboard: "Everything you copy, ready to use again"
        case .screen: "Take what you see"
        case .text: "Understand it, change it"
        case .extras: "Not about copying, but close at hand"
        }
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, features, shortcuts, privacy, shelf, screenshots, ai, translation, timer, notes
    var id: String { rawValue }

    var title: String {
        switch self {
        case .ai: "AI"
        case .screenshots: "Capture"
        default: rawValue.capitalized
        }
    }

    /// The part of the app it's about; nil for all of it.
    var group: FeatureGroup? {
        switch self {
        case .general, .features, .shortcuts, .privacy: nil
        case .shelf: .clipboard
        case .screenshots: .screen
        case .ai, .translation: .text
        case .timer, .notes: .extras
        }
    }

    /// What is turned off has no page.
    func isShown(_ settings: AppSettings) -> Bool {
        switch self {
        case .screenshots: settings.captureEnabled
        case .ai: settings.aiEnabled
        case .translation: settings.translationEnabled
        case .timer: settings.timerEnabled
        case .notes: settings.notesEnabled
        default: true
        }
    }

    static func shown(_ settings: AppSettings) -> [SettingsPage] { allCases.filter { $0.isShown(settings) } }

    var subtitle: String {
        switch self {
        case .general: return "The basics, and how long clips are kept."
        case .features: return "Use what you need. The rest stays out of sight."
        case .shelf: return "Everything you copy, one key away."
        case .screenshots: return "Capture anything on the screen, or just its text."
        case .ai: return "Summarize, rewrite and ask about anything you copy."
        case .translation: return "Select text anywhere and read it in your language."
        case .timer: return "Small rings that keep you on time."
        case .notes: return "Quick notes, tucked into the edge of the screen."
        case .privacy: return "What PasteClip doesn't save, and what stays out of sight."
        case .shortcuts: return "Click a shortcut, then press the keys you want."
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .features: return "square.grid.2x2"
        case .shelf: return "rectangle.bottomthird.inset.filled"
        case .screenshots: return "camera.viewfinder"
        case .ai: return "sparkles"
        case .translation: return "character.bubble"
        case .timer: return "timer"
        case .notes: return "note.text"
        case .privacy: return "hand.raised"
        case .shortcuts: return "keyboard"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    let store: ClipStore
    let keys: APIKeys
    let notes: NoteStore
    @ObservedObject var page: ViewState<SettingsPage>
    var place = ViewState(SettingsPlace?.none)
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Color.primary.opacity(0.07)).frame(width: 1).ignoresSafeArea()
            detail
        }
        .frame(width: SettingsMetrics.window.width, height: SettingsMetrics.window.height)
    }

    /// "Version 1.2 (34)", from the app's Info.plist.
    private static var versionText: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "–"
        let build = info["CFBundleVersion"] as? String
        return "Version \(version)" + (build.map { " (\($0))" } ?? "")
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            let shown = SettingsPage.shown(settings)
            ForEach(shown.filter { $0.group == nil }) { item($0) }
            ForEach(FeatureGroup.allCases, id: \.self) { group in
                let pages = shown.filter { $0.group == group }
                if !pages.isEmpty {
                    Text(group.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.quiet)
                        .padding(.leading, 12).padding(.top, 10).padding(.bottom, 1).accessibilityAddTraits(.isHeader)
                    ForEach(pages) { item($0) }
                }
            }
            Spacer(minLength: 0)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([store.directory])
            } label: {
                Label("Show Data in Finder", systemImage: "folder").contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.quiet)
            .font(.system(size: 12))
            .padding(.horizontal, 12)
            Text(Self.versionText)
                .font(.system(size: 11))
                .foregroundStyle(.quiet)
                .padding(.horizontal, 12)
                .padding(.top, 6)
        }
        .slidingFill(page.value) { CapsuleFill(prominent: true) }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 14)
        .frame(width: SettingsMetrics.sidebar)
        .background {
            (colorScheme == .dark ? Color(red: 0.2, green: 0.18, blue: 0.27).opacity(0.62) : Color(red: 0.925, green: 0.914, blue: 0.965).opacity(0.74))
                .background(VisualEffect(material: .sidebar))
                .ignoresSafeArea()
        }
        // ↑ and ↓ go through the pages, as in a list.
        .focusable()
        .focusEffectDisabled()
        .onMoveCommand { direction in
            let all = SettingsPage.shown(settings)
            guard let i = all.firstIndex(of: page.value) else { return }
            if direction == .up, i > 0 { page.value = all[i - 1] }
            if direction == .down, i < all.count - 1 { page.value = all[i + 1] }
        }
    }

    private func item(_ p: SettingsPage) -> some View { SidebarItem(page: p, picked: page.value == p) { page.value = p } }

    private var detail: some View {
        SettingsPageView(title: page.value.title, subtitle: page.value.subtitle, place: place) {
            switch page.value {
            case .general: GeneralPage(settings: settings, store: store)
            case .features: FeaturesPage(settings: settings)
            case .shelf: ShelfPage(settings: settings)
            case .screenshots: ScreenshotsPage(settings: settings)
            case .ai: AIPage(settings: settings, keys: keys)
            case .translation: TranslationPage(settings: settings, keys: keys)
            case .timer: TimerPage(settings: settings)
            case .notes: NotesPage(settings: settings, notes: notes)
            case .privacy: PrivacyPage(settings: settings)
            case .shortcuts: ShortcutsPage(settings: settings)
            }
        }
        // Each page starts at its top.
        .id(page.value)
        .buttonStyle(SettingsButtonStyle())
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            (colorScheme == .dark ? Color(red: 0.125, green: 0.12, blue: 0.155).opacity(0.86) : Color(red: 0.972, green: 0.967, blue: 0.985).opacity(0.86))
                .background(VisualEffect(material: .underWindowBackground))
                .ignoresSafeArea()
        }
    }
}

private struct SidebarItem: View {
    let page: SettingsPage
    let picked: Bool
    let action: () -> Void
    @StateObject private var hovering = ViewState(false)

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: page.symbol).font(.system(size: 13, weight: .medium)).frame(width: 18)
                    .opacity(picked ? 1 : 0.75)
                Text(page.title).font(.system(size: 13, weight: .medium))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(height: 32)
            .background(Capsule().fill(Color.primary.opacity(hovering.value && !picked ? 0.07 : 0)))
            .foregroundStyle(picked ? Color.onInk : .primary)
            .slidesWhenPicked(picked)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovering.value = $0 }
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

// MARK: - Features

/// Every part of the app with a switch, in the groups the menu and the other pages have.
private struct FeaturesPage: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        group(.clipboard) {
            row("doc.on.clipboard", "Clipboard history", "The shelf, search and pinboards", settings.shelfHotKey, isOn: nil)
            row("square.stack.3d.up", "Paste stack", "Copy several things, paste them in order", settings.stackHotKey, isOn: $settings.stackEnabled)
        }
        group(.screen) {
            row("camera.viewfinder", "Capture", "A picture, or just the text in it", settings.screenshotHotKey, isOn: $settings.captureEnabled)
            row("pip", "Floating images", "Keep a picture above every window", settings.floatImageKey, isOn: $settings.floatEnabled)
        }
        group(.text) {
            row(AIColors.symbol, "Ask and edit with AI", "Ask about a clip or selected text, or rewrite it. Off, nothing is sent", settings.aiHotKey, isOn: $settings.aiEnabled)
            row("character.bubble", "Translate", "Selected text, pictures and the screen", settings.translateHotKey, isOn: $settings.translationEnabled)
        }
        group(.extras, footer: "Off, its buttons, menu items and shortcuts go away. Nothing you made is deleted.") {
            row("timer", "Timers", "Small rings beside the Dock", settings.newTimerHotKey, isOn: $settings.timerEnabled)
            row("note.text", "Notes", "Tucked into the edge of the screen", settings.newNoteHotKey, isOn: $settings.notesEnabled)
        }
    }

    private func group<Rows: View>(_ group: FeatureGroup, footer: String? = nil, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(group.title).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text(group.words).font(.system(size: 11.5)).foregroundStyle(.quiet)
            }
            .padding(.horizontal, 4)
            SettingsGroup(footer: footer) { rows() }
        }
    }

    /// `isOn` is nil for what the app is made for.
    private func row(_ symbol: String, _ title: String, _ words: String, _ key: KeyCombo?, isOn: Binding<Bool>?) -> some View {
        HStack(spacing: 12) {
            Group { if symbol == AIColors.symbol { AISymbol(size: 14) } else { Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(.quiet) } }
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13))
                Text(words).font(.system(size: 11.5)).foregroundStyle(.quiet).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let key, isOn?.wrappedValue != false { Text(key.display).font(.system(size: 12)).foregroundStyle(.faint) }
            if let isOn { Toggle(title, isOn: isOn).toggleStyle(FlatSwitch()).labelsHidden().accessibilityHint(words) } else {
                Text("Always on").font(.system(size: 12)).foregroundStyle(.faint)
            }
        }
        .settingsRow()
    }
}

// MARK: - General

private struct GeneralPage: View {
    @ObservedObject var settings: AppSettings
    let store: ClipStore
    @StateObject private var launchAtLogin = ViewState(SMAppService.mainApp.status == .enabled)

    var body: some View {
        SettingsGroup {
            SettingToggle("Open at login", isOn: $launchAtLogin.value)
                .onChange(of: launchAtLogin.value) { _, on in setLaunchAtLogin(on) }
            SettingToggle("Sound effects", isOn: $settings.playSounds)
            SettingRow("Appearance") {
                PillPicker(label: "Appearance", values: AppAppearance.allCases, selection: $settings.appearance, title: \.shortTitle)
            }
        }
        PermissionsGroup(settings: settings)
        SettingsGroup("History", footer: "Clips on a pinboard are always kept.") {
            SettingRow("Keep clips for") {
                StepSlider(name: "Keep clips for", steps: ClipAge.steps, title: ClipAge.title, value: Binding { settings.retentionMinutes } set: { keep(settings.historyLimit, for: $0) })
            }
            SettingRow("Keep at most") {
                StepSlider(name: "Keep at most", steps: AppSettings.historyLimits, title: { "\($0.formatted()) clips" }, value: Binding { settings.historyLimit } set: { keep($0, for: settings.retentionMinutes) })
            }
            SettingRow("Erase history", "Deletes every clip that isn't on a pinboard.") {
                Button("Erase…", role: .destructive, action: eraseHistory)
            }
        }
        UpdatesGroup()
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            launchAtLogin.value = SMAppService.mainApp.status == .enabled
            NSAlert(error: error).runModal()
        }
    }

    /// A slider is let go in the wrong place easily, and what goes then doesn't come back: said first.
    private func keep(_ limit: Int, for minutes: Int) {
        guard limit != settings.historyLimit || minutes != settings.retentionMinutes else { return }
        let set = {
            if settings.historyLimit != limit { settings.historyLimit = limit }
            if settings.retentionMinutes != minutes { settings.retentionMinutes = minutes }
        }
        // By what is kept now: clips given time by an update aren't counted as lost by the other slider.
        let lost = store.losing(limit: limit, minutes: minutes == settings.retentionMinutes ? 0 : minutes)
        guard lost > 0 else { return set() }
        // After the slider has let go of the mouse.
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = lost == 1 ? "Delete 1 clip now?" : "Delete \(lost.formatted()) clips now?"
            alert.informativeText = "They are older or more than what you want to keep. Clips on a pinboard stay. This can't be undone."
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn { set() }
        }
    }

    private func eraseHistory() {
        let alert = NSAlert()
        alert.messageText = "Erase clipboard history?"
        alert.informativeText = "Clips on a pinboard and pinned AI chats are kept; other AI chats are deleted too. This can't be undone."
        alert.addButton(withTitle: "Erase")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { store.clearHistory() }
    }
}

private extension AppAppearance {
    /// Short enough for a row of choices.
    var shortTitle: String { self == .system ? "System" : title }
}

// MARK: - Shelf

private struct ShelfPage: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        ShelfPreview(edge: settings.shelfEdge, mode: settings.pasteMode, openKeys: settings.shelfHotKey?.caps ?? [])
        SettingsGroup {
            SettingRow("Open the shelf") { ShortcutField(combo: $settings.shelfHotKey, settings: settings) }
            SettingRow("Opens at the") {
                PillPicker(label: "Opens at the", values: ShelfEdge.allCases, selection: $settings.shelfEdge) { $0.rawValue.capitalized }
            }
            SettingRow("Choosing a clip") {
                PillPicker(label: "Choosing a clip", values: PasteMode.allCases, selection: $settings.pasteMode) {
                    $0 == .frontApp ? "Paste into the app" : "Copy only"
                }
            }
            SettingToggle("Always paste as plain text", "Bold, colour and links are removed from what you paste.", isOn: $settings.alwaysPlainText)
        }
        // On the page of Capture, but clips are searched by it without that too.
        if !settings.captureEnabled {
            SettingsGroup("Text in pictures") { FindTextToggle(settings: settings) }
            ReadingLanguages(settings: settings)
        }
    }
}

/// How long chats are kept.
private struct RetentionSlider: View {
    let name: String
    var steps = RetentionStep.allCases
    @Binding var days: Int

    var body: some View {
        StepSlider(name: name, steps: steps.map(\.rawValue), title: { RetentionStep(days: $0).title }, value: $days)
    }
}

/// A few lengths or numbers on a slider, the one under the knob said beside it.
private struct StepSlider: View {
    let name: String
    let steps: [Int]
    let title: (Int) -> String
    @Binding var value: Int
    /// The step under the knob while it's dragged. It counts once let go: passing over Day on the
    /// way to Week must not delete what's older than a day.
    @StateObject private var draggedState = ViewState<Int?>(nil)
    @StateObject private var dragging = ViewState(false)
    private var dragged: Int? { draggedState.value }
    private var shown: Int { dragged ?? value }
    /// The step nearest to a value from an earlier version.
    private func index(_ value: Int) -> Int { steps.indices.min { abs(steps[$0] - value) < abs(steps[$1] - value) } ?? 0 }

    var body: some View {
        HStack(spacing: 10) {
            Text(title(steps[index(shown)])).font(.system(size: 12.5)).foregroundStyle(.quiet)
            FlatSlider(value: Binding(
                get: { Double(index(shown)) },
                set: {
                    let step = steps[Int($0.rounded())]
                    if dragging.value { draggedState.value = step } else { value = step }
                }
            ), range: 0...Double(steps.count - 1), label: name) { editing in
                dragging.value = editing
                if !editing, let step = dragged {
                    value = step
                    draggedState.value = nil
                }
            }
            .accessibilityValue(title(steps[index(shown)]))
        }
    }
}

// MARK: - Screenshots

private struct ScreenshotsPage: View {
    @ObservedObject var settings: AppSettings
    @StateObject private var hasAccess = ViewState(ScreenTextCapture.hasAccess)

    var body: some View {
        ScreenshotPreview(action: settings.activeScreenshotAction)
        SettingsGroup(footer: "Drag an area. At the top, or with 1, 2, 3 or Space, switch to a scrolling capture or a window; Esc cancels. "
                      + "The screenshot is always copied and kept as a clip.") {
            SettingRow("Capture the screen") { ShortcutField(combo: $settings.screenshotHotKey, settings: settings) }
            SettingRow("Afterwards") {
                PillPicker(label: "Afterwards", values: ScreenshotAction.allCases.filter { $0 != .float || settings.floatEnabled },
                           selection: Binding(get: { settings.activeScreenshotAction }, set: { settings.screenshotAction = $0 })) {
                    switch $0 {
                    case .offer: "Offer choices"
                    case .copy: "Only copy"
                    case .edit: "Mark up"
                    case .float: "Float"
                    }
                }
            }
            SettingRow("Screen recording", hasAccess.value ? "Only the area you pick is read, on this Mac."
                       : "Needed to picture the screen.") {
                if hasAccess.value {
                    Label("Allowed", systemImage: "checkmark.circle.fill").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.good)
                } else {
                    Button("Allow…") { PermissionCard.shared.askForScreen() }
                }
            }
        }
        SettingsGroup("Text in pictures", footer: "Capture, then Copy Text (C) on the card. With a shortcut of its own, it's copied in one step.") {
            SettingRow("Copy text in one step") { ShortcutField(combo: $settings.captureTextHotKey, settings: settings) }
            SettingToggle("Keep line breaks", "Turn off to join wrapped lines into paragraphs.", isOn: $settings.keepLineBreaks)
            FindTextToggle(settings: settings)
        }
        ReadingLanguages(settings: settings)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasAccess.value = ScreenTextCapture.hasAccess
        }
    }
}

private struct FindTextToggle: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        SettingToggle("Find text in copied images",
                      "Copied images can be searched, and pasted as text with \(settings.plainTextModifier.symbol) Return.",
                      isOn: $settings.findTextInImages)
    }
}

private struct ReadingLanguages: View {
    @ObservedObject var settings: AppSettings
    /// English, Vietnamese, Japanese and Chinese first, then the rest by name.
    private let languages = TextRecognizer.defaultLanguages + TextRecognizer.supportedLanguages
        .filter { !TextRecognizer.defaultLanguages.contains($0) }
        .sorted { TextRecognizer.name(of: $0).localizedStandardCompare(TextRecognizer.name(of: $1)) == .orderedAscending }

    var body: some View {
        SettingsGroup("Languages to read", note: "Turn on only the languages you read, for the most accurate text.") {
            resetButton
        } content: {
            ForEach(languages, id: \.self) { language in
                SettingToggle(TextRecognizer.name(of: language), isOn: binding(for: language))
                    .disabled(settings.textLanguages == [language])
            }
        }
    }

    private var resetButton: some View {
        Button("Reset to Defaults") { settings.textLanguages = TextRecognizer.defaultLanguages }
            .disabled(settings.textLanguages == TextRecognizer.defaultLanguages)
    }

    private func binding(for language: String) -> Binding<Bool> {
        Binding(get: { settings.textLanguages.contains(language) }, set: { on in
            settings.textLanguages.removeAll { $0 == language }
            if on { settings.textLanguages.append(language) }
        })
    }
}

// MARK: - AI

private struct AIPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var keys: APIKeys
    @StateObject private var state = ViewState(OnDeviceAI.state)
    @StateObject private var editing = ViewState<AIPrompt?>(nil)
    /// The prompt just removed, to be had back for a moment.
    @StateObject private var removed = ViewState<(at: Int, prompt: AIPrompt)?>(nil)

    private var services: [TranslationService] { TranslationService.allCases.filter(\.isAI) }
    private var service: TranslationService? {
        if let chosen = settings.aiService, keys.hasKey(chosen) { return chosen }
        return services.first(where: keys.hasKey)
    }

    var body: some View {
        AIPreview(provider: settings.aiProvider.usesKey(hasKey: service != nil, macIsReady: state.value == .ready)
                  ? service?.title ?? "My key" : "On this Mac")
        SettingsGroup(footer: "In the shelf, press A on a clip, then a number, or type what you want.") {
            SettingRow("Ask AI", "In any app: about the selected text, or a new chat when none is. Press it again to change the text instead.") {
                ShortcutField(combo: $settings.aiHotKey, settings: settings)
            }
            SettingRow("Edit selected text", "Optional: straight to changing it. Pressed again, it does the last change once more.") {
                ShortcutField(combo: $settings.editHotKey, settings: settings)
            }
        }
        SettingsGroup("Who answers", footer: "With This Mac only, nothing leaves it. With a service, only the clips you ask about are sent, to that service. "
                      + "A free Gemini key lets Google use what's sent to improve its products.") {
            SettingRow("Runs with", settings.aiProvider == .automatic ? service.map { $0.isLocal ? "\($0.title), running on this Mac." : "\($0.title), which you set up. It asks before sending anything the first time." } ?? "This Mac, until you add a service. A service gives better answers." : nil) {
                PillPicker(label: "Runs with", values: AIProvider.allCases, selection: $settings.aiProvider, title: \.title)
            }
            if settings.aiProvider != .key {
                SettingRow("Apple Intelligence", stateDetail) {
                    switch state.value {
                    case .ready: Label("Ready", systemImage: "checkmark.circle.fill").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.good)
                    case .turnedOff:
                        Button("Open System Settings…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!)
                        }
                    case .downloading:
                        Button("Open System Settings…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!)
                        }
                    case .unsupported: Text("Not available").font(.system(size: 12.5)).foregroundStyle(.quiet)
                    }
                }
            }
            if settings.aiProvider != .onDevice {
                ForEach(services.filter(keys.hasKey)) { AIKeyRow(service: $0, picked: service == $0, settings: settings, keys: keys) }
                AddServiceRow(forTranslation: false, settings: settings, keys: keys)
                if let service, services.filter(keys.hasKey).count > 1 { BackupRow(service: service, others: services.filter { keys.hasKey($0) && $0 != service }, settings: settings) }
            }
        }
        AboutYouGroup(settings: settings, onMac: !settings.aiProvider.usesKey(hasKey: service != nil, macIsReady: state.value == .ready)).id(SettingsPlace.aboutYou)
        SettingsGroup("Answers") {
            SettingRow("Language", "Of summaries, descriptions and explanations. A rewrite keeps the clip's own.") {
                Picker("Language", selection: $settings.aiLanguage) {
                    Text("Same as the clip").tag(String?.none)
                    ForEach(Translator.languages, id: \.self) { Text(Translator.name(of: $0)).tag(String?.some($0)) }
                }
                .labelsHidden().fixedSize()
            }
            SettingToggle("Keep chats", "On this Mac only. Off, they're gone when PasteClip quits, pinned ones too.", isOn: $settings.aiKeepsChats)
            if settings.aiKeepsChats {
                SettingRow("Keep chats for", "Since you last used them, up to \(AnswerHistory.limit). Pinned chats are always kept.") {
                    RetentionSlider(name: "Keep chats for", steps: [.week, .month, .quarter, .year], days: $settings.aiChatDays)
                }
            }
        }
        SettingsGroup("My prompts", note: "Prompts you use often, one click away wherever you ask AI.") {
            Button("Add Prompt…") { editing.value = AIPrompt(name: "", text: "") }
        } content: {
            if settings.aiPrompts.isEmpty {
                Text("None yet. For example: “Write a friendly reply in Japanese, under 5 sentences.”")
                    .font(.system(size: 12.5)).foregroundStyle(.quiet).settingsRow()
            }
            ForEach(settings.aiPrompts) { prompt in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(prompt.name).font(.system(size: 13)).lineLimit(1)
                        Text(prompt.text).font(.system(size: 11.5)).foregroundStyle(.quiet).lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    Button("Edit…") { editing.value = prompt }
                    Button {
                        guard let at = settings.aiPrompts.firstIndex(where: { $0.id == prompt.id }) else { return }
                        removed.value = (at, settings.aiPrompts.remove(at: at))
                        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { if removed.value?.prompt.id == prompt.id { removed.value = nil } }
                    } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).help("Remove").accessibilityLabel("Remove \(prompt.name)")
                }
                .settingsRow()
            }
            if let gone = removed.value {
                HStack(spacing: 8) {
                    Text("“\(gone.prompt.name)” removed").font(.system(size: 12.5)).foregroundStyle(.quiet).lineLimit(1)
                    Spacer(minLength: 8)
                    Button("Undo") {
                        settings.aiPrompts.insert(gone.prompt, at: min(gone.at, settings.aiPrompts.count))
                        removed.value = nil
                    }
                }
                .settingsRow()
            }
        }
        .sheet(item: $editing.value) { prompt in
            AIPromptEditor(prompt: prompt) { saved in
                if let saved {
                    if let i = settings.aiPrompts.firstIndex(where: { $0.id == saved.id }) { settings.aiPrompts[i] = saved } else { settings.aiPrompts.append(saved) }
                }
                editing.value = nil
            }
            .buttonStyle(.automatic)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in state.value = OnDeviceAI.state }
    }

    private var stateDetail: String {
        switch state.value {
        case .ready: return "Free and offline."
        case .turnedOff: return "Turn it on to use AI free and offline."
        case .downloading: return "Not ready: macOS hasn't got the model yet. In System Settings → Siri, set Siri's language to the same as your Mac's, then leave it on Wi-Fi and power."
        case .unsupported: return "Needs macOS 26 and a Mac with Apple Intelligence."
        }
    }
}

/// All that AI is told about the user, in one place: who they are, how they like to be answered, and how they write.
private struct AboutYouGroup: View {
    @ObservedObject var settings: AppSettings
    /// Apple's model answers, which isn't told of it.
    let onMac: Bool
    @StateObject private var pointed = ViewState<AnswerWish?>(nil)

    var body: some View {
        SettingsGroup("About you", footer: "Kept on this Mac, and sent along with your question to the service that answers. Not used to translate, fix grammar or read text.") {
            SettingToggle("Use it in answers", onMac ? "Works once a service such as Gemini answers. Apple’s model on this Mac gives worse answers with it, so it isn’t told." : "In chats, and when you ask about a clip.", isOn: $settings.usesAboutYou)
            part("Who you are", text: $settings.aboutYou.who) {
                field("Such as “I look after customers at a small shop. Good at writing, new to spreadsheets.”", text: limited($settings.aboutYou.who), lines: 2...5, name: "Who you are")
            }
            .modifier(Dimmed(on: !settings.usesAboutYou))
            part("How to answer", text: $settings.aboutYou.own) {
                VStack(alignment: .leading, spacing: 6) {
                    // Two rows of the same buttons, so that none moves when one is picked: how much and in what words, then how it deals with you.
                    ForEach(Array(stride(from: 0, to: AnswerWish.allCases.count, by: 4)), id: \.self) { i in
                        HStack(spacing: 6) { ForEach(AnswerWish.allCases[i..<i + 4]) { WishButton(wish: $0, settings: settings, pointed: pointed) } }
                    }
                    Text(told).font(.system(size: 11.5)).foregroundStyle(.quiet).lineLimit(1).frame(height: 18)
                        .animation(.easeOut(duration: 0.12), value: told)
                }
                .padding(.top, 3)
                field("Anything else, such as “Prices in euros.”", text: limited($settings.aboutYou.own), lines: 1...4, name: "How to answer, in your own words")
            }
            .modifier(Dimmed(on: !settings.usesAboutYou))
            part("How you write", detail: "for My style and replies") {
                field("Paste two or three messages you wrote, or describe it: “Short sentences. No emoji.”", text: $settings.writingStyle, lines: 2...6, name: "How you write")
            }
        }
    }

    private var told: String {
        if let wish = pointed.value { return wish.explained }
        let picked = settings.aboutYou.wishes
        if picked.count > AboutYou.many { return "With this many at once, AI follows each one less closely." }
        return picked.isEmpty ? "Pick what you miss in answers. Point at one to see what it does." : "Point at one to see what it does."
    }

    private func limited(_ text: Binding<String>) -> Binding<String> {
        Binding(get: { text.wrappedValue }, set: { text.wrappedValue = String($0.prefix(AboutYou.limit)) })
    }

    private func part<Content: View>(_ title: String, detail: String? = nil, text: Binding<String>? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(title).font(.system(size: 13))
                if let detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(.quiet) }
                Spacer(minLength: 8)
                // Only near the end: until then nobody has to think of it.
                if let left = text.map({ AboutYou.limit - $0.wrappedValue.count }), left < 150 {
                    Text("\(left) left").font(.system(size: 11)).monospacedDigit().foregroundStyle(.quiet)
                }
            }
            content()
        }
        .padding(.vertical, 4).settingsRow()
    }

    private func field(_ prompt: String, text: Binding<String>, lines: ClosedRange<Int>, name: String) -> some View {
        TextField("", text: text, axis: .vertical).textFieldStyle(.plain).font(.system(size: 13)).lineLimit(lines)
            .prompt(prompt, showing: text.wrappedValue.isEmpty, alignment: .topLeading)
            .font(.system(size: 13))
            .padding(.horizontal, 10).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.04)))
            .accessibilityLabel(name)
    }
}

/// Off, but there to come back to. Not `disabled`: that dims the words once more, and those on a picked button were lost.
private struct Dimmed: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View { content.opacity(on ? 0.5 : 1).allowsHitTesting(!on).animation(.easeOut(duration: 0.15), value: on) }
}

private struct WishButton: View {
    let wish: AnswerWish
    @ObservedObject var settings: AppSettings
    let pointed: ViewState<AnswerWish?>
    @StateObject private var hovering = ViewState(false)

    var body: some View {
        let on = settings.aboutYou.wishes.contains(wish)
        Button { settings.aboutYou.wishes = wish.toggled(in: settings.aboutYou.wishes) } label: {
            Text(wish.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1).foregroundStyle(on ? Color.onInk : .primary)
                .frame(maxWidth: .infinity).frame(height: 28)
                .background { if on { CapsuleFill(prominent: true, hovering: hovering.value) } else { RaisedFill(shape: Capsule(), hovering: hovering.value) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover {
            hovering.value = $0
            if $0 { pointed.value = wish } else if pointed.value == wish { pointed.value = nil }
        }
        .accessibilityAddTraits(on ? .isSelected : []).accessibilityHint(wish.explained)
    }
}

/// A service AI can use with the user's key, shared with Translation.
private struct AIKeyRow: View {
    let service: TranslationService
    let picked: Bool
    @ObservedObject var settings: AppSettings
    @ObservedObject var keys: APIKeys
    @StateObject private var editingKey = ViewState(false)

    var body: some View {
        let hasKey = keys.hasKey(service)
        let model = settings.translationModels[service.rawValue].flatMap { $0.isEmpty ? nil : $0 } ?? service.defaultModel ?? ""
        HStack(spacing: 10) {
            Button { if hasKey { settings.aiService = service } else { editingKey.value = true } } label: {
                HStack(spacing: 10) {
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle").font(.system(size: 17))
                        .foregroundStyle(picked ? Color.switched : .quiet).opacity(hasKey ? 1 : 0.4)
                    ServiceTile(service: service)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(service.title).font(.system(size: 13))
                        Text(hasKey ? model + (AIClient.seesPictures(service, model: model) ? "" : " · reads text only") : "No key yet")
                            .font(.system(size: 11.5)).foregroundStyle(.quiet)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(picked ? .isSelected : [])
            RestingNote(service: service)
            Button("Edit…") { editingKey.value = true }
                .accessibilityLabel("Edit \(service.title)")
                .sheet(isPresented: $editingKey.value) {
                    ServiceEditor(service: service, keys: keys, settings: settings, forTranslation: false) { editingKey.value = false }
                }
        }
        .settingsRow()
    }
}

/// A service's logo on a small tile, to tell them apart at a glance; the first letter of one without.
private struct ServiceTile: View {
    let logo: ServiceLogo?
    let title: String
    var size: CGFloat = 27

    var body: some View {
        Group {
            if let logo {
                Image(nsImage: logo.image(size: (size * 0.6).rounded()))
            } else if title.isEmpty {
                Image(systemName: "sparkles").font(.system(size: size * 0.45, weight: .medium)).foregroundStyle(.quiet)
            } else {
                Text(title.prefix(1).uppercased()).font(.system(size: size * 0.48, weight: .semibold))
            }
        }
        .foregroundStyle(.primary).frame(width: size, height: size)
        .background(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(Color.primary.opacity(0.07)))
        .accessibilityHidden(true)
    }
}

extension ServiceTile {
    init(service: TranslationService, size: CGFloat = 27) { self.init(logo: ServiceLogo(service), title: service.title, size: size) }
}

/// A sheet to write or change a saved prompt.
private struct AIPromptEditor: View {
    let prompt: AIPrompt
    let done: (AIPrompt?) -> Void
    @StateObject private var name: ViewState<String>
    @StateObject private var text: ViewState<String>
    @FocusState private var nameFocused: Bool

    init(prompt: AIPrompt, done: @escaping (AIPrompt?) -> Void) {
        self.prompt = prompt
        self.done = done
        _name = StateObject(wrappedValue: ViewState(prompt.name))
        _text = StateObject(wrappedValue: ViewState(prompt.text))
    }

    private var ready: Bool { ![name.value, text.value].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(prompt.name.isEmpty ? "New Prompt" : "Edit Prompt").font(.title3.weight(.semibold))
            TextField("Name", text: $name.value).roomyField(focused: nameFocused, monospaced: false).focused($nameFocused)
            TextEditor(text: $text.value).font(.system(size: 13)).scrollContentBackground(.hidden)
                .padding(6).frame(height: 120)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
                .accessibilityLabel("Prompt")
            Text("Say what to do with the clip, and in which language or how long if it matters.").font(.callout).foregroundStyle(.quiet)
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    var saved = prompt
                    saved.name = name.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    saved.text = text.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    done(saved)
                }
                .keyboardShortcut(.defaultAction).disabled(!ready)
            }
        }
        .padding(20).frame(width: 460)
        .onAppear { nameFocused = true }
    }
}

// MARK: - Translation

private struct TranslationPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var keys: APIKeys

    var body: some View {
        TranslationPreview(targets: settings.translationTargets, keys: settings.translateHotKey?.caps ?? [])
        SettingsGroup(footer: "In a translation, 1–\(min(settings.translationTargets.count, 9)) picks the language, ↑ ↓ the service, Return copies, "
                      + "⌘Return pastes into the app, Esc closes. With the shelf open, the shortcut translates the selected clips.") {
            SettingRow("Translate") { ShortcutField(combo: $settings.translateHotKey, settings: settings) }
            if settings.captureEnabled {
                SettingRow("Translate a screen area in one step", "Or capture it, then Translate (T) on the card.") { ShortcutField(combo: $settings.translateScreenHotKey, settings: settings) }
            }
            SettingToggle("Switch when a free service is busy", "Google and Bing stand in for each other, then Apple if the languages are downloaded. The panel says who translated.",
                          isOn: $settings.translationStandIn)
            SettingToggle("Translate the selected text",
                          "What's selected in the app you're using, or the clipboard if nothing is. The clipboard is left as it was.",
                          isOn: $settings.translateSelection)
            if let key = settings.activeCaptureTextKey {
                SettingToggle("Translate text copied from the screen", "Show a translation after \(key.display).", isOn: $settings.translateScreenText)
            }
            SettingRow("Translate pictures with", pictureHint) {
                let choices = [nil] + ImageTranslator.choices(settings, keys)
                let picked = Binding(get: { settings.pictureService }, set: { ImageTranslator.choose($0, in: settings) })
                // Side by side while they fit.
                if choices.count <= 5, !choices.contains(where: { $0?.other != nil }) {
                    PillPicker(label: "Translate pictures with", values: choices, selection: picked) { $0?.shortTitle ?? "Automatic" }
                } else {
                    Picker("Translate pictures with", selection: picked) {
                        ForEach(choices, id: \.self) { ServiceLabel(service: $0, title: $0?.shortTitle ?? "Automatic").tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            SettingToggle("Save translated images to history",
                          "Off, a translated image is only shown; editing it saves it then.",
                          isOn: $settings.saveImageTranslations)
        }

        SettingsGroup("Translate into", note: orderHint) {
            Button("Reset to Defaults") { settings.translationTargets = Translator.defaultTargets }
                .disabled(settings.translationTargets == Translator.defaultTargets)
        } content: {
            ForEach(Array(settings.translationTargets.enumerated()), id: \.element) { i, language in
                HStack(spacing: 12) {
                    KeyCap("\(i + 1)", size: 22)
                    Text(Translator.name(of: language)).font(.system(size: 13))
                    Spacer()
                    HStack(spacing: 14) {
                        Button { move(i, by: -1) } label: { Image(systemName: "chevron.up") }.disabled(i == 0)
                            .help("Move up").accessibilityLabel("Move \(Translator.name(of: language)) up")
                        Button { move(i, by: 1) } label: { Image(systemName: "chevron.down") }
                            .disabled(i == settings.translationTargets.count - 1)
                            .help("Move down").accessibilityLabel("Move \(Translator.name(of: language)) down")
                        Button { settings.translationTargets.remove(at: i) } label: { Image(systemName: "minus.circle") }
                            .disabled(settings.translationTargets.count <= 1)
                            .help("Remove").accessibilityLabel("Remove \(Translator.name(of: language))")
                    }
                    .buttonStyle(.borderless)
                }
                .settingsRow()
            }
            if settings.translationTargets.count < Translator.languages.count {
                Menu("Add Language") {
                    ForEach(Translator.languages.filter { !settings.translationTargets.contains($0) }, id: \.self) { language in
                        Button(Translator.name(of: language)) { settings.translationTargets.append(language) }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .settingsRow()
            }
        }

        SettingsGroup("Service", note: "Google, Bing and Apple work without setup. The others use your own API key, which is checked before "
                      + "it's saved, and kept encrypted on this Mac.") {
            ForEach(TranslationService.allCases.filter { !$0.isAI }) { service in
                ServiceRow(service: service, settings: settings, keys: keys)
            }
        }
        SettingsGroup("AI", note: "Language models follow context and keep the tone, but take a few seconds and bill each "
                      + "translation to your API key. The same services as in AI.") {
            ForEach(TranslationService.allCases.filter { $0.isAI && keys.hasKey($0) }) { service in
                ServiceRow(service: service, settings: settings, keys: keys)
            }
            AddServiceRow(forTranslation: true, settings: settings, keys: keys)
        }
        .id(SettingsPlace.services)
    }

    private var pictureHint: String {
        switch settings.pictureService {
        case .apple?: "Private: nothing leaves this Mac. Languages have to be downloaded, below."
        case let service? where service.isAI: "\(service.title) sees the picture itself, so short labels and misread letters come out right."
        case let service?: "\(service.title) gets the text only, line by line."
        case nil: settings.translationService == .apple ? "On this Mac, as your text is. Pick another to send pictures there." : "Your AI key first, then \(settings.translationService.isAI ? "Google" : settings.translationService.shortTitle), and this Mac when you're offline."
        }
    }

    /// "Vietnamese text goes into English; anything else into Vietnamese."
    private var orderHint: String {
        let targets = settings.translationTargets
        guard targets.count > 1 else { return "Everything is translated into \(targets.first.map(Translator.name(of:)) ?? "")." }
        return "Text goes into the first language it isn't already in: \(Translator.name(of: targets[0])) text into "
            + "\(Translator.name(of: targets[1])), anything else into \(Translator.name(of: targets[0]))."
    }

    private func move(_ i: Int, by delta: Int) {
        let j = i + delta
        guard settings.translationTargets.indices.contains(j) else { return }
        settings.translationTargets.swapAt(i, j)
    }
}

/// One translation service: pick it, see what it means for your text, and add its key if it needs one.
private struct ServiceRow: View {
    let service: TranslationService
    @ObservedObject var settings: AppSettings
    @ObservedObject var keys: APIKeys
    @StateObject private var editingKey = ViewState(false)

    private var selected: Bool { settings.translationService == service }
    private var hasKey: Bool { keys.hasKey(service) }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Button(action: select) {
                HStack(spacing: 10) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 17))
                        .foregroundStyle(selected ? Color.switched : .quiet)
                        .opacity(service.needsKey && !hasKey ? 0.4 : 1)
                    ServiceTile(service: service)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(service.title).font(.system(size: 13))
                            if service.isAI { Self.badge("AI", AIColors.accent, words: .primary) }
                            badge
                        }
                        Text(detail).font(.system(size: 11.5)).foregroundStyle(.quiet)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if service == .apple {
                Button("Languages…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension")!)
                }
                .help("Download or remove translation languages in System Settings")
            } else if service.needsKey || service.isAI {
                Button(service.isAI ? "Edit…" : hasKey ? "Edit Key…" : "Add Key…") { editingKey.value = true }
                    .accessibilityLabel("\(hasKey ? "Edit" : "Add key for") \(service.title)")
                    .sheet(isPresented: $editingKey.value) {
                        ServiceEditor(service: service, keys: keys, settings: settings, forTranslation: true) { editingKey.value = false }
                    }
            }
        }
        .settingsRow()
    }

    /// A service without a key can't be picked yet; choosing it asks for one.
    private func select() {
        if service.needsKey && !hasKey { editingKey.value = true } else { settings.translationService = service }
    }

    private var badge: some View {
        let (label, color): (String, Color) = switch service {
        case .google, .bing: ("Free", .green)
        case .apple: ("Offline", .secondary)
        case .other: service.isLocal ? ("On this Mac", .secondary) : ("Your own", .secondary)
        default: hasKey ? ("Key saved", .green) : ("API key", .secondary)
        }
        return Self.badge(label, color)
    }

    private static func badge(_ label: String, _ color: Color, words: Color? = nil) -> some View {
        Text(label)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(words ?? color)
            .background(Capsule().fill(color.opacity(words == nil ? 0.14 : 0.24)))
    }

    private var detail: String {
        switch service {
        case .google: return "No setup, and strong with Vietnamese. Text is sent to Google through an unofficial API that Google may limit."
        case .bing: return "No setup, with Microsoft's engine. Text is sent to Microsoft through Bing's web translator, which Microsoft may limit."
        case .apple: return "Runs on this Mac, so text never leaves it. Each language downloads the first time it's used."
        case .googleCloud: return "Google's official API, billed to your Google Cloud account after a free monthly allowance."
        case .deepL: return "Very natural wording. The DeepL API Free plan has a monthly allowance."
        case .microsoft: return "Microsoft's Azure Translator, with a free monthly allowance."
        default:
            let model = settings.translationModels[service.rawValue].flatMap { $0.isEmpty ? nil : $0 } ?? service.defaultModel ?? ""
            let maker = ["openAI": "OpenAI", "claude": "Anthropic", "gemini": "Google", "deepSeek": "DeepSeek", "grok": "xAI", "qwen": "Alibaba Cloud",
                         "kimi": "Moonshot AI", "glm": "Z.ai"][service.rawValue] ?? service.other?.host ?? ""
            if service.isLocal { return "Uses \(model). Runs on this Mac, so text never leaves it." }
            if service.other != nil { return "Uses \(model). Text is sent to \(maker)." }
            return "Uses \(model). Text is sent to \(maker) with your API key."
        }
    }
}

/// A sheet on the Settings window for a service's API key (and region or model). A sheet stays
/// open while you switch to another app to copy the key, and keeps what you've typed.
/// The key is saved only after a test translation works.
private struct APIKeyEditor: View {
    let service: TranslationService
    @ObservedObject var keys: APIKeys
    @ObservedObject var settings: AppSettings
    /// Saving the key also picks the service for translating; from the AI page it's picked for AI.
    let forTranslation: Bool
    let close: () -> Void
    /// The test, to be given up with Cancel.
    @StateObject private var running = ViewState<Task<Void, Never>?>(nil)
    @StateObject private var draft: ViewState<String>
    @StateObject private var model: ViewState<String>
    @StateObject private var showsKey = ViewState(false)
    @StateObject private var testing = ViewState(false)
    @StateObject private var error = ViewState<String?>(nil)
    @StateObject private var refreshing = ViewState(false)
    /// The key typed when the list was last fetched.
    @StateObject private var listedFor = ViewState<String?>(nil)
    @FocusState private var focus: Field?

    private enum Field { case key, region, model }

    init(service: TranslationService, keys: APIKeys, settings: AppSettings, forTranslation: Bool = true, close: @escaping () -> Void) {
        self.forTranslation = forTranslation
        self.service = service
        self.keys = keys
        self.settings = settings
        self.close = close
        // A saved key isn't put back in the field: it shows as dots, and stays unless a new one is typed.
        _draft = StateObject(wrappedValue: ViewState(""))
        let saved = settings.translationModels[service.rawValue] ?? ""
        _model = StateObject(wrappedValue: ViewState(saved.isEmpty ? service.defaultModel ?? "" : saved))
    }

    private var hasKey: Bool { keys.hasKey(service) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                ServiceTile(service: service, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(service.title) API Key").font(.title3.weight(.semibold))
                    Text(hasKey ? "Your key is saved. Change the key or the model, then test again to save the change."
                                : "PasteClip translates “Hello” with the key to check it, then keeps it encrypted on this Mac.")
                        .font(.callout).foregroundStyle(.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)

            Divider()

            VStack(alignment: .leading, spacing: 16) {
                EditorRow("API key") {
                    Group {
                        if showsKey.value {
                            TextField(keyPlaceholder, text: $draft.value)
                        } else {
                            SecureField(keyPlaceholder, text: $draft.value)
                        }
                    }
                    .focused($focus, equals: .key)
                    .roomyField(focused: focus == .key)
                    .onSubmit(test)
                } accessory: {
                    Button { showsKey.value.toggle() } label: {
                        Image(systemName: showsKey.value ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(showsKey.value ? "Hide the key" : "Show the key")
                } note: {
                    if hasKey {
                        let kept = draft.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        Label(kept ? "Key saved on this Mac. Paste a new one only to replace it." : "New key — Test & Save to keep it",
                              systemImage: kept ? "checkmark.circle.fill" : "pencil.circle")
                            .foregroundStyle(kept ? Color.good : Color.orange)
                    }
                }
                if service == .microsoft {
                    EditorRow("Region") {
                        TextField("southeastasia", text: $settings.microsoftRegion)
                            .focused($focus, equals: .region)
                            .roomyField(focused: focus == .region, monospaced: false)
                    } accessory: {
                        EmptyView()
                    } note: {
                        Text("The Azure region of your Translator resource. Leave empty for a global one.")
                            .foregroundStyle(.quiet)
                    }
                }
                if let defaultModel = service.defaultModel {
                    EditorRow("Model") {
                        TextField(defaultModel, text: $model.value)
                            .focused($focus, equals: .model)
                            .roomyField(focused: focus == .model)
                            .onSubmit(test)
                    } accessory: {
                        ModelButton(service: service, names: listedModels, isUpdating: refreshing.value, isFresh: listedFor.value == draft.value, canUpdate: canTest,
                                    pick: { model.value = $0 }, update: refreshModels)
                    } note: {
                        Text("\(defaultModel) is the default: fast and cheap. Pick another from the list, or type any model name \(service.title) offers. "
                             + "The list comes from \(service.title) once there's a key.")
                            .foregroundStyle(.quiet)
                    }
                }
            }
            .padding(20)

            Group {
                if testing.value {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Testing the key…") }
                        .foregroundStyle(.quiet)
                } else if let message = error.value {
                    Label(message, systemImage: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.callout)
            .padding(.horizontal, 20)
            .padding(.bottom, testing.value || error.value != nil ? 16 : 0)

            Divider()

            HStack {
                if let url = service.keyURL {
                    Link(destination: url) { Label("Get a Key", systemImage: "arrow.up.right.square") }
                }
                Spacer()
                if hasKey {
                    Button("Remove Key", role: .destructive) {
                        guard keys.set("", for: service) else {
                            error.value = keys.needsMoving ? APIKeys.stillInKeychain : "The key couldn't be removed. Try again."
                            return
                        }
                        if settings.translationService == service { settings.translationService = .google }
                        running.value?.cancel()
                        close()
                    }
                }
                Button("Cancel") {
                    running.value?.cancel()
                    close()
                }.keyboardShortcut(.cancelAction)
                Button("Test & Save", action: test)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canTest || testing.value)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 560)
        .onAppear { focus = .key }
    }

    private var listedModels: [String] {
        let listed = settings.translationModelLists[service.rawValue] ?? []
        guard let first = service.defaultModel, !listed.isEmpty else { return service.suggestedModels }
        return [first] + listed.filter { $0 != first }
    }

    private var keyPlaceholder: String {
        hasKey ? String(repeating: "•", count: 24) : "Paste your API key"
    }

    /// A key was typed, or one is saved. Doesn't read the key itself.
    private var canTest: Bool {
        hasKey || !draft.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The key typed in, or else the saved one.
    private var keyToTest: String {
        let typed = draft.value.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? keys.key(for: service) : typed
    }

    /// Asks the provider which models the key can use, for the menu.
    private func refreshModels() {
        let translator = WebTranslator(service: service, key: keyToTest)
        guard !refreshing.value else { return }
        refreshing.value = true
        error.value = nil
        let typed = draft.value
        Task { @MainActor in
            do {
                let names = try await translator.models()
                listedFor.value = typed
                if !names.isEmpty { settings.translationModelLists[service.rawValue] = names }
            } catch {
                self.error.value = "Couldn't get the list of models: \(error.localizedDescription)"
            }
            refreshing.value = false
        }
    }

    private func test() {
        let key = keyToTest
        guard !key.isEmpty, !testing.value else { return }
        let model = model.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let translator = WebTranslator(service: service, key: key, region: settings.microsoftRegion, model: model)
        testing.value = true
        error.value = nil
        running.value = Task { @MainActor in
            do {
                _ = try await translator.translate("Hello", to: "vi")
                // Given up meanwhile: nothing is saved.
                try Task.checkCancellation()
                guard keys.set(key, for: service) else {
                    self.error.value = "The key works, but PasteClip couldn't save it. " + (keys.needsMoving ? APIKeys.stillInKeychain : "Try again, and check that the disk isn't full.")
                    testing.value = false
                    return
                }
                // The default is stored as empty, so a newer default reaches it later.
                if let defaultModel = service.defaultModel {
                    settings.translationModels[service.rawValue] = model == defaultModel ? "" : model
                    // The one named here is the one that answers, until Fast or Thorough is picked again.
                    settings.aiSpeed = nil
                }
                if forTranslation { settings.translationService = service } else { settings.aiService = service }
                StandIns.shared.wake(service)
                close()
                // A fresh list of models for the menu, after the sheet has closed.
                if service.isAI, let names = try? await WebTranslator(service: service, key: key).models(), !names.isEmpty {
                    settings.translationModelLists[service.rawValue] = names
                }
            } catch {
                self.error.value = error.localizedDescription
            }
            testing.value = false
        }
    }
}

/// The sheet for a service: its key and model, and for one of the user's own its address too.
private struct ServiceEditor: View {
    let service: TranslationService
    let keys: APIKeys
    let settings: AppSettings
    let forTranslation: Bool
    let close: () -> Void

    var body: some View {
        Group {
            if case .other(let id) = service {
                OtherServiceEditor(id: id, keys: keys, settings: settings, forTranslation: forTranslation, close: close)
            } else {
                APIKeyEditor(service: service, keys: keys, settings: settings, forTranslation: forTranslation, close: close)
            }
        }
        .buttonStyle(.automatic)
    }
}

/// Beside a service that couldn't answer: when it's asked again. Nothing while all is well.
private struct RestingNote: View {
    let service: TranslationService

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { now in
            if let until = StandIns.shared.rests(service, now: now.date) {
                HStack(spacing: 5) {
                    BusyDot()
                    Text("Not answering, asked again at \(until.formatted(date: .omitted, time: .shortened))").font(.system(size: 11)).foregroundStyle(.quiet)
                }
                .fixedSize()
            }
        }
    }
}

/// Who answers when the service picked can't. Picking one agrees to what is asked being sent there.
private struct BackupRow: View {
    let service: TranslationService
    let others: [TranslationService]
    @ObservedObject var settings: AppSettings

    var body: some View {
        let able = others.filter { $0.isLocal || !service.isLocal }
        SettingRow("If it fails, use", able.isEmpty ? "Nothing asked of a model on this Mac leaves it, so no other service steps in."
                   : "When \(service.title) is busy, out of requests or can't be reached. The answer says who gave it.") {
            Picker("If it fails, use", selection: Binding(get: { settings.backup(for: service, among: others) }, set: pick)) {
                ForEach(able) { ServiceLabel(service: $0).tag(TranslationService?.some($0)) }
                Text("Off").tag(TranslationService?.none)
            }
            .labelsHidden().fixedSize().disabled(able.isEmpty)
        }
    }

    private func pick(_ other: TranslationService?) {
        if let other, !other.isLocal, !settings.aiAllowed.contains(other.rawValue) { settings.aiAllowed.append(other.rawValue) }
        settings.aiBackup = other?.rawValue ?? "off"
    }
}

/// The last row of the AI services: only those set up are listed, the others are in its menu.
private struct AddServiceRow: View {
    let forTranslation: Bool
    @ObservedObject var settings: AppSettings
    @ObservedObject var keys: APIKeys
    @StateObject private var adding = ViewState<TranslationService?>(nil)

    var body: some View {
        SettingRow("Add a service", "With your own key, or a model running on this Mac.") {
            Menu {
                ForEach(TranslationService.allCases.filter { $0.isAI && !keys.hasKey($0) }) { service in
                    Button { adding.value = service } label: { ServiceLabel(service: service) }
                }
                Divider()
                Button("Other…") { adding.value = .other(OtherService.newID()) }
            } label: {
                Text("Add Service…")
            }
            .menuStyle(.button).buttonStyle(SettingsButtonStyle()).menuIndicator(.hidden).fixedSize()
        }
        .sheet(item: $adding.value) { service in
            ServiceEditor(service: service, keys: keys, settings: settings, forTranslation: forTranslation) { adding.value = nil }
        }
    }
}

/// A sheet for a service PasteClip doesn't know by name: its address, key and model, as its guide gives them.
/// Saved only once it has answered.
private struct OtherServiceEditor: View {
    let id: String
    let keys: APIKeys
    let settings: AppSettings
    let forTranslation: Bool
    let close: () -> Void
    @StateObject private var name: ViewState<String>
    @StateObject private var address: ViewState<String>
    @StateObject private var key = ViewState("")
    @StateObject private var model: ViewState<String>
    @StateObject private var seesPictures: ViewState<Bool>
    @StateObject private var names: ViewState<[String]>
    @StateObject private var showsKey = ViewState(false)
    @StateObject private var refreshing = ViewState(false)
    /// The address and key the list was last fetched with.
    @StateObject private var listedFor = ViewState<String?>(nil)
    @StateObject private var testing = ViewState<Task<Void, Never>?>(nil)
    @StateObject private var error = ViewState<String?>(nil)
    @FocusState private var focus: Field?

    private enum Field { case name, address, key, model }

    init(id: String, keys: APIKeys, settings: AppSettings, forTranslation: Bool, close: @escaping () -> Void) {
        self.id = id
        self.keys = keys
        self.settings = settings
        self.forTranslation = forTranslation
        self.close = close
        let saved = settings.otherServices.first { $0.id == id }
        _name = StateObject(wrappedValue: ViewState(saved?.name ?? ""))
        _address = StateObject(wrappedValue: ViewState(saved?.address ?? ""))
        _model = StateObject(wrappedValue: ViewState(settings.translationModels[id] ?? ""))
        _seesPictures = StateObject(wrappedValue: ViewState(saved?.seesPictures ?? false))
        _names = StateObject(wrappedValue: ViewState(settings.translationModelLists[id] ?? []))
    }

    private var service: TranslationService { .other(id) }
    private var isSaved: Bool { settings.otherServices.contains { $0.id == id } }
    private var hasKey: Bool { keys.hasSavedKey(service) }
    /// The address is another server's now, which the saved key isn't for.
    private var hasMoved: Bool {
        guard let saved = settings.otherServices.first(where: { $0.id == id }), let typed else { return false }
        return !typed.isSamePlace(as: saved)
    }
    private var usesSavedKey: Bool { hasKey && !hasMoved }
    private var listSource: String { "\(typed?.address ?? "") \(key.value)" }
    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// What the fields say, once the address can be used.
    private var typed: OtherService? {
        guard let address = OtherService.address(from: address.value) else { return nil }
        var service = OtherService(id: id, name: String(Self.trimmed(name.value).prefix(30)), address: address, seesPictures: seesPictures.value)
        if service.name.isEmpty { service.name = service.host }
        return service
    }

    private var addressNote: String {
        if Self.trimmed(address.value).isEmpty { return "From the service's guide, often called “Base URL”." }
        guard let typed else { return "Use an address that starts with https://, or http://localhost for this Mac." }
        return typed.isLocal ? "On this Mac: what you ask doesn't leave it." : "What you ask is sent to \(typed.host)."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                // Known as soon as its address is typed.
                ServiceTile(logo: typed.flatMap { ServiceLogo(host: $0.host, name: $0.name, isLocal: $0.isLocal) }, title: Self.trimmed(name.value), size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(isSaved ? "Edit Service" : "Other Service").font(.title3.weight(.semibold))
                    Text("Works with any service or app that is compatible with OpenAI's API.")
                        .font(.callout).foregroundStyle(.quiet)
                }
            }
            .padding(20)
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                EditorRow("Name") {
                    TextField(typed?.host ?? "My AI", text: $name.value).focused($focus, equals: .name)
                        .roomyField(focused: focus == .name, monospaced: false).onSubmit(test)
                } accessory: { EmptyView() } note: {
                    Text("What you want to call it.").foregroundStyle(.quiet)
                }
                EditorRow("Address") {
                    TextField("https://ai.example.com/v1", text: $address.value).focused($focus, equals: .address)
                        .roomyField(focused: focus == .address).onSubmit(test)
                } accessory: { EmptyView() } note: {
                    Text(addressNote).foregroundStyle(.quiet)
                }
                EditorRow("API key") {
                    Group {
                        if showsKey.value { TextField(keyPlaceholder, text: $key.value) } else { SecureField(keyPlaceholder, text: $key.value) }
                    }
                    .focused($focus, equals: .key).roomyField(focused: focus == .key).onSubmit(test)
                } accessory: {
                    Button { showsKey.value.toggle() } label: { Image(systemName: showsKey.value ? "eye.slash" : "eye") }
                        .buttonStyle(.borderless).help(showsKey.value ? "Hide the key" : "Show the key")
                } note: {
                    Text(usesSavedKey ? "Key saved on this Mac. Paste a new one only to replace it."
                         : hasKey ? "The saved key was for another address, and isn't sent to this one. Leave empty if it needs none." : "Leave empty if it needs none.").foregroundStyle(.quiet)
                }
                EditorRow("Model") {
                    TextField("Model name", text: $model.value).focused($focus, equals: .model)
                        .roomyField(focused: focus == .model).onSubmit(test)
                } accessory: {
                    ModelButton(service: service, names: names.value, isUpdating: refreshing.value, isFresh: listedFor.value == listSource, canUpdate: typed != nil,
                                pick: { model.value = $0 }, update: refresh)
                } note: {
                    Text("Type its name, or pick it from the service's own list.").foregroundStyle(.quiet)
                }
                EditorRow("Pictures") {
                    HStack(spacing: 10) {
                        Toggle("This model can see pictures", isOn: $seesPictures.value).toggleStyle(FlatSwitch()).controlSize(.small).labelsHidden()
                        Text("This model can see pictures").font(.callout).foregroundStyle(.quiet)
                        Spacer(minLength: 0)
                    }
                } accessory: { EmptyView() } note: { EmptyView() }
            }
            .padding(20)
            // Always there, so the buttons stay where they are: an empty Group would have no height.
            ZStack(alignment: .topLeading) {
                Color.clear
                if testing.value != nil {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(typed?.isLocal == true ? "Testing… A model on this Mac can take a minute to load." : "Testing…")
                    }
                    .foregroundStyle(.quiet)
                } else if let message = error.value {
                    Label(message, systemImage: "xmark.octagon.fill").foregroundStyle(.red).lineLimit(3).help(message)
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, minHeight: 48, maxHeight: 48, alignment: .topLeading)
            .padding(.horizontal, 20)
            Divider()
            HStack {
                Spacer()
                if isSaved {
                    Button("Remove", role: .destructive) {
                        guard !hasKey || keys.set("", for: service) else {
                            error.value = keys.needsMoving ? APIKeys.stillInKeychain : "The key couldn't be removed. Try again."
                            return
                        }
                        cancel()
                        settings.removeOther(id)
                    }
                }
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Test & Save", action: test).keyboardShortcut(.defaultAction)
                    .disabled(typed == nil || Self.trimmed(model.value).isEmpty || testing.value != nil)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 560)
        .onAppear { focus = isSaved ? .model : .name }
    }

    private var keyPlaceholder: String { usesSavedKey ? String(repeating: "•", count: 24) : "Optional" }

    private func cancel() {
        testing.value?.cancel()
        close()
    }

    /// The key typed in, or else the saved one, or none.
    private var keyToUse: String {
        let typed = Self.trimmed(key.value)
        return typed.isEmpty && usesSavedKey ? keys.key(for: service) : typed
    }

    private func said(_ error: Error, by service: OtherService) -> String {
        guard error as? TranslationFailure == .network || error is URLError else { return error.localizedDescription }
        return service.isLocal ? "Nothing answers at this address. Is the app that runs the model open?"
            : "Nothing answers at this address. Check it, and the internet connection."
    }

    private func refresh() {
        guard let typed, !refreshing.value else { return }
        let translator = WebTranslator(service: .tryingOut(typed), key: keyToUse)
        refreshing.value = true
        error.value = nil
        let source = listSource
        Task { @MainActor in
            do {
                names.value = try await translator.models()
                listedFor.value = source
                if names.value.isEmpty { error.value = "The service gave no list. Type the model's name." }
            } catch { self.error.value = "Couldn't get the list of models. " + said(error, by: typed) }
            refreshing.value = false
        }
    }

    private func test() {
        let model = Self.trimmed(model.value), key = keyToUse
        guard let typed, !model.isEmpty, testing.value == nil else { return }
        let translator = WebTranslator(service: .tryingOut(typed), key: key, model: model), dropsKey = hasKey && hasMoved
        error.value = nil
        testing.value = Task { @MainActor in
            defer { testing.value = nil }
            do {
                _ = try await translator.translate("Hello", to: "vi")
                // Closed meanwhile: nothing is to be saved.
                guard !Task.isCancelled else { return }
                // Empty for a new address: the old one's key goes, rather than along with the next question.
                guard key.isEmpty && !dropsKey || keys.set(key, for: service) else {
                    error.value = "It works, but PasteClip couldn't save the key. " + (keys.needsMoving ? APIKeys.stillInKeychain : "Try again, and check that the disk isn't full.")
                    return
                }
                settings.keep(typed)
                settings.translationModels[id] = model
                settings.translationModelLists[id] = names.value
                if forTranslation { settings.translationService = service } else { settings.aiService = service }
                StandIns.shared.wake(service)
                close()
            } catch {
                if !Task.isCancelled { self.error.value = said(error, by: typed) }
            }
        }
    }
}

/// The button beside a model's name: the names the service offers, to search and pick from. Some offer hundreds.
private struct ModelButton: View {
    let service: TranslationService
    let names: [String]
    let isUpdating: Bool
    /// The names came from the service just now.
    let isFresh: Bool
    let canUpdate: Bool
    let pick: (String) -> Void
    let update: () -> Void
    @StateObject private var open = ViewState(false)
    @StateObject private var search = ViewState("")

    private var found: [String] {
        let words = search.value.split(separator: " ")
        return names.filter { name in words.allSatisfy { name.localizedCaseInsensitiveContains($0) } }
    }

    var body: some View {
        Button {
            search.value = ""
            open.value = true
            if !isFresh, canUpdate { update() }
        } label: { Image(systemName: "list.bullet") }
        .buttonStyle(.borderless)
        .disabled(names.isEmpty && !canUpdate)
        .help("Pick a model").accessibilityLabel("Pick a model")
        .popover(isPresented: $open.value, arrowEdge: .bottom) {
            VStack(spacing: 0) {
                TextField("Search models", text: $search.value)
                    .textFieldStyle(.plain).font(.system(size: 13)).padding(.horizontal, 12).frame(height: 36)
                    .onSubmit { if !isUpdating { found.first.map(choose) } }
                Divider()
                ScrollView {
                    LazyVStack(spacing: 1) {
                        // Not until they're here: names would move under the pointer.
                        ForEach(isUpdating ? [] : found, id: \.self) { name in
                            ModelRow(name: name, isDefault: name == service.defaultModel) { choose(name) }
                        }
                    }
                    .padding(5)
                }
                .overlay {
                    if found.isEmpty || isUpdating {
                        Text(isUpdating ? "Getting the list…" : names.isEmpty ? "No list yet" : "No model by that name")
                            .font(.system(size: 12)).foregroundStyle(.quiet)
                    }
                }
                Divider()
                HStack {
                    Button("Update List", action: update).buttonStyle(.borderless).disabled(!canUpdate || isUpdating)
                    Spacer()
                    if isUpdating { ProgressView().controlSize(.small) }
                }
                .font(.system(size: 12)).padding(.horizontal, 12).frame(height: 32)
            }
            .frame(width: 330, height: 300)
        }
    }

    private func choose(_ name: String) {
        pick(name)
        open.value = false
    }
}

private struct ModelRow: View {
    let name: String
    let isDefault: Bool
    let action: () -> Void
    @StateObject private var hovering = ViewState(false)

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(name).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if isDefault { Text("Default").font(.system(size: 11)).foregroundStyle(.quiet) }
            }
            .padding(.horizontal, 8).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hovering.value ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering.value = $0 }.help(name)
    }
}

/// A labelled field: the label on the left, the field filling the width, a button beside it
/// (each row keeps the same room for one, so the fields line up), and a note underneath.
private struct EditorRow<Field: View, Accessory: View, Note: View>: View {
    let label: String
    @ViewBuilder let field: Field
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let note: Note

    init(_ label: String, @ViewBuilder field: () -> Field, @ViewBuilder accessory: () -> Accessory, @ViewBuilder note: () -> Note) {
        self.label = label
        self.field = field()
        self.accessory = accessory()
        self.note = note()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(label).frame(width: 64, alignment: .trailing)
                field.frame(maxWidth: .infinity)
                accessory.frame(width: 28)
            }
            note
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 74)
                .padding(.trailing, 38)
        }
    }
}

private extension View {
    /// A tall text field with room around the text, for keys and model names.
    func roomyField(focused: Bool, monospaced: Bool = true) -> some View {
        textFieldStyle(.plain)
            .font(.system(size: 13, design: monospaced ? .monospaced : .default))
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(focused ? Color.accentColor : Color.primary.opacity(0.18), lineWidth: focused ? 1.4 : 1))
    }
}

// MARK: - Privacy

private struct PrivacyPage: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        SettingsGroup("Not saved") {
            SettingToggle("Skip passwords", "Don't save clips that password managers mark as private.", isOn: $settings.skipConcealed)
            SettingToggle("Skip temporary clips", "Don't save clips that apps mark as temporary or generated automatically.", isOn: $settings.skipTransient)
        }
        SettingsGroup("Keys and passwords", footer: "Clips, notes and chats are saved on this Mac, encrypted.") {
            SettingToggle("Hide keys and secrets", "API keys, tokens, private keys and .env values are covered in the shelf, and AI gets them only if you say so.", isOn: $settings.hidesSecrets)
            if settings.hidesSecrets {
                SettingRow("Delete them after", "Only from PasteClip. What is on the clipboard can still be pasted.") {
                    PillPicker(label: "Delete them after", values: AppSettings.secretTimes, selection: $settings.secretMinutes) { $0 == 0 ? "Like others" : $0 < 60 ? "\($0) min" : $0 == 60 ? "1 hour" : "1 day" }
                }
            }
        }
        SettingsGroup("Ignore these apps", note: "Nothing you copy while one of these apps is in front is saved.") {
            Button("Add App…", action: addApp)
        } content: {
            if settings.excludedBundleIDs.isEmpty {
                Text("No apps are ignored.").font(.system(size: 13)).foregroundStyle(.quiet).settingsRow()
            }
            ForEach(settings.excludedBundleIDs, id: \.self) { id in
                HStack(spacing: 10) {
                    Image(nsImage: Self.icon(id)).resizable().frame(width: 24, height: 24)
                    Text(Self.name(id)).font(.system(size: 13))
                    Spacer()
                    Button { settings.excludedBundleIDs.removeAll { $0 == id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Stop ignoring \(Self.name(id))").accessibilityLabel("Stop ignoring \(Self.name(id))")
                }
                .settingsRow()
            }
        }
        SettingsGroup("Out of sight") {
            SettingToggle("Hide during screen sharing",
                          "Keep PasteClip's windows out of screen recordings, shared screens and screenshots, PasteClip's own included.",
                          isOn: $settings.hideDuringScreenSharing)
            SettingToggle("Load link previews",
                          "Fetch page titles and images for copied links. Opening a link this way can count as a visit.",
                          isOn: $settings.linkPreviews)
        }
    }

    private static func appURL(_ id: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) }

    private static func name(_ id: String) -> String {
        appURL(id).map { FileManager.default.displayName(atPath: $0.path) } ?? id
    }

    private static func icon(_ id: String) -> NSImage {
        appURL(id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application)
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !settings.excludedBundleIDs.contains(id) {
                settings.excludedBundleIDs.append(id)
            }
        }
    }
}

// MARK: - Timer

private struct TimerPage: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        TimerPreview(vertical: settings.timerVertical, scale: settings.timerScale, count: settings.timerMaxVisible,
                     look: settings.timerAppearance)
        SettingsGroup(footer: "Drag the + or a ring to put the widget anywhere, on any screen. Drag a task's time to set it, up to 24 hours. "
                      + "Finished timers are listed in the Timer tab of the notes bar.") {
            SettingRow("New timer") { ShortcutField(combo: $settings.newTimerHotKey, settings: settings) }
            SettingToggle("Play a sound when a timer ends", isOn: $settings.timerSound)
        }
        SettingsGroup("Look") {
            SettingRow("Layout") {
                PillPicker(label: "Layout", values: [false, true], selection: $settings.timerVertical) { $0 ? "Column" : "Row" }
            }
            SettingRow("Appearance") {
                PillPicker(label: "Appearance", values: AppAppearance.allCases, selection: $settings.timerAppearance, title: \.shortTitle)
            }
            SettingRow("Size") {
                SettingSlider(label: "Size", value: $settings.timerScale, range: 0.6...1.2, step: 0.05,
                              shown: "\(Int((settings.timerScale * 100).rounded()))%")
            }
            SettingRow("Position", "At the bottom left unless you drag it.") {
                Button("Reset") { settings.timerPosition = [] }.disabled(settings.timerPosition.isEmpty)
            }
        }
        SettingsGroup("Tasks") {
            SettingRow("Order") {
                PillPicker(label: "Order", values: [false, true], selection: $settings.timerSortByRemaining) { $0 ? "Soonest first" : "As added" }
            }
            SettingRow("Show at most", "The others are counted beside the rings.") {
                SettingSlider(label: "Show at most",
                              value: Binding(get: { Double(settings.timerMaxVisible) }, set: { settings.timerMaxVisible = Int($0) }),
                              range: Double(TimerLayout.minLimit)...Double(TimerLayout.maxLimit), step: 1,
                              shown: "\(settings.timerMaxVisible) timers")
            }
            SettingRow("Colour of the Timer tab", "On the notes bar.") {
                Picker("Colour of the Timer tab", selection: $settings.timerTabColor) {
                    Text("Automatic").tag(NoteColor?.none)
                    ForEach(NoteColor.allCases) { Text($0.label).tag(NoteColor?.some($0)) }
                }
                .labelsHidden().fixedSize()
            }
        }
    }
}

// MARK: - Notes

private struct NotesPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var notes: NoteStore
    @StateObject private var message = ViewState<String?>(nil)

    var body: some View {
        NotesPreview(edge: settings.notesEdge, placement: settings.notesPlacement,
                     timerTab: settings.timerTabColor?.color ?? .accentColor)
        SettingsGroup(footer: "Point at a note to peek, click to write.") {
            SettingRow("Edge") {
                PillPicker(label: "Edge", values: [NotesEdge.left, .right], selection: $settings.notesEdge) { $0.rawValue.capitalized }
            }
            SettingRow("Place") {
                PillPicker(label: "Place", values: NotesPlacement.allCases, selection: $settings.notesPlacement, title: \.title)
            }
            SettingRow("Screens") {
                PillPicker(label: "Screens", values: [true, false], selection: $settings.notesOnAllScreens) { $0 ? "All" : "Main only" }
            }
            SettingRow("Wait before opening") {
                SettingSlider(label: "Wait before opening",
                              value: Binding(get: { Double(settings.notesHoverDelay) }, set: { settings.notesHoverDelay = Int($0) }),
                              range: 0...600, step: 50, shown: "\(settings.notesHoverDelay) ms")
            }
            SettingToggle("Show in full-screen apps", isOn: $settings.notesShowInFullScreen)
        }
        SettingsGroup("Writing", footer: "Markdown and tasks stay plain text, so a note reads the same in any app.") {
            SettingRow("Font") {
                PillPicker(label: "Font", values: NotesFont.allCases, selection: $settings.notesFont, title: \.title)
            }
            SettingRow("Size") {
                SettingSlider(label: "Size", value: $settings.notesFontSize, range: AppSettings.notesFontSizes, step: 0.5,
                              shown: String(format: "%.1f pt", settings.notesFontSize))
            }
            SettingToggle("Format Markdown as you type", isOn: $settings.notesMarkdown)
        }
        SettingsGroup("Shortcuts") {
            SettingRow("New note") { ShortcutField(combo: $settings.newNoteHotKey, settings: settings) }
            SettingRow("All notes") { ShortcutField(combo: $settings.allNotesHotKey, settings: settings) }
            SettingRow("Archived notes") { ShortcutField(combo: $settings.archivedNotesHotKey, settings: settings) }
        }
        SettingsGroup("In a note") {
            NotesKeyList().padding(.vertical, 6).settingsRow()
        }
        SettingsGroup("Your notes", footer: (message.value.map { $0 + " " } ?? "")
                      + "Notes are kept encrypted on this Mac; exported files aren't.") {
            SettingRow("\(notes.notes.count) \(notes.notes.count == 1 ? "note" : "notes") on this Mac") {
                HStack(spacing: 6) {
                    Button("Import…") { importNotes() }
                    Button("Export…") { exportNotes() }
                }
            }
        }
    }

    private func exportNotes() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "PasteClip Notes.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url, let data = notes.exportData() else { return }
        do { try data.write(to: url, options: .atomic); message.value = "Exported." }
        catch { message.value = "Couldn't save the file." }
    }

    private func importNotes() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        let added = notes.importData(data)
        message.value = added == 0 ? "Nothing new in that file." : "Added \(added) \(added == 1 ? "note" : "notes")."
    }
}

/// The keys that work inside a note, in the same columns as the rest of Settings.
private struct NotesKeyList: View {
    private let rows: [(String, String)] = [
        ("Checklist", "⌘T"), ("Find", "⌘F"), ("Keep on screen", "⌘P"), ("Close", "esc"),
        ("Bold", "⌘B"), ("Italic", "⌘I"), ("Code", "⌘E"), ("Strikethrough", "⇧⌘X"), ("Highlight", "⇧⌘H"),
        ("Heading", "⌥⌘1–3"), ("Bulleted list", "⇧⌘L"), ("Numbered list", "⇧⌘N"), ("Quote", "⇧⌘U"),
        ("Indent list item", "Tab"), ("Outdent", "⇧Tab"),
    ]

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 24), GridItem(.flexible())], alignment: .leading, spacing: 6) {
            ForEach(rows, id: \.0) { row in
                HStack {
                    Text(row.0).font(.system(size: 12))
                    Spacer()
                    Text(row.1).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.quiet)
                }
            }
        }
    }
}

// MARK: - Shortcuts

private struct ShortcutsPage: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        SettingsGroup(FeatureGroup.clipboard.title, footer: "All but the last group work in any app, and come before its own shortcuts. Change or clear any that get in the way.") {
            row("Open the shelf", $settings.shelfHotKey)
            row("Pause or resume saving", $settings.pauseHotKey)
            if settings.stackEnabled {
                row("Start or stop paste stack", $settings.stackHotKey)
                row("Paste next from stack", $settings.pasteNextHotKey)
            }
        }
        if settings.captureEnabled || settings.floatEnabled {
            SettingsGroup(FeatureGroup.screen.title) {
                if settings.captureEnabled {
                    row("Capture the screen", $settings.screenshotHotKey)
                    row("Copy text in one step", $settings.captureTextHotKey)
                    if settings.translationEnabled { row("Translate a screen area in one step", $settings.translateScreenHotKey) }
                }
                if settings.floatEnabled { row("Float latest image", $settings.floatImageKey) }
            }
        }
        if settings.aiEnabled || settings.translationEnabled {
            SettingsGroup(FeatureGroup.text.title) {
                if settings.aiEnabled {
                    row("Ask AI", $settings.aiHotKey)
                    row("Edit selected text", $settings.editHotKey)
                }
                if settings.translationEnabled { row("Translate selection or clipboard", $settings.translateHotKey) }
            }
        }
        if settings.timerEnabled || settings.notesEnabled {
            SettingsGroup(FeatureGroup.extras.title) {
                if settings.timerEnabled { row("New timer", $settings.newTimerHotKey) }
                if settings.notesEnabled {
                    row("New note", $settings.newNoteHotKey)
                    row("All notes", $settings.allNotesHotKey)
                    row("Archived notes", $settings.archivedNotesHotKey)
                }
            }
        }
        SettingsGroup("In the shelf") {
            row("Next pinboard", $settings.nextPinboardKey)
            row("Previous pinboard", $settings.previousPinboardKey)
            SettingRow("Quick paste") {
                PillPicker(label: "Quick paste", values: [ModifierKey.command, .option, .control], selection: $settings.quickPasteModifier) {
                    "\($0.symbol) 1…9"
                }
            }
            SettingRow("Paste as plain text") {
                PillPicker(label: "Paste as plain text", values: [ModifierKey.shift, .option], selection: $settings.plainTextModifier) {
                    "\($0.symbol) Return"
                }
            }
        }
        HStack {
            Spacer()
            Button("Reset Shortcuts to Defaults…") {
                let alert = NSAlert()
                alert.messageText = "Reset all shortcuts?"
                alert.addButton(withTitle: "Reset")
                alert.addButton(withTitle: "Cancel")
                if alert.runModal() == .alertFirstButtonReturn { settings.resetShortcuts() }
            }
        }
    }

    private func row(_ title: String, _ combo: Binding<KeyCombo?>) -> some View {
        SettingRow(title) { ShortcutField(combo: combo, settings: settings) }
    }
}

/// A shortcut as the keys it's made of. A click records the next combination pressed.
private struct ShortcutField: View {
    @Binding var combo: KeyCombo?
    let settings: AppSettings
    @StateObject private var recording = ViewState(false)
    @StateObject private var hovering = ViewState(false)
    @StateObject private var monitor = ViewState<Any?>(nil)

    var body: some View {
        HStack(spacing: 8) {
            if let combo, !recording.value, combo.isUsedBySystem() {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help("macOS uses \(combo.display) too, so it won't reach PasteClip. Turn it off in System Settings → "
                          + "Keyboard → Keyboard Shortcuts, or pick another shortcut.")
            }
            // To the left of the keys and always given its room, so nothing moves under the pointer.
            if combo != nil, !recording.value {
                Button { combo = nil } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13)).frame(width: 22, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.quiet)
                .opacity(hovering.value ? 1 : 0)
                .help("Remove shortcut").accessibilityLabel("Remove shortcut")
            }
            Button { recording.value ? stop() : start() } label: {
                Group {
                    if recording.value {
                        Text("Type shortcut…").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.onInk)
                            .padding(.horizontal, 12).frame(height: 27).background(CapsuleFill(prominent: true))
                    } else if let combo {
                        KeyCaps(keys: combo.caps)
                    } else {
                        Text("Add…").font(.system(size: 12.5, weight: .medium))
                            .padding(.horizontal, 12).frame(height: 27).background(RaisedFill(shape: Capsule()))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(recording.value ? "Esc cancels" : "Click to change")
        }
        .frame(minHeight: 28)
        .contentShape(Rectangle())
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering.value = inside } }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording.value = true
        settings.isRecordingShortcut = true
        monitor.value = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil } // Esc
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard !flags.isDisjoint(with: [.command, .option, .control]) else { NSSound.beep(); return nil }
            var mods = 0
            if flags.contains(.command) { mods |= KeyCombo.command }
            if flags.contains(.shift) { mods |= KeyCombo.shift }
            if flags.contains(.option) { mods |= KeyCombo.option }
            if flags.contains(.control) { mods |= KeyCombo.control }
            combo = KeyCombo(keyCode: Int(event.keyCode), modifiers: mods, keyName: Self.keyName(event))
            stop()
            return nil
        }
    }

    private func stop() {
        if let m = monitor.value { NSEvent.removeMonitor(m) }
        monitor.value = nil
        if recording.value { settings.isRecordingShortcut = false }
        recording.value = false
    }

    private static let specialKeys: [UInt16: String] = [
        36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑",
        115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]

    private static func keyName(_ event: NSEvent) -> String {
        if let name = specialKeys[event.keyCode] { return name }
        return (event.characters(byApplyingModifiers: []) ?? "?").uppercased()
    }
}
