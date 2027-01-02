import AppKit
import Combine
import PasteClipCore
import UserNotifications
import PasteClipSystem

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    /// `--settings <name>` keeps settings in a domain of their own, starting from the defaults (as
    /// for recording demos), without touching your own.
    private let settings = AppSettings(defaults: CommandLine.arguments.firstIndex(of: "--settings")
        .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? UserDefaults(suiteName: CommandLine.arguments[$0 + 1]) : nil }
        ?? .standard)
    /// `--store <folder>` keeps history somewhere else, for trying things out without touching your own.
    static let folder = CommandLine.arguments.firstIndex(of: "--store")
        .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? URL(fileURLWithPath: CommandLine.arguments[$0 + 1]) : nil } ?? ClipStore.usualFolder
    private let store = ClipStore(directory: folder)
    private lazy var apiKeys = APIKeys(directory: store.directory)
    private lazy var settingsWindow = SettingsWindowController(settings: settings, store: store, keys: apiKeys, notes: noteStore)
    private lazy var shelf = ShelfController(store: store, settings: settings, access: aiAccess) { [weak self] page in
        self?.settingsWindow.show(page)
    }
    /// The panel for text selected in another app; clips have the shelf's frame.
    private lazy var textPanel = CardPanelController(access: aiAccess)
    /// Changes that text where it is.
    private lazy var textEdits = TextEdits(access: aiAccess)
    /// Which side the panel for selected text opens on, while the text is still being read.
    private var opensEditing = false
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
    private lazy var pauseNotice = PauseNotice(store: store, settings: settings)
    private lazy var screenTranslation = ScreenTranslation()
    private lazy var translation = TranslationController(store: store, settings: settings, keys: apiKeys, access: aiAccess)
    private lazy var imageEditors = ImageEditors(store: store, settings: settings)
    private lazy var floatingImages = FloatingImages(store: store, settings: settings, access: aiAccess)
    private var statusItem: NSStatusItem!
    private var hotKeys: [HotKey] = []
    private var subscriptions = Set<AnyCancellable>()
    private var lastWarmUp = Date.distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.editMenu()
        Task { await PageReader.shared.use { try await PageBrowser.read($0) } }
        // New here rather than from when history was kept forever.
        if settings.retentionWasUnset, store.items.isEmpty { settings.startFresh() }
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
        shelf.onTranslateInto = { [weak self] items, language in self?.translation.show(items.map(\.withoutSecrets), target: language) }
        shelf.frame.start = { [weak self] in self?.answers.answer($0) }
        shelf.frame.newChat = { [weak self] in self?.answers.chat($0) }
        translation.newChat = { [weak self] in self?.answers.chat($0) }
        translation.openChat = { [weak self] in self?.answers.open($0) }
        shelf.frame.isElsewhere = { [weak self] in self?.answers.shows($0) ?? false }
        answers.isInShelf = { [weak self] in self?.shelf.frame.holds($0) ?? false }
        shelf.onOpenChat = { [weak self] in self?.answers.open($0) }
        translation.openSettings = { [weak self] in self?.settingsWindow.show(.ai) }
        answers.paste = { [weak self] answer in self?.paste(answer) }
        // Clips picked while the AI window was in use go into it, not into the app behind it.
        shelf.preparePinches()
        floatingImages.preparePinches()
        shelf.onPinchElsewhere = { [weak self] in self?.floatingImages.pinch($0, at: $1) }
        shelf.receiver = { [weak self] in self?.answers.active }
        shelf.onOpenChats = { [weak self] in self?.answers.open(about: $0) }
        textPanel.model.actions.openChats = { [weak self] in
            self?.textPanel.hide()
            self?.answers.open()
        }
        answers.openSettings = { [weak self] in self?.settingsWindow.show(.ai) }
        answers.openAboutYou = { [weak self] in self?.settingsWindow.show(.ai, at: .aboutYou) }
        textPanel.model.actions.answer = { [weak self] request in
            self?.textPanel.hide()
            self?.answers.show(request)
        }
        textPanel.model.actions.translate = { [weak self] _, text, language in
            self?.textPanel.hide()
            if let text { self?.translation.show(text, target: language, withAI: true) }
        }
        textPanel.model.actions.change = { [weak self] edit, text, note in
            guard let self else { return }
            let frame = self.textPanel.frame, canReplace = self.textPanel.model.canReplace
            self.textPanel.hide()
            self.textEdits.start(edit, text, note: note, canReplace: canReplace, at: frame, wasMoved: self.textPanel.wasMoved)
        }
        textEdits.openSettings = { [weak self] in self?.settingsWindow.show(.ai) }
        textPanel.model.actions.openSettings = { [weak self] in
            self?.textPanel.hide()
            self?.settingsWindow.show(.ai)
        }
        shelf.onEditImage = { [weak self] item in self?.imageEditors.edit(item) }
        shelf.onFloatImages = { [weak self] items in items.forEach { self?.floatingImages.show($0) } }
        floatingImages.onAskAI = { [weak self] image, name in self?.answers.ask(about: image, name: name) }
        imageEditors.onFloat = { [weak self] item in self?.floatingImages.show(item) }
        floatingImages.onEdit = { [weak self] item in self?.imageEditors.edit(item) }
        translation.onTranslateImage = { [weak self] item in self?.floatingImages.show(item, translate: true) }
        translation.onShowOnImage = { [weak self] item, target in self?.floatingImages.show(item, translate: true, target: target) }
        screenTranslation.onCaptured = { [weak self] image, placement in self?.floatingImages.show(image, over: placement, translate: true) }
        shelf.onFloatUnsaved = { [weak self] in self?.floatingImages.show($0, over: nil) }
        screenshot.onUnsaved = { [weak self] image, placement in
            if self?.settings.activeScreenshotAction == .float { self?.floatingImages.show(image, over: placement) }
        }
        screenshot.onCaptured = { [weak self] item in
            guard let self else { return }
            self.play("Tink")
            switch self.settings.activeScreenshotAction {
            case .offer:
                self.offer(item)
            case .copy: break
            case .edit: self.imageEditors.edit(item)
            case .float: self.floatingImages.show(item)
            }
        }
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }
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
        PermissionCard.shared.say = { [weak self] in self?.say($0, symbol: "doc.on.clipboard") }
        openFromArguments()
        if store.isFromAnotherMac { DispatchQueue.main.async { [store] in Self.sayFromAnotherMac(store.directory) } }
    }

    /// Another copy of the app has the folder: this one says so and ends, before it has read or written anything.
    static func sayAlreadyRunning() {
        let alert = NSAlert()
        alert.messageText = "PasteClip is already running"
        alert.informativeText = "Another copy of it is open. To use this one, quit that one from its menu bar icon first, then open this one again."
        NSApp.activate()
        alert.runModal()
    }

    private static func sayFromAnotherMac(_ folder: URL) {
        let alert = NSAlert()
        alert.messageText = "Your earlier clips can't be opened on this Mac"
        alert.informativeText = "PasteClip encrypts them for the Mac they were copied on. The old files are kept, and what you copy from now on is saved as usual."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Show Files")
        NSApp.activate()
        if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(folder) }
    }

    /// A few words at the bottom of the screen.
    private func say(_ words: String, symbol: String) {
        toast.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
        toast.show(words, symbol: symbol)
    }

    /// Lets you jump straight to a screen while working on the UI:
    /// `PasteClip --open shelf|card|ask-text|welcome|chat|answer|capture|pause|timer|timer-due|note|notes-list|preview|editor|float|general|text|translation|privacy|shortcuts`, `--translate "some text"`,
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
            floatingImages.show(image, over: nil, translate: true)
            return
        }
        guard let i = args.firstIndex(of: "--open"), args.indices.contains(i + 1) else { return }
        if args[i + 1] == "offer", let image = store.items.first(where: \.isImage) {
            offer(image)
        } else if args[i + 1] == "stack" {
            store.stackMode = true
            for item in store.items.filter({ $0.kind == .text }).prefix(3).reversed() { store.addToStack(item) }
        } else if args[i + 1] == "pause" {
            // The menu bar icon isn't in its place yet.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.store.pause() }
        } else if args[i + 1] == "note" {
            notes.newNote()
        } else if args[i + 1] == "notes-list" {
            notes.showList(.all)
        } else if args[i + 1] == "shelf" {
            shelf.show()
        } else if args[i + 1] == "card" {
            shelf.show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.shelf.openList() }
        } else if args[i + 1] == "ask-text" {
            textPanel.show(text: "Thanks for the quick turnaround! The new build fixes the login issue.")
        } else if args[i + 1] == "edit-text" {
            textPanel.show(text: "Thanks for the quick turnaround! The new build fixes the login issue.", editing: true, canReplace: true)
        } else if args[i + 1] == "menu" {
            DispatchQueue.main.async { self.statusItem.button?.performClick(nil) }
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
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.shelf.showLarger() }
        } else if args[i + 1] == "editor" || args[i + 1] == "float", let image = store.items.first(where: \.isImage) {
            args[i + 1] == "editor" ? imageEditors.edit(image) : floatingImages.show(image)
        } else if args[i + 1].hasPrefix("settings-"), let page = SettingsPage(rawValue: String(args[i + 1].dropFirst(9))) {
            settingsWindow.show(page)
        }
    }

    /// The card with what can be done with a screenshot just taken, of what is on.
    private func offer(_ item: ClipItem) {
        guard let image = store.image(for: item) else { return }
        let offered: [ScreenshotOffer.Choice] = [.text, .edit] + (settings.floatEnabled ? [.float] : []) + (settings.translationEnabled ? [.translate] : []) + (settings.aiEnabled ? [.ask] : [])
        screenshotOffer.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
        screenshotOffer.show(item, image: image, choices: offered) { [weak self] choice in
            guard let self, let current = self.store.item(withID: item.id) else { return }
            switch choice {
            case .text: self.store.pictureURL(for: current).map { self.screenText.copyText(inPictureAt: $0) }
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
        store.pause(until: settings.pausedUntil)
        settings.$historyLimit.sink { [store] in store.historyLimit = $0 }.store(in: &subscriptions)
        settings.$retentionMinutes.sink { [store, settings] in store.retentionMinutes = settings.clipMinutes($0) }.store(in: &subscriptions)
        settings.$hidesSecrets.sink { [store] in store.hidesSecrets = $0 }.store(in: &subscriptions)
        settings.$secretMinutes.sink { [store] in store.secretMinutes = $0 }.store(in: &subscriptions)
        settings.$secretMinutes.dropFirst().sink { [store] _ in store.restartSecrets() }.store(in: &subscriptions)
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
        let shortcuts = [settings.$shelfHotKey, settings.$stackHotKey, settings.$pasteNextHotKey, settings.$pauseHotKey,
                         settings.$captureTextHotKey, settings.$screenshotHotKey, settings.$translateHotKey,
                         settings.$translateScreenHotKey, settings.$floatImageKey,
                         settings.$newNoteHotKey, settings.$allNotesHotKey, settings.$archivedNotesHotKey,
                         settings.$newTimerHotKey, settings.$aiHotKey, settings.$editHotKey]
        Publishers.MergeMany(shortcuts.map { $0.map { _ in () }.eraseToAnyPublisher() }
                             + [settings.$isRecordingShortcut.map { _ in () }.eraseToAnyPublisher(),
                                settings.$notesEnabled.map { _ in () }.eraseToAnyPublisher(),
                                settings.$aiEnabled.map { _ in () }.eraseToAnyPublisher(),
                                settings.$stackEnabled.map { _ in () }.eraseToAnyPublisher(),
                                settings.$captureEnabled.map { _ in () }.eraseToAnyPublisher(),
                                settings.$floatEnabled.map { _ in () }.eraseToAnyPublisher(),
                                settings.$translationEnabled.map { _ in () }.eraseToAnyPublisher(),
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

        // Turned off in the middle of collecting: its panel goes too.
        settings.$stackEnabled.filter { !$0 }.sink { [store] _ in store.stackMode = false }.store(in: &subscriptions)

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
            (settings.stackEnabled ? settings.stackHotKey : nil, { [weak self] in self?.toggleStack() }),
            (settings.stackEnabled ? settings.pasteNextHotKey : nil, { [weak self] in self?.pasteNextFromStack() }),
            (settings.pauseHotKey, { [weak self] in self?.togglePause() }),
            (settings.activeCaptureTextKey, { [weak self] in self?.captureText() }),
            (settings.activeCaptureKey, { [weak self] in self?.captureScreenshot() }),
            (settings.activeTranslateScreenKey, { [weak self] in self?.translateScreen() }),
            (settings.activeFloatKey, { [weak self] in self?.floatImage() }),
            (settings.activeTranslateKey, { [weak self] in self?.translate() }),
        ] + (settings.aiEnabled ? [(settings.aiHotKey, { [weak self] in self?.askAI() }), (settings.editHotKey, { [weak self] in self?.editText() })] : []) + (settings.timerEnabled ? [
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
        // It collects what is saved: nothing would come in.
        if store.paused, !store.stackMode { return pauseNotice.show(under: iconPlace) }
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

    private func captureText() {
        shelf.hide()
        screenText.start()
    }

    private func translateScreen() {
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
        screenshot.start(hiding: screenshotOffer.windowIDs.union(pauseNotice.windowIDs), frozen: { [weak self] in self?.shelf.hide() })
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
    /// a chat. Pressed again it closes the chat, and in the panel for selected text goes between asking about it and changing it.
    @objc private func askAI() {
        if let window = answers.active { return window.close() }
        if translation.offersChat { return translation.goOnInChat() }
        if shelf.isVisible { return shelf.askAI() }
        if textPanel.isVisible {
            if textPanel.model.hasSides { textPanel.model.switchSide() } else { textPanel.hide() }
            return
        }
        // Pressed twice with ⌃ held: an app that has to be asked to copy only does so once ⌃ is let go.
        guard !SelectedText.isReading else { return opensEditing.toggle() }
        readSelection(editing: false)
    }

    /// The shortcut of its own, for who sets one: straight to changing the selected text. Pressed again, the change made last.
    private func editText() {
        if answers.active != nil || shelf.isVisible { return askAI() }
        if textPanel.isVisible {
            let model = textPanel.model
            if model.screen == .edit { model.change(model.usualEdit) } else if model.hasSides { model.switchSide() } else { textPanel.hide() }
            return
        }
        guard !SelectedText.isReading else { return }
        readSelection(editing: true)
    }

    private func readSelection(editing: Bool) {
        textEdits.close()
        opensEditing = editing
        // An editor that copies the whole line when nothing is selected would get that line twice.
        let canReplace = Paster.selectedText()?.isEmpty == true ? nil : Paster.selectionIsEditable()
        SelectedText.read(suspending: store, late: { [weak self] text in
            // There was a selection after all: the panel for it takes the place of the chat just opened,
            // unless that was closed or is being typed in already.
            guard let self else { return }
            if editing { return self.showTextPanel(text, editing: true, canReplace: canReplace) }
            guard let window = self.answers.active, !window.desk.current.hasQuestion else { return }
            if window.desk.current.isNew, !window.desk.pinned { window.close() }
            self.showTextPanel(text, editing: self.opensEditing, canReplace: canReplace)
        }, { [weak self] text in
            guard let self else { return }
            guard let text else {
                // A chat is no help to who wanted a text changed.
                if editing { return self.say("Select some text to change first", symbol: "pencil") }
                return self.answers.open()
            }
            self.showTextPanel(text, editing: self.opensEditing, canReplace: canReplace)
        })
    }

    private func showTextPanel(_ text: String, editing: Bool, canReplace: Bool?) {
        let place = Paster.selectionBounds()
        textEdits.selection = place
        textPanel.show(text: text, editing: editing, canReplace: canReplace, beside: place)
        guard canReplace == nil, textPanel.model.hasSides else { return }
        textEdits.learning(about: text)
        Paster.learnWhetherEditable(text) { [weak self] known, place in
            guard let self else { return }
            // Slack and the like tell at once. Told later, only what comes after the panel goes beside the text.
            if self.textEdits.selection == nil { self.textEdits.selection = place }
            if let place, self.textPanel.model.selectedText == text { self.textPanel.place(beside: place) }
            if known != nil, self.textPanel.isVisible, self.textPanel.model.selectedText == text { self.textPanel.model.canReplace = known }
            self.textEdits.learned(known, about: text)
        }
    }

    /// The AI window: the earlier chats and a new one.
    @objc private func openChats() { answers.open() }

    /// Puts an answer where the selected text was.
    private func paste(_ answer: AnswerCopy) {
        store.copyWithoutSaving(answer.plain, html: answer.html)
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
        guard settings.translationEnabled, service != .apple, force || Date().timeIntervalSince(lastWarmUp) > 20 else { return }
        lastWarmUp = Date()
        Task { await WebTranslator(service: service).warmUp() }
    }

    // MARK: - Menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        // Items are greyed out by hand.
        menu.autoenablesItems = false
        statusItem.menu = menu
        var last = store.pausedUntil
        store.$pausedUntil.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] until in
            guard let self else { return }
            self.settings.pausedUntil = until
            self.statusItem.button?.image = until == nil ? MenuBarIcon.image : MenuBarIcon.paused
            self.statusItem.button?.toolTip = until == nil ? nil : "Saving is paused"
            defer { last = until }
            guard until != last else { return }
            self.pauseNotice.show(under: self.iconPlace, ended: last.map { $0 <= Date() } ?? false)
        }.store(in: &subscriptions)
        store.onSkipped = { [weak self] in self?.nod() }
    }

    /// Nil just after launch, when macOS hasn't given it a place.
    private var iconPlace: NSRect? { statusItem.button?.window.flatMap { $0.frame.height > 0 ? $0.frame : nil } }

    /// The icon blinks once, softly: that copy was let go by.
    private func nod() {
        guard let button = statusItem.button, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.14; button.animator().alphaValue = 0.25 }, completionHandler: {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.22; button.animator().alphaValue = 1 }
        })
    }

    /// The notice would lie under it.
    func menuWillOpen(_ menu: NSMenu) { pauseNotice.hide() }

    // MARK: - Notifications

    /// Also while PasteClip itself is in front, such as its Settings: macOS keeps them back then unless told.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list] }

    /// A click on "Time's up" opens that timer, to finish or snooze it.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        await MainActor.run { timers.openDue(id) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        func group(_ title: String, _ items: [NSMenuItem?]) {
            let items = items.compactMap { $0 }
            guard !items.isEmpty else { return }
            menu.addItem(.sectionHeader(title: title))
            items.forEach(menu.addItem)
        }
        // The same groups as in Settings, with only what is on. Copying text from the screen and translating an area are on
        // the card after a capture, the archived notes in the window of all notes.
        menu.addItem(item("Open PasteClip", #selector(openShelf), settings.shelfHotKey))
        if settings.stackEnabled {
            let stack = item(store.stackMode ? "Stop Paste Stack" : "Start Paste Stack", #selector(toggleStack), settings.stackHotKey)
            stack.isEnabled = store.stackMode || !store.paused
            menu.addItem(stack)
        }
        group(FeatureGroup.screen.title, [
            settings.captureEnabled ? item("Capture Screen Area", #selector(captureScreenshot), settings.screenshotHotKey) : nil,
            settings.floatEnabled ? item("Float Latest Image", #selector(floatImage), settings.floatImageKey) : nil,
            floatingImages.count > 0 ? item(floatingImages.count == 1 ? "Close Floating Image" : "Close \(floatingImages.count) Floating Images",
                                            #selector(closeFloatingImages), nil) : nil,
        ])
        group(FeatureGroup.text.title, [
            settings.aiEnabled ? item("Ask AI", #selector(openChats), settings.aiHotKey) : nil,
            settings.translationEnabled ? item("Translate Selection or Clipboard", #selector(translate), settings.translateHotKey) : nil,
        ])
        group(FeatureGroup.extras.title, [
            settings.timerEnabled ? item("New Timer", #selector(newTimer), settings.newTimerHotKey) : nil,
            settings.notesEnabled ? item("New Note", #selector(newNote), settings.newNoteHotKey) : nil,
            settings.notesEnabled ? item("All Notes", #selector(allNotes), settings.allNotesHotKey) : nil,
        ])
        menu.addItem(.separator())
        // For how long is chosen in the notice that follows.
        let pause = item(store.paused ? "Resume Saving" : "Pause Saving", #selector(togglePause), settings.pauseHotKey)
        if store.paused { pause.subtitle = store.pauseLeft.map { "Paused, \($0) min left" } ?? "Paused until you resume" }
        menu.addItem(pause)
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

    @objc private func closeFloatingImages() { floatingImages.closeAll() }

    @objc private func openSettings() { settingsWindow.show() }

    @objc private func togglePause() { store.paused ? store.resume() : store.pause() }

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
