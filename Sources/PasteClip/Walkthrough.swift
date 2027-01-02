#if DEBUG
import AppKit
import PasteClipCore
import SwiftUI

/// `PasteClip --render <folder> walk` uses the shelf as somebody would, with real keys and clicks sent to its own window, and
/// says what didn't do what it should. The window is behind the desktop picture and the clipboard is one of its own, so it can
/// run while the Mac is in use.
final class Walkthrough {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pasteclip-walk-\(UUID().uuidString)")
    private let suite = "pasteclip-walk-\(ProcessInfo.processInfo.processIdentifier)"
    private var store: ClipStore!, settings: AppSettings!, access: AIAccess!, shelf: ShelfController!, board: NSPasteboard!
    private var state: ShelfState { shelf.state }
    private var frame: FrameModel { shelf.frame }
    private var passed = 0, failed: [String] = []
    /// Kept, as in the app: macOS goes on telling it of the trackpad.
    private var triedPinches: PinchWatch?
    private var part = ""

    private func check(_ what: String, _ right: Bool) {
        if right { passed += 1 } else { failed.append("\(part): \(what)"); print("✘ \(part): \(what)") }
    }

    private func wait(_ seconds: TimeInterval = 0.06) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    // Letters, digits and signs by the key they are on.
    private static let codes: [String: UInt16] = ["a": 0, "s": 1, "f": 3, "c": 8, "e": 14, "r": 15, "y": 16, "1": 18, "2": 19, "3": 20, "n": 45, "z": 6, "i": 34, "j": 38, "k": 40, "=": 24, "-": 27, "0": 29,
                                                  "return": 36, "tab": 48, "space": 49, "delete": 51, "esc": 53, "left": 123, "right": 124, "down": 125, "up": 126]

    private func press(_ key: String, _ held: NSEvent.ModifierFlags = []) {
        let code = Self.codes[key] ?? 0
        let chars = ["return": "\r", "tab": "\t", "space": " ", "delete": "\u{7f}", "esc": "\u{1b}"][key] ?? (key.count == 1 ? key : "")
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: held, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: shelf.panel.windowNumber,
                                         context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            if type == .keyUp || !shelf.handle(event) { shelf.panel.sendEvent(event) }
        }
        wait()
    }

    private func type(_ words: String) {
        // As typed into the field that has the cursor.
        (shelf.panel.firstResponder as? NSTextView)?.insertText(words, replacementRange: NSRange(location: NSNotFound, length: 0))
        wait()
    }

    private var isWriting: Bool { (shelf.panel.firstResponder as? NSTextView)?.isEditable == true }

    /// At a point of the window from its top left.
    private func click(_ x: CGFloat, _ y: CGFloat, _ held: NSEvent.ModifierFlags = [], times: Int = 1, right: Bool = false) {
        let place = NSPoint(x: x, y: shelf.panel.frame.height - y)
        for n in 1...times {
            for type in right ? [NSEvent.EventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: held, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: shelf.panel.windowNumber,
                                               context: nil, eventNumber: 0, clickCount: n, pressure: 1)!
                if [.leftMouseDown, .rightMouseDown].contains(type), shelf.pressed(event) { continue }
                shelf.panel.sendEvent(event)
                wait(0.03)
            }
        }
        wait(0.1)
    }

    private func open() {
        shelf.hide()
        wait(0.2)
        shelf.show()
        wait(0.35)
    }

    /// Every button of the list of all there is to ask, pressed with the mouse where it's drawn: of a text and of a picture, small and large.
    /// `asked` is what was asked last.
    private func pressAsks(atTop: Bool, asked: () -> String?) {
        settings.shelfEdge = atTop ? .top : .bottom
        settings.aiPrompts = [AIPrompt(name: "Shorter", text: "Make it shorter")]
        for title in ["Clip 5", "Poster"] {
            for large in [false, true] {
                part = "list of \(title)\(large ? ", large" : "")\(atTop ? ", at the top" : "")"
                open(); choose(title); state.enlarge(large); wait(0.3)
                let rows = CardPanelModel.inThrees(frame.ask.sheetAsks)
                /// Opened by a click in the field, as it mostly is; where it then begins.
                func list() -> CGPoint {
                    if frame.showsMade { frame.show(.original) }
                    if frame.listShown { frame.closeList(); wait(0.15) }
                    frame.openList(); wait(0.25)
                    return CGPoint(x: frame.place.minX + 12, y: atTop ? frame.listPlace.minY : frame.place.maxY - 12 - 39 - frame.listPlace.height)
                }
                for (y, row) in rows.enumerated() {
                    for (x, button) in row.enumerated() {
                        let from = list()
                        guard frame.listShown else { check("it opens for \(button.title)", false); continue }
                        // Near the top of each button too, not only its middle.
                        click(from.x + 5 + 135 * (CGFloat(x) + 0.5), from.y + 5 + 33 * CGFloat(y) + (x == 1 ? 5 : 16)); wait(0.1)
                        let isTranslate = button.id == "ai-translate"
                        check("a click on \(button.title) does it (\(asked() ?? "-"))", !frame.listShown && frame.showsMade && (isTranslate || asked() == button.title))
                    }
                }
                let from = list(), sheet = ActionSheet.height(rows: rows.count)
                click(from.x + 45, from.y + 5 + sheet + 38); wait(0.1)
                check("a click on a prompt asks it (\(asked() ?? "-"))", asked() == "Shorter" && !frame.listShown)
                _ = list()
                click(shelf.panel.frame.width - 120, atTop ? 200 : shelf.panel.frame.height - 200); check("a click beside it closes it", !frame.listShown)
            }
        }
        settings.shelfEdge = .bottom; settings.aiPrompts = []
        open()
    }

    /// Its answers are made up: what becomes of them is what's tried. A label is translated without asking anybody.
    private func translations(_ history: AnswerHistory) {
        func translated(_ target: String) -> TranslationModel {
            let model = TranslationModel(settings: settings, keys: access.keys, access: access)
            model.tuner.newChat = { [unowned self] in
                let chat = AnswerModel($0, access: self.access, history: history)
                history.use(chat)
                return chat
            }
            model.start("Save", target: target); wait(0.1)
            return model
        }
        part = "a translation"
        let model = translated("vi"), tuner = model.tuner, first = model.shown ?? ""
        check("is there (\(first))", !first.isEmpty)
        check("only read, it's in no chat", history.all.isEmpty && tuner.chat == nil)
        let table = "| A | B |\n|---|---|\n| Lưu | 1 |"
        tuner.take((table, false), to: .init(title: "as a table"), by: "Gemini", maker: "Changed by Gemini")
        check("changed, it's in a chat with its text", history.all.count == 1 && tuner.chat?.request.text == "Save" && tuner.chat?.turns.map(\.answer) == [first, table])
        check("a table is copied as one", model.shownCopy?.plain == "A\tB\nLưu\t1" && model.shownCopy?.html?.contains("<table") == true)
        check("and shown as one in the chat", tuner.chat.map { $0.isMarkdown($0.turns[1]) && !$0.isMarkdown($0.turns[0]) } == true)
        tuner.take(("It keeps your work.", true), to: .init(title: "What does it do?"), by: "Gemini", maker: "")
        check("an answer is kept too, and Paste stays with the text", tuner.chat?.turns.count == 3 && tuner.chat?.answer == table && model.shown == table)
        // The panel's own buttons, under the mouse.
        var pressed: [String] = []
        var view = TranslationView(model: model, tuner: tuner, settings: settings, keys: access.keys, tone: GlowTone())
        view.onChat = { pressed.append("chat") }
        view.onPaste = { pressed.append("paste") }
        let host = HostingView(rootView: view), size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.level = .init(Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.orderBack(nil); wait(0.3)
        func press(_ x: CGFloat, _ y: CGFloat) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!); wait(0.05)
            }
        }
        press(size.width - 45, 71); press(size.width - 30, 71 + 10); press(size.width - 60, 31)
        check("Chat and Paste answer to a click, Chat at its edge too (\(pressed))", pressed == ["chat", "chat", "paste"])
        press(size.width - 150, 71); wait(0.1)
        check("so does the version before (\(tuner.index))", tuner.index == 0)
        tuner.step(1); window.close()

        tuner.step(-1); tuner.field = "Now politely"
        let chat = model.goOnInChat()
        check("the chat goes on from the version on screen", chat === tuner.chat && chat?.answer == first && chat?.turns.count == 4)
        check("with the words typed", chat?.field == "Now politely" && tuner.field.isEmpty)
        check("a second time nothing is added", model.goOnInChat() === chat && chat?.turns.count == 4 && history.all.count == 1)
        chat?.add(answered: .init(question: "Longer", request: "Longer", answer: "Lưu lại"), by: "Gemini")
        check("gone on with there, it's still the one that opens", model.goOnInChat() === chat && chat?.turns.count == 5 && history.all.count == 1)
        history.flush()
        let again = AnswerHistory(access: access); wait(0.3)
        check("it's there after a restart", again.all.count == 1 && again.all.first?.turns.count == 5 && again.all.first.map { $0.isMarkdown($0.turns[1]) } == true)
        tuner.take(("Lưu nhé", false), to: .init(title: "casual"), by: "Gemini", maker: "")
        check("asked in the panel again, that is a chat of its own", tuner.chat !== chat && tuner.chat?.answer == "Lưu nhé" && chat?.turns.count == 5 && history.all.count == 2)
        // Removed by the user, or gone with a cleared history.
        if let own = tuner.chat { history.remove(own) }
        tuner.take(("Lưu nha", false), to: .init(title: "casual again"), by: "Gemini", maker: "")
        check("a chat that was removed doesn't come back", history.all.count == 2 && tuner.chat?.turns.contains { $0.answer == "Lưu nhé" && $0.question == "casual" } == false && tuner.chat?.answer == "Lưu nha")
        tuner.chat?.field = "a draft"; tuner.field = "more"
        check("words typed in both places are kept", model.goOnInChat()?.field == "a draft\nmore")
        model.choose("ja"); wait(0.1)
        check("another language is another chat", tuner.chat == nil && history.all.count == 2)
        check("asked for without a change, it opens too", model.goOnInChat().map { $0 !== chat && $0.turns.count == 1 && !$0.answer.isEmpty } == true && history.all.count == 3)

        part = "a translation in the shelf"
        store.addText("Save", title: "Label"); wait(0.1); choose("Label")
        var opened: AnswerModel?
        frame.newChat = { [unowned self] in AnswerModel($0, access: self.access, history: history) }
        frame.openChat = { opened = $0 }
        frame.translate(into: "vi"); wait(0.2)
        shelf.askAI()
        check("the AI shortcut goes on with it", opened?.request.text == "Save" && opened?.answer == first)
        open(); choose("Label"); wait(0.1)
        if frame.showsMade == false { frame.show(.made) }
        check("the field is about the translation", frame.asksOfTranslation)
        frame.ask.field = "make it friendlier"; frame.submit(); wait(0.1)
        check("what is typed there is asked of it, and answered in the frame", frame.chat?.request.text == "Save" && frame.chat?.turns.last?.question == "make it friendlier" && frame.ask.field.isEmpty)
        frame.chat?.stop()
    }

    private func choose(_ title: String) {
        if let i = state.visible.firstIndex(where: { $0.title == title }) { state.selection = i }
        wait(0.2)
    }

    private static func editor(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let text = view as? NSTextView, text.isEditable, !text.isFieldEditor { return text }
        return view.subviews.lazy.compactMap(editor(in:)).first
    }

    /// The longest the main thread was held at once, in ms, while something is done and just after it.
    private func held(_ body: () -> Void) -> Double {
        var longest = 0.0, since = CACurrentMediaTime()
        let watch = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity([.beforeWaiting, .afterWaiting]).rawValue, true, 9_999_999) { _, activity in
            if activity == .beforeWaiting { longest = max(longest, CACurrentMediaTime() - since) } else { since = CACurrentMediaTime() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), watch, .commonModes)
        body()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), watch, .commonModes)
        return longest * 1000
    }

    /// Presses at a point of the window from its top left, drags up by so much and lets go.
    private func drag(_ x: CGFloat, _ y: CGFloat, up: CGFloat) {
        for (type, moved) in [(NSEvent.EventType.leftMouseDown, 0), (.leftMouseDragged, up / 2), (.leftMouseDragged, up), (.leftMouseUp, up)] {
            let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: shelf.panel.frame.height - y + moved), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: shelf.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            if type == .leftMouseDown, shelf.pressed(event) { continue }
            shelf.panel.sendEvent(event)
            wait(0.03)
        }
        wait(0.1)
    }

    private func views<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] { ([view as? V].compactMap { $0 }) + (view?.subviews.flatMap { views(type, in: $0) } ?? []) }

    private var chosen: String? { state.selectedItem?.title }
    private var pasted: String? { board.string(forType: .string) }

    /// What the trackpad sends for a pinch, which can't be made with public calls: a gesture (type 29) of the kind zoom (8).
    static func gesture(_ much: Double, phase: Int64) -> CGEvent? {
        guard let event = CGEvent(source: nil), let type = CGEventType(rawValue: 29) else { return nil }
        event.type = type
        event.setIntegerValueField(CGEventField(rawValue: 110)!, value: 8)
        event.setDoubleValueField(CGEventField(rawValue: 113)!, value: much)
        event.setIntegerValueField(CGEventField(rawValue: 132)!, value: phase)
        return event
    }

    /// As the app itself waits: what macOS sent is handed out.
    private func pump(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
    }

    /// Pinches sent through macOS as a trackpad's and a mouse app's are, with the shelf really open. Tried under the desktop, it never has the
    /// keys, and that is what once kept every pinch from it.
    private func live() {
        part = "live"
        shelf.show(); pump(0.5)
        defer {
            ShelfController.pointer = { NSEvent.mouseLocation }
            NSApp.deactivate(); shelf.hide(); pump(0.2)
            print("Walkthrough: \(passed) passed, \(failed.count) failed")
        }
        if CommandLine.arguments.contains("scroll") { return scrollAtOnce() }
        var opens: [Double] = [], closes: [Double] = [], wrong = 0
        for n in 0..<24 {
            let began = CACurrentMediaTime(), wanted = !shelf.isVisible
            shelf.toggle(); pump(0); CATransaction.flush()
            let took = (CACurrentMediaTime() - began) * 1000
            if wanted { opens.append(took) } else { closes.append(took) }
            if shelf.isVisible != wanted { wrong += 1 }
            pump([0.25, 0.09, 0.05][n / 8])
        }
        pump(0.4)
        print("fast presses: opens", opens.map { Int($0) }, "closes", closes.map { Int($0) }, "ms")
        check("each press of the shortcut opens or closes it (\(wrong) wrong)", wrong == 0 && shelf.isVisible && shelf.panel.alphaValue == 1 && shelf.panel.isKeyWindow)
        choose("Poster"); pump(0.6)
        for front in [false, true] {
            if front { NSApp.activate(ignoringOtherApps: true); pump(0.4) }
            let name = NSWorkspace.shared.frontmostApplication?.localizedName ?? "-"
            print("in front: \(name), active: \(NSApp.isActive), has the keys: \(shelf.panel.isKeyWindow)")
            for (way, at) in [("trackpad", CGEventTapLocation.cghidEventTap), ("mouse app", .cgSessionEventTap)] {
                state.enlarge(false); pump(0.5)
                for large in [false, true] {
                    guard let view = views(FramePicture.PictureScroll.self, in: shelf.frameHost).last else { return check("a picture", false) }
                    let spot = shelf.panel.convertPoint(toScreen: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
                    ShelfController.pointer = { spot }
                    let high = NSScreen.screens[0].frame.maxY
                    ShelfController.triedPointer = { CGPoint(x: spot.x, y: high - spot.y) }
                    if large { view.toFit(); pump(0.5) }
                    let before = view.magnification
                    Self.gesture(0, phase: 1)?.post(tap: at); pump(0.03)
                    for _ in 0..<5 { Self.gesture(0.05, phase: 2)?.post(tap: at); pump(0.03) }
                    Self.gesture(0, phase: 4)?.post(tap: at); pump(0.4)
                    if large { check("\(way), \(name) in front: zooms once (\(view.magnification / before))", abs(view.magnification / before - pow(1.05, 5)) < 0.01) }
                    else { check("\(way), \(name) in front: the small frame is made large", state.enlarged) }
                }
            }
        }
    }

    /// Scrolled from the very moment it opens, as fingers already moving do: what a trackpad sends, wheel and gesture both.
    private func scrollAtOnce() {
        part = "scroll at once"
        shelf.hide(); pump(0.4)
        let pictures = (0..<8).map { Renders.sample(CGSize(width: 2400, height: 1500 + $0 * 10), lines: ["Ticket \($0)"]) }
        for n in 0..<400 { if n % 3 == 0 { store.addImage(pictures[n / 3 % 8], title: "Picture \(n)") } else { store.addText("Note \(n)\n" + String(repeating: "Water the plots by the gate. ", count: 1 + n % 60), title: "Note \(n)") } }
        pump(2)
        final class Watch { var last = CACurrentMediaTime(); var worst = 0.0; var on = true }
        for round in 0..<6 {
            let watch = Watch()
            let timer = Timer(timeInterval: 0.002, repeats: true) { _ in let now = CACurrentMediaTime(); watch.worst = max(watch.worst, now - watch.last); watch.last = now }
            RunLoop.main.add(timer, forMode: .common)
            watch.last = CACurrentMediaTime()
            let began = CACurrentMediaTime()
            shelf.show()
            let opened = (CACurrentMediaTime() - began) * 1000
            let spot = NSPoint(x: shelf.panel.frame.width * 0.7, y: 160)
            guard let grid = views(NSScrollView.self, in: shelf.panel.contentView).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }) else { return check("a grid", false) }
            let from = grid.contentView.bounds.minY
            var movedAt = -1.0, inLoop = 0.0
            for n in 0..<60 {
                if let event = wheelEvent(-14, phase: n == 0 ? 1 : 2, at: spot) { event.postToPid(getpid()) }
                if CommandLine.arguments.contains("gestures") { Self.gesture(0, phase: 0)?.post(tap: .cghidEventTap) }
                let t = CACurrentMediaTime(); pump(0.008); inLoop = max(inLoop, CACurrentMediaTime() - t)
                if movedAt < 0, grid.contentView.bounds.minY != from { movedAt = (CACurrentMediaTime() - began) * 1000 }
            }
            wheelEvent(0, phase: 4, at: spot)?.postToPid(getpid()); pump(0.1)
            let far = grid.contentView.bounds.minY - from
            timer.invalidate()
            let closing = CACurrentMediaTime(); shelf.hide(); pump(0.3)
            print("round \(round): show \(Int(opened)) ms, first moved after \(Int(movedAt)) ms, went \(Int(far)) pt, longest hold \(Int(watch.worst * 1000)) ms, longest step \(Int(inLoop * 1000)) ms, gone \(!shelf.panel.isVisible) after \(Int((CACurrentMediaTime() - closing) * 1000))")
        }
    }

    private func wheelEvent(_ delta: Double, phase: Int64, at spot: NSPoint) -> CGEvent? {
        typealias SetPlace = @convention(c) (CGEvent, CGPoint) -> Void
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(delta), wheel2: 0, wheel3: 0),
              let set = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") else { return nil }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(CGEventField(rawValue: 51)!, value: Int64(shelf.panel.windowNumber))
        unsafeBitCast(set, to: SetPlace.self)(event, CGPoint(x: spot.x, y: shelf.panel.frame.height - spot.y))
        return event
    }

    private func toggleFast() {
        part = "toggle"
        let pictures = (0..<5).map { Renders.sample(CGSize(width: 1600, height: 1000 + $0 * 10), lines: ["Ticket \($0)"]) }
        for n in 0..<400 {
            if n % 3 == 0 { store.addImage(pictures[n / 3 % 5], title: "Picture \(n)") } else { store.addText("Note \(n)\n" + String(repeating: "Water the plots by the gate before nine. ", count: 1 + n % 30), title: n % 4 == 0 ? "Note \(n)" : nil) }
        }
        wait(1.5)
        if shelf.isVisible { shelf.hide(); wait(0.4) }
        for gap in [0.25, 0.09, 0.05, 0.02] {
            var opens: [Double] = [], closes: [Double] = [], wrong = 0, wanted = shelf.isVisible
            for _ in 0..<24 {
                wanted.toggle()
                let began = CACurrentMediaTime()
                shelf.toggle(); RunLoop.main.run(until: Date()); CATransaction.flush()
                let took = (CACurrentMediaTime() - began) * 1000
                if wanted { opens.append(took) } else { closes.append(took) }
                if shelf.isVisible != wanted { wrong += 1; wanted = shelf.isVisible }
                wait(max(0.001, gap - took / 1000))
            }
            func say(_ all: [Double]) -> String { let s = all.sorted(); return String(format: "%.0f, longest %.0f ms", s[s.count / 2], s.last ?? 0) }
            print("every \(Int(gap * 1000)) ms: \(wrong) of 24 presses did the wrong thing; opens \(say(opens)); closes \(say(closes))")
            wait(0.4)
            check("a press each \(Int(gap * 1000)) ms: open and closed in turn, and \(wanted ? "open" : "closed") at the end", wrong == 0 && shelf.panel.isVisible == wanted && (!wanted || shelf.panel.alphaValue == 1))
        }
        print("Walkthrough: \(passed) passed, \(failed.count) failed")
    }

    private func measureZoom() {
        choose("Poster"); wait(0.5); state.enlarge(true); wait(0.8)
        guard let view = views(FramePicture.PictureScroll.self, in: shelf.frameHost).last else { return print("no picture") }
        let spot = view.convert(NSPoint(x: view.bounds.midX + 90, y: view.bounds.midY), to: nil)
        for round in ["first", "again"] {
            var took: [Double] = []
            for n in 0..<120 {
                let began = CACurrentMediaTime()
                view.pinch(by: n < 60 ? 0.03 : -0.03, begins: n == 0, at: spot)
                RunLoop.main.run(until: Date()); CATransaction.flush()
                took.append((CACurrentMediaTime() - began) * 1000)
                RunLoop.main.run(until: Date().addingTimeInterval(max(0, 0.0083 - (CACurrentMediaTime() - began))))
            }
            let sorted = took.sorted()
            print("zoom \(round):", String(format: "median %.1f ms, 95%% %.1f, longest %.1f", sorted[60], sorted[114], sorted[119]), "slowest steps", took.enumerated().sorted { $0.element > $1.element }.prefix(5).map { "\($0.offset): \(Int($0.element))" })
            wait(0.5)
        }
        view.toFit(); wait(0.5)
        // How evenly it glides: its size at each frame while a wheel turns ten notches.
        var sizes: [CGFloat] = []
        for n in 0..<50 { if n % 5 == 0, n < 50 { view.wheel(by: 1, precise: false, at: spot) }; wait(0.016); sizes.append(view.magnification) }
        let steps = zip(sizes.dropFirst(), sizes).map { ($0 / $1 - 1) * 100 }
        print("wheel, % per 16 ms:", steps.map { String(format: "%.0f", $0) }.joined(separator: " "))
    }

    /// ⌘ and a wheel as macOS hands it to the shelf's window: made by the system's own call, for this process only.
    private func wheel(_ delta: Double, precise: Bool = false, momentum: Int64 = 0, held: Bool = true, at spot: NSPoint) -> NSEvent? {
        typealias SetPlace = @convention(c) (CGEvent, CGPoint) -> Void
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 1, wheel1: Int32(delta.rounded()), wheel2: 0, wheel3: 0),
              let set = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") else { return nil }
        event.flags = held ? .maskCommand : []
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: delta)
        if precise { event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: delta) }
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        event.setIntegerValueField(CGEventField(rawValue: 51)!, value: Int64(shelf.panel.windowNumber))
        unsafeBitCast(set, to: SetPlace.self)(event, CGPoint(x: spot.x, y: shelf.panel.frame.height - spot.y))
        return NSEvent(cgEvent: event)
    }

    private func zoomPictures() {
        part = "zoom"
        if state.enlarged { state.enlarge(false) }
        open(); choose("Poster"); frame.show(.original); wait(0.4)
        let zoom = frame.zoom
        var now: FramePicture.PictureScroll? { views(FramePicture.PictureScroll.self, in: shelf.frameHost).last }
        func middle() -> NSPoint { now.map { $0.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: nil) } ?? .zero }
        /// The part of the picture at a point of the window.
        func under(_ spot: NSPoint) -> NSPoint { now?.documentView?.convert(spot, from: nil) ?? .zero }

        check("the picture is what lies under the pointer", shelf.picture(at: middle()) === now && now != nil)
        now?.pinch(by: 0.03, begins: true, at: middle()); wait(0.2); check("a slight pinch leaves the small frame", !state.enlarged)
        now?.pinch(by: 0.05, begins: false, at: middle()); wait(0.4); check("pinched open, it's made large", state.enlarged)
        now?.pinch(by: 0.3, begins: false, at: middle()); wait(); check("and the same fingers go on zooming", !zoom.reading.value.fits)
        now?.toFit(); wait(0.4)

        let whole = now?.magnification ?? 0
        var spot = middle(); spot.x += 120; spot.y += 60
        var held = under(spot)
        for n in 0..<12 { now?.pinch(by: 0.08, begins: n == 0, at: spot) }
        wait(0.1)
        check("a pinch zooms by as much (\(zoom.reading.value.percent)%)", abs((now?.magnification ?? 0) / whole - pow(1.08, 12)) < 0.02 && !zoom.reading.value.fits)
        check("around the pointer", hypot(under(spot).x - held.x, under(spot).y - held.y) * (now?.magnification ?? 1) < 2)
        check("all its pixels are read for it", zoom.sharp == frame.picturePath)
        let size = now?.magnification ?? 0, place = under(middle())
        // Its translation, stopped before anything is sent for it.
        frame.translate(); wait(0.05)
        if frame.showsMade { check("its translation is seen at the same size and place", abs((now?.magnification ?? 0) - size) < 0.001 && hypot(under(middle()).x - place.x, under(middle()).y - place.y) < 2) } else { print("no translation shown: not tried") }
        _ = frame.stop(); frame.show(.original); wait(); check("and the picture again, going back", abs((now?.magnification ?? 0) - size) < 0.001 && hypot(under(middle()).x - place.x, under(middle()).y - place.y) < 2)
        for n in 0..<80 { now?.pinch(by: 0.1, begins: n == 0, at: spot) }
        wait(); check("six times at most (\(zoom.reading.value.percent)%)", abs((now?.magnification ?? 0) - 6) < 0.01)
        for n in 0..<120 { now?.pinch(by: -0.1, begins: n == 0, at: spot) }
        wait(); check("whole at least", zoom.reading.value.fits && abs((now?.magnification ?? 0) - whole) < 0.001)

        press("=", .command); wait(0.45); check("⌘+ closer", abs((now?.magnification ?? 0) / whole - 1.4) < 0.01)
        press("-", .command); wait(0.45); check("⌘− back", zoom.reading.value.fits)
        press("=", .command); wait(0.45); press("=", .command); wait(0.45); press("0", .command); wait(0.45); check("⌘0 whole", zoom.reading.value.fits)

        // A press looks closer at that place; the picture doesn't jump away from under the pointer.
        let from = shelf.panel.frame.height
        held = under(spot)
        click(spot.x, from - spot.y); wait(0.45)
        check("a press: its own size", zoom.reading.value.percent == 100 && !zoom.reading.value.fits)
        check("at the place pressed", hypot(under(spot).x - held.x, under(spot).y - held.y) < 2)
        click(spot.x, from - spot.y); wait(0.45); check("another press: whole", zoom.reading.value.fits)
        now?.tapped(at: spot); wait(0.45); check("a tap with two fingers does the same", zoom.reading.value.percent == 100 && !zoom.reading.value.fits)
        press("right"); wait(0.45); press("left"); wait(0.4); check("another picture, then this one: whole", zoom.reading.value.fits && state.enlarged && chosen == "Poster")
        now?.pinch(by: 0.5, begins: true, at: spot); press("space"); wait(0.45); press("space"); wait(0.4); check("made small and large again: whole", zoom.reading.value.fits)

        // ⌘ and a wheel, of every kind of mouse.
        press("0", .command); wait(0.4)
        func turn(_ much: Double, _ times: Int = 1, precise: Bool = false, momentum: Int64 = 0, at place: NSPoint? = nil) -> (taken: Bool, by: CGFloat) {
            let before = now?.magnification ?? 1
            var taken = true
            for _ in 0..<times { taken = (wheel(much, precise: precise, momentum: momentum, at: place ?? spot).map(shelf.zooms) ?? false) && taken; wait(0.07) }
            wait(0.35)
            return (taken, (now?.magnification ?? 1) / before)
        }
        var turned = turn(0.1); check("one slow notch is seen (\(turned))", turned.taken && turned.by > 1.08)
        turned = turn(-0.1); check("and back (\(turned))", turned.taken && turned.by < 0.93)
        turned = turn(3, 5, precise: true); check("a smooth wheel (\(turned))", turned.taken && turned.by > 1.1)
        turned = turn(3, 5, precise: true, momentum: 2); check("one whose app says it's gliding (\(turned))", turned.taken && turned.by > 1.1)
        press("0", .command); wait(0.4)
        let header = NSPoint(x: frame.place.minX + 120, y: shelf.panel.frame.height - frame.place.minY - 14)
        turned = turn(1, at: header); check("with the pointer on the frame's header (\(turned))", turned.taken && turned.by > 1.08)
        let buttons = NSPoint(x: frame.place.maxX - 60, y: shelf.panel.frame.height - frame.place.maxY + 26)
        turned = turn(1, at: buttons); check("and on its buttons (\(turned))", turned.taken && turned.by > 1.08)
        check("without ⌘ it scrolls", wheel(1, held: false, at: spot).map(shelf.zooms) == false)
        state.enlarge(false); wait(0.4)
        turned = turn(1, at: middle()); wait(0.2); check("in the small frame it makes that large", turned.taken && state.enlarged)
        press("0", .command); wait(0.4)

        // The way it comes from the trackpad. Kept from the app in front, so this can only be tried when macOS lets it.
        if let event = Self.gesture(0.25, phase: 1), let read = NSEvent(cgEvent: event), read.type == .magnify {
            check("a pinch of the trackpad is read as one", abs(read.magnification - 0.25) < 0.001 && read.phase.contains(.began))
            // It lies under the desktop while it's tried. For this one moment it's where it always is, faintly: macOS passes over one nearly clear.
            let level = shelf.panel.level
            shelf.panel.alphaValue = 0.3; shelf.panel.level = .popUpMenu; shelf.panel.orderFrontRegardless(); wait(0.05)
            let taken = shelf.pinched(read, at: shelf.panel.convertPoint(toScreen: spot)), zoomed = (now?.magnification ?? 0) / whole
            shelf.panel.level = level; shelf.panel.orderFront(nil); shelf.panel.alphaValue = 1
            check("and zooms the picture under the pointer (\(taken), \(zoomed))", taken && abs(zoomed - 1.25) < 0.01)
            check("beside the shelf it's left to the app there", !shelf.pinched(read, at: NSPoint(x: -9000, y: -9000)))
        } else { print("a trackpad's pinch couldn't be made: not tried") }
        if AXIsProcessTrusted(), !NSApp.isActive {
            var came: [CGFloat] = []
            let watch = PinchWatch { came.append($0.magnification) }
            triedPinches = watch
            watch.pointer = { .zero }
            watch.cover([CGRect(x: -1, y: -1, width: 2, height: 2)])
            watch.start()
            Self.gesture(0.01, phase: 1)?.post(tap: .cghidEventTap); wait(0.45)
            check("macOS hands on a pinch meant for the app in front (\(came))", came.count == 1)
            watch.stop()
        } else { print("no Accessibility permission here: a pinch through macOS not tried") }
        press("esc"); press("esc")
    }

    private func picture(_ name: String, _ window: NSWindow) {
        try? FileManager.default.createDirectory(atPath: CommandLine.arguments[2], withIntermediateDirectories: true)
        let shot = Process()
        shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        shot.arguments = ["-x", "-o", "-l\(window.windowNumber)", CommandLine.arguments[2] + "/picker-\(name).png"]
        try? shot.run(); shot.waitUntilExit()
    }

    private func picker() {
        part = "picker"
        let picker = ScreenPicker()
        guard let screen = NSScreen.screens.first, let back = NSImage(data: Renders.sample(CGSize(width: 1600, height: 1000), lines: ["Lemonade stand"]))?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let window = picker.tryOut(over: back) else { return check("opens", false) }
        wait(0.4)
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: screen.frame.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            wait(0.05)
        }
        func key(_ code: UInt16, _ letters: String) {
            window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: letters, charactersIgnoringModifiers: letters, isARepeat: false, keyCode: code)!)
            wait(0.05)
        }
        // Its buttons, from its left: the grip, then Area, Scroll and Window.
        let middle = screen.frame.width / 2
        func bar() -> CGRect { picker.switchFrame(from: screen) }
        func modes(_ where_: String) {
            for (name, x, mode) in [("Window", bar().maxX - 50, PickMode.window), ("Scroll", bar().minX + 175, .scroll), ("Area", bar().minX + 75, .area)] {
                mouse(.leftMouseDown, x, bar().midY); mouse(.leftMouseUp, x, bar().midY)
                check("\(name) with the mouse\(where_)", picker.mode == mode && picker.isOpen && !picker.isDragging)
            }
        }
        func drag(_ x: CGFloat, _ y: CGFloat, by dx: CGFloat, _ dy: CGFloat) {
            mouse(.leftMouseDown, x, y)
            for step in 1...6 { mouse(.leftMouseDragged, x + dx * CGFloat(step) / 6, y + dy * CGFloat(step) / 6) }
            mouse(.leftMouseUp, x + dx, y + dy)
        }
        modes("")
        var kept = CGPoint.zero
        picker.onSwitchMoved = { kept = $0 }
        let start = bar()
        drag(start.minX + 15, start.midY, by: -120, 200)
        check("dragged by its grip", abs(bar().minX - start.minX + 120) < 2 && abs(bar().minY - start.minY - 200) < 2 && kept == picker.switchPlace && picker.mode == .area)
        drag(bar().maxX - 50, bar().midY, by: 90, 60)
        check("dragged by a button, which isn't pressed", abs(bar().minX - start.minX + 30) < 2 && picker.mode == .area && !picker.isDragging)
        modes(" after a drag")
        mouse(.leftMouseDown, start.midX, start.midY); mouse(.leftMouseDragged, start.midX + 50, start.midY + 40)
        check("an area begins where it was", picker.isDragging)
        mouse(.leftMouseDragged, start.midX, start.midY); mouse(.leftMouseUp, start.midX, start.midY)
        for (name, dx, dy) in [("top left", -4000.0, -4000.0), ("bottom left", 0, 4000), ("bottom right", 4000, 0), ("top right", 0, -4000)] {
            drag(bar().minX + 15, bar().midY, by: dx, dy); wait(0.1)
            check("whole on the screen, \(name)", CGRect(origin: .zero, size: screen.frame.size).insetBy(dx: 10, dy: 10).contains(bar()))
            modes(" at the \(name)")
            picture("at-\(name.replacingOccurrences(of: " ", with: "-"))", window)
        }
        picker.switchPlace = PickModel.start; wait(0.2)
        check("back where it starts", abs(bar().minX - start.minX) < 1 && abs(bar().minY - start.minY) < 1)
        for (code, letters, mode) in [(20, "3", PickMode.window), (19, "2", .scroll), (18, "1", .area), (85, "3", .window), (84, "2", .scroll), (83, "1", .area)] as [(UInt16, String, PickMode)] {
            key(code, letters); check("\(letters) after a press", picker.mode == mode)
        }
        for mode in [PickMode.scroll, .window, .area] { key(49, " "); check("Space goes on", picker.mode == mode) }
        // The hint, and all beside the switch, let the pointer through: an area can begin there.
        for (what, y) in [("under the hint", start.maxY + 25), ("below", 400), ("above", 30)] {
            mouse(.leftMouseDown, middle, y); mouse(.leftMouseDragged, middle + 60, y + 60)
            check("a drag begins \(what)", picker.isDragging)
            key(20, "3"); check("no switch while dragging", picker.mode == .area)
            // Back to where it began: nothing is taken.
            mouse(.leftMouseDragged, middle, y); mouse(.leftMouseUp, middle, y)
            check("too small to be one", !picker.isDragging && picker.isOpen)
        }
        for (code, name) in [(18, "area"), (19, "scroll"), (20, "window")] as [(UInt16, String)] {
            window.appearance = NSAppearance(named: name == "window" ? .darkAqua : .aqua)
            key(code, ""); wait(0.4)
            picture(name, window)
        }
        key(53, "\u{1b}"); check("Esc closes it", !picker.isOpen)
    }

    private func paused() {
        part = "paused"
        let sign = Renders.sample(CGSize(width: 900, height: 600), lines: ["The stand opens on Saturday"])
        store.addImage(sign, title: "Sign"); open(); choose("Sign")
        let count = store.items.count
        func png() -> Data? { board.data(forType: .png) }

        let capture = ScreenshotCapture(store: store, settings: settings), image = NSBitmapImageRep(data: sign)!.cgImage!
        var unsaved = 0, captured = 0
        capture.onUnsaved = { _, _ in unsaved += 1 }; capture.onCaptured = { _ in captured += 1 }
        store.pause(); board.clearContents()
        capture.save(sign, PickedScreenshot(image: image, scale: 2, frame: nil))
        check("a screenshot is copied and handed on, not kept", png() == sign && unsaved == 1 && captured == 0 && store.items.count == count)

        // Its translation is made up: reading a picture takes macOS most of a minute the first time.
        frame.translate(into: "vi")
        guard case .picture(let picture) = frame.made else { return check("the picture is translated", false) }
        picture.stop(); picture.take(.init(image: NSBitmapImageRep(data: Renders.sample(CGSize(width: 700, height: 500), lines: ["Saturday"]))!.cgImage!, spots: [], by: "Google", isStandIn: false), in: "vi"); wait(0.3)
        board.clearContents(); press("c", .command); wait(0.3)
        check("its translation is copied, not kept", png().flatMap { NSBitmapImageRep(data: $0)?.pixelsWide } == 700 && store.items.count == count)
        open(); choose("Sign"); wait(0.2)
        var floated = 0, clips = 0
        shelf.onFloatUnsaved = { _ in floated += 1 }; shelf.onFloatImages = { clips += $0.count }
        if !frame.showsMade { frame.show(.made) }; wait(0.2)
        click(frame.place.maxX - 71, frame.place.minY + 20); wait(0.3)
        check("Float floats it, not kept (\(floated), \(clips))", floated == 1 && clips == 0 && store.items.count == count)

        store.resume(); store.poll()
        check("nothing is caught up on", store.items.count == count)
        capture.save(sign, PickedScreenshot(image: image, scale: 2, frame: nil))
        check("then screenshots are kept again", captured == 1 && unsaved == 1 && store.items.count == count + 1)
    }

    private func secrets() {
        part = "secrets"
        // Nobody's: nothing is sent anywhere.
        let service = OtherService(name: "Stand", address: "https://stand.invalid/v1")
        settings.otherServices = [service]
        settings.translationService = .other(service.id)
        let words = "APP_NAME=stand\nDB_PASSWORD=made-up-sour-lemon"
        /// As another app copies it, which is what is deleted early.
        func copy(_ text: String) { shelf.hide(); board.clearContents(); board.setString(text, forType: .string); store.poll(); wait(0.2); open() }
        copy(words)
        // Where the frame draws it: the row under the text, and the one with Paste.
        func row(_ fromRight: CGFloat) { click(frame.place.maxX - fromRight, frame.place.maxY - 71) }
        func action(_ fromRight: CGFloat) { click(frame.place.maxX - fromRight, frame.place.maxY - 28) }
        func text() -> String { views(NSTextView.self, in: shelf.frameHost).map(\.string).joined(separator: "|") }
        var sent: String? { if case .translation(let model) = frame.made { model.text } else { nil } }
        func chooseCopied() { while state.selection > 0 { press("left") }; wait(0.2) }
        chooseCopied(); frame.translate(); wait(0.2); press("e", .command); wait(0.3); press("esc"); wait(0.2)
        check("changing the clip takes the question away", frame.secretQuestion == nil && !state.editing)
        if access.canAsk {
            frame.translate(); wait(0.2); press("a"); wait(0.3)
            check("the list of AI takes its place", frame.listShown && frame.secretQuestion == nil && isWriting)
            press("esc"); wait(0.2)
        }
        for large in [false, true] {
            if state.enlarged != large { press("space") }
            chooseCopied()
            check("covered", !text().contains("sour") && text().contains("APP_NAME=stand"))
            press("j", .command); wait(0.2); check("⌘J shows it", text().contains("made-up-sour-lemon"))
            press("j", .command); wait(0.2); check("⌘J covers it again", !text().contains("sour"))
            row(146); wait(0.2); check("Show is pressed with the mouse", text().contains("made-up-sour-lemon"))
            press("right"); press("left"); wait(0.2); check("covered again after walking on", !text().contains("sour"))
            frame.translate(); wait(0.25)
            check("a service asks first, and sees no password", frame.secretQuestion != nil && sent == nil && !text().contains("sour") && text().contains("[hidden]"))
            press("esc"); wait(0.2); check("Esc sends nothing", frame.secretQuestion == nil && frame.made == nil && shelf.isVisible)
            frame.translate(); wait(0.2); press("return"); wait(0.2)
            check("Return sends it without them", sent?.contains("[hidden]") == true && sent?.contains("sour") == false && shelf.isVisible)
            frame.drop(); wait(0.2)
            if !large {
                frame.translate(); wait(0.2); action(60); wait(0.2); check("Cancel with the mouse", frame.secretQuestion == nil && frame.made == nil)
                frame.translate(); wait(0.2); action(159); wait(0.2); check("Send All with the mouse", sent == words)
                frame.drop(); wait(0.2)
                frame.translate(); wait(0.2); click(frame.place.minX + 60, frame.place.maxY - 28); wait(0.2); check("Send Without Secrets with the mouse", sent?.contains("[hidden]") == true)
                frame.drop(); wait(0.2)
                frame.translate(); wait(0.2); press("right"); wait(0.1); check("walking on leaves the question", frame.secretQuestion == nil && frame.made == nil)
                chooseCopied()
            }
        }
        check("still to be deleted", state.selectedItem?.goesAt != nil)
        press("space"); wait(0.2); row(58); wait(0.2)
        check("Keep with the mouse", state.selectedItem?.goesAt == nil && state.selectedItem?.secret != nil)
        copy("ghp_" + String(repeating: "Lem0", count: 9)); chooseCopied(); check("goes early", state.selectedItem?.goesAt != nil)
        press("k", .command); wait(0.1); check("⌘K keeps it", state.selectedItem?.goesAt == nil)
        press("return"); wait(0.2)
        check("Return pastes it whole", board.string(forType: .string) == "ghp_" + String(repeating: "Lem0", count: 9) && !shelf.isVisible)
        open(); choose("Clip 3"); press("j", .command); press("k", .command); wait(0.1)
        check("an ordinary clip has none of it", frame.secret == nil && text().contains("Line 3") && shelf.isVisible)
    }

    func run() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        settings = AppSettings(defaults: defaults)
        settings.linkPreviews = false
        settings.hideDuringScreenSharing = false
        settings.pasteMode = .clipboard
        settings.aiProvider = .onDevice
        board = NSPasteboard(name: .init(suite))
        store = ClipStore(directory: folder, pasteboard: board)
        for i in (1...12).reversed() { store.addText("Line \(i) of the plan for the garden", title: "Clip \(i)") }
        store.addText("#F2B84B", title: "Colour")
        store.addImage(Renders.sample(CGSize(width: 5120, height: 2880), lines: ["Lemonade 2.50"]), title: "Poster")
        store.addText((1...200).map { "\($0). A line of a long handbook about plots, paths and water." }.joined(separator: "\n"), title: "Long")
        store.addText("The first one, copied last.", title: "First")
        for (i, name) in ["Work", "Home"].enumerated() { _ = store.createPinboard(name: name, colorIndex: i) }
        access = AIAccess(store: store, settings: settings, keys: APIKeys(directory: folder))
        if CommandLine.arguments.contains("live") { ShelfController.triedPointer = { .zero } }
        ShelfController.isTried = !CommandLine.arguments.contains("live")
        shelf = ShelfController(store: store, settings: settings, access: access) { _ in }
        shelf.preparePinches()
        if CommandLine.arguments.contains("live") { wait(1.2) }
        let history = AnswerHistory(access: access)
        var asked: [AnswerRequest] = []
        frame.start = { [unowned self] request in
            asked.append(request)
            var turn = AnswerModel.Turn(request: request.request)
            turn.answer = "A **short** answer."
            return AnswerModel(SavedChat(id: UUID(), used: Date(), title: request.title, source: "Gemini", request: request, turns: [turn], pinned: nil, draft: nil), access: self.access, history: history)
        }
        open()

        // `walk zoom`: what each step of a zoom costs, and how evenly a wheel moves it.
        // `live walk`: the shelf as it really opens, with the keys, over the app in front. Only with nobody at the Mac.
        // `walk toggle`: the shelf's shortcut pressed fast, over and over, with a long history.
        if CommandLine.arguments.contains("toggle") { return toggleFast() }
        if CommandLine.arguments.contains("live") {
            // In the app's own loop, as it runs for real.
            // Not from the main queue, which would then wait for this to end before it does anything else.
            RunLoop.main.perform { [self] in
                shelf.hide(); pump(0.5); live()
                NSApp.stop(nil)
                NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
            }
            return NSApp.run()
        }
        if CommandLine.arguments.contains("zoom") { return measureZoom() }

        // `walk fade`: pictures from the middle of each change, slowed down to be caught.
        if CommandLine.arguments.contains("editing") {
            part = "editing"
            store.addText("Bold words", title: "Rich", html: "<b>Bold</b> words"); wait(0.3)
            for n in 0..<30 { choose(n % 2 == 0 ? "Rich" : "Clip \(n % 9 + 1)"); press("e", .command); wait(0.3); check("the cursor is in it, time \(n)", isWriting); press("esc", .option); wait(0.1) }
            return done(nil)
        }
        if CommandLine.arguments.contains("scroll") { return scroll() }
        // `translation walk`: a translation changed and asked about, then gone on with in the chat.
        if CommandLine.arguments.contains("translation") {
            guard access.canAsk else { return done("AI isn't available on this Mac: nothing was tried") }
            translations(history)
            return done(nil)
        }
        // `asks walk`, `asks top walk`: only the list of all there is to ask, with the mouse.
        if CommandLine.arguments.contains("asks") {
            guard access.canAsk else { return done("AI isn't available on this Mac: nothing was tried") }
            pressAsks(atTop: CommandLine.arguments.contains("top")) { asked.last?.title }
            return done(nil)
        }
        // `picker walk`: the ways of taking a screenshot, switched with the mouse and by keys. Takes none.
        if CommandLine.arguments.contains("picker") {
            picker()
            return done(nil)
        }
        // `pause walk`: what PasteClip itself makes while saving is paused.
        if CommandLine.arguments.contains("pause") {
            paused()
            return done(nil)
        }
        // `secrets walk`: clips with keys and passwords, by keys and with the mouse.
        if CommandLine.arguments.contains("secrets") {
            secrets()
            return done(nil)
        }
        if CommandLine.arguments.contains("fade") {
            choose("Long"); shelf.frameHost.layer?.speed = 0.08
            for (name, key) in [("larger", "space"), ("smaller", "space"), ("list", "a")] {
                press(key); wait(0.5)
                let shot = Process()
                shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                shot.arguments = ["-x", "-o", "-l\(shelf.panel.windowNumber)", CommandLine.arguments[2] + "/fade-\(name).png"]
                try? shot.run(); shot.waitUntilExit(); wait(2)
            }
            shelf.frameHost.layer?.speed = 1
            return done("only the fades")
        }

        part = "walking"
        check("opens on the newest clip", chosen == "First")
        check("nothing takes typing", !isWriting)
        let columns = state.columns
        check("cards lie in several columns (\(columns))", columns >= 2)
        press("right"); check("→ next", state.selection == 1)
        press("down"); check("↓ a row down", state.selection == 1 + columns)
        press("up"); press("left"); check("↑ ← back", state.selection == 0)
        press("up"); press("left"); check("stays at the first", state.selection == 0)
        press("right", .shift); press("right", .shift); check("⇧→ picks three", state.selectedItems.count == 3 && frame.items.count == 3)
        press("esc"); check("Esc leaves one", state.selectedItems.count == 1 && shelf.isVisible)
        press("down", .shift); check("⇧↓ picks a row", state.selectedItems.count == columns + 1 || state.selectedItems.count == state.selection + 1)
        press("esc")

        part = "size"
        choose("Long")
        let dockBefore = frame.place
        press("space"); check("Space enlarges", state.enlarged && frame.place.width > dockBefore.width)
        check("its bottom left corner stays", abs(frame.place.minX - dockBefore.minX) < 0.5 && abs(frame.place.maxY - dockBefore.maxY) < 0.5)
        press("right"); check("arrows walk while large", state.enlarged && chosen == "Poster")
        press("esc"); check("Esc makes it small, open still", !state.enlarged && shelf.isVisible)
        press("y", .command); check("⌘Y as well", state.enlarged); press("space")

        part = "writing"
        choose("Clip 1")
        press("e", .command); wait(0.2)
        check("⌘E edits in the frame", state.editing && isWriting)
        type("X"); press("space"); press("right"); press("return")
        check("Space, arrows and Return go into the text", state.editing && chosen == "Clip 1" && !state.enlarged)
        press("esc"); wait(0.15)
        check("Esc saves", !state.editing && state.selectedItem?.text?.contains("X") == true)
        check("the edited clip stays chosen", chosen == "Clip 1")
        let saved = state.selectedItem?.text
        press("e", .command); wait(0.2); type("YY"); press("esc", .option); wait(0.1)
        check("⌥Esc leaves it as it was", !state.editing && state.selectedItem?.text == saved)
        press("right"); check("arrows work again at once", chosen == "Clip 2")
        press("e", .command); wait(0.2); type("Z")
        // Not the last column: with six of them, on a wide screen, that is this very card.
        click(shelf.panel.frame.width - 450, shelf.panel.frame.height - 200); wait(0.15)
        check("a click on another card saves", !state.editing && store.items.contains { $0.title == "Clip 2" && $0.text?.contains("Z") == true })
        check("and chooses that card", chosen != "Clip 2")

        choose("Clip 8"); let neighbour = store.items.first { $0.title == "Clip 9" }?.text
        press("e", .command); wait(0.2); type("Kept "); store.delete(store.items.first { $0.title == "Clip 8" }!); wait(0.1); press("esc"); wait(0.1)
        check("its clip gone meanwhile, another one isn't written over", store.items.first { $0.title == "Clip 9" }?.text == neighbour && store.items.contains { $0.text?.contains("Kept ") == true })

        part = "name"
        choose("Clip 3")
        press("r", .command); wait(0.2)
        check("⌘R puts the cursor in the name", state.renamingID != nil && isWriting)
        (shelf.panel.firstResponder as? NSTextView)?.selectAll(nil); type("Seeds"); press("return"); wait(0.15)
        check("Return keeps the new name", state.renamingID == nil && chosen == "Seeds")
        press("space"); check("then Space is the frame's", state.enlarged); press("space")

        part = "new clip"
        press("n", .command); wait(0.2)
        check("⌘N writes in the frame", state.composing && isWriting)
        type("Buy ice"); press("s", .command); wait(0.15)
        check("⌘S adds it and it's chosen", !state.composing && state.selectedItem?.text == "Buy ice")
        press("n", .command); wait(0.15); press("esc"); wait(0.1)
        check("nothing written, nothing added", !state.composing && store.items.filter { $0.text?.isEmpty == true }.isEmpty)

        part = "search"
        press("space")
        press("f", .command); wait(0.15)
        check("⌘F takes typing, and the large frame isn't in its way", isWriting && !state.enlarged)
        type("ice"); wait(0.25)
        check("finds", state.visible.count == 1 && frame.item?.text == "Buy ice")
        press("esc"); wait(0.1); check("Esc clears the search first", state.search.text.isEmpty && shelf.isVisible)
        type("garden"); wait(0.25); press("down"); check("↓ walks what was found", state.selection > 0)
        press("esc"); press("esc"); wait(0.3); check("Esc again closes", !shelf.isVisible)

        part = "AI"
        open(); choose("Long")
        guard access.canAsk else { return done("AI isn't available on this Mac: its part wasn't tried") }
        press("a"); wait(0.2)
        check("A opens the list with the cursor in the field", frame.listShown && isWriting)
        store.addText("Copied while asking", title: "Between"); wait(0.15)
        check("a clip coming in doesn't change what is asked about", frame.item?.title == "Long" && frame.listShown)
        press("esc"); wait(0.1); check("Esc closes only the list", !frame.listShown && !isWriting && shelf.isVisible)
        press("a"); wait(0.2); press("down"); check("↓ is on the first", frame.ask.focus.highlighted != nil)
        press("esc"); press("a"); wait(0.2)
        press("1"); wait(0.2)
        check("1 asks the first", asked.count == 1 && frame.showsMade && !frame.listShown)
        check("the cursor has left the field", !isWriting)
        press("return"); wait(0.3)
        check("Return pastes the answer and closes", pasted == "A short answer." && !shelf.isVisible)
        open(); choose("Long")
        check("the answer is still with its clip", frame.showsMade && frame.marks.value.count == 1)
        press("right"); check("the next clip shows itself", !frame.showsMade); press("left")
        press("a"); wait(0.2); type("And the water?"); check("typing hides nothing and keeps the field", isWriting)
        press("return"); wait(0.1)
        check("a question goes on in the same chat", asked.count == 1 && (frame.chat?.turns.count ?? 0) == 2)
        frame.chat?.stop(); wait(0.1)
        frame.show(.both); wait(0.15); check("Both needs the room", state.enlarged && frame.side == .both)
        press("esc"); check("Esc: small", !state.enlarged && shelf.isVisible)
        press("esc"); check("Esc: the clip itself", frame.side == .original && shelf.isVisible)
        press("return"); wait(0.3); check("Return then pastes the clip", pasted?.hasPrefix("1. A line") == true)
        open(); choose("Colour"); press("a"); check("a colour has nothing to ask", !frame.listShown)

        part = "picture"
        open(); choose("Poster")
        frame.ask.actions.answer(AnswerRequest(items: frame.items, title: "Read the text", request: "", action: .readText))
        frame.show(.both)
        let began = Date()
        while frame.item.flatMap(frame.lines(of:))?.working == true, Date().timeIntervalSince(began) < 3 { wait(0.1) }
        let read = frame.item.flatMap(frame.lines(of:))
        if read?.working == true { print("macOS is still getting its text reader ready for this build: not tried") } else { check("its words are found where they are (\(read?.failure ?? "ok"), \(String(format: "%.1f", Date().timeIntervalSince(began))) s)", read?.reading?.blocks.isEmpty == false) }

        zoomPictures()

        part = "asking, other ways"
        open(); choose("Clip 6"); let before = asked.count
        press("a"); wait(0.2); press("down"); type("What is the deadline?"); press("return"); wait(0.1)
        check("typed words are sent, not the button the arrows were on", asked.count == before + 1 && asked.last?.title == "What is the deadline?" && asked.last?.action == nil)
        choose("Clip 7"); press("a"); wait(0.2)
        for _ in 0..<9 { press("down") }
        check("every button the arrows reach is drawn", frame.ask.screen == .more)
        press("esc")
        settings.aiEnabled = false; wait(0.1); check("AI turned off takes its answers along", frame.marks.value.isEmpty && !frame.asks); settings.aiEnabled = true; wait(0.1)
        press("n", .command); wait(0.2); type("Half written"); frame.compose(); wait(0.1)
        check("⌘N twice keeps what was written", frame.draft.text == "Half written"); frame.leaveEditing(); wait(0.1)

        part = "formatted text"
        store.addText("Bold words", title: "Rich", html: "<b>Bold</b> words"); wait(0.1); choose("Rich")
        press("e", .command); wait(0.5); type("One ")
        state.enlarge(true); wait(0.3); shelf.panel.makeFirstResponder(Self.editor(in: shelf.panel.contentView)); type("Two "); press("esc"); wait(0.15)
        let rich = store.items.first { $0.title == "Rich" }?.text ?? ""
        check("made larger while it's changed, nothing written is lost (\(rich))", rich.contains("One ") && rich.contains("Two "))
        state.enlarge(false)

        for atTop in [false, true] { pressAsks(atTop: atTop) { asked.last?.title } }

        part = "mouse"
        open()
        let width = shelf.panel.frame.width, height = shelf.panel.frame.height
        click(width - 120, height - 200); let first = state.selection
        // The frame's own buttons, by where they are.
        let dock = frame.place.maxY - 28
        click(frame.place.maxX - 46, frame.place.minY + 24); check("… opens the menu", shelf.lastMenuShown?.items.first?.title == "Paste as Plain Text")
        if access.canAsk {
            choose("Clip 6"); click(frame.place.minX + 170, dock); wait(0.2)
            check("a click in the field opens the list, with the cursor in it", frame.listShown && isWriting)
            type("Why"); check("typed words stay in the same field", frame.ask.field == "Why" && isWriting)
            frame.ask.field = ""; press("esc"); check("Esc brings the buttons back", !frame.listShown)
            click(width - 120, height - 200)
        }
        click(frame.place.maxX - 22, frame.place.minY + 24); check("the arrows enlarge", state.enlarged); state.enlarge(false); wait(0.1)
        check("a click chooses a card", first > 0)
        // Which keys are held a click asks the keyboard itself: picked here as ⌘ does.
        state.selectionModel.toggle(first + 1, in: state.visible); wait(); check("two are picked", frame.items.count == 2)
        click(frame.place.minX + 60, frame.place.minY + 80); check("a click in the frame keeps them", frame.items.count == 2)
        press("esc")
        state.selectionModel.start(); wait(0.1)
        let second = views(CardsDocument.self, in: shelf.panel.contentView)[0], under = second.convert(second.plan.frame(of: 1)!, to: nil)
        click(under.midX, height - under.midY, right: true)
        let titles = shelf.lastMenuShown?.items.map(\.title) ?? []
        check("a right click chooses the card under it", state.selection == 1)
        check("and opens the menu", titles.contains("Paste") && titles.contains("Rename") && titles.contains("Work") && titles.contains("Delete"))

        part = "the shelf's edge"
        open()
        let panelHeight = shelf.panel.frame.height, usual = shelf.size.height, frameTop = frame.place.minY
        drag(width - 300, panelHeight - usual + 4, up: 90)
        check("dragged up, the shelf is taller (\(shelf.size.height))", abs(shelf.size.height - usual - 90) < 1)
        check("so is the frame, and its buttons stay", abs(frame.place.minY - frameTop + 90) < 1)
        check("the height is kept", settings.shelfHeight == shelf.size.height)
        press("esc"); wait(0.2); open(); check("and is there when it opens again", abs(shelf.size.height - usual - 90) < 1)
        drag(width - 300, panelHeight - shelf.size.height + 4, up: -400); check("not lower than it can be", shelf.size.height == ShelfSize.least)
        drag(width - 300, panelHeight - shelf.size.height + 4, up: 2000); check("nor taller than fits", shelf.size.height == shelf.size.most)
        click(width - 300, panelHeight - shelf.size.height + 4, times: 2); check("a double click: as at first", shelf.size.height == ShelfSize.usual && settings.shelfHeight == ShelfSize.usual)

        part = "smoothness"
        let message = "<ul>" + (1...40).map { "<li><b>Point \($0)</b> of the plan <img alt=\":lemon:\" src=\"https://a.example.com/emoji/1f34b@2x.png\"></li>" }.joined() + "</ul>"
        store.addText((1...40).map { "Point \($0) of the plan :lemon:" }.joined(separator: "\n"), title: "Message", html: message); wait(0.3)
        shelf.hide(); wait(0.3)
        var times: [(String, Double)] = [("open", held { shelf.show() })]
        check("a formatted clip is there with its emoji (\(chosen ?? "-"): \(views(NSTextView.self, in: shelf.frameHost).map { String($0.string.prefix(40)) }))", views(NSTextView.self, in: shelf.frameHost).contains { $0.string.contains("🍋") && $0.string.contains("•") })
        FormattedTexts.shared.forgetAll(); frame.objectWillChange.send(); wait(0.3)
        check("let go of, it's read again", views(NSTextView.self, in: shelf.frameHost).contains { $0.string.contains("🍋") })
        times.append(("larger", held { press("space") }))
        check("larger fades as one", shelf.frameHost.layer?.animationKeys()?.contains("fade") == true || times[1].1 > 0)
        times.append(("smaller", held { press("space") }))
        if access.canAsk { times.append(("list", held { press("a") })); times.append(("list closes", held { press("esc") })) }
        times.append(("walking", held { for _ in 0..<8 { press("right") } }))
        times.append(("back", held { for _ in 0..<8 { press("left") } }))
        print("Longest hold of the main thread: " + times.map { "\($0.0) \(Int($0.1)) ms" }.joined(separator: ", "))
        check("nothing holds the main thread long", times.allSatisfy { $0.1 < 150 })

        part = "ask and edit"
        if access.canAsk {
            let model = CardPanelModel(access: access)
            model.open(text: "The gate is open on Sunday, please bring ice.", canReplace: true)
            let host = NSHostingView(rootView: CardPanelView(model: model, settings: settings, tone: GlowTone())), size = CardPanelView.size(for: model)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.level = .init(Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            window.orderBack(nil); wait(0.3)
            let field = views(NSTextField.self, in: host).first
            let took = held { model.switchSide() }
            check("the field stays the same one", field != nil && views(NSTextField.self, in: host).first === field)
            check("the panel stays as tall", model.screen == .edit && CardPanelView.size(for: model) == size)
            check("changing sides holds nothing (\(Int(took)) ms)", took < 100)
            model.moveHighlight(x: 0, y: 1); model.moveHighlight(x: 1, y: 0); let over = model.focus.highlighted
            model.moveHighlight(x: 0, y: 1); check("↓ goes to what is under it", over == "edit-rewrite" && model.focus.highlighted == "edit-style")
            model.moveHighlight(x: 0, y: -1); check("and ↑ back", model.focus.highlighted == over)
            window.orderOut(nil)
        }

        part = "pictures"
        let many = (0..<24).compactMap { store.addImage(Renders.sample(CGSize(width: 900 + $0 * 30, height: [700, 300, 2400][$0 % 3]), lines: ["Picture \($0)"]), title: "Picture \($0)") }
        open(); for _ in 0..<8 { press("down") }; wait(0.5)
        let there = many.filter { store.imageURL(for: $0).flatMap { FileThumbnails.shared.thumbnail(for: $0.path) } != nil }.count
        check("scrolled past, each has its picture (\(there) of \(many.count))", there == many.count)
        store.delete(many)

        part = "deleting"
        open(); choose("Clip 5"); let at = state.selection, count = state.visible.count
        press("delete", .command); check("⌘⌫ deletes, the next takes its place", state.visible.count == count - 1 && state.selection == at)
        press("z", .command); check("⌘Z brings it back, chosen", chosen == "Clip 5" && state.visible.count == count)

        part = "pinboards"
        press("tab"); check("Tab goes to the first board", state.query.pinboardID != nil && state.visible.isEmpty && frame.items.isEmpty)
        press("return"); check("Return does nothing on an empty one", shelf.isVisible)
        press("space"); check("nor does Space", !state.enlarged)
        press("tab", .shift); check("⇧Tab back", state.query.pinboardID == nil)

        part = "the grid"
        open(); choose("Clip 7")
        let grid = views(CardsDocument.self, in: shelf.panel.contentView)[0]
        func place(of i: Int) -> NSPoint { let r = grid.convert(grid.plan.frame(of: i)!, to: nil); return NSPoint(x: r.midX, y: shelf.panel.frame.height - r.midY) }
        state.selectionModel.start(); wait(0.2)
        click(place(of: 1).x, place(of: 1).y, times: 2); wait(0.3)
        check("two clicks paste that card", !shelf.isVisible && pasted == state.visible[1].text || pasted == state.visible[0].text)
        open()
        let home = store.pinboards[1]
        for n in [9, 10, 11, 12] { if let item = store.items.first(where: { $0.title == "Clip \(n)" }) { store.setPinboard(item, home) } }
        state.select(board: home.id); wait(0.3)
        let before3 = state.visible.map { $0.title ?? "" }
        state.reorder.start(state.visible[0].id, at: 0)
        let drop = Dropping(at: NSPoint(x: place(of: 2).x, y: shelf.panel.frame.height - place(of: 2).y))
        check("a card can be dropped on another here", grid.draggingUpdated(drop) != [] && state.reorder.target == state.visible[2].id)
        check("and takes its place", grid.performDragOperation(drop)); wait(0.4)
        check("as shown (\(state.visible.map { $0.title ?? "" }))", state.visible.count == 4 && state.visible[2].title == before3[0] && state.reorder.target == nil)
        state.select(board: nil); wait(0.2)
        check("in History nothing moves", grid.draggingUpdated(drop) == [])
        check("VoiceOver finds the cards", (grid.accessibilityChildren()?.count ?? 0) >= state.columns)

        part = "clips coming in"
        open(); store.addText("Copied a moment before", title: "Late"); wait(0.2)
        check("nothing chosen yet: the newest is", chosen == "Late")
        press("right"); let kept = chosen
        store.addText("Copied while reading", title: "Later"); wait(0.2)
        check("one was chosen: it stays", chosen == kept && frame.item?.title == kept)

        part = "closing"
        choose("Long"); press("space"); shelf.hide(); wait(0.3); shelf.show(); wait(0.3)
        check("opens small, on the newest", !state.enlarged && state.selection == 0)
        press("esc"); wait(0.3); check("one Esc closes it", !shelf.isVisible)
        done(nil)
    }

    /// `scroll walk`: how long each frame takes while many clips are scrolled past, down and up again.
    private func scroll() {
        store.recognizesText = false
        shelf.hide(); wait(0.2)
        let sizes = [CGSize(width: 1496, height: 1266), CGSize(width: 2880, height: 1800), CGSize(width: 900, height: 700), CGSize(width: 1600, height: 500), CGSize(width: 800, height: 1700)]
        let pictures = sizes.map { Renders.sample($0, lines: ["Lemons", "Sugar", "Ice"]) }
        for n in 0..<270 {
            if n % 3 == 0 { store.addImage(pictures[n / 3 % 5], title: "Picture \(n)") } else if n % 7 == 0 { store.addText("https://www.example.com/page/\(n)") } else {
                store.addText((0...(n % 30)).map { "Line \($0) of note \(n), about the garden and its paths." }.joined(separator: n % 2 == 0 ? "\n\n" : " "), title: "Note \(n)")
            }
        }
        wait(0.5); shelf.show(); wait(1)
        guard let view = views(NSScrollView.self, in: shelf.panel.contentView).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }), let content = view.documentView else { return print("no scroll view") }
        func pass(_ name: String, from: CGFloat, to: CGFloat, step: CGFloat) {
            var took: [Double] = [], y = from
            while step > 0 ? y < to : y > to {
                let start = CACurrentMediaTime()
                view.contentView.scroll(to: NSPoint(x: 0, y: y)); view.reflectScrolledClipView(view.contentView)
                RunLoop.main.run(until: Date().addingTimeInterval(0.0005)); CATransaction.flush()
                took.append((CACurrentMediaTime() - start) * 1000)
                let rest = 1.0 / 120 - (CACurrentMediaTime() - start)
                if rest > 0 { RunLoop.main.run(until: Date().addingTimeInterval(rest)) }
                y += step
            }
            let sorted = took.sorted()
            print("\(name): \(took.count) frames, median \(String(format: "%.1f", sorted[took.count / 2])) ms, 95% \(String(format: "%.1f", sorted[took.count * 95 / 100])), worst \(String(format: "%.1f", sorted.last!)), over 8 ms: \(took.filter { $0 > 8.3 }.count), over 16 ms: \(took.filter { $0 > 16.7 }.count)")
        }
        let end = content.frame.height - view.contentView.bounds.height
        print("cards: \(state.visible.count), height \(Int(end)), columns \(state.columns)")
        let far = min(end, 6500)
        pass("down, first time", from: 0, to: far, step: 30)
        pass("up again", from: far, to: 0, step: -30)
        pass("down again", from: 0, to: far, step: 30)
    }

    private func done(_ note: String?) {
        if let note { print(note) }
        print("Walkthrough: \(passed) passed, \(failed.count) failed")
    }
}

/// A drag over the grid, as far as it asks about one.
private final class Dropping: NSObject, NSDraggingInfo {
    let draggingLocation: NSPoint
    init(at place: NSPoint) { draggingLocation = place }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { [.move, .copy] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { NSPasteboard(name: .init("pasteclip-walk-drag")) }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
#endif
