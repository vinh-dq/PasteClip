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

    init(settings: AppSettings, store: ClipStore, keys: APIKeys, notes: NoteStore) {
        self.settings = settings
        self.store = store
        self.keys = keys
        self.notes = notes
    }

    func show(_ initialPage: SettingsPage? = nil) {
        // The page of something turned off: where it can be turned on.
        if let initialPage { page.value = initialPage.isShown(settings) ? initialPage : .features }
        if window == nil {
            let root = SettingsView(settings: settings, store: store, keys: keys, notes: notes, page: page)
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
            .foregroundStyle(.secondary)
            .font(.system(size: 12))
            .padding(.horizontal, 12)
            Text(Self.versionText)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 12)
                .padding(.top, 6)
        }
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
        SettingsPageView(title: page.value.title, subtitle: page.value.subtitle) {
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
            .pickedCapsule(picked)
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
                Text(group.words).font(.system(size: 11.5)).foregroundStyle(.secondary)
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
                Text(words).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let key, isOn?.wrappedValue != false { Text(key.display).font(.system(size: 12)).foregroundStyle(.faint) }
            if let isOn { Toggle(title, isOn: isOn).toggleStyle(.switch).labelsHidden().accessibilityHint(words) } else {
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
            SettingRow("Keep clips for") { RetentionSlider(name: "Keep clips for", days: $settings.retentionDays) }
            SettingRow("Keep at most") {
                PillPicker(label: "Keep at most", values: AppSettings.historyLimits, selection: $settings.historyLimit) { $0.formatted() }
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

/// Day / Week / Month / 3 months / Year.
private struct RetentionSlider: View {
    let name: String
    var steps = RetentionStep.allCases
    @Binding var days: Int
    /// The step under the knob while it's dragged. It counts once let go: passing over Day on the
    /// way to Week must not delete what's older than a day.
    @StateObject private var draggedState = ViewState<Int?>(nil)
    @StateObject private var dragging = ViewState(false)
    private var dragged: Int? { draggedState.value }
    private var shown: Int { dragged ?? days }

    var body: some View {
        HStack(spacing: 10) {
            Text(RetentionStep(days: shown).title).font(.system(size: 12.5)).foregroundStyle(.secondary)
            // Without its step the slider draws no tick marks; the value still lands on one.
            Slider(value: Binding(
                get: { Double(steps.firstIndex(of: RetentionStep(days: shown)) ?? steps.count - 1) },
                set: {
                    let step = steps[Int($0.rounded())].rawValue
                    if dragging.value { draggedState.value = step } else { days = step }
                }
            ), in: 0...Double(steps.count - 1)) {
                Text(name)
            } onEditingChanged: { editing in
                dragging.value = editing
                if !editing, let step = dragged {
                    days = step
                    draggedState.value = nil
                }
            }
            .labelsHidden()
            .frame(width: 190)
            .accessibilityValue(RetentionStep(days: shown).title)
        }
    }
}

// MARK: - Screenshots

private struct ScreenshotsPage: View {
    @ObservedObject var settings: AppSettings
    @StateObject private var hasAccess = ViewState(ScreenTextCapture.hasAccess)

    var body: some View {
        ScreenshotPreview(action: settings.activeScreenshotAction)
        SettingsGroup(footer: "Drag an area; Space switches to a scrolling capture or a window, Esc cancels. "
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
                    Label("Allowed", systemImage: "checkmark.circle.fill").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.green)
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

    private var services: [TranslationService] { TranslationService.allCases.filter(\.isAI) }
    private var service: TranslationService? {
        if let chosen = settings.aiService, keys.hasKey(chosen) { return chosen }
        return services.first(where: keys.hasKey)
    }

    var body: some View {
        AIPreview(provider: settings.aiProvider.usesKey(hasKey: service != nil, macIsReady: state.value == .ready)
                  ? service?.title ?? "My key" : "On this Mac")
        SettingsGroup(footer: "In the shelf, click ✦ on a card, press A, or right-click a card.") {
            SettingRow("Ask AI", "In any app: about the selected text, or a new chat when none is. Press it again to change the text instead.") {
                ShortcutField(combo: $settings.aiHotKey, settings: settings)
            }
            SettingRow("Edit selected text", "Optional: straight to changing it. Pressed again, it does the last change once more.") {
                ShortcutField(combo: $settings.editHotKey, settings: settings)
            }
        }
        SettingsGroup("Who answers", footer: "With This Mac only, nothing leaves it. With a key, only the clips you ask about are sent, to that service. "
                      + "A free Gemini key lets Google use what's sent to improve its products.") {
            SettingRow("Runs with", settings.aiProvider == .automatic ? service.map { "\($0.title), with your key. It asks before sending anything the first time." } ?? "This Mac, until you add a key. A key gives better answers." : nil) {
                PillPicker(label: "Runs with", values: AIProvider.allCases, selection: $settings.aiProvider, title: \.title)
            }
            if settings.aiProvider != .key {
                SettingRow("Apple Intelligence", stateDetail) {
                    switch state.value {
                    case .ready: Label("Ready", systemImage: "checkmark.circle.fill").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.green)
                    case .turnedOff:
                        Button("Open System Settings…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!)
                        }
                    case .downloading:
                        Button("Open System Settings…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!)
                        }
                    case .unsupported: Text("Not available").font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }
                }
            }
            if settings.aiProvider != .onDevice {
                ForEach(services) { AIKeyRow(service: $0, picked: service == $0, settings: settings, keys: keys) }
            }
        }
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
        SettingsGroup("My writing style", footer: "Used by My style, when you change selected text, and when AI writes a reply. Nothing else changes because of it.") {
            TextField("Describe it, such as “Short sentences. No emoji.”, or paste two or three messages you wrote.", text: $settings.writingStyle, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(2...6).settingsRow()
                .accessibilityLabel("My writing style")
        }
        SettingsGroup("My prompts", note: "Prompts you use often, one click away wherever you ask AI.") {
            Button("Add Prompt…") { editing.value = AIPrompt(name: "", text: "") }
        } content: {
            if settings.aiPrompts.isEmpty {
                Text("None yet. For example: “Write a friendly reply in Japanese, under 5 sentences.”")
                    .font(.system(size: 12.5)).foregroundStyle(.secondary).settingsRow()
            }
            ForEach(settings.aiPrompts) { prompt in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(prompt.name).font(.system(size: 13)).lineLimit(1)
                        Text(prompt.text).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    Button("Edit…") { editing.value = prompt }
                    Button { settings.aiPrompts.removeAll { $0.id == prompt.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).help("Remove").accessibilityLabel("Remove \(prompt.name)")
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
                        .foregroundStyle(picked ? Color.accentColor : Color.secondary).opacity(hasKey ? 1 : 0.4)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(service.title).font(.system(size: 13))
                        Text(hasKey ? "Uses \(model)" + (AIClient.seesPictures(service) ? "" : ". Reads text only.") : "No key yet")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(picked ? .isSelected : [])
            Button(hasKey ? "Edit Key…" : "Add Key…") { editingKey.value = true }
                .sheet(isPresented: $editingKey.value) {
                    APIKeyEditor(service: service, keys: keys, settings: settings, forTranslation: false) { editingKey.value = false }
                        .buttonStyle(.automatic)
                }
        }
        .settingsRow()
    }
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
            Text("Say what to do with the clip, and in which language or how long if it matters.").font(.callout).foregroundStyle(.secondary)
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
                PillPicker(label: "Translate pictures with", values: [nil] + ImageTranslator.choices(settings, keys),
                           selection: Binding(get: { settings.pictureService }, set: { ImageTranslator.choose($0, in: settings) })) { $0?.shortTitle ?? "Automatic" }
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
                      + "translation to your API key. Pick the model when you add the key.") {
            ForEach(TranslationService.allCases.filter(\.isAI)) { service in
                ServiceRow(service: service, settings: settings, keys: keys)
            }
        }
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
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 17))
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                        .opacity(service.needsKey && !hasKey ? 0.4 : 1)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(service.title).font(.system(size: 13))
                            if service.isAI { Self.badge("AI", AIColors.accent, words: .primary) }
                            badge
                        }
                        Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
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
            } else if service.needsKey {
                Button(hasKey ? "Edit Key…" : "Add Key…") { editingKey.value = true }
                    .sheet(isPresented: $editingKey.value) {
                        APIKeyEditor(service: service, keys: keys, settings: settings) { editingKey.value = false }
                            .buttonStyle(.automatic)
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
        case .apple: ("Offline", .blue)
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
            let maker = ["openAI": "OpenAI", "claude": "Anthropic", "gemini": "Google", "deepSeek": "DeepSeek", "grok": "xAI"][service.rawValue] ?? ""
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
    @StateObject private var draft: ViewState<String>
    @StateObject private var model: ViewState<String>
    @StateObject private var showsKey = ViewState(false)
    @StateObject private var testing = ViewState(false)
    @StateObject private var error = ViewState<String?>(nil)
    @StateObject private var refreshing = ViewState(false)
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
                Image(systemName: service.isAI ? "sparkles" : "key.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(RoundedRectangle(cornerRadius: 9).fill(service.isAI ? Color.brandFill : Color.accentColor))
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(service.title) API Key").font(.title3.weight(.semibold))
                    Text(hasKey ? "Your key is saved. Change the key or the model, then test again to save the change."
                                : "PasteClip translates “Hello” with the key to check it, then keeps it encrypted on this Mac.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)

            Divider()

            VStack(alignment: .leading, spacing: 16) {
                row("API key") {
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
                            .foregroundStyle(kept ? Color.green : Color.orange)
                    }
                }
                if service == .microsoft {
                    row("Region") {
                        TextField("southeastasia", text: $settings.microsoftRegion)
                            .focused($focus, equals: .region)
                            .roomyField(focused: focus == .region, monospaced: false)
                    } accessory: {
                        EmptyView()
                    } note: {
                        Text("The Azure region of your Translator resource. Leave empty for a global one.")
                            .foregroundStyle(.secondary)
                    }
                }
                if let defaultModel = service.defaultModel {
                    row("Model") {
                        TextField(defaultModel, text: $model.value)
                            .focused($focus, equals: .model)
                            .roomyField(focused: focus == .model)
                            .onSubmit(test)
                    } accessory: {
                        Menu {
                            Button("\(defaultModel) (default)") { model.value = defaultModel }
                            Divider()
                            let listed = settings.translationModelLists[service.rawValue] ?? []
                            Section(listed.isEmpty ? "Suggested" : "From \(service.title)") {
                                ForEach((listed.isEmpty ? service.suggestedModels : listed).filter { $0 != defaultModel }, id: \.self) { name in
                                    Button(name) { model.value = name }
                                }
                            }
                            Divider()
                            Button("Update List from \(service.title)", action: refreshModels)
                                .disabled(!canTest || refreshing.value)
                        } label: {
                            Image(systemName: refreshing.value ? "arrow.triangle.2.circlepath" : "list.bullet")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Pick a model")
                    } note: {
                        Text("\(defaultModel) is the default: fast and cheap. Pick another from the list, or type any model name \(service.title) offers. "
                             + "The list comes from \(service.title) when the key is saved; Update List in the menu fetches it again.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(20)

            Group {
                if testing.value {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Testing the key…") }
                        .foregroundStyle(.secondary)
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
                        close()
                    }
                }
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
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

    /// A labelled field: the label on the left, the field filling the width, a button beside it
    /// (each row keeps the same room for one, so the fields line up), and a note underneath.
    private func row<Field: View, Accessory: View, Note: View>(
        _ label: String, @ViewBuilder field: () -> Field, @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder note: () -> Note
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(label).frame(width: 64, alignment: .trailing)
                field().frame(maxWidth: .infinity)
                accessory().frame(width: 28)
            }
            note()
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 74)
                .padding(.trailing, 38)
        }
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
        refreshing.value = true
        error.value = nil
        Task { @MainActor in
            do {
                let names = try await translator.models()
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
        Task { @MainActor in
            do {
                _ = try await translator.translate("Hello", to: "vi")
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
        SettingsGroup("Ignore these apps", note: "Nothing you copy while one of these apps is in front is saved.") {
            Button("Add App…", action: addApp)
        } content: {
            if settings.excludedBundleIDs.isEmpty {
                Text("No apps are ignored.").font(.system(size: 13)).foregroundStyle(.secondary).settingsRow()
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
                      + "Notes are kept in a file on this Mac, not encrypted; exported files aren't either.") {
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
                    Text(row.1).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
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
                .buttonStyle(.plain).foregroundStyle(.tertiary)
                .opacity(hovering.value ? 1 : 0)
                .help("Remove shortcut").accessibilityLabel("Remove shortcut")
            }
            Button { recording.value ? stop() : start() } label: {
                Group {
                    if recording.value {
                        Text("Type shortcut…").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white)
                            .padding(.horizontal, 12).frame(height: 27).background(Capsule().fill(Color.accentColor))
                    } else if let combo {
                        KeyCaps(keys: combo.caps)
                    } else {
                        Text("Add…").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 12).frame(height: 27).background(Capsule().fill(Color.primary.opacity(0.07)))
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
