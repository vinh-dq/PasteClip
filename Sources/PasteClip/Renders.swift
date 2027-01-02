#if DEBUG
import AppKit
import PasteClipCore
import SwiftUI

/// `PasteClip --render <folder> light|dark` takes pictures of the shelf and the panels and quits. Their windows are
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
        if args.last == "walk" { Walkthrough().run(); exit(0) }
        if args.contains("wishes") { wishes(into: out, service: args.last ?? ""); exit(0) }
        if args.last == "search" { timeSearch() } else { draw(into: out, dark: args.last == "dark") }
        exit(0)
    }

    /// `--render <folder> wishes [others] gemini|groq|mac`: what people ask of a translation, sent for real to a service set up in the app on this
    /// Mac, about a made-up text. Its key and settings are only read. Each answer is written to a file, with what Copy would take.
    private static func wishes(into out: URL, service name: String) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pasteclip-wishes-\(UUID().uuidString)")
        let suite = "pasteclip-wishes-\(ProcessInfo.processInfo.processIdentifier)", defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            // macOS leaves an empty file behind.
            try? FileManager.default.removeItem(at: FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Preferences/\(suite).plist"))
            try? FileManager.default.removeItem(at: folder)
        }
        for (key, value) in UserDefaults.standard.persistentDomain(forName: "io.github.cmdn-vinhdang.pasteclip") ?? [:] { defaults.set(value, forKey: key) }
        let home = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PasteClip")
        guard KeyFile(url: home.appendingPathComponent("api-keys")).read() != nil else { return print("no keys on this Mac") }
        let settings = AppSettings(defaults: defaults), store = ClipStore(directory: folder, pasteboard: NSPasteboard(name: .init(suite)))
        let access = AIAccess(store: store, settings: settings, keys: APIKeys(directory: home))
        if name == "mac" { settings.aiProvider = .onDevice } else {
            guard let service = TranslationService.allCases.first(where: { $0.isAI && $0.title.lowercased() == name.lowercased() }) else { return print("not set up: \(name)") }
            settings.aiService = service
            settings.aiProvider = .key
        }
        settings.aiBackup = "off"
        access.refresh()
        guard access.canAsk else { return print("AI isn't available: \(name)") }
        let original = "Notes from the lemonade stand\nOrder 20 more cups before Friday (Hoa). Repaint the sign on Saturday (Nam). Lan signs for the lemons on Thursday at 8:00.\nA cup costs 15,000 and a jug 60,000. Ask about the second freezer."
        let translation = "Ghi chú từ quầy nước chanh\nĐặt thêm 20 cái ly trước thứ Sáu (Hoa). Sơn lại bảng hiệu vào thứ Bảy (Nam). Lan ký nhận chanh lúc 8:00 thứ Năm.\nMột ly giá 15.000 và một bình giá 60.000. Hỏi về chiếc tủ đông thứ hai."
        let all = ["viết thành bảng", "viết thành danh sách gạch đầu dòng", "đánh số từng việc", "thành checklist có ô tick", "chia thành các mục có tiêu đề", "in đậm tên người và ngày giờ",
                   "bảng song ngữ Anh - Việt", "viết lại thành email lịch sự gửi cả nhóm", "gộp thành một đoạn văn", "chuyển thành JSON", "xuất ra CSV", "viết hoa toàn bộ", "ngắn gọn còn 1 câu", "thêm cột giá tiền vào bảng",
                   "giải thích bản dịch này", "từ jug ở đây nghĩa là gì, sao dịch là bình?", "dịch sang tiếng Nhật", "cách nấu nước đường cho nước chanh?",
                   "bảng 3 cột: người, việc, hạn", "bỏ hết xuống dòng thừa, mỗi câu một dòng", "thêm emoji cho sinh động", "đổi giá sang dạng 15k", "dịch trang trọng hơn", "format lại cho dễ đọc", "make it a numbered list", "表にして",
                   "viết giúp tôi tin nhắn xin nghỉ ốm", "1 USD bằng khoảng bao nhiêu VND?", "+ còn từ sign?"]
        // The free limits of Groq take one every eight seconds.
        let others = ["cách nấu nước đường cho nước chanh?", "1 USD bằng khoảng bao nhiêu VND?", "viết giúp tôi tin nhắn xin nghỉ ốm", "thủ đô của Pháp là gì?", "how do I write a VLOOKUP?", "why is the sky blue?", "kể tên 3 món ăn sáng nhanh", "hôm nay thứ mấy?", "đóng cửa sổ đi", "giải thích bản dịch này", "thêm cột giá tiền vào bảng", "viết thành bảng"]
        let isSlow = !["gemini", "mac"].contains(name.lowercased()), asked = CommandLine.arguments.contains("others") ? others + (isSlow ? [] : others.prefix(5)) : isSlow ? all.enumerated().filter { $0.offset % 2 == 1 || $0.offset > 25 }.map(\.element) : all
        var lines = ""
        let tuner = TranslationTuner(access: access)
        let history = AnswerHistory(access: access)
        tuner.newChat = { AnswerModel($0, access: access, history: history) }
        for wish in asked {
            tuner.begin(translation, original: original, target: "vi")
            // Follows a question.
            if wish.hasPrefix("+") { tuner.take(("Từ “jug” là cái bình lớn có tay cầm.", true), to: .init(title: "từ jug nghĩa là gì?"), by: "", maker: "") }
            if wish.hasPrefix("thêm cột") { tuner.take(("| Việc | Người |\n|---|---|\n| Đặt ly | Hoa |\n| Sơn bảng hiệu | Nam |", false), to: .init(title: "viết thành bảng"), by: "", maker: "") }
            let start = Date()
            tuner.ask(.init(title: wish))
            var began: Date?
            while tuner.working, Date().timeIntervalSince(start) < 40 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)); if tuner.note != nil, began == nil { began = Date() } }
            let took = String(format: "%.1f s", Date().timeIntervalSince(start)) + (began.map { String(format: ", first words after %.1f s", $0.timeIntervalSince(start)) } ?? "")
            if isSlow { RunLoop.main.run(until: Date().addingTimeInterval(7)) }
            if let failure = tuner.failure { lines += "\n### \(wish) [\(took)] FAILED \(failure)\n"; RunLoop.main.run(until: Date().addingTimeInterval(4)); continue }
            let answer = tuner.note?.answer ?? tuner.current ?? "", isLaidOut = tuner.note == nil && AnswerBlock.isLaidOut(answer, from: original)
            lines += "\n### \(wish) [\(took)] \(tuner.note != nil ? "SAID BESIDE" : isLaidOut ? "VERSION, laid out" : "VERSION, plain")\n\(answer)\n"
            if isLaidOut { lines += "--- copied:\n\(AnswerCopy(answer, markdown: true).plain)\n" }
        }
        try? lines.write(to: out.appendingPathComponent("wishes-\(name).txt"), atomically: true, encoding: .utf8)
    }

    /// A translation laid out as a table and asked about, with made-up answers, and its chat.
    private static func translationAsked(into out: URL, dark: Bool, settings: AppSettings, access: AIAccess, tone: GlowTone) {
        let look = dark ? "dark" : "light", keys = access.keys, history = AnswerHistory(access: access)
        let model = TranslationModel(settings: settings, keys: keys, access: access), tuner = model.tuner
        tuner.newChat = { AnswerModel($0, access: access, history: history) }
        model.start("Save", target: "vi")
        func panel(_ name: String) {
            let view = TranslationView(model: model, tuner: tuner, settings: settings, keys: keys, tone: tone)
            save(view, NSHostingView(rootView: view).fittingSize, to: out.appendingPathComponent("\(name)-\(look).png"), dark: dark)
        }
        panel("translation-short")
        tuner.take(("| Việc | Người làm | Hạn |\n|---|---|---|\n| Mua thêm ly | Hoa | thứ Sáu |\n| Sơn lại bảng hiệu | Nam | thứ Bảy |\n| Nhận chanh lúc 8 giờ | Lan | thứ Năm |", false), to: .init(title: "Viết thành bảng"), by: "Gemini", maker: "Changed by Gemini")
        panel("translation-table")
        tuner.show()
        tuner.take(("Bản dịch nói về ba việc cần làm:\n- **Ly:** mua thêm trước thứ Sáu.\n- **Bảng hiệu:** sơn lại vào cuối tuần.", true), to: .init(title: "Giải thích giúp tôi"), by: "Gemini", maker: "")
        panel("translation-asked")
        tuner.take(("| Món | Giá | Ghi chú |\n|---|---|---|\n" + (1...12).map { "| Nước chanh số \($0) | \($0 * 5).000 | Ít đường, nhiều đá, thêm một lát chanh và lá bạc hà ở trên |" }.joined(separator: "\n"), false), to: .init(title: "Bảng giá"), by: "Gemini", maker: "Changed by Gemini")
        panel("translation-long")
        settings.aiTextSize = .largest
        panel("translation-larger")
        settings.aiTextSize = .standard
        tuner.dismissNote()
        tuner.ask(.init(title: "Viết thành một đoạn văn thật dài"))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        panel("translation-waiting")
        tuner.giveUp()
        tuner.field = ""
        guard let chat = model.goOnInChat() else { return print("no chat: AI isn't available on this Mac") }
        let desk = AnswerDesk(chat, history: history)
        save(AnswerDeskView(desk: desk, access: access, tone: tone, reader: AnswerReader()), AnswerWindow.defaultSize, to: out.appendingPathComponent("translation-chat-\(look).png"), dark: dark)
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
        let state = ShelfState(store: store), size = NSSize(width: 1500, height: ShelfSize.usual)
        let frame = FrameModel(state: state, store: store, settings: settings, access: AIAccess(store: store, settings: settings, keys: APIKeys(directory: folder)))
        let host = NSHostingView(rootView: WholeShelf(state: state, store: store, settings: settings, frame: frame, tone: GlowTone(), size: ShelfSize()))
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
        // The same for walking with the arrows, held: each press is one step.
        state.clearQuery()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        for (name, walk) in [("→", { state.move(1) }), ("↓", { state.moveRow(down: true) })] as [(String, () -> Void)] {
            var took: [Double] = []
            for _ in 0..<40 {
                let start = CACurrentMediaTime()
                walk()
                RunLoop.main.run(until: Date().addingTimeInterval(0.001))
                window.displayIfNeeded()
                CATransaction.flush()
                took.append((CACurrentMediaTime() - start) * 1000 - 1)
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            }
            // The slowest ones, by the clip they came to.
            print("slowest", took.enumerated().sorted { $0.element > $1.element }.prefix(4).map { String(format: "%d: %.0f ms", $0.offset, $0.element) })
            took.sort()
            print("walk \(name)", String(format: "middle %5.1f ms   19 of 20 under %5.1f ms   longest %5.1f ms", took[20], took[37], took[39]))
        }
    }

    private static func draw(into out: URL, dark: Bool) {
        let look = dark ? "dark" : "light"
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pasteclip-render-\(UUID().uuidString)")
        let suite = "pasteclip-render-\(look)-\(ProcessInfo.processInfo.processIdentifier)"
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

        board = NSPasteboard(name: .init(suite))
        let store = ClipStore(directory: folder, pasteboard: board)
        for (i, name) in ["Work", "Recipes", "Garden plans", "Travel", "Reading list"].enumerated() { _ = store.createPinboard(name: name, colorIndex: i) }
        let settings = AppSettings(defaults: defaults)
        settings.linkPreviews = false
        let access = AIAccess(store: store, settings: settings, keys: APIKeys(directory: folder))
        access.refresh()
        let tone = GlowTone()
        tone.light = !dark
        // `--render <folder> translation light|dark`: only the panel for translations, and the chat it leads to.
        if CommandLine.arguments.contains("translation") {
            settings.aiProvider = .onDevice
            return translationAsked(into: out, dark: dark, settings: settings, access: access, tone: tone)
        }
        func item(_ kind: ClipKind) -> ClipItem { store.items.first { $0.kind == kind }! }
        if CommandLine.arguments.contains("shelf") { return shelf(into: out, dark: dark, store: store, settings: settings, access: access, tone: tone) }
        // `--render <folder> pause light|dark`: saving paused, in all its places.
        if CommandLine.arguments.contains("pause") {
            let state = ShelfState(store: store), frame = FrameModel(state: state, store: store, settings: settings, access: access)
            func all(_ name: String) {
                let view = HStack(alignment: .top, spacing: 30) {
                    PauseNoticeView(store: store, settings: settings, ended: false, tone: tone)
                    PauseNoticeView(store: store, settings: settings, ended: true, tone: tone)
                    StackView(store: store, settings: settings, tone: tone)
                    Image(nsImage: store.paused ? MenuBarIcon.paused : MenuBarIcon.image).resizable().frame(width: 90, height: 90)
                    Image(nsImage: store.paused ? MenuBarIcon.paused : MenuBarIcon.image)
                }
                save(view, NSSize(width: 1180, height: 150), to: out.appendingPathComponent("pause-\(name)-\(look).png"), dark: dark)
                for width in [1480.0, 1000] {
                    save(WholeShelf(state: state, store: store, settings: settings, frame: frame, tone: tone, size: ShelfSize()), NSSize(width: width, height: ShelfSize.usual),
                         to: out.appendingPathComponent("pause-shelf-\(Int(width))-\(name)-\(look).png"), dark: dark, wait: 0.7)
                }
            }
            all("off")
            store.pause(); all("open")
            store.pause(minutes: 15); all("timed")
            return
        }
        func panel(_ name: String, text: String, editing: Bool = false, set up: (CardPanelModel) -> Void = { _ in }) {
            let model = CardPanelModel(access: access)
            model.open(text: text, editing: editing, canReplace: true)
            up(model)
            save(CardPanelView(model: model, settings: settings, tone: tone), CardPanelView.size(for: model), to: out.appendingPathComponent("\(name)-\(look).png"), dark: dark)
        }
        let words = "Thanks for the quick turnaround! The new sign looks great."
        if !CommandLine.arguments.contains("chat"), !CommandLine.arguments.contains("settings") {
        panel("ask-text", text: words)
        panel("edit-text", text: words, editing: true)
        // What fits the text takes Return: one of the buttons there, or one more over them.
        panel("ask-error", text: "2026-05-04 09:12:02 ERROR could not save the order\nPermissionError: [Errno 13] Permission denied: '/orders/today.txt'")
        panel("ask-message", text: mail.text!)
        panel("style", text: words, editing: true) { $0.show(.style) }
        panel("prompt", text: words) { $0.show(.newPrompt) }
        settings.aiProvider = .key
        panel("setup", text: words)
        settings.aiProvider = .automatic
        }

        // Answered on this Mac, so nothing is sent.
        settings.aiProvider = .onDevice
        let history = AnswerHistory(access: access)
        let chat = AnswerModel(.chat, access: access, history: history), reader = AnswerReader()
        let desk = AnswerDesk(chat, history: history)
        func answers(_ name: String) {
            save(AnswerDeskView(desk: desk, access: access, tone: tone, reader: reader), AnswerWindow.defaultSize, to: out.appendingPathComponent("\(name)-\(look).png"), dark: dark)
        }
        answers("chat")
        settings.aiShowsChats = false
        answers("chat-alone")
        settings.aiShowsChats = true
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
            save(AnswerDeskView(desk: desk, access: access, tone: tone, reader: reader), AnswerWindow.minSize, to: out.appendingPathComponent("answer-small-\(look).png"), dark: dark)
        }
        // `--render <folder> chat light|dark`: only the AI window.
        if CommandLine.arguments.contains("chat") { return }
        if access.canAsk {
            let keys = APIKeys(directory: folder), translation = TranslationModel(settings: settings, keys: keys, access: access)
            translation.start(mail.text!, target: "vi", withAI: true)
            let end = Date().addingTimeInterval(12)
            while translation.phase == .working, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            translation.showsKeys = true
            translation.copied.tell()
            let view = TranslationView(model: translation, tuner: translation.tuner, settings: settings, keys: keys, tone: tone)
            save(view, NSHostingView(rootView: view).fittingSize, to: out.appendingPathComponent("translation-\(look).png"), dark: dark)
            translationAsked(into: out, dark: dark, settings: settings, access: access, tone: tone)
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

        shelf(into: out, dark: dark, store: store, settings: settings, access: access, tone: tone)
    }

    /// `--render <folder> shelf light|dark`: only the shelf, with what its frame can show; `--only long,tall` before the look for some of it.
    private static func shelf(into out: URL, dark: Bool, store: ClipStore, settings: AppSettings, access: AIAccess, tone: GlowTone) {
        for (i, words) in ["The seeds are in the shed, second shelf.", "func total(_ items: [Item]) -> Int {\n    items.reduce(0) { $0 + $1.price }\n}", "Bread, olives, two lemons, a bag of ice", "Gate code for Sunday: 4 2 7"].enumerated() {
            store.addText(words, title: i == 0 ? "Seeds" : nil)
        }
        let big = store.addImage(sample(CGSize(width: 5120, height: 2880), lines: ["Summer stand", "Lemonade 2.50", "Ice tea 3.00", "Open Saturday from nine"]), title: "Poster")!
        let tall = store.addImage(sample(CGSize(width: 1170, height: 6390), lines: (1...34).map { "\($0). Step \($0) of the recipe" }), title: "Recipe")!
        let long = store.addText((1...60).map { "\($0). Every plot is four metres by three, and the paths between them are shared. Please keep them free of pots and hoses, and close the gate behind you in the evening." }.joined(separator: "\n\n"), title: "Garden handbook")!
        let state = ShelfState(store: store), frame = FrameModel(state: state, store: store, settings: settings, access: access)
        let tallness = ShelfSize(), size = NSSize(width: 1492, height: ShelfView.edge + ClipFrameView.tallest + ShelfView.shadowRoom)
        func shot(_ name: String, _ clip: ClipItem? = nil, large: Bool = false, wait: TimeInterval = 0.3, _ set: () -> Void = {}) {
            // `--only long,tall` for some of them.
            if let i = CommandLine.arguments.firstIndex(of: "--only"), !CommandLine.arguments[i + 1].split(separator: ",").contains(Substring(name)) { return }
            state.reset()
            if let clip, let i = state.visible.firstIndex(where: { $0.id == clip.id }) { state.selection = i }
            frame.follow()
            state.enlarge(large)
            set()
            RunLoop.main.run(until: Date().addingTimeInterval(wait))
            save(WholeShelf(state: state, store: store, settings: settings, frame: frame, tone: tone, size: tallness), size, to: out.appendingPathComponent("shelf-\(name)-\(dark ? "dark" : "light").png"), dark: dark, wait: 0.7)
        }
        let history = AnswerHistory(access: access)
        func answer(_ clip: ClipItem, _ title: String, _ action: AIAction, _ words: String) -> AnswerModel {
            var turn = AnswerModel.Turn(request: "")
            turn.answer = words
            return AnswerModel(SavedChat(id: UUID(), used: Date(), title: title, source: "Gemini", request: AnswerRequest(items: [clip], title: title, request: "", action: action), turns: [turn], pinned: nil, draft: nil), access: access, history: history)
        }
        settings.aiProvider = .onDevice
        access.refresh()
        // As a chat has it on the clipboard: emoji are pictures from the network, its font is its own.
        let emoji = { (code: String, name: String) in "<img data-stringify-type=\"emoji\" data-stringify-emoji=\":\(name):\" alt=\":\(name):\" src=\"https://a.example.com/standard-emoji-assets/14.0/\(code)@2x.png\">" }
        let chat = store.addText("Hello all, the stand opens on Saturday :lemon:\n• Mai brings 40 cups :white_check_mark:\n• An writes the sign, prices as in price-list\n• Who has the big freezer box? :pray:\nThanks!", title: "Chat message",
                                 html: "<meta charset='utf-8'><span style=\"color: rgb(29, 28, 29); font-family: Slack-Lato, sans-serif; font-size: 15px; background-color: rgb(248, 248, 248)\">Hello all, the stand opens on <b data-stringify-type=\"bold\">Saturday</b> \(emoji("1f34b", "lemon"))</span><ul><li><a href=\"https://example.com/mai\">@Mai</a> brings <b>40 cups</b> \(emoji("2705", "white_check_mark"))</li><li><a href=\"https://example.com/an\">@An</a> writes the sign, prices as in <code>price-list</code></li><li>Who has the <i>big freezer box</i>? \(emoji("1f64f", "pray"))</li></ul><span>Thanks!</span>")!
        let names = ["Stand.png", "Price list.pdf", "Shopping.txt", "Garden.png", "Notes from Saturday.txt"].map { FileManager.default.temporaryDirectory.appendingPathComponent("pasteclip-samples").appendingPathComponent($0) }
        try? FileManager.default.createDirectory(at: names[0].deletingLastPathComponent(), withIntermediateDirectories: true)
        for (i, url) in names.enumerated() { try? (url.pathExtension == "png" ? sample(CGSize(width: 900, height: i == 0 ? 600 : 1100), lines: ["Stand", "Open"]) : Data("Lemons, sugar, ice".utf8)).write(to: url) }
        func files(_ urls: [URL]) -> ClipItem? {
            board.clearContents()
            board.writeObjects(urls as [NSURL])
            store.poll()
            return store.items.first
        }
        let several = files(names), pair = files([names[0], names[3]])
        let wide = store.addImage(sample(CGSize(width: 1600, height: 260), lines: ["One long, low picture of a sign"]), title: "Sign")
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        // Many pictures, scrolled to: each must have its picture once it's in sight.
        if CommandLine.arguments.contains("pictures") {
            let shapes = [CGSize(width: 1496, height: 1266), CGSize(width: 2400, height: 1500), CGSize(width: 900, height: 700), CGSize(width: 1600, height: 500), CGSize(width: 800, height: 1700)]
            let made = (0..<45).compactMap { store.addImage(sample(shapes[$0 % 5], lines: ["Picture \($0)"]), title: "Picture \($0)") }
            shot("pictures", made[44], wait: 0.5)
            let paths = made.compactMap { store.imageURL(for: $0)?.path }
            print("pictures ready:", paths.filter { FileThumbnails.shared.thumbnail(for: $0) != nil }.count)
        }
        shot("chat", chat)
        shot("chat-large", chat, large: true)
        shot("found", chat) { state.type("cups"); RunLoop.main.run(until: Date().addingTimeInterval(0.2)); state.selection = 0; frame.follow() }
        shot("files", several)
        shot("files-large", several, large: true)
        shot("pair", pair)
        for (size, name) in [(CGSize(width: 1170, height: 2532), "Phone"), (CGSize(width: 1000, height: 1000), "Square"), (CGSize(width: 1536, height: 2048), "Page")] { store.addImage(sample(size, lines: (1...8).map { "\($0). A line of it" }), title: name) }
        let strip = store.addImage(sample(CGSize(width: 196, height: 668), lines: (1...7).map { "Line \($0)" }), title: "Strip")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        shot("wide", wide)
        let little = store.addImage(sample(CGSize(width: 282, height: 316), lines: (1...5).map { "Line \($0)" }), title: "Little")
        shot("little", little)
        shot("little-large", little, large: true)
        shot("strip-large", strip, large: true)
        shot("strip", strip) { state.heldKeys.quickPaste = true }
        state.heldKeys.quickPaste = false
        tallness.set(500)
        shot("taller", long)
        tallness.set(ShelfSize.least)
        shot("lowest", chat) { frame.listShown = true }
        tallness.set(ShelfSize.usual)
        shot("long", long)
        shot("long-large", long, large: true)
        shot("tall", tall)
        shot("tall-large", tall, large: true)
        shot("big", big)
        shot("big-large", big, large: true)
        shot("big-actual", big, large: true) { frame.zoom.picture?.toActual(); RunLoop.main.run(until: Date().addingTimeInterval(0.4)) }
        shot("big-closer", big, large: true) { frame.zoom.picture?.step(closer: true); RunLoop.main.run(until: Date().addingTimeInterval(0.4)) }
        shot("list", long) { frame.listShown = true }
        let summary = answer(long, "Summarize", .summarize, "How the shared garden is run, in short.\n\n- **Plots:** four by three metres, with shared paths\n- **Gate:** closed in the evening\n- **Paths:** free of pots and hoses")
        frame.start = { _ in summary }
        if let wide { store.setTitle(wide, "Screenshot") }
        let described = answer(wide ?? big, "Describe", .describe, "A long, low sign with one line of words on it.")
        frame.start = { _ in described }
        shot("described", wide) { frame.ask.actions.answer(described.request) }
        frame.start = { _ in summary }
        shot("answer", long) { frame.ask.actions.answer(summary.request) }
        shot("both", long, large: true) { frame.show(.both) }
        let read = answer(big, "Read the text", .readText, "Summer stand\nLemonade 2.50\nIce tea 3.00\nOpen Saturday from nine")
        frame.start = { _ in read }
        shot("both-picture", big, large: true, wait: 4) {
            frame.ask.actions.answer(read.request)
            frame.show(.both)
        }
        // Read and translated for real; the first time after a build macOS takes up to a minute to make its reader ready.
        if CommandLine.arguments.contains("translated") {
            settings.aiEnabled = false
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            shot("translated", big, large: true) {
                frame.translate(into: "vi")
                let end = Date().addingTimeInterval(48)
                while frame.working, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
                if case .picture(let picture) = frame.made { print("translated:", !frame.working, picture.failure ?? "ok", picture.reading?.blocks.map(\.text) ?? []) }
                frame.show(.both)
            }
            settings.aiEnabled = true
        }
        shot("color", store.items.first { $0.kind == .color })
        shot("link", store.items.first { $0.kind == .link })
        // Made up, and put together here: written out whole it would be taken for a leaked one.
        store.addText("-----BEGIN PRIVATE KEY-----\n" + String(repeating: "madeUpLemon0", count: 5) + "\n-----END PRIVATE KEY-----", source: "Terminal")
        func copied(_ text: String) -> ClipItem? { board.clearContents(); board.setString(text, forType: .string); store.poll(); return store.items.first }
        let key = copied("sk-proj-" + String(repeating: "Lem0nade", count: 6) + "4F9a")
        let env = copied("APP_NAME=lemonade-stand\nAPP_PORT=8080\nDB_PASSWORD=made-up-sour-lemon\nPAYMENT_SECRET=demo51LemonNotReal\nMAP_API_KEY=demo-map-000-111")
        store.addText("postgres://lemon:made-up-sour@db.example.com:5432/stand", source: "Terminal")
        shot("secret", key)
        shot("secret-env", env)
        shot("secret-shown", env) { frame.toggleSecret() }
        shot("secret-large", env, large: true)
        shot("secret-kept", key) { frame.keepSecret(); RunLoop.main.run(until: Date().addingTimeInterval(0.1)); frame.follow() }
        shot("secret-asked", env) { frame.translate() }
        shot("secret-asked-large", env, large: true) { frame.translate() }
        shot("file", store.items.first { $0.kind == .file })
        shot("edit", long) { frame.edit() }
        frame.leaveEditing()
        shot("compose") { frame.compose() }
        frame.leaveEditing()
        shot("several") { state.extend(1); state.extend(1) }
        shot("rename", tall) { state.startRenaming(state.selection) }
        settings.shelfEdge = .top
        shot("top", long)
        shot("top-large", long, large: true)
        settings.shelfEdge = .bottom
    }

    /// One of its own, never the user's.
    private static var board = NSPasteboard(name: .init("pasteclip-render"))

    /// The shelf with the frame over it, as `ShelfController` lays them.
    private struct WholeShelf: View {
        let state: ShelfState, store: ClipStore, settings: AppSettings, frame: FrameModel, tone: GlowTone, size: ShelfSize

        var body: some View {
            ShelfView(state: state, store: store, settings: settings, frame: frame, tone: tone, size: size)
                .overlay(alignment: .leading) { FrameLayer(frame: frame, state: state, store: store, settings: settings, actions: FrameActions(), size: size).frame(width: FrameLayer.width) }
        }
    }

    /// A made-up picture with a few lines on it.
    static func sample(_ size: CGSize, lines: [String]) -> Data {
        let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSColor(srgbRed: 1, green: 0.96, blue: 0.86, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        let step = size.height / CGFloat(lines.count + 1), points = min(step * 0.5, size.width / 14)
        for (i, line) in lines.enumerated() {
            (line as NSString).draw(at: NSPoint(x: size.width * 0.08, y: size.height - step * (CGFloat(i) + 1) - points / 2), withAttributes: [.font: NSFont.systemFont(ofSize: points, weight: i == 0 ? .bold : .medium), .foregroundColor: NSColor(srgbRed: 0.25, green: 0.18, blue: 0.1, alpha: 1)])
        }
        NSGraphicsContext.restoreGraphicsState()
        return MarkupRenderer.pngData(context.makeImage()!)!
    }

    /// Draws its switches as in the window being used, in their colour, though it never takes the keys.
    private final class ActiveWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        @objc(hasKeyAppearance) var looksKey: Bool { true }
        @objc(_hasActiveAppearance) var looksActive: Bool { true }
    }

    private static func save<V: View>(_ view: V, _ size: NSSize, to url: URL, dark: Bool, wait: TimeInterval = 0.35) {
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
        RunLoop.main.run(until: Date().addingTimeInterval(wait))
        let shot = Process()
        shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        shot.arguments = ["-x", "-o", "-l\(window.windowNumber)", url.path]
        try? shot.run()
        shot.waitUntilExit()
        window.orderOut(nil)
    }
}
#endif
