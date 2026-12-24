import AppKit
import Combine
import PasteClipCore
import PasteClipSystem

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// `--settings <name>` keeps settings in a domain of their own, starting from the defaults (as
    /// for recording demos), without touching your own.
    private let settings = AppSettings(defaults: CommandLine.arguments.firstIndex(of: "--settings")
        .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? UserDefaults(suiteName: CommandLine.arguments[$0 + 1]) : nil }
        ?? .standard)
    /// `--store <folder>` keeps history somewhere else, for trying things out without touching your own.
    private let store = ClipStore(directory: CommandLine.arguments.firstIndex(of: "--store")
        .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? URL(fileURLWithPath: CommandLine.arguments[$0 + 1]) : nil })
    private lazy var apiKeys = APIKeys(directory: store.directory)
    private lazy var settingsWindow = SettingsWindowController(settings: settings, store: store, keys: apiKeys, notes: noteStore)
    private lazy var shelf = ShelfController(store: store, settings: settings, access: aiAccess) { [weak self] page in
        self?.settingsWindow.show(page)
    }
    /// The card panel for text selected in another app; the shelf has its own for clips.
    private lazy var textPanel = CardPanelController(access: aiAccess)
    private lazy var aiAccess = AIAccess(store: store, settings: settings, keys: apiKeys)
    private lazy var answers = AnswerWindows(access: aiAccess)
    private lazy var welcome: WelcomeController = {
        let welcome = WelcomeController(settings: settings, access: aiAccess)
        welcome.openSettings = { [weak self] in self?.settingsWindow.show(.ai) }
        return welcome
    }()
    private let toast = Toast()
    private lazy var stackPanel = StackController(store: store, settings: settings)
    private lazy var noteStore = NoteStore(directory: store.directory)
    private lazy var timerStore = TimerStore(directory: store.directory)
    private lazy var timers = TimerController(store: timerStore, settings: settings)
    private lazy var notes = NotesController(store: noteStore, settings: settings, timers: timerStore)
    private lazy var screenText = ScreenTextCapture(store: store, settings: settings)
    private lazy var screenshot = ScreenshotCapture(store: store, settings: settings)
    private let screenshotOffer = ScreenshotOffer()
    private lazy var screenTranslation = ScreenTranslation()
    private lazy var translation = TranslationController(store: store, settings: settings, keys: apiKeys, access: aiAccess)
    private lazy var imageEditors = ImageEditors(store: store, settings: settings)
    private lazy var floatingImages = FloatingImages(store: store, settings: settings, keys: apiKeys)
    private var statusItem: NSStatusItem!
    private var hotKeys: [HotKey] = []
    private var subscriptions = Set<AnyCancellable>()
    private var lastWarmUp = Date.distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.editMenu()
        // New here rather than from when history was kept forever.
        if settings.retentionWasUnset, store.items.isEmpty { settings.retentionDays = RetentionStep.month.rawValue }
        bindSettings()
        store.onCleared = { [weak self] in self?.answers.clear() }
        store.onCapture = { [weak self] _ in self?.play("Tink") }
        shelf.onPasted = { [weak self] in self?.play("Pop") }
        shelf.onSaveAsNote = { [weak self] items in
            let text = items.filter(\.isTextual).compactMap(\.text).joined(separator: "\n\n")
            if !text.isEmpty { self?.notes.saveAsNote(text) }
        }
        screenText.onCopied = { [weak self] in self?.play("Tink") }
        screenText.onTranslate = { [weak self] text in self?.translation.show(text) }
        shelf.onTranslateItems = { [weak self] items in self?.translation.show(items) }
        shelf.onTranslate = { [weak self] item, target in self?.translation.show([item], target: target) }
        shelf.onAnswer = { [weak self] in self?.answers.show($0) }
        shelf.onTranslateInto = { [weak self] items, language, withAI in self?.translation.show(items, target: language, withAI: withAI) }
        translation.openSettings = { [weak self] in self?.settingsWindow.show(.ai) }
        answers.paste = { [weak self] text in self?.paste(answer: text) }
        // Clips picked while the AI window was in use go into it, not into the app behind it.
        shelf.receiver = { [weak self] in self?.answers.active }
        shelf.onOpenChats = { [weak self] in self?.answers.open(about: $0) }
        textPanel.model.actions.openChats = { [weak self] in
            self?.textPanel.hide()
            self?.answers.open()
        }
        answers.openSettings = { [weak self] in self?.settingsWindow.show(.ai) }
        shelf.onTranslateImage = { [weak self] item, language in self?.floatingImages.show(item, translate: true, target: language) }
        textPanel.model.actions.answer = { [weak self] request in
            self?.textPanel.hide()
            self?.answers.show(request)
        }
        textPanel.model.actions.translate = { [weak self] _, text, language, withAI in
            self?.textPanel.hide()
            if let text { self?.translation.show(text, target: language, withAI: withAI) }
        }
        textPanel.model.actions.openSettings = { [weak self] in
            self?.textPanel.hide()
            self?.settingsWindow.show(.ai)
        }
        shelf.onEditImage = { [weak self] item in self?.imageEditors.edit(item) }
        shelf.onFloatImages = { [weak self] items in items.forEach { self?.floatingImages.show($0) } }
        floatingImages.onAskAI = { [weak self] image, name in self?.answers.ask(about: image, name: name) }
        imageEditors.onFloat = { [weak self] item in self?.floatingImages.show(item) }
        floatingImages.onEdit = { [weak self] item in self?.imageEditors.edit(item) }
        shelf.onTranslateImages = { [weak self] items in items.forEach { self?.floatingImages.show($0, translate: true) } }
        translation.onTranslateImage = { [weak self] item in self?.floatingImages.show(item, translate: true) }
        translation.onShowOnImage = { [weak self] item, target in self?.floatingImages.show(item, translate: true, target: target) }
        screenTranslation.onCaptured = { [weak self] image, placement in self?.floatingImages.showTranslated(image, over: placement) }
        screenshot.onCaptured = { [weak self] item in
            guard let self else { return }
            self.play("Tink")
            switch self.settings.screenshotAction {
            case .offer:
                self.offer(item)
            case .copy: break
            case .edit: self.imageEditors.edit(item)
            case .float: self.floatingImages.show(item)
            }
        }
        store.start()
        notes.start()
        timers.start()
        setupStatusItem()

        // Not over what a run for trying something out was opened for.
        if !CommandLine.arguments.contains(where: ["--open", "--store", "--translate", "--translate-image", "--read-text-from"].contains) {
            welcome.showIfNeeded(isNew: store.items.isEmpty)
            // From a timer rather than the main queue, which would stand still, shortcuts and all, until it's answered.
            let keys = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
                guard let self, !self.welcome.isOpen else { return }
                timer.invalidate()
                self.apiKeys.moveOutOnce()
            }
            RunLoop.main.add(keys, forMode: .default)
        }
        PermissionCard.shared.say = { [weak self] words in
            guard let self else { return }
            self.toast.sharingType = self.settings.hideDuringScreenSharing ? .none : .readOnly
            self.toast.show(words, symbol: "doc.on.clipboard")
        }
        openFromArguments()
    }

    /// Lets you jump straight to a screen while working on the UI:
    /// `PasteClip --open shelf|card|ask-text|welcome|chat|answer|capture|timer|timer-due|note|notes-list|preview|editor|float|general|text|translation|privacy|shortcuts`, `--translate "some text"`,
    /// `--translate-image path/to/image.png` (floated, translated where its text is), `--read-text-from
    /// path/to/image.png` (as if that area of the screen were picked for its text), or `--open offer|stack`
    /// (the card after a screenshot for the latest image; the paste stack with the three latest texts).
    private func openFromArguments() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--translate"), args.indices.contains(i + 1) {
            translation.show(args[i + 1])
            return
        }
        if let i = args.firstIndex(of: "--read-text-from"), args.indices.contains(i + 1) {
            // Reading removes the file it reads, as it does a screenshot's: a copy goes.
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("PasteClip-\(UUID().uuidString).png")
            try? FileManager.default.copyItem(at: URL(fileURLWithPath: args[i + 1]), to: copy)
            screenText.read(copy)
            return
        }
        if let i = args.firstIndex(of: "--translate-image"), args.indices.contains(i + 1),
           let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            floatingImages.showTranslated(image, over: nil)
            return
        }
        guard let i = args.firstIndex(of: "--open"), args.indices.contains(i + 1) else { return }
        if args[i + 1] == "offer", let image = store.items.first(where: \.isImage) {
            offer(image)
        } else if args[i + 1] == "stack" {
            store.stackMode = true
            for item in store.items.filter({ $0.kind == .text }).prefix(3).reversed() { store.addToStack(item) }
        } else if args[i + 1] == "note" {
            notes.newNote()
        } else if args[i + 1] == "notes-list" {
            notes.showList(.all)
        } else if args[i + 1] == "shelf" {
            shelf.show()
        } else if args[i + 1] == "card" {
            shelf.show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.shelf.showCardPanel() }
        } else if args[i + 1] == "ask-text" {
            textPanel.show(text: "Thanks for the quick turnaround! The new build fixes the login issue.")
        } else if args[i + 1] == "welcome" {
            welcome.show()
        } else if args[i + 1] == "chat" {
            answers.open()
        } else if args[i + 1] == "answer", let item = store.items.first(where: \.isImage) ?? store.items.first {
            answers.show(AnswerRequest(items: [item], title: "Describe", request: AIAction.describe.request(subject: .image), action: .describe))
        } else if args[i + 1] == "timer" {
            timers.beginAdd()
        } else if args[i + 1] == "timer-due" {
            timers.openDue()
        } else if args[i + 1] == "capture" {
            // The screenshot picker over an open shelf, which the picture has in it.
            shelf.show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.captureScreenshot() }
        } else if args[i + 1] == "preview" {
            shelf.show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.shelf.showPreview() }
        } else if args[i + 1] == "editor" || args[i + 1] == "float", let image = store.items.first(where: \.isImage) {
            args[i + 1] == "editor" ? imageEditors.edit(image) : floatingImages.show(image)
        } else if args[i + 1].hasPrefix("settings-"), let page = SettingsPage(rawValue: String(args[i + 1].dropFirst(9))) {
            settingsWindow.show(page)
        }
    }

    /// The card offering Edit, Float and Translate for a screenshot just taken.
    private func offer(_ item: ClipItem) {
        guard let image = store.image(for: item) else { return }
        screenshotOffer.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
        screenshotOffer.show(item, image: image, asksAI: settings.aiEnabled) { [weak self] choice in
            guard let self, let current = self.store.item(withID: item.id) else { return }
            switch choice {
            case .edit: self.imageEditors.edit(current)
            case .float: self.floatingImages.show(current)
            case .translate: self.floatingImages.show(current, translate: true)
            case .ask: self.answers.ask(about: current)
            }
        }
    }

    /// Pictures being marked up are saved before quitting, as when their windows are closed.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard imageEditors.hasUnsaved else { return .terminateNow }
        imageEditors.saveAll { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.flush()
        notes.flush()
        timers.flush()
        answers.flush()
    }

    private func bindSettings() {
        settings.$historyLimit.sink { [store] in store.historyLimit = $0 }.store(in: &subscriptions)
        settings.$retentionDays.sink { [store, settings] in store.retentionDays = settings.clipDays($0) }.store(in: &subscriptions)
        settings.$excludedBundleIDs.sink { [store] in store.excludedBundleIDs = Set($0) }.store(in: &subscriptions)
        settings.$skipConcealed.sink { [store] in store.skipConcealed = $0 }.store(in: &subscriptions)
        settings.$skipTransient.sink { [store] in store.skipTransient = $0 }.store(in: &subscriptions)
        settings.$textLanguages.sink { [store] in store.recognitionLanguages = $0 }.store(in: &subscriptions)
        settings.$textLanguages
            .debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { TextRecognizer.prepare(languages: $0) }
            .store(in: &subscriptions)
        settings.$findTextInImages.sink { [store] in store.recognizesText = $0 }.store(in: &subscriptions)
        // The connection to the translation service (and Bing's token) is ready before it's needed:
        // at launch, after picking a service, and every 10 minutes for Bing, whose token lasts an hour.
        settings.$translationService
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.warmUpTranslation(force: true) }
            .store(in: &subscriptions)
        Timer.publish(every: 600, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in
                if self?.settings.translationService == .bing { self?.warmUpTranslation(force: true) }
            }
            .store(in: &subscriptions)

        // Re-register shortcuts when they change; drop them while a shortcut field is recording.
        let shortcuts = [settings.$shelfHotKey, settings.$stackHotKey, settings.$pasteNextHotKey,
                         settings.$captureTextHotKey, settings.$screenshotHotKey, settings.$translateHotKey,
                         settings.$translateScreenHotKey, settings.$floatImageKey,
                         settings.$newNoteHotKey, settings.$allNotesHotKey, settings.$archivedNotesHotKey,
                         settings.$newTimerHotKey, settings.$aiHotKey]
        Publishers.MergeMany(shortcuts.map { $0.map { _ in () }.eraseToAnyPublisher() }
                             + [settings.$isRecordingShortcut.map { _ in () }.eraseToAnyPublisher(),
                                settings.$notesEnabled.map { _ in () }.eraseToAnyPublisher(),
                                settings.$aiEnabled.map { _ in () }.eraseToAnyPublisher(),
                                settings.$timerEnabled.map { _ in () }.eraseToAnyPublisher()])
            .debounce(for: .milliseconds(10), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.registerHotKeys() }
            .store(in: &subscriptions)

        // Light or dark for every PasteClip window; `--appearance` (for checking the look) wins.
        if !CommandLine.arguments.contains("--appearance") {
            settings.$appearance
                .sink { appearance in
                    switch appearance {
                    case .system: NSApp.appearance = nil
                    case .light: NSApp.appearance = NSAppearance(named: .aqua)
                    case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
                    }
                }
                .store(in: &subscriptions)
        }

        store.$stackMode
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in self?.stackPanel.setVisible(on) }
            .store(in: &subscriptions)
    }

    private func registerHotKeys() {
        hotKeys.removeAll()
        guard !settings.isRecordingShortcut else { return }
        let bindings: [(KeyCombo?, () -> Void)] = [
            (settings.shelfHotKey, { [weak self] in self?.shelf.toggle() }),
            (settings.stackHotKey, { [weak self] in self?.toggleStack() }),
            (settings.pasteNextHotKey, { [weak self] in self?.pasteNextFromStack() }),
            (settings.captureTextHotKey, { [weak self] in self?.captureText() }),
            (settings.screenshotHotKey, { [weak self] in self?.captureScreenshot() }),
            (settings.translateScreenHotKey, { [weak self] in self?.translateScreen() }),
            (settings.floatImageKey, { [weak self] in self?.floatImage() }),
            (settings.translateHotKey, { [weak self] in self?.translate() }),
        ] + (settings.aiEnabled ? [(settings.aiHotKey, { [weak self] in self?.askAI() })] : []) + (settings.timerEnabled ? [
            (settings.newTimerHotKey, { [weak self] in self?.timers.beginAdd() }),
        ] : []) + (settings.notesEnabled ? [
            (settings.newNoteHotKey, { [weak self] in self?.notes.newNote() }),
            (settings.allNotesHotKey, { [weak self] in self?.notes.showList(.all) }),
            (settings.archivedNotesHotKey, { [weak self] in self?.notes.showList(.archived) }),
        ] : [])
        for (combo, action) in bindings {
            guard let combo else { continue }
            if let hotKey = HotKey(keyCode: combo.keyCode, modifiers: combo.modifiers, action: {
                DispatchQueue.main.async(execute: action)
            }) {
                hotKeys.append(hotKey)
            } else {
                NSLog("PasteClip: shortcut %@ is already in use", combo.display)
            }
        }
    }

    private func play(_ sound: String) {
        guard settings.playSounds else { return }
        NSSound(named: sound)?.play()
    }

    // MARK: - Paste stack

    @objc private func toggleStack() {
        store.stackMode.toggle()
    }

    private func pasteNextFromStack() {
        guard let item = store.popStack() else {
            NSSound.beep()
            return
        }
        store.copyToPasteboard(item, plainText: settings.alwaysPlainText)
        if PermissionCard.shared.paste(after: 0.05) { play("Pop") }
    }

    // MARK: - Text from the screen

    @objc private func captureText() {
        shelf.hide()
        screenText.start()
    }

    @objc private func translateScreen() {
        shelf.hide()
        screenTranslation.start()
    }

    /// The image being edited, the images selected in the shelf, or else the latest image.
    @objc private func floatImage() {
        if imageEditors.floatFromFrontEditor() { return }
        if shelf.isVisible { return shelf.floatSelection() }
        guard let item = store.items.first(where: \.isImage) else { return NSSound.beep() }
        floatingImages.show(item)
    }

    /// The shelf closes only once the screen is pictured, so an open shelf is in the screenshot.
    @objc private func captureScreenshot() {
        // Not allowed yet: the card that says so comes up where the shelf is.
        if !ScreenTextCapture.hasAccess { shelf.hide() }
        screenshot.start(hiding: screenshotOffer.windowIDs, frozen: { [weak self] in self?.shelf.hide() })
    }

    // MARK: - Translation

    /// With the shelf open, translates the clips selected there; otherwise the text selected in
    /// the front app, or the clipboard.
    @objc private func translate() {
        // Opens the connection while the selected text is read, so the request doesn't wait for it.
        warmUpTranslation(force: false)
        if shelf.isVisible { return shelf.translateSelection() }
        translation.translateSelectionOrClipboard()
    }

    /// The shortcut: a chat about the cards chosen in the shelf, else the text selected in the app in front, else
    /// a chat. Pressed again it closes what it opened.
    @objc private func askAI() {
        if let window = answers.active { return window.close() }
        if shelf.isVisible { return shelf.askAI() }
        if textPanel.isVisible { return textPanel.hide() }
        guard !SelectedText.isReading else { return }
        SelectedText.read(suspending: store, late: { [weak self] text in
            // There was a selection after all: the panel for it takes the place of the chat just opened,
            // unless that was closed or is being typed in already.
            guard let self, let window = self.answers.active, !window.desk.current.hasQuestion else { return }
            if window.desk.current.isNew, !window.desk.pinned { window.close() }
            self.textPanel.show(text: text)
        }, { [weak self] text in
            guard let self else { return }
            guard let text else { return self.answers.open() }
            self.textPanel.show(text: text)
        })
    }

    /// The AI window: the earlier chats and a new one.
    @objc private func openChats() { answers.open() }

    /// Puts an answer where the selected text was.
    private func paste(answer: String) {
        store.copyWithoutSaving(answer)
        PermissionCard.shared.paste(after: 0.05)
    }

    /// The app shows no menu bar, but text fields (Settings, the key popover) only get ⌘X, ⌘C, ⌘V,
    /// ⌘A and ⌘Z through the key equivalents of an Edit menu in the main menu.
    private static func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let item = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        item.submenu = edit
        let main = NSMenu()
        main.addItem(NSMenuItem(title: "PasteClip", action: nil, keyEquivalent: ""))
        main.addItem(item)
        return main
    }

    /// Opens the connection to the chosen web service. Skipped if done in the last 20 seconds,
    /// when the connection is still open, unless `force`.
    private func warmUpTranslation(force: Bool) {
        let service = StandIns.shared.likely(for: settings.translationService, standIn: settings.translationStandIn)
        guard service != .apple, force || Date().timeIntervalSince(lastWarmUp) > 20 else { return }
        lastWarmUp = Date()
        Task { await WebTranslator(service: service).warmUp() }
    }

    // MARK: - Menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = MenuBarIcon.image
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        menu.addItem(item("Open PasteClip", #selector(openShelf), settings.shelfHotKey))
        menu.addItem(item(store.stackMode ? "Stop Paste Stack" : "Start Paste Stack", #selector(toggleStack),
                          settings.stackHotKey))
        menu.addItem(item("Copy Text from Screen", #selector(captureText), settings.captureTextHotKey))
        menu.addItem(item("Capture Screen Area", #selector(captureScreenshot), settings.screenshotHotKey))
        menu.addItem(item("Translate Screen Area", #selector(translateScreen), settings.translateScreenHotKey))
        menu.addItem(item("Float Latest Image", #selector(floatImage), settings.floatImageKey))
        menu.addItem(item("Translate Selection or Clipboard", #selector(translate), settings.translateHotKey))
        if settings.aiEnabled { menu.addItem(item("Ask AI", #selector(openChats), settings.aiHotKey)) }
        if settings.timerEnabled {
            menu.addItem(.separator())
            menu.addItem(item("New Timer", #selector(newTimer), settings.newTimerHotKey))
        }
        if settings.notesEnabled {
            menu.addItem(.separator())
            menu.addItem(item("New Note", #selector(newNote), settings.newNoteHotKey))
            menu.addItem(item("All Notes", #selector(allNotes), settings.allNotesHotKey))
            menu.addItem(item("Archived Notes", #selector(archivedNotes), settings.archivedNotesHotKey))
            menu.addItem(.separator())
        }
        if floatingImages.count > 0 {
            menu.addItem(.separator())
            if floatingImages.hasLocked { menu.addItem(item("Unlock Floating Images", #selector(unlockFloatingImages), nil)) }
            menu.addItem(item(floatingImages.count == 1 ? "Close Floating Image" : "Close \(floatingImages.count) Floating Images",
                              #selector(closeFloatingImages), nil))
        }
        menu.addItem(.separator())
        menu.addItem(item(store.paused ? "Resume Capturing" : "Pause Capturing", #selector(togglePause), nil))
        if !Permission.allCases.allSatisfy(\.isOn) {
            menu.addItem(item("Finish Setting Up…", #selector(showPermissions), nil))
        }
        menu.addItem(item("Settings…", #selector(openSettings), nil, key: ","))
        menu.addItem(.separator())
        menu.addItem(item("Clear History…", #selector(clearHistory), nil))
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit PasteClip", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    /// Menu item that shows a global shortcut as a hint (it fires through the hotkey, not the menu).
    private func item(_ title: String, _ action: Selector, _ combo: KeyCombo?, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        if let combo, combo.keyName.count == 1 || combo.keyName == "Space" {
            item.keyEquivalent = combo.keyName == "Space" ? " " : combo.keyName.lowercased()
            var mask: NSEvent.ModifierFlags = []
            if combo.modifiers & KeyCombo.command != 0 { mask.insert(.command) }
            if combo.modifiers & KeyCombo.shift != 0 { mask.insert(.shift) }
            if combo.modifiers & KeyCombo.option != 0 { mask.insert(.option) }
            if combo.modifiers & KeyCombo.control != 0 { mask.insert(.control) }
            item.keyEquivalentModifierMask = mask
        }
        return item
    }

    @objc private func openShelf() { shelf.show() }

    @objc private func newTimer() { timers.beginAdd() }

    @objc private func newNote() { notes.newNote() }

    @objc private func allNotes() { notes.showList(.all) }

    @objc private func archivedNotes() { notes.showList(.archived) }

    @objc private func closeFloatingImages() { floatingImages.closeAll() }

    @objc private func unlockFloatingImages() { floatingImages.unlockAll() }

    @objc private func openSettings() { settingsWindow.show() }

    @objc private func togglePause() { store.paused.toggle() }

    @objc private func showPermissions() { settingsWindow.show(.general) }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "Clear clipboard history?"
        alert.informativeText = "Clips on a pinboard are kept. AI chats are deleted too."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            store.clearHistory()
        }
    }
}
