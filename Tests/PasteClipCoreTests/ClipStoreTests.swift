import AppKit
import Foundation
import Testing
@testable import PasteClipCore

/// Each test gets its own history folder and a private pasteboard, so the user's
/// real clipboard and history are never touched.
private func makeStore() -> (ClipStore, NSPasteboard, URL) {
    let dir = Scratch.folder()
    let pasteboard = Scratch.pasteboard()
    return (ClipStore(directory: dir, pasteboard: pasteboard), pasteboard, dir)
}

@Test func detectsLinks() {
    #expect(ClipKind.isLink("https://example.com/a?b=1"))
    #expect(ClipKind.isLink("  http://example.com  "))
    #expect(!ClipKind.isLink("example.com"))
    #expect(!ClipKind.isLink("see https://example.com"))
    #expect(!ClipKind.isLink("ftp://example.com"))
}

@Test func capturesTextAndLinksFromPasteboard() {
    let (store, pb, _) = makeStore()
    pb.clearContents()
    pb.setString("hello", forType: .string)
    store.poll()
    pb.clearContents()
    pb.setString("https://swift.org", forType: .string)
    store.poll()

    #expect(store.items.map(\.kind) == [.link, .text])
    #expect(store.items.map(\.text) == ["https://swift.org", "hello"])
}

@Test func ignoresConcealedAndUnchangedPasteboard() {
    let (store, pb, _) = makeStore()
    pb.clearContents()
    pb.declareTypes([.string, .init("org.nspasteboard.ConcealedType")], owner: nil)
    pb.setString("secret", forType: .string)
    store.poll()
    #expect(store.items.isEmpty)

    pb.clearContents()
    pb.setString("visible", forType: .string)
    store.poll()
    store.poll() // same changeCount: no duplicate
    #expect(store.items.count == 1)
}

@Test func skipsCaptureWhilePaused() {
    let (store, pb, _) = makeStore()
    var skipped = 0
    store.onSkipped = { skipped += 1 }
    store.pause()
    pb.clearContents()
    pb.setString("hello", forType: .string)
    store.poll()
    #expect(store.items.isEmpty && skipped == 1 && pb.string(forType: .string) == "hello")
}

@Test func whatWasCopiedWhilePausedIsNeverCaughtUpOn() {
    let (store, pb, _) = makeStore()
    func copy(_ text: String) { pb.clearContents(); pb.setString(text, forType: .string) }
    store.pause()
    // Resumed before the clipboard was looked at again.
    copy("lemon secret")
    store.resume()
    store.poll()
    #expect(store.items.isEmpty)
    // The same when the time is up by itself.
    store.pause(minutes: 15)
    #expect(store.pauseLeft == 15 && store.pauseMinutes == 15)
    copy("another lemon secret")
    store.endPause()
    copy("and one more")
    store.poll()
    #expect(!store.paused && store.items.isEmpty)
    copy("sugar")
    store.poll()
    #expect(store.items.map(\.text) == ["sugar"])
}

@Test func aPauseOutlivesTheApp() {
    let defaults = Scratch.defaults(), (store, _, _) = makeStore()
    AppSettings(defaults: defaults).pausedUntil = .distantFuture
    store.pause(until: AppSettings(defaults: defaults).pausedUntil)
    #expect(store.paused && store.pauseLeft == nil && store.pauseMinutes == 0)
    store.resume()
    AppSettings(defaults: defaults).pausedUntil = store.pausedUntil
    #expect(AppSettings(defaults: defaults).pausedUntil == nil)
    store.pause(until: Date().addingTimeInterval(-1))
    #expect(!store.paused)
}

@Test func whatPasteClipMakesIsCopiedButNotKeptWhilePaused() {
    let (store, pb, _) = makeStore()
    store.pause()
    store.copyMade("Nước chanh", source: "Translation", html: "<b>Nước chanh</b>")
    #expect(store.items.isEmpty && pb.string(forType: .string) == "Nước chanh" && pb.string(forType: .html) != nil)
    store.copyWithoutSaving(picture: Data([1, 2, 3]))
    #expect(store.items.isEmpty && pb.data(forType: .png) == Data([1, 2, 3]))
    // Typed into the shelf: asked for.
    #expect(store.addText("Cups, ice") != nil)
    store.resume()
    store.poll()
    store.copyMade("Nước chanh", source: "Translation")
    #expect(store.items.map(\.text) == ["Nước chanh", "Cups, ice"])
}

/// A clip pinned before Pin was removed, which is still kept.
private func pinned(_ item: ClipItem) -> ClipItem {
    var item = item
    item.pinned = true
    return item
}

@Test func deduplicatesAndKeepsPin() {
    let (store, _, _) = makeStore()
    store.insert(pinned(ClipItem(kind: .text, text: "a")))
    store.insert(ClipItem(kind: .text, text: "b"))
    store.insert(ClipItem(kind: .text, text: "a"))

    #expect(store.items.map(\.text) == ["a", "b"])
    #expect(store.items[0].pinned)
}

@Test func trimsUnpinnedOnly() {
    let (store, _, _) = makeStore()
    store.historyLimit = 2
    store.insert(pinned(ClipItem(kind: .text, text: "pinned")))
    for t in ["1", "2", "3"] { store.insert(ClipItem(kind: .text, text: t)) }

    #expect(store.items.map(\.text) == ["3", "2", "pinned"])
}

@Test func clearHistoryKeepsPinned() {
    let (store, _, _) = makeStore()
    store.insert(pinned(ClipItem(kind: .text, text: "keep")))
    store.insert(ClipItem(kind: .text, text: "drop"))
    store.clearHistory()

    #expect(store.items.map(\.text) == ["keep"])
}

@Test func copyBackMovesToTopWithoutRecapturing() {
    let (store, pb, _) = makeStore()
    store.insert(ClipItem(kind: .text, text: "old"))
    store.insert(ClipItem(kind: .text, text: "new"))
    store.copyToPasteboard(store.items[1])
    store.poll()

    #expect(pb.string(forType: .string) == "old")
    #expect(store.items.map(\.text) == ["old", "new"])
}

@Test func persistsHistoryAcrossLaunches() {
    let (store, pb, dir) = makeStore()
    store.insert(pinned(ClipItem(kind: .link, text: "https://swift.org")))
    store.flush()

    let reloaded = ClipStore(directory: dir, pasteboard: pb)
    #expect(reloaded.items.count == 1)
    #expect(reloaded.items[0].kind == .link)
    #expect(reloaded.items[0].pinned)
}

// MARK: - Kinds and rich text

@Test func detectsColors() {
    #expect(ClipKind.detect("#FF8800") == .color)
    #expect(ClipKind.detect("#f80") == .color)
    #expect(ClipKind.detect("#11223344") == .color)
    #expect(ClipKind.detect("FF8800") == .text)
    #expect(ClipKind.detect("#GG0000") == .text)
    #expect(RGBA(hex: "#f80") == RGBA(hex: "#FF8800"))
    #expect(RGBA(hex: "#FF000080")?.a == 128.0 / 255)
}

@Test func keepsAndRestoresRichText() throws {
    let (store, pb, _) = makeStore()
    let rtf = try NSAttributedString(string: "bold").data(
        from: NSRange(location: 0, length: 4), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    pb.clearContents()
    pb.setString("bold", forType: .string)
    pb.setData(rtf, forType: .rtf)
    store.poll()

    let item = try #require(store.items.first)
    #expect(item.richType == "rtf")
    #expect(store.richData(for: item)?.0 == rtf)

    store.copyToPasteboard(item)
    #expect(pb.data(forType: .rtf) == rtf)
    store.copyToPasteboard(item, plainText: true)
    #expect(pb.data(forType: .rtf) == nil)
    #expect(pb.string(forType: .string) == "bold")
}

@Test func editingTextDropsFormattingAndRedetectsKind() throws {
    let (store, pb, _) = makeStore()
    pb.clearContents()
    pb.setString("hello", forType: .string)
    pb.setData(Data("<b>hello</b>".utf8), forType: .html)
    store.poll()
    let item = try #require(store.items.first)
    let richURL = try #require(store.richURL(for: item))

    store.updateText(item, "https://swift.org")
    store.setTitle(item, "  Swift  ")
    let edited = try #require(store.item(withID: item.id))
    #expect(edited.kind == .link)
    #expect(edited.richFile == nil)
    #expect(edited.title == "Swift")
    #expect(!FileManager.default.fileExists(atPath: richURL.path))
}

private func linked(_ label: String, to url: String) -> NSAttributedString {
    let text = NSMutableAttributedString(string: "Read \(label) now")
    text.addAttribute(.link, value: URL(string: url)!, range: NSRange(location: 5, length: label.count))
    text.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 13), range: NSRange(location: 0, length: 4))
    return text
}

private func hasLink(_ data: Data?, to url: String) -> Bool {
    guard let data, let text = NSAttributedString(rtf: data, documentAttributes: nil) else { return false }
    var found = false
    text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, _, _ in
        if (value as? URL)?.absoluteString == url || value as? String == url { found = true }
    }
    return found
}

@Test func pastesFormattingAsBothRTFAndHTML() throws {
    let (store, pb, _) = makeStore()
    let rtf = try #require(ClipStore.rtf(of: linked("docs", to: "https://swift.org/")))
    pb.clearContents()
    pb.setString("Read docs now", forType: .string)
    pb.setData(rtf, forType: .rtf)
    store.poll()

    store.copyToPasteboard(try #require(store.items.first))
    #expect(pb.data(forType: .rtf) == rtf)
    let html = String(decoding: try #require(pb.data(forType: .html)), as: UTF8.self)
    #expect(html.contains("href=\"https://swift.org/\""))
}

@Test func keepsFormattingFromRTFDAndFormattedOnlyCopies() throws {
    let (store, pb, _) = makeStore()
    let text = linked("notes", to: "https://example.com/")
    let rtfd = try #require(text.rtfd(from: NSRange(location: 0, length: text.length), documentAttributes: [:]))
    pb.clearContents()
    pb.setString(text.string, forType: .string)
    pb.setData(rtfd, forType: .rtfd)
    store.poll()
    let fromRTFD = try #require(store.items.first)
    #expect(fromRTFD.richType == "rtf")
    #expect(hasLink(store.richData(for: fromRTFD)?.0, to: "https://example.com/"))

    // No plain text on the pasteboard at all: the text is read from the formatting.
    pb.clearContents()
    pb.setData(ClipStore.rtf(of: linked("site", to: "https://swift.org/")), forType: .rtf)
    store.poll()
    let formattedOnly = try #require(store.items.first)
    #expect(formattedOnly.text == "Read site now")
    #expect(formattedOnly.richType == "rtf")
}

@Test func linkClipsKeepTheirFormatting() throws {
    let (store, pb, _) = makeStore()
    pb.clearContents()
    pb.setString("https://swift.org", forType: .string)
    pb.setData(Data("<a href=\"https://swift.org\">https://swift.org</a>".utf8), forType: .html)
    store.poll()
    let item = try #require(store.items.first)
    #expect(item.kind == .link)
    #expect(item.richType == "html")
}

@Test func editingFormattedTextKeepsFormattingAndBoard() throws {
    let (store, pb, _) = makeStore()
    let board = store.createPinboard(name: "Work", colorIndex: 0)
    pb.clearContents()
    pb.setString("hello", forType: .string)
    pb.setData(Data("<b>hello</b>".utf8), forType: .html)
    store.poll()
    let item = try #require(store.items.first)
    store.setPinboard(item, board)
    let oldURL = try #require(store.richURL(for: item))

    store.updateText(item, linked("guide", to: "https://swift.org/"))
    let edited = try #require(store.item(withID: item.id))
    #expect(edited.text == "Read guide now")
    #expect(edited.richType == "rtf")
    #expect(edited.pinboardID == board.id)
    #expect(hasLink(store.richData(for: edited)?.0, to: "https://swift.org/"))
    #expect(!FileManager.default.fileExists(atPath: oldURL.path))

    // Changing only the formatting writes a new file, so cached previews update.
    store.updateText(edited, NSAttributedString(string: "Read guide now"))
    #expect(store.item(withID: item.id)?.richFile != edited.richFile)
}

@Test func keepsAppSpecificFormatsAndRestoresThem() throws {
    let (store, pb, _) = makeStore()
    let custom = NSPasteboard.PasteboardType("org.chromium.web-custom-data")
    let blob = Data("mentions".utf8)
    pb.clearContents()
    pb.declareTypes([.string, custom], owner: nil)
    pb.setString("@team please review", forType: .string)
    pb.setData(blob, forType: custom)
    store.poll()
    let item = try #require(store.items.first)
    #expect(item.hasFormatting)
    #expect(item.richFile == nil)

    store.copyToPasteboard(item)
    #expect(pb.data(forType: custom) == blob)
    #expect(pb.string(forType: .string) == "@team please review")

    store.copyToPasteboard(item, plainText: true)
    #expect(pb.data(forType: custom) == nil)

    // Copying the same text plainly keeps the formats; editing the text drops them.
    pb.clearContents()
    pb.setString("@team please review", forType: .string)
    store.poll()
    #expect(store.items.first?.pasteboardFile == item.pasteboardFile)
    store.updateText(item, "@team please check")
    #expect(store.item(withID: item.id)?.hasFormatting == false)
}

@Test func plainAndRTFOnlyCopiesStoreNoExtraFormats() throws {
    let (store, pb, _) = makeStore()
    pb.clearContents()
    pb.setString("plain", forType: .string)
    pb.setData(ClipStore.rtf(of: NSAttributedString(string: "plain")), forType: .rtf)
    store.poll()
    #expect(store.items.first?.pasteboardFile == nil)
}

private let slackDelta = #"{"ops":[{"attributes":{"slackmention":{"id":"U1","label":"@An"}},"insert":"@An"},"#
    + #"{"insert":" please "},{"attributes":{"bold":true},"insert":"review"},{"insert":" the "},"#
    + #"{"attributes":{"link":"https://swift.org/"},"insert":"doc"},{"insert":"\n"}]}"#

private func slackCustomData(_ delta: String, plain: String) -> Data {
    ChromiumCustomData.encode([("public.utf8-plain-text", plain), ("slack/texty", delta)])
}

private func ops(in contents: [[String: Data]]?) throws -> [[String: Any]] {
    let data = try #require(contents?.first?["org.chromium.web-custom-data"])
    let delta = try #require(ChromiumCustomData.decode(data)?.first { $0.key == "slack/texty" }?.value)
    let root = try #require(try JSONSerialization.jsonObject(with: Data(delta.utf8)) as? [String: Any])
    return try #require(root["ops"] as? [[String: Any]])
}

@Test func chromiumCustomDataRoundTrips() throws {
    let data = slackCustomData(slackDelta, plain: "@An please review the doc\n")
    let pairs = try #require(ChromiumCustomData.decode(data))
    #expect(pairs.map(\.key) == ["public.utf8-plain-text", "slack/texty"])
    #expect(ChromiumCustomData.encode(pairs) == data)
}

@Test func editingSlackTextKeepsMentionsBoldAndLinks() throws {
    let (store, pb, _) = makeStore()
    let custom = NSPasteboard.PasteboardType("org.chromium.web-custom-data")
    pb.clearContents()
    pb.declareTypes([.string, custom], owner: nil)
    pb.setString("@An please review the doc\n", forType: .string)
    pb.setData(slackCustomData(slackDelta, plain: "@An please review the doc\n"), forType: custom)
    store.poll()
    let item = try #require(store.items.first)
    // Kept as RTF too, for apps other than Slack.
    #expect(item.richType == "rtf")

    let shown = try #require(store.formattedText(for: item))
    #expect(shown.string == "@An please review the doc\n")
    #expect(shown.attribute(.slackMention, at: 0, effectiveRange: nil) != nil)

    // Change "review" to "check", as the editor would.
    let edited = NSMutableAttributedString(attributedString: shown)
    let range = (edited.string as NSString).range(of: "review")
    edited.replaceCharacters(in: range, with: "check")
    edited.insert(NSAttributedString(string: "!"), at: 3)
    store.updateText(item, edited)

    let saved = try #require(store.item(withID: item.id))
    #expect(saved.text == "@An! please check the doc\n")
    let newOps = try ops(in: store.pasteboardContents(for: saved))
    let mention = try #require(newOps.first)
    #expect(mention["insert"] as? String == "@An")
    #expect((mention["attributes"] as? [String: Any])?["slackmention"] != nil)
    #expect(newOps.contains { $0["insert"] as? String == "check" && ($0["attributes"] as? [String: Any])?["bold"] as? Bool == true })
    #expect(newOps.contains { ($0["attributes"] as? [String: Any])?["link"] as? String == "https://swift.org/" })
    #expect(!newOps.contains { ($0["insert"] as? String)?.hasPrefix("!") == true && $0["attributes"] != nil })
    #expect(hasLink(store.richData(for: saved)?.0, to: "https://swift.org/"))

    store.copyToPasteboard(saved)
    #expect(pb.string(forType: .string) == "@An! please check the doc\n")
    #expect(pb.data(forType: custom) != nil)
    #expect(pb.data(forType: .html) != nil)
}

// MARK: - Pinboards

@Test func pinboardClipsSurviveTrimAndClear() {
    let (store, _, _) = makeStore()
    let board = store.createPinboard(name: "Work", colorIndex: 2)
    store.insert(ClipItem(kind: .text, text: "keep"))
    store.setPinboard(store.items[0], board)
    store.historyLimit = 1
    store.insert(ClipItem(kind: .text, text: "1"))
    store.insert(ClipItem(kind: .text, text: "2"))
    #expect(store.items.map(\.text) == ["2", "keep"])

    store.clearHistory()
    #expect(store.items.map(\.text) == ["keep"])
}

@Test func deletingPinboardKeepsItsClips() {
    let (store, _, _) = makeStore()
    let board = store.createPinboard(name: "Work", colorIndex: 0)
    store.insert(ClipItem(kind: .text, text: "a"))
    store.setPinboard(store.items[0], board)
    store.deletePinboard(board)

    #expect(store.pinboards.isEmpty)
    #expect(store.items.first?.pinboardID == nil)
}

@Test func reordersClipsOnAPinboard() {
    let (store, _, dir) = makeStore()
    let board = store.createPinboard(name: "Work", colorIndex: 0)
    for text in ["a", "b", "c"] {
        store.insert(ClipItem(kind: .text, text: text))
        store.setPinboard(store.items[0], board)
    }
    var query = ClipQuery()
    query.pinboardID = board.id
    func texts(_ store: ClipStore) -> [String?] { query.apply(store.items).map(\.text) }
    #expect(texts(store) == ["c", "b", "a"])

    store.moveClip(store.items.first { $0.text == "a" }!.id, to: store.items.first { $0.text == "c" }!.id)
    #expect(texts(store) == ["a", "c", "b"])
    store.moveClip(store.items.first { $0.text == "a" }!.id, to: store.items.first { $0.text == "b" }!.id)
    #expect(texts(store) == ["c", "b", "a"])

    // A clip added later goes to the front, and the order survives a relaunch.
    store.insert(ClipItem(kind: .text, text: "d"))
    store.setPinboard(store.items[0], board)
    #expect(texts(store) == ["d", "c", "b", "a"])
    store.flush()
    #expect(texts(ClipStore(directory: dir, pasteboard: NSPasteboard(name: .init(UUID().uuidString)))) == ["d", "c", "b", "a"])
    // History is still newest first.
    #expect(ClipQuery().apply(store.items).map(\.text) == ["d", "c", "b", "a"])
}

@Test func reordersPinboards() {
    let (store, _, _) = makeStore()
    let a = store.createPinboard(name: "A", colorIndex: 0)
    store.createPinboard(name: "B", colorIndex: 1)
    let c = store.createPinboard(name: "C", colorIndex: 2)
    store.movePinboard(c.id, to: 0)
    #expect(store.pinboards.map(\.name) == ["C", "A", "B"])
    store.movePinboard(c.id, to: 2)
    #expect(store.pinboards.map(\.name) == ["A", "B", "C"])
    store.movePinboard(a.id, to: 1)
    #expect(store.pinboards.map(\.name) == ["B", "A", "C"])
    // New pinboards go at the end.
    store.createPinboard(name: "D", colorIndex: 3)
    #expect(store.pinboards.map(\.name) == ["B", "A", "C", "D"])
}

@Test func duplicateKeepsIdentityTitleAndBoard() {
    let (store, _, _) = makeStore()
    let board = store.createPinboard(name: "Work", colorIndex: 0)
    store.insert(ClipItem(kind: .text, text: "a"))
    let id = store.items[0].id
    store.setTitle(store.items[0], "Greeting")
    store.setPinboard(store.items[0], board)
    store.insert(ClipItem(kind: .text, text: "b"))
    store.insert(ClipItem(kind: .text, text: "a"))

    #expect(store.items[0].id == id)
    #expect(store.items[0].title == "Greeting")
    #expect(store.items[0].pinboardID == board.id)
}

@Test func persistsPinboards() {
    let (store, pb, dir) = makeStore()
    store.createPinboard(name: "Snippets", colorIndex: 5)
    store.flush()
    let reloaded = ClipStore(directory: dir, pasteboard: pb)
    #expect(reloaded.pinboards.map(\.name) == ["Snippets"])
}

// MARK: - Retention

@Test func dropsClipsOlderThanRetention() {
    let (store, _, _) = makeStore()
    var old = ClipItem(kind: .text, text: "old")
    old.date = Date().addingTimeInterval(-3 * 86_400)
    store.insert(old)
    var oldPinned = ClipItem(kind: .text, text: "old pinned")
    oldPinned.date = old.date
    oldPinned.pinned = true
    store.insert(oldPinned)
    store.insert(ClipItem(kind: .text, text: "new"))

    store.retentionMinutes = 1440
    #expect(store.items.map(\.text) == ["new", "old pinned"])
}

@Test func pinboardClipsOutliveRetention() {
    let (store, _, _) = makeStore()
    let board = store.createPinboard(name: "Work", colorIndex: 1)
    var old = ClipItem(kind: .text, text: "old on board")
    old.date = Date().addingTimeInterval(-30 * 86_400)
    store.insert(old)
    store.setPinboard(store.items[0], board)
    var stale = ClipItem(kind: .text, text: "old")
    stale.date = old.date
    store.insert(stale)

    store.retentionMinutes = 1440
    store.insert(ClipItem(kind: .text, text: "new"))
    #expect(store.items.map(\.text) == ["new", "old on board"])
}

@Test func pinboardClipsDontCountTowardTheLimit() {
    let (store, _, dir) = makeStore()
    let board = store.createPinboard(name: "Work", colorIndex: 1)
    for text in ["a", "b", "c"] {
        store.insert(ClipItem(kind: .text, text: text))
        store.setPinboard(store.items[0], board)
    }
    store.historyLimit = 2
    for text in ["1", "2", "3"] { store.insert(ClipItem(kind: .text, text: text)) }

    let kept = { (s: ClipStore) in Set(s.items.compactMap(\.text)) }
    #expect(kept(store) == ["a", "b", "c", "2", "3"])

    // Still there after a restart with a tighter limit.
    store.flush()
    let reopened = ClipStore(directory: dir, pasteboard: Scratch.pasteboard())
    reopened.historyLimit = 1
    #expect(kept(reopened) == ["a", "b", "c", "3"])
}

// MARK: - Paste stack

@Test func stackCollectsInCopyOrderAndPopsOldestFirst() {
    let (store, pb, _) = makeStore()
    store.stackMode = true
    for t in ["one", "two", "three"] {
        pb.clearContents()
        pb.setString(t, forType: .string)
        store.poll()
    }
    #expect(store.stackItems.map(\.text) == ["one", "two", "three"])
    #expect(store.popStack()?.text == "one")
    #expect(store.popStack()?.text == "two")
    #expect(store.stack.count == 1)

    store.stackMode = false
    #expect(store.stack.isEmpty)
    #expect(store.popStack() == nil)
}

@Test func stackSkipsDeletedClips() {
    let (store, _, _) = makeStore()
    store.insert(ClipItem(kind: .text, text: "a"))
    store.insert(ClipItem(kind: .text, text: "b"))
    store.addToStack(store.items[1])
    store.addToStack(store.items[0])
    store.delete(store.items[1])
    #expect(store.popStack()?.text == "b")
}

// MARK: - Query

@Test func queryMatchesAllWordsAcrossFields() {
    var item = ClipItem(kind: .text, text: "Café meeting notes", sourceName: "Notes")
    item.title = "Agenda"
    var q = ClipQuery()
    q.text = "cafe agenda"
    #expect(q.matches(item))
    q.text = "cafe budget"
    #expect(!q.matches(item))
    q.text = "notes"
    #expect(q.matches(item))
}

@Test func searchTakesDForTheVietnameseLetterToo() {
    let item = ClipItem(kind: .text, text: "Đang kiểm tra đơn hàng ở Đà Nẵng, deadline thứ Hai")
    var q = ClipQuery()
    for words in ["dang", "don hang", "da nang", "Đà Nẵng", "đơn", "DON", "kiem", "deadline", "đeadline"] {
        q.text = words
        #expect(q.matches(item), "\(words)")
    }
    q.text = "dong"
    #expect(!q.matches(item))
}

@Test func searchFollowsAClipThatChanges() {
    let index = SearchIndex()
    var item = ClipItem(kind: .text, text: "Lemonade"), q = ClipQuery()
    q.text = "lemon"
    #expect(q.apply([item], index: index).count == 1)
    item.text = "Orange juice"
    #expect(q.apply([item], index: index).isEmpty)
    item.title = "Lemons"
    #expect(q.apply([item], index: index).count == 1)
    // A file's name comes with its accents apart, typed words with theirs together.
    let file = ClipItem(kind: .file, filePaths: ["/tmp/" + "한글 Đường.txt".decomposedStringWithCanonicalMapping])
    for words in ["한글", "đường", "duong txt"] {
        q.text = words
        #expect(q.apply([file], index: index).count == 1, "\(words)")
    }
}

@Test func queryFiltersByTypeAppDateAndBoard() {
    let board = UUID()
    var a = ClipItem(kind: .link, text: "https://a.com", sourceBundleID: "com.apple.Safari")
    a.pinboardID = board
    var b = ClipItem(kind: .text, text: "b", sourceBundleID: "com.apple.Notes")
    b.date = Date().addingTimeInterval(-10 * 86_400)

    var q = ClipQuery()
    q.type = .link
    #expect(q.apply([a, b]).map(\.id) == [a.id])
    q = ClipQuery()
    q.sourceBundleID = "com.apple.Notes"
    #expect(q.apply([a, b]).map(\.id) == [b.id])
    q = ClipQuery()
    q.dateRange = .week
    #expect(q.apply([a, b]).map(\.id) == [a.id])
    q = ClipQuery()
    q.pinboardID = board
    #expect(q.apply([a, b]).map(\.id) == [a.id])
}

@Test func settingsKeepClearedShortcutsCleared() {
    let defaults = Scratch.defaults()
    let settings = AppSettings(defaults: defaults)
    #expect(settings.shelfHotKey == .openShelf)
    settings.shelfHotKey = nil
    settings.historyLimit = 1000
    let reloaded = AppSettings(defaults: defaults)
    #expect(reloaded.shelfHotKey == nil)
    #expect(reloaded.historyLimit == 1000)
    #expect(KeyCombo.openShelf.display == "⌃V")
}

// MARK: - Settings page helpers

@Test func retentionStepsSnapToNearest() {
    #expect(RetentionStep(days: 0) == .year)
    #expect(RetentionStep(days: 10) == .week)
    #expect(RetentionStep(days: 300) == .year)
    #expect(ClipAge.steps.map(ClipAge.title) == ["10 min", "1 hour", "8 hours", "Day", "Week", "2 weeks", "Month"])
}

/// A month is the longest there is. Who had longer, or forever, gets a month to pin what is old.
@Test func aLongerHistoryBecomesAMonthWithTimeToSaveWhatIsOld() {
    let later = Date().addingTimeInterval(31 * 86_400), month = ClipAge.month
    for before in [0, nil, 90, 365] as [Int?] {
        let defaults = Scratch.defaults()
        if let before { defaults.set(before, forKey: "retentionDays") }
        let first = AppSettings(defaults: defaults)
        #expect(first.retentionMinutes == month && first.retentionWasUnset == (before == nil))
        #expect(first.clipMinutes(month) == 0 && first.clipMinutes(month, now: later) == month)
        // The same after another launch; it isn't put off again.
        let again = AppSettings(defaults: defaults)
        #expect(!again.retentionWasUnset && again.clipMinutes(month) == 0 && again.clipMinutes(month, now: later) == month)
        // A choice of the user's counts at once, also while it's being made.
        #expect(again.clipMinutes(10) == 10)
        again.retentionMinutes = 10
        again.retentionMinutes = month
        #expect(again.clipMinutes(month) == month && AppSettings(defaults: defaults).clipMinutes(month) == month)
    }
    for days in [1, 7, 30] {
        let defaults = Scratch.defaults()
        defaults.set(days, forKey: "retentionDays")
        let settings = AppSettings(defaults: defaults)
        #expect(settings.retentionMinutes == days * 1440 && settings.clipMinutes(days * 1440) == days * 1440)
    }
}

@Test func chatsFromBeforeTheirLimitCountFromTheUpdate() {
    let defaults = Scratch.defaults(), settings = AppSettings(defaults: defaults), day = 86_400.0, now = Date()
    #expect(settings.aiChatDays == 30)
    let old = now.addingTimeInterval(-60 * day)
    #expect(!settings.chatIsOld(old))
    #expect(!AppSettings(defaults: defaults).chatIsOld(old, now: now.addingTimeInterval(29 * day)))
    #expect(settings.chatIsOld(old, now: now.addingTimeInterval(31 * day)))
    // Used since: from then.
    #expect(!settings.chatIsOld(now.addingTimeInterval(10 * day), now: now.addingTimeInterval(31 * day)))
    settings.aiChatDays = 7
    #expect(settings.chatIsOld(old) && !settings.chatIsOld(now.addingTimeInterval(-6 * day)))
}

@Test func resetShortcutsRestoresDefaults() {
    let settings = AppSettings(defaults: Scratch.defaults())
    settings.shelfHotKey = nil
    settings.nextPinboardKey = nil
    settings.quickPasteModifier = .option
    settings.resetShortcuts()
    #expect(settings.shelfHotKey == .openShelf)
    #expect(settings.nextPinboardKey == .nextPinboard)
    #expect(settings.quickPasteModifier == .command)
}

@Test func thePauseKeyTakesNoKeyInUse() {
    let defaults = Scratch.defaults()
    #expect(AppSettings(defaults: defaults).pauseHotKey == .pauseSaving)
    AppSettings(defaults: defaults).editHotKey = .pauseSaving
    #expect(AppSettings(defaults: defaults).pauseHotKey == nil && AppSettings(defaults: defaults).editHotKey == .pauseSaving)
}

@Test func addsTypedTextClips() {
    let (store, _, _) = makeStore()
    #expect(store.addText("   ") == nil)
    let item = store.addText("#00FF00", title: "Green")
    #expect(item?.kind == .color)
    #expect(store.items.first?.title == "Green")
}

@Test func transientAndConcealedSkippingCanBeTurnedOff() {
    let (store, pb, _) = makeStore()
    pb.clearContents()
    pb.declareTypes([.string, .init("org.nspasteboard.TransientType")], owner: nil)
    pb.setString("temp", forType: .string)
    store.poll()
    #expect(store.items.isEmpty)

    store.skipTransient = false
    pb.clearContents()
    pb.declareTypes([.string, .init("org.nspasteboard.AutoGeneratedType")], owner: nil)
    pb.setString("generated", forType: .string)
    store.poll()
    #expect(store.items.map(\.text) == ["generated"])

    store.skipConcealed = false
    pb.clearContents()
    pb.declareTypes([.string, .init("org.nspasteboard.ConcealedType")], owner: nil)
    pb.setString("secret", forType: .string)
    store.poll()
    #expect(store.items.first?.text == "secret")
}

@Test func severalClipsPasteTogetherInTheirOrder() {
    let (store, pb, _) = makeStore()
    for text in ["one", "two", "three"] {
        pb.clearContents()
        pb.setString(text, forType: .string)
        store.poll()
    }
    // Newest first: three, two, one.
    let picked = [store.items[2], store.items[0]]
    store.copyToPasteboard(picked)
    #expect(pb.string(forType: .string) == "one\nthree")
    #expect(store.items.map(\.text) == ["one", "three", "two"])
    store.poll()
    #expect(store.items.count == 3)

    // Images can't join text, so each clip goes as its own pasteboard item; as plain text they join.
    var image = ClipItem(kind: .image)
    image.ocrText = "text in image"
    store.copyToPasteboard([store.items[0], image], plainText: true)
    #expect(pb.string(forType: .string) == "one\ntext in image")
}

/// Pictures next to each other go in one ⌘V, and the texts around them in their place.
@Test func aMixOfTextsAndPicturesIsPastedInParts() throws {
    let (store, pb, _) = makeStore()
    let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
    let first = try #require(store.addImage(png)), second = try #require(store.addImage(png))
    let one = ClipItem(kind: .text, text: "one"), two = ClipItem(kind: .text, text: "two")
    let steps = ClipStore.pasteSteps([one, two, first, second, one])
    #expect(steps.map { $0.map(\.id) } == [[one.id, two.id], [first.id, second.id], [one.id]])
    // Texts alone, or files alone, still go in one.
    #expect(ClipStore.pasteSteps([one, two]).count == 1)
    #expect(ClipStore.pasteSteps([ClipItem(kind: .file, filePaths: ["/a.pdf"]), ClipItem(kind: .file, filePaths: ["/b.pdf"])]).count == 1)
    var read = first
    read.ocrText = "words"
    #expect(ClipStore.pasteSteps([one, read], plainText: true).count == 1)

    // As a picture pasted alone: no file beside it, and the history stays in its order.
    let order = store.items.map(\.id)
    store.putOnPasteboard([first])
    #expect(pb.pasteboardItems?.count == 1)
    #expect(pb.data(forType: .png) == png)
    #expect(pb.string(forType: .fileURL) == nil)
    #expect(store.items.map(\.id) == order)
    store.putOnPasteboard(steps[0])
    #expect(pb.string(forType: .string) == "one\ntwo")
    store.poll()
    #expect(store.items.map(\.id) == order)
}

@Test func severalClipsAreDeletedAtOnce() {
    let (store, pb, _) = makeStore()
    for text in ["a", "b", "c", "d"] {
        pb.clearContents()
        pb.setString(text, forType: .string)
        store.poll()
    }
    store.addToStack(store.items[0])
    store.delete([store.items[0], store.items[2]])
    #expect(store.items.map(\.text) == ["c", "a"])
    #expect(store.stack.isEmpty)
}

@Test func aDeletedClipComesBackWhereItWas() throws {
    let (store, _, dir) = makeStore()
    let board = store.createPinboard(name: "Work", colorIndex: 0)
    store.insert(ClipItem(kind: .text, text: "a"))
    let png = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?.representation(using: .png, properties: [:]))
    let picture = try #require(store.addImage(png, title: "Chart"))
    store.setPinboard(picture, board)
    store.insert(ClipItem(kind: .text, text: "b"))
    store.stackMode = true
    store.addToStack(store.items[2])
    store.addToStack(store.items[1])
    let before = store.items, stack = store.stack, file = try #require(store.imageURL(for: picture))

    store.deleteForNow([before[0]])
    store.deleteForNow([before[1], before[2]])
    #expect(store.items.isEmpty && store.stack.isEmpty && !FileManager.default.fileExists(atPath: file.path))
    // The last deleted come back first.
    #expect(store.undoDelete().map(\.id) == [before[1].id, before[2].id])
    #expect(store.canUndoDelete)
    store.undoDelete()
    #expect(store.items == before && store.stack == stack && FileManager.default.fileExists(atPath: file.path))
    #expect(!store.canUndoDelete && store.undoDelete().isEmpty)

    // Quitting ends it, and leaves no file behind.
    store.deleteForNow([before[1]])
    store.flush()
    #expect(!store.canUndoDelete && !FileManager.default.fileExists(atPath: dir.appendingPathComponent("deleted").path))
}

@Test func undoingADeletionOfAClipCopiedAgainKeepsOne() {
    let (store, _, _) = makeStore()
    store.insert(ClipItem(kind: .text, text: "a"))
    store.setTitle(store.items[0], "Mine")
    let old = store.items[0].id
    store.deleteForNow([store.items[0]])
    store.insert(ClipItem(kind: .text, text: "a"))
    store.undoDelete()
    #expect(store.items.map(\.id) == [old] && store.items[0].title == "Mine")
    // Cleared history doesn't come back.
    store.deleteForNow([store.items[0]])
    store.clearHistory()
    #expect(!store.canUndoDelete)
}

@Test func anUnreadableClipDoesNotLoseTheHistory() throws {
    let (store, pb, dir) = makeStore()
    store.insert(ClipItem(kind: .text, text: "keep me"))
    store.flush()
    let url = dir.appendingPathComponent("history.json")
    // One entry a later version wrote in a way this one can't read.
    let saved = try #require(Vault.shared.read(url))
    var list = try #require(JSONSerialization.jsonObject(with: saved) as? [Any])
    list.append(["kind": "hologram"])
    try JSONSerialization.data(withJSONObject: list).write(to: url)
    let reloaded = ClipStore(directory: dir, pasteboard: pb)
    #expect(reloaded.items.map(\.text) == ["keep me"])
    // The file as it was is kept, before a save writes over it.
    let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".bak") }
    #expect(backups.count == 1)
    // A file that isn't a list at all doesn't take the history down with it either.
    try Data("not json".utf8).write(to: url)
    #expect(ClipStore(directory: dir, pasteboard: pb).items.isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".bak") }.count >= 1)
}

/// Hands over its data only from the given request on, as an app does that is still fetching it.
private final class SlowProvider: NSObject, NSPasteboardItemDataProvider {
    let data: Data
    let after: Int
    var requests = 0
    init(_ data: Data, after: Int) { self.data = data; self.after = after }
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        requests += 1
        if requests >= after { item.setData(data, forType: type) }
    }
}

private func samplePicture(_ type: NSBitmapImageRep.FileType) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    return rep.representation(using: type, properties: [:])!
}

func waitUntil(_ timeout: Double = 3, _ done: () -> Bool) async {
    let end = Date().addingTimeInterval(timeout)
    while !done(), Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
}

@Test func keepsPicturesInOtherFormatsAsPNG() async {
    let (store, pb, _) = makeStore()
    pb.clearContents()
    pb.setData(samplePicture(.jpeg), forType: .init("public.jpeg"))
    store.poll()
    await waitUntil { !store.items.isEmpty }
    #expect(store.items.count == 1)
    #expect(store.items.first?.kind == .image)
    #expect(store.items.first.flatMap { store.image(for: $0) } != nil)
}

@Test func retriesAnImageWhoseDataArrivesLate() async {
    ClipStore.retryInterval = 0.02
    defer { ClipStore.retryInterval = 0.3 }
    let (store, pb, _) = makeStore()
    // The type is announced first and the data follows, with no new change of the clipboard.
    pb.declareTypes([.png], owner: nil)
    store.poll()
    #expect(store.items.isEmpty)
    try? await Task.sleep(nanoseconds: 100_000_000)
    pb.setData(samplePicture(.png), forType: .png)
    await waitUntil { !store.items.isEmpty }
    #expect(store.items.count == 1)
}

@Test func notesACopyThatNeverTurnsUp() async {
    ClipStore.retryInterval = 0.01
    defer { ClipStore.retryInterval = 0.3 }
    let (store, pb, _) = makeStore()
    let item = NSPasteboardItem()
    item.setDataProvider(SlowProvider(Data(), after: Int.max), forTypes: [.png])
    pb.clearContents()
    pb.writeObjects([item])
    store.poll()
    await waitUntil(5) { FileManager.default.fileExists(atPath: store.captureLog.path) }
    let log = (try? String(contentsOf: store.captureLog, encoding: .utf8)) ?? ""
    #expect(store.items.isEmpty)
    #expect(log.contains("public.png"))
}

@Test func imageWithSpotlightsKeepsItsUndimmedPicture() throws {
    let (store, _, _) = makeStore()
    let area = CGRect(x: 5, y: 5, width: 20, height: 10)
    let item = try #require(store.addImage(Data([1]), base: Data([2]), spotlights: [area]))
    #expect(item.spotlights == [area])
    let base = try #require(store.editableURL(for: item))
    #expect(Vault.shared.read(base) == Data([2]))
    store.delete(item)
    #expect(!FileManager.default.fileExists(atPath: base.path))
    // Without spotlights the edit starts from the saved picture itself.
    let plain = try #require(store.addImage(Data([3])))
    #expect(plain.spotlightBase == nil)
}

/// Copying the same file again and again leaves clips that share files (A, A+B, A+B+C); pasting
/// or dragging them together must not send A three times.
@Test func pastingSeveralFileClipsSendsEachFileOnce() throws {
    let (store, pb, _) = makeStore()
    let a = ClipItem(kind: .file, filePaths: ["/tmp/pc-a.txt"])
    let ab = ClipItem(kind: .file, filePaths: ["/tmp/pc-a.txt", "/tmp/pc-b.txt"])
    let abc = ClipItem(kind: .file, filePaths: ["/tmp/pc-a.txt", "/tmp/pc-b.txt", "/tmp/pc-c.txt"])
    store.copyToPasteboard([a, ab, abc])

    let urls = try #require(pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL])
    #expect(urls.map(\.lastPathComponent) == ["pc-a.txt", "pc-b.txt", "pc-c.txt"])
}

private func copyFiles(_ names: [String], to pb: NSPasteboard, store: ClipStore) {
    pb.clearContents()
    pb.writeObjects(names.map { URL(fileURLWithPath: "/tmp/pc-\($0).txt") as NSURL })
    store.poll()
}

@Test func copyingFilesAgainShowsThemFirst() {
    let (store, pb, _) = makeStore()
    copyFiles(["a"], to: pb, store: store)
    copyFiles(["b"], to: pb, store: store)
    copyFiles(["a", "b", "c"], to: pb, store: store)

    #expect(store.items.first?.filePaths?.map { ($0 as NSString).lastPathComponent } == ["pc-a.txt", "pc-b.txt", "pc-c.txt"])
    #expect(store.items.count == 3)
}

@Test func aPictureIsCopiedAsItsFileWithATIFFOnRequest() throws {
    let pasteboard = Scratch.pasteboard()
    let store = ClipStore(directory: Scratch.folder(), pasteboard: pasteboard)
    let png = samplePicture(.png)
    let item = try #require(store.addImage(png))
    store.copyToPasteboard(item)
    #expect(pasteboard.data(forType: .png) == png)
    let tiff = try #require(pasteboard.data(forType: .tiff))
    #expect(NSImage(data: tiff) != nil)
    // Its own copy isn't captured again as a new clip.
    store.poll()
    #expect(store.items.count == 1)
    #expect(pasteboard.canReadObject(forClasses: [NSImage.self]))
}

@Test func aClipThatMovesIsNeverSeenAsGone() throws {
    let (store, pb, _) = makeStore()
    let first = try #require(store.addText("first")), second = try #require(store.addText("second"))
    var missing = 0
    let watching = store.$items.sink { items in
        if !items.contains(where: { $0.id == first.id }) || !items.contains(where: { $0.id == second.id }) { missing += 1 }
    }
    // Copied again as it is, copied back from the shelf, and pasted with another.
    pb.clearContents()
    pb.setString("first", forType: .string)
    store.poll()
    store.copyToPasteboard(second)
    store.copyToPasteboard([first, second])
    watching.cancel()
    #expect(missing == 0)
    #expect(store.items.map(\.text) == ["first", "second"])
}

@Test @MainActor func anAnswerKeepsItsLookOnTheWayToAnotherApp() throws {
    let (store, pb, _) = makeStore()
    let copy = AnswerCopy("The gist.\n- **Rent:** four\n\n| A | B |\n|---|---|\n| 1 | 2 |", markdown: true)
    let clip = try #require(store.addText(copy.plain, source: "AI", html: copy.html))
    store.copyToPasteboard(clip)
    let html = try #require(pb.data(forType: .html))
    #expect(pb.string(forType: .string) == copy.plain && html == Data((copy.html ?? "").utf8) && clip.hasFormatting)
    // As TextEdit, Mail or Pages read it.
    let read = try #require(NSAttributedString(html: html, documentAttributes: nil))
    let rent = (read.string as NSString).range(of: "Rent:")
    let font = try #require(read.attribute(.font, at: rent.location, effectiveRange: nil) as? NSFont)
    let cell = (read.string as NSString).range(of: "2")
    let style = try #require(read.attribute(.paragraphStyle, at: cell.location, effectiveRange: nil) as? NSParagraphStyle)
    #expect(font.fontDescriptor.symbolicTraits.contains(.bold) && style.textBlocks.first is NSTextTableBlock)
    // Pasted as plain text, only its words.
    store.copyToPasteboard(clip, plainText: true)
    #expect(pb.data(forType: .html) == nil)
    store.copyWithoutSaving("words")
    #expect(pb.data(forType: .html) == nil && pb.string(forType: .string) == "words")
}

@Test func severalPicturesGoTogetherAsFiles() throws {
    let (store, pb, _) = makeStore()
    let png = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?.representation(using: .png, properties: [:]))
    let a = try #require(store.addImage(png)), b = try #require(store.addImage(png)), words = try #require(store.addText("between"))
    #expect(ClipStore.pasteSteps([a, b, a]).map(\.count) == [3])
    #expect(ClipStore.pasteSteps([a, b, words, a]).map(\.count) == [2, 1, 1])
    // The same whether pasted (Return) or copied (⌘C), also when plain text finds no words in them.
    store.copyToPasteboard([a, b], plainText: true)
    #expect(pb.pasteboardItems?.count == 2 && pb.types?.contains(.png) == false)
    store.copyToPasteboard([a, b])
    let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL]
    #expect(urls?.map(\.lastPathComponent) == [a.imageFile, b.imageFile].compactMap { $0 } && pb.types?.contains(.png) == false && pb.types?.contains(.tiff) == false)
    // One alone stays a picture.
    store.putOnPasteboard([a])
    #expect(pb.types?.contains(.png) == true)
    // None of it is captured as a new clip.
    let count = store.items.count
    store.poll()
    #expect(store.items.count == count)
}

/// Everything is on to start with; what is turned off has no shortcut, and has it back when it's turned on again.
@Test func featuresCanBeTurnedOff() {
    let defaults = Scratch.defaults(), settings = AppSettings(defaults: defaults)
    #expect(settings.stackEnabled && settings.captureEnabled && settings.floatEnabled && settings.translationEnabled && settings.aiEnabled && settings.timerEnabled && settings.notesEnabled)
    #expect(settings.activeTranslateScreenKey == .translateScreen && settings.activeFloatKey == .floatImage)
    settings.screenshotAction = .float
    settings.translationEnabled = false
    settings.floatEnabled = false
    #expect(settings.activeTranslateKey == nil && settings.activeTranslateScreenKey == nil && settings.activeFloatKey == nil && settings.activeCaptureKey == .captureArea)
    #expect(settings.activeScreenshotAction == .offer && settings.screenshotAction == .float)
    let again = AppSettings(defaults: defaults)
    #expect(!again.translationEnabled && !again.floatEnabled && again.captureEnabled)
    again.translationEnabled = true
    #expect(again.activeTranslateKey == .translate)
    again.captureEnabled = false
    #expect(again.activeCaptureKey == nil && again.activeCaptureTextKey == nil && again.activeTranslateScreenKey == nil)
}

/// New here: one shortcut for the screen. Who used the others before keeps them.
@Test func aNewUserHasOneShortcutForTheScreen() {
    let defaults = Scratch.defaults(), settings = AppSettings(defaults: defaults)
    #expect(settings.retentionWasUnset)
    settings.startFresh()
    let again = AppSettings(defaults: defaults)
    #expect(again.captureTextHotKey == nil && again.translateScreenHotKey == nil && again.screenshotHotKey == .captureArea && !again.retentionWasUnset)
    #expect(AppSettings(defaults: Scratch.defaults()).captureTextHotKey == .captureText)
}

@Test func aSaveThatFailsIsTriedAgain() throws {
    let folder = Scratch.folder()
    let store = ClipStore(directory: folder, pasteboard: Scratch.pasteboard())
    let history = folder.appendingPathComponent("history.json")
    // A folder in the file's place: writing it fails.
    try FileManager.default.createDirectory(at: history.appendingPathComponent("in-the-way"), withIntermediateDirectories: true)
    store.addText("Buy milk")
    store.flush()
    try FileManager.default.removeItem(at: history)
    store.flush()
    #expect(ClipStore(directory: folder, pasteboard: Scratch.pasteboard()).items.map(\.text) == ["Buy milk"])
}
