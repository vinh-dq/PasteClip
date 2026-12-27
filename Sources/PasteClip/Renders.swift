#if DEBUG
import AppKit
import PasteClipCore
import SwiftUI

/// `PasteClip --render <folder> light|dark` takes pictures of the card's panel and the shelf and quits. Their windows are
/// behind the desktop picture, and it never reads the clipboard or takes a key: a look can be checked while the Mac is in use.
/// Made-up clips, and settings of its own. Pictures come from `screencapture`: a view drawn into one by itself has its
/// shadows upside down.
enum Renders {
    static func runIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--render"), args.indices.contains(i + 1) else { return }
        let out = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        if args.last == "search" { timeSearch() } else { draw(into: out, dark: args.last == "dark") }
        exit(0)
    }

    /// `--render <folder> search`: how long the shelf keeps the main thread at each letter typed in its search field, with
    /// 1,000 clips, one of them a megabyte long. Build with `-c release -Xswiftc -DDEBUG` for real numbers.
    private static func timeSearch() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pasteclip-render-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let words = ["lemon", "sugar", "đường", "ly giấy", "Đà Nẵng", "freezer", "sign", "summer", "thứ Hai", "recipe"]
        let clips = (0..<1000).map { i -> ClipItem in
            let size = i == 7 ? 200_000 : 30 + i % 90
            // Each clip lacks some of the words, so what is found changes as more is typed.
            let some = words.enumerated().filter { ($0.offset + i) % 3 != 0 }.map(\.element)
            var clip = ClipItem(kind: .text, text: (0..<size).map { some[($0 * 7 + i * 3 + $0 / 5) % some.count] }.joined(separator: " "), sourceBundleID: "com.apple.Notes", sourceName: "Notes")
            clip.date = Date().addingTimeInterval(-Double(i) * 1800)
            return clip
        }
        try? JSONEncoder().encode(clips).write(to: folder.appendingPathComponent("history.json"))
        let store = ClipStore(directory: folder, pasteboard: NSPasteboard(name: .init("pasteclip-render-search")))
        let settings = AppSettings(defaults: UserDefaults(suiteName: "pasteclip-render-search")!)
        let state = ShelfState(store: store), size = NSSize(width: 1500, height: 330)
        let host = NSHostingView(rootView: ShelfView(state: state, store: store, settings: settings, tone: GlowTone()))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.level = .init(Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        func ms(_ start: DispatchTime) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6 }
        for typed in ["l", "le", "lem", "lemo", "lemon", "lemon ", "lemon d", "lemon du", "lemon duo", "lemon du", "lemon", "lem", "", "zzz", "zz", ""] {
            // The longest the main thread was held at once: for the letter in the field, then for the row that follows.
            var letter = 0.0, row = 0.0, held = DispatchTime.now()
            let key = held
            state.type(typed)
            let watch = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity([.beforeWaiting, .afterWaiting]).rawValue, true, 9_999_999) { _, activity in
                if activity == .beforeWaiting {
                    if ms(key) < 85 || ms(held) > ms(key) - 85 { letter = max(letter, ms(held)) } else { row = max(row, ms(held)) }
                } else { held = .now() }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), watch, .commonModes)
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), watch, .commonModes)
            print("\"\(typed)\"".padding(toLength: 14, withPad: " ", startingAt: 0), String(format: "letter %6.1f ms   row %6.1f ms", letter, row), " \(state.visible.count) clips")
        }
    }

    private static func draw(into out: URL, dark: Bool) {
        let look = dark ? "dark" : "light"
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pasteclip-render-\(UUID().uuidString)")
        let suite = "pasteclip-render-\(look)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var text = ClipItem(kind: .text, text: "Notes for the summer stand. Order more cups before Friday, repaint the sign and ask about the second freezer. The lemons arrive on Thursday morning; somebody should be there at eight to sign for them.", sourceBundleID: "com.apple.Notes", sourceName: "Notes")
        text.date = Date().addingTimeInterval(-60)
        var link = ClipItem(kind: .link, text: "https://www.example.com/lemonade/recipes", sourceBundleID: "com.apple.Safari", sourceName: "Safari")
        link.date = Date().addingTimeInterval(-600)
        var mail = ClipItem(kind: .text, text: "Hi Sam,\nthe new cups are here. Shall we meet at the stand at nine?", sourceBundleID: "com.apple.mail", sourceName: "Mail")
        mail.date = Date().addingTimeInterval(-4000)
        var color = ClipItem(kind: .color, text: "#F2B84B")
        color.date = Date().addingTimeInterval(-7000)
        var file = ClipItem(kind: .file, filePaths: ["/System/Library/CoreServices/Finder.app"], sourceBundleID: "com.apple.finder", sourceName: "Finder")
        file.date = Date().addingTimeInterval(-8000)
        try? JSONEncoder().encode([text, link, mail, color, file]).write(to: folder.appendingPathComponent("history.json"))

        let store = ClipStore(directory: folder, pasteboard: NSPasteboard(name: .init(suite)))
        for (i, name) in ["Work", "Recipes", "Garden plans", "Travel", "Reading list"].enumerated() { _ = store.createPinboard(name: name, colorIndex: i) }
        let settings = AppSettings(defaults: defaults)
        settings.linkPreviews = false
        let access = AIAccess(store: store, settings: settings, keys: APIKeys(directory: folder))
        access.refresh()
        let tone = GlowTone()
        tone.light = !dark
        func item(_ kind: ClipKind) -> ClipItem { store.items.first { $0.kind == kind }! }
        func panel(_ name: String, _ items: [ClipItem], text: String? = nil, editing: Bool = false, set up: (CardPanelModel) -> Void = { _ in }) {
            let model = CardPanelModel(access: access)
            model.open(items, text: text, typing: false, editing: editing, canReplace: true)
            up(model)
            save(CardPanelView(model: model, settings: settings, tone: tone), CardPanelView.size(for: model), to: out.appendingPathComponent("\(name)-\(look).png"), dark: dark)
        }
        store.items.first.map { store.setPinboard($0, store.pinboards[0]) }
        panel("home", [item(.text)])
        panel("home-keys", [item(.text)]) { $0.focus.showsKeys = true; $0.focus.highlighted = "copy" }
        panel("home-link", [item(.link)])
        panel("home-file", [item(.file)])
        panel("home-color", [item(.color)])
        panel("home-several", Array(store.items.prefix(3)))
        panel("more", [item(.text)]) { $0.show(.more) }
        panel("more-link", [item(.link)]) { $0.show(.more) }
        panel("board", [item(.text)]) { $0.show(.newBoard) }
        let words = "Thanks for the quick turnaround! The new sign looks great."
        panel("ask-text", [], text: words)
        panel("edit-text", [], text: words, editing: true)
        // What fits the text takes Return: one of the buttons there, or one more over them.
        panel("ask-error", [], text: "2026-05-04 09:12:02 ERROR could not save the order\nPermissionError: [Errno 13] Permission denied: '/orders/today.txt'")
        panel("home-message", [store.items.first { $0.text == mail.text }!])
        panel("ask-message", [], text: mail.text)
        var shot = ClipItem(kind: .image, imageFile: "none.png")
        shot.ocrText = "Lemonade stand\nHTTP 502 Bad Gateway"
        panel("more-picture-error", [shot]) { $0.show(.more) }
        panel("style", [], text: words, editing: true) { $0.show(.style) }
        panel("prompt", [], text: words) { $0.show(.newPrompt) }
        settings.aiProvider = .key
        panel("setup", [item(.text)])
        settings.aiProvider = .automatic
        settings.aiEnabled = false
        panel("no-ai", [item(.text)])
        settings.aiEnabled = true

        // Answered on this Mac, so nothing is sent.
        settings.aiProvider = .onDevice
        let history = AnswerHistory(access: access)
        let chat = AnswerModel(.chat, access: access, history: history), reader = AnswerReader()
        let desk = AnswerDesk(chat, history: history)
        func answers(_ name: String) {
            save(AnswerDeskView(desk: desk, access: access, tone: tone, reader: reader), AnswerWindow.defaultSize, to: out.appendingPathComponent("\(name)-\(look).png"), dark: dark)
        }
        answers("chat")
        chat.attach { [.success(.text(mail.text!))] }
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        answers("chat-text")
        chat.forget()
        var told = AnswerModel.Turn(question: "How do I put up the sign?", request: "")
        told.answer = "The most likely cause is a **loose *left* hook**. See [the maker's page](https://example.com/sign) or https://example.com/help.\n\n1. Unscrew the ~~right~~ left hook with `key 4`.\n2. Hang it again.\n\n| Part | Price |\n|---|---|\n| **Hook** | 2.50, [shop](https://example.com/shop) |\n| `M4` screw | *free* |"
        let formats = AnswerModel(SavedChat(id: UUID(), used: Date(), title: "The sign", source: "Gemini", request: .chat, turns: [told], pinned: nil, draft: nil), access: access, history: history)
        history.use(formats)
        desk.pick(formats)
        answers("formats")
        if access.canAsk {
            let asked = AnswerModel(AnswerRequest(items: [item(.text)], title: "Key points", request: AIAction.keyPoints.request(subject: .text), action: .keyPoints), access: access, history: history)
            history.use(asked)
            asked.start()
            let end = Date().addingTimeInterval(12)
            while asked.working, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            desk.pick(asked)
            answers("answer")
            desk.copied.tell()
            save(AnswerDeskView(desk: desk, access: access, tone: tone, reader: reader), NSSize(width: 1180, height: 460), to: out.appendingPathComponent("answer-wide-\(look).png"), dark: dark)
        }
        if access.canAsk {
            let keys = APIKeys(directory: folder), translation = TranslationModel(settings: settings, keys: keys, access: access)
            translation.start(mail.text!, target: "vi", withAI: true)
            let end = Date().addingTimeInterval(12)
            while translation.phase == .working, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            translation.showsKeys = true
            translation.copied.tell()
            let view = TranslationView(model: translation, tuner: translation.tuner, settings: settings, keys: keys, tone: tone)
            save(view, NSHostingView(rootView: view).fittingSize, to: out.appendingPathComponent("translation-\(look).png"), dark: dark)
        }
        let small = HStack(spacing: 20) {
            DragHint.Words(words: "Pin to Work")
            AIChooser(access: access, settings: settings, title: "Gemini", insteadOf: "GLM", openSettings: {})
            AIChooser(access: access, settings: settings, title: "OpenAI", openSettings: {})
            ServiceName(name: "Claude", insteadOf: nil, tellsWell: true)
        }
        let logos = LazyVGrid(columns: Array(repeating: GridItem(.fixed(44)), count: 9), spacing: 12) {
            ForEach(ServiceLogo.allCases, id: \.self) { logo in Image(nsImage: logo.image(size: 28)).foregroundStyle(.primary).help(logo.rawValue) }
        }
        save(logos, NSSize(width: 480, height: 200), to: out.appendingPathComponent("logos-\(look).png"), dark: dark)
        save(small, NSSize(width: 520, height: 60), to: out.appendingPathComponent("small-\(look).png"), dark: dark)
        settings.aiProvider = .automatic
        // Not real keys, and nothing is sent: only the rows are looked at.
        let keys = APIKeys(directory: folder)
        for service in TranslationService.allCases where service.isAI && ["Gemini", "OpenRouter"].contains(service.title) { keys.set("made-up", for: service) }
        settings.otherServices = [OtherService(name: "Groq", address: "https://api.groq.com/openai/v1"), OtherService(name: "OpenRouter", address: "https://openrouter.ai/api/v1"),
                                  OtherService(name: "Ollama", address: "http://localhost:11434/v1"), OtherService(name: "Garden AI", address: "https://ai.example.com/v1")]
        for page in SettingsPage.allCases {
            save(SettingsView(settings: settings, store: store, keys: keys, notes: NoteStore(directory: folder), page: ViewState(page)), SettingsMetrics.window, to: out.appendingPathComponent("settings-\(page.rawValue)-\(look).png"), dark: dark)
        }
        // What is said about the user, as it's found from a chat: empty, then filled in.
        func aboutYou(_ name: String) {
            let place = ViewState<SettingsPlace?>(.aboutYou)
            save(SettingsView(settings: settings, store: store, keys: keys, notes: NoteStore(directory: folder), page: ViewState(.ai), place: place), SettingsMetrics.window, to: out.appendingPathComponent("\(name)-\(look).png"), dark: dark)
        }
        let services = SettingsView(settings: settings, store: store, keys: keys, notes: NoteStore(directory: folder), page: ViewState(.translation), place: ViewState(.services))
        save(services, SettingsMetrics.window, to: out.appendingPathComponent("services-\(look).png"), dark: dark)
        aboutYou("about-empty")
        // The line in a new chat. Nothing is asked.
        let withKey = AIAccess(store: store, settings: settings, keys: keys)
        withKey.refresh()
        save(AnswerDeskView(desk: AnswerDesk(AnswerModel(.chat, access: withKey, history: history), history: history), access: withKey, tone: tone, reader: reader),
             AnswerWindow.defaultSize, to: out.appendingPathComponent("chat-first-\(look).png"), dark: dark)
        settings.aboutYou = AboutYou(who: "I run a small drinks stand. Good with people and recipes, not with computers.", wishes: [.short, .plainWords, .frank])
        settings.writingStyle = "Short sentences. No emoji."
        aboutYou("about")
        settings.usesAboutYou = false
        aboutYou("about-off")
        settings.usesAboutYou = true
        save(ShortcutsSheet(settings: settings, tone: tone), NSSize(width: 760, height: 520), to: out.appendingPathComponent("shortcuts-\(look).png"), dark: dark)

        let state = ShelfState(store: store)
        save(ShelfView(state: state, store: store, settings: settings, tone: tone), NSSize(width: 1120, height: 330), to: out.appendingPathComponent("shelf-\(look).png"), dark: dark)
    }

    /// Draws its switches as in the window being used, in their colour, though it never takes the keys.
    private final class ActiveWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        @objc(hasKeyAppearance) var looksKey: Bool { true }
        @objc(_hasActiveAppearance) var looksActive: Bool { true }
    }

    private static func save<V: View>(_ view: V, _ size: NSSize, to url: URL, dark: Bool) {
        let margin: CGFloat = 14
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).padding(margin)
            .background(dark ? Color(white: 0.2) : Color(red: 0.8, green: 0.84, blue: 0.9)))
        host.sizingOptions = []
        let window = ActiveWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: size.width + margin * 2, height: size.height + margin * 2)),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.level = .init(Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        let shot = Process()
        shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        shot.arguments = ["-x", "-o", "-l\(window.windowNumber)", url.path]
        try? shot.run()
        shot.waitUntilExit()
        window.orderOut(nil)
    }
}
#endif
