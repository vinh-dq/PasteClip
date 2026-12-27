import Foundation
import Testing
@testable import PasteClipCore

private func hint(_ text: String) -> AIAction? { ClipHint.of(text, languages: ["vi", "en", "ja", "zh-Hans"])?.action }

@Test func anErrorIsToldFromWordsAboutOne() {
    for error in [
        "Traceback (most recent call last):\n  File \"stand.py\", line 4, in <module>\n    cups[9]\nIndexError: list index out of range",
        "Uncaught TypeError: Cannot read properties of undefined (reading 'price')\n    at total (cart.js:14:22)",
        "2026-05-04 09:12:01 ERROR could not open the drawer",
        "Stand.swift:12:5: error: cannot find 'lemon' in scope",
        "npm ERR! missing script: start",
        "Error: listen EADDRINUSE: address already in use :::3000",
        "Request failed with status code 500",
        "java.lang.NullPointerException\n\tat com.example.Stand.open(Stand.java:20)",
        "zsh: command not found: lemonade",
        "fatal: not a git repository (or any of the parent directories): .git",
    ] { #expect(hint(error) == .findCause, "\(error)") }
    for other in [
        "There was an error in the order, so we made a new one for you.", "Hôm nay quầy đóng cửa sớm vì trời mưa.", "Lỗi hôm qua đã sửa xong, không cần làm gì thêm.",
        "An error: I wrote Tuesday, but the market is on Wednesday.", "Room 404 is on the fourth floor.",
    ] { #expect(hint(other) != .findCause, "\(other)") }
    #expect(ClipHint.ofPicture(reading: "Oops\nHTTP 502 Bad Gateway")?.action == .findCause && ClipHint.ofPicture(reading: "Menu\nLemonade 3.50") == nil)
}

@Test func dataCodeAndMessagesAreTold() {
    #expect(hint("name\tprice\nlemon\t3\ncup\t1") == .table && hint("name,price,left\nlemon,3,20\ncup,1,80") == .table)
    #expect(hint("[{\"name\": \"lemon\", \"price\": 3}, {\"name\": \"cup\", \"price\": 1}]") == .table)
    #expect(hint("func total() -> Int {\n    let cups = 3\n    return cups * 2\n}") == .explain)
    #expect(hint("SELECT name FROM drinks\nWHERE price < 4;") == .explain)
    for message in ["Hi Sam,\nthe new cups are here. Shall we meet at nine?", "Chào chị, bên em gửi báo giá cho quầy nước ạ.", "Anh ơi, mai mấy giờ mình họp?", "Chị Lan ơi, ly mới về rồi", "お世話になっております。見積もりの件です。",
                    "The cups are here. Could you please sign for them? Thanks in advance"] { #expect(hint(message) == .reply, "\(message)") }
    // Lines of a list have commas too, and a story isn't a letter.
    #expect(hint("sữa, đường, chanh\ntrà, đá, ống hút\nly, nắp, khăn giấy") != .table)
    #expect(hint("Mua thêm ly, sơn lại bảng hiệu và hỏi về tủ đông thứ hai.") == nil)
}

@Test func aLongTextOrAnotherLanguageIsTold() {
    #expect(hint(String(repeating: "Quầy nước mở cửa lúc chín giờ và bán hết chanh trước trưa. ", count: 40)) == .summarize)
    #expect(ClipHint.of("The market opens at nine and closes when the lemons are gone.", languages: ["vi", "en"]) == ClipHint(.translate, "it’s in English"))
    #expect(ClipHint.of("The market opens at nine and closes when the lemons are gone.", languages: ["en", "vi"]) == nil)
    #expect(hint("4521") == nil && hint("ok") == nil && hint("") == nil)
}

@Test func aHugeTextIsToldAtOnce() {
    let log = String(repeating: "12:00:01 INFO opened the stand, sold a cup (3.50) at the window; all fine\n", count: 30_000), start = Date()
    _ = hint(log)
    #expect(hint(log + "KeyError: 'lemon'") == .findCause)
    print("two hints for \(log.utf8.count) bytes: \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    #expect(Date().timeIntervalSince(start) < 0.6)
}

@Test func aTextWithoutSpacesIsToldAtOnceToo() {
    // The panel waits for it: these held it up for up to three seconds.
    for (name, text) in [("Japanese", String(repeating: "お店は九時に開きます。レモンは昼前に売り切れました。", count: 400)), ("base64", String(repeating: "aGVsbG8gd29ybGQrYWJjZGVm", count: 400)),
                         ("dotted", String(repeating: "a.ba.b", count: 2000)), ("JSON", "{" + String(repeating: "\"cup\":{\"left\":12,\"at\":\"10:20:30\"},", count: 300) + "\"a\":1}"),
                         ("colons", String(repeating: "1:2:", count: 2500)), ("greeting", "Hi " + String(repeating: "ab ", count: 3000))] {
        let start = Date()
        _ = hint(text)
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        print("HINT \(name) \(ms) ms")
        #expect(ms < 250, "\(name)")
    }
    #expect(hint("Stand.swift:12:5: error: no lemon") == .findCause)
}

@Test func aTextWaitingInTheChatIsOfferedWhatFitsFirst() {
    let asks = AISuggestion.waitingText("Hi Sam,\nthe new cups are here. Shall we meet at nine?", languages: ["vi", "en"])
    #expect(asks.map(\.title) == ["Reply", "Summarize", "Explain", "Key points", "Translate"] && asks.last?.language == "vi")
    #expect(AISuggestion.waitingText("Mai mình họp ở quầy lúc chín giờ sáng.", languages: ["vi", "en"]).map(\.title) == ["Summarize", "Explain", "Key points", "Translate"])
}

@Test func signsInALineAreReadOnce() {
    func looks(_ line: String) -> [String] {
        AnswerSpan.all(in: line).map { ($0.isBold ? "b" : "") + ($0.isItalic ? "i" : "") + ($0.isStruck ? "s" : "") + ($0.isCode ? "c" : "") + ($0.address.map { "<\($0)>" } ?? "") + ":" + $0.text }
    }
    #expect(looks("Take **two *big* cups** and `ls *a*`") == [":Take ", "b:two ", "bi:big", "b: cups", ": and ", "c:ls *a*"])
    #expect(looks("See [the **menu**](https://example.com/a_(b)).") == [":See ", "<https://example.com/a_(b)>:the ", "b<https://example.com/a_(b)>:menu", ":."])
    #expect(looks("(at https://example.com/x?y=1).") == [":(at ", "<https://example.com/x?y=1>:https://example.com/x?y=1", ":)."])
    #expect(looks("~~old~~ ***new***") == ["s:old", ": ", "bi:new"])
    // Not signs, or not a place to send anyone.
    for plain in ["2 * 3 * 4", "5*3*2", "*.txt and *.md", "snake_case_name", "* a", "[ ] x", "[run](javascript:alert)", "[key](file:///etc/hosts)", "a [1] b (2)"] { #expect(looks(plain) == [":" + plain], "\(plain)") }
    #expect(AnswerBlock.bare("**A** [menu](https://example.com/m), *soon*, https://example.com") == "A menu (https://example.com/m), soon, https://example.com")
    #expect(AnswerBlock.bare("[the **left** `hook`](https://example.com/x)!") == "the left hook (https://example.com/x)!")
    #expect(looks("詳細はhttps://example.com/aをご覧ください") == [":詳細は", "<https://example.com/a>:https://example.com/a", ":をご覧ください"])
    #expect(AnswerCopy("See [menu](https://example.com/?a=1&b=2) *now*", markdown: true).html?.contains("<a href=\"https://example.com/?a=1&amp;b=2\">menu</a> <i>now</i>") == true)
}

@Test func aQuestionIsAnsweredInItsForm() {
    let day = Date(timeIntervalSince1970: 1_778_000_000)
    let chat = AIPromptText.chat(now: day)
    #expect(chat.contains("Today is ") && chat.contains(", May ") && chat.contains(" 2026"))
    #expect(chat.contains("yes or no") && chat.contains("never in LaTeX") && !AIPromptText.chat(small: true).contains("yes or no"))
    var weeks = Calendar(identifier: .gregorian)
    (weeks.firstWeekday, weeks.timeZone) = (2, TimeZone(identifier: "Asia/Ho_Chi_Minh")!)
    let sunday = Date(timeIntervalSince1970: 1_772_960_400)
    #expect(AIPromptText.today(sunday, calendar: weeks).hasPrefix("Today is Sunday, March 8, 2026. Next week is from Monday, March 9, 2026 to Sunday, March 15, 2026."))
    weeks.firstWeekday = 1
    #expect(AIPromptText.today(sunday, calendar: weeks).contains("from Sunday, March 15, 2026 to Saturday, March 21, 2026"))
    // What is made of a clip has a form already, and needs no date.
    #expect(!AIPromptText.instructions(language: "vi", look: .laidOut).contains("yes or no") && !AIPromptText.instructions(language: "vi").contains("Today"))
    #expect(AIPromptText.instructions(language: "vi", look: .byRequest).contains("yes or no"))
    print("CHAT PROMPT \(chat.count) letters")
}
