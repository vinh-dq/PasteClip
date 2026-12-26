import Foundation
import Testing
@testable import PasteClipCore

@Test func whatChangesATextIsNotAmongWhatIsAskedAboutIt() {
    let asks = AIAction.all(for: .selection)
    #expect(!asks.contains(.rewrite) && !asks.contains(.fixGrammar) && asks.count == 6)
    // A clip in the shelf has no place to be replaced in: it keeps them all.
    #expect(AIAction.all(for: .text).contains(.rewrite) && AIAction.all(for: .text).contains(.fixGrammar))
}

@Test func editsAreRememberedByTheirID() {
    for edit in TextEdit.readyMade + [.translate("ja"), .translate("zh-Hans")] { #expect(edit.id.flatMap(TextEdit.init(id:)) == edit) }
    #expect(TextEdit.custom("add a greeting").id == nil && TextEdit(id: "to-") == nil && TextEdit(id: "x") == nil)
    let defaults = Scratch.defaults(), settings = AppSettings(defaults: defaults)
    #expect(settings.lastEdit == .fix && settings.writingStyle.isEmpty && settings.editHotKey == nil)
    settings.lastEdit = .translate("ja")
    settings.writingStyle = "Short."
    settings.editHotKey = .newNote
    var again = AppSettings(defaults: defaults)
    #expect(again.lastEdit == .translate("ja") && again.writingStyle == "Short." && again.editHotKey == .newNote)
    again.resetShortcuts()
    again = AppSettings(defaults: defaults)
    #expect(again.editHotKey == nil)
}

@Test func aResultKeepsTheSpaceSelectedAroundTheText() {
    #expect(TextEdit.fitted("Hello there.", to: "  helo there\n") == "  Hello there.\n")
    #expect(TextEdit.fitted("\nHello\nthere\n\n", to: "helo\nthere") == "Hello\nthere")
    #expect(TextEdit.fitted("Xin chào", to: "\n\nxin chao \n") == "\n\nXin chào \n")
    #expect(TextEdit.fitted("a", to: "") == "a" && TextEdit.fitted("", to: " a ") == "")
}

@Test func quotationMarksAndFencesAModelAddsAreTakenOff() {
    #expect(TextEdit.fitted("\"Hello there.\"", to: "helo there") == "Hello there.")
    #expect(TextEdit.fitted("“Hello.”", to: "helo") == "Hello.")
    #expect(TextEdit.fitted("```\nlet a = 1\n```", to: "let a=1") == "let a = 1")
    #expect(TextEdit.fitted("**Shopping:**\n- eggs", to: "Shopping:\n- egs") == "Shopping:\n- eggs" && TextEdit.fitted("**Shopping:**", to: "**Shoping:**") == "**Shopping:**")
    // The user's own stay.
    #expect(TextEdit.fitted("\"Hello.\"", to: "\"helo\"") == "\"Hello.\"")
    #expect(TextEdit.fitted("“One” and “two”", to: "one and two") == "“One” and “two”")
    #expect(TextEdit.fitted("```\na\n```", to: "```\nb\n```") == "```\na\n```")
}

@Test func aResultThatLostMostOfTheTextIsNotTrusted() {
    let text = String(repeating: "The pool is closed on Tuesday. ", count: 10)
    #expect(TextEdit.fix.isPlausible(text + "!", for: text) && !TextEdit.fix.isPlausible("The pool is closed.", for: text))
    #expect(!TextEdit.rewrite.isPlausible(String(repeating: text, count: 4), for: text) && !TextEdit.natural.isPlausible("Sorry, I can't do that.", for: text))
    #expect(TextEdit.shorter.isPlausible("The pool is closed on Tuesday, as said ten times over.", for: text) && !TextEdit.shorter.isPlausible(text + text, for: text))
    #expect(TextEdit.rewrite.isPlausible("Repairs on 12/3, for 3.200.000", for: "fixing it 12/3 cost 3.200.000") && !TextEdit.natural.isPlausible("The repair is on 12/3.", for: "fix on 12/3 at 10:30"))
    #expect(TextEdit.translate("zh-Hans").isPlausible(String(repeating: "星期二泳池关闭。", count: 10), for: text) && !TextEdit.translate("en").isPlausible("OK", for: text))
    // Short ones vary, and what the user asked for in words is theirs.
    #expect(TextEdit.natural.isPlausible("Thank you very much for your kind help.", for: "thx!") && TextEdit.custom("one word").isPlausible("Pool", for: text))
}

@Test func windowsLineEndsStayAsTheyWere() {
    #expect(TextEdit.fitted("One\ntwo", to: "one\r\ntwo\r\n") == "One\r\ntwo\r\n" && TextEdit.fitted("One\r\ntwo", to: "one\ntwo") == "One\ntwo")
}

@Test func aLongTextThatLostItsEndIsNotTrusted() {
    let text = (0..<200).map { "Sentence number \($0) says something." }.joined(separator: " ")
    #expect(TextEdit.fix.isPlausible(text, for: text) && !TextEdit.fix.isPlausible(String(text.prefix(text.count * 6 / 10)), for: text))
    #expect(!TextEdit.natural.isPlausible(String(repeating: "Here is what I think about it. ", count: 20), for: "What do you think?") && !TextEdit.rewrite.isPlausible("", for: "ok"))
}

@Test func correctingATextChangesOnlySomeOfItsLetters() {
    for (old, new) in [("helo", "hello"), ("the libary closs at 5", "The library closes at 5."), ("cam on ban nhieu", "Cảm ơn bạn nhiều"), ("em gữi lại lịch, hồ đóng cữa", "em gửi lại lịch, hồ đóng cửa"), ("i", "I")] {
        #expect(TextEdit.isClose(new, to: old), "\(old)")
    }
    for (old, new) in [("Hi Lan,", "Chào Lan,"), ("Good morning", "Chào buổi sáng"), ("a b", "There is nothing to correct in this text.")] { #expect(!TextEdit.isClose(new, to: old), "\(old)") }
    let long = (0..<300).map { "word\($0) is hre" }.joined(separator: " ")
    let began = Date()
    #expect(TextEdit.isClose(long.replacingOccurrences(of: "hre", with: "here"), to: long) && !TextEdit.isClose(String(repeating: "something else entirely ", count: 300), to: long))
    #expect(Date().timeIntervalSince(began) < 5)
}

@Test func aFewWordsAreNotTakenForTheWrongLanguage() {
    let known = ["vi", "en", "ja"]
    #expect(AILanguage.sure("Hi Lan,", known: known) == nil && AILanguage.sure("Dear Lan", known: known) == nil)
    #expect(AILanguage.sure("Xin chào", known: known) == "vi" && AILanguage.sure("はい", known: known) == "ja")
    #expect(AILanguage.sure("Fix bug login trên staging, deploy xong báo team QC", known: known) == "vi")
}

@Test func vietnameseWithoutAccentsIsKnown() {
    for text in ["cam on ban nhieu, hen gap lai thu 6", "em gui lai lich hop tuan sau nhe chi", "hom nay troi dep qua di choi khong"] { #expect(AILanguage.of(text, known: ["vi", "en"]) == "vi", "\(text)") }
    for text in ["can you come to the pool at 7", "He can not go on then", "Thanks for the update", "Let me know when the build is done", "saya mau pergi ke toko", "Do not run", "I am on it"] {
        #expect(AILanguage.of(text, known: ["vi", "en"]) != "vi", "\(text)")
    }
    #expect(AILanguage.of("cam on ban nhieu, hen gap lai", known: ["en", "ja"]) != "vi")
}

@Test func theWritingStyleGoesOnlyWhereItIsMeantTo() {
    let style = "Short sentences. No emoji."
    // Told with the instructions: in the request it ended up in the text.
    for edit in TextEdit.readyMade { #expect(!edit.request.contains(style)) }
    #expect(AIPromptText.style(style).contains(style))
    #expect(AIPromptText.style("  \n").isEmpty && AIPromptText.style(String(repeating: "a", count: 50_000)).count < 6000)
    #expect(TextEdit(id: "formal") == nil && TextEdit.readyMade.contains(.natural))
    #expect(WritingStyle.adding("Friendly", to: "") == "Friendly." && WritingStyle.adding("No emoji", to: "Friendly.") == "Friendly. No emoji.")
    #expect(WritingStyle.adding("No emoji", to: "Friendly") == "Friendly. No emoji." && WritingStyle.adding("friendly", to: "Friendly.") == "Friendly.")
}

@Test func languagesAreNamedAsTheirSpeakersWriteThem() {
    #expect(["vi", "en", "ja", "zh-Hans", "zh-Hant", "fr"].map(Translator.ownName) == ["Tiếng Việt", "English", "日本語", "中文", "繁體中文", "Français"])
    for language in Translator.languages { #expect(!Translator.ownName(of: language).isEmpty) }
}

@Test func aTableMadeOnThisMacHasOnlyWhatIsInIt() {
    #expect(AIGuide.laidOut(table: [["Day", "What", "Time"], ["Mon", "Pool | closed", "–"], ["Tue", "Open", "9:00"], ["Tue", "Open", "9:00"]])
        == "| Day | What | Time |\n|---|---|---|\n| Mon | Pool / closed | – |\n| Tue | Open | 9:00 |")
    #expect(AIGuide.laidOut(table: [["Item", "Amount", "Other"], ["Flour", "2 kg", ""], ["Milk", "1 l", "–"]]) == "| Item | Amount |\n|---|---|\n| Flour | 2 kg |\n| Milk | 1 l |")
    #expect(AIGuide.laidOut(table: [["", "", ""], ["a", "b", "c"]]).isEmpty && AIGuide.laidOut(table: [["a", "b", "c"]]).isEmpty)
    #expect(AIAction.table.request(subject: .selection).contains("Markdown") && AIAction.table.request(subject: .image).contains("tab"))
}

@Test func aTableIsNotOfferedAnotherTone() {
    let table = "| Day | What |\n|---|---|\n| Monday | The pool is closed |"
    let offered = AISuggestion.after(table, of: .table, inChat: false, languages: ["vi", "en"]).map(\.title)
    #expect(offered.contains("Fewer columns") && !offered.contains("Friendlier") && !offered.contains("More natural"))
    #expect(AISuggestion.after(table, of: .table, inChat: false, languages: ["vi", "en"], small: true).isEmpty)
}

@Test func aPanelGoesBesideTheTextItIsAbout() {
    let room = CGRect(x: 0, y: 0, width: 1400, height: 900), card = CGSize(width: 440, height: 300)
    func place(_ text: CGRect) -> CGRect? { PanelPlace.beside(text, size: card, in: room).map { CGRect(origin: $0, size: card) } }
    // Under it; over it near the bottom; beside a tall one, on the side with room.
    #expect(place(CGRect(x: 200, y: 600, width: 500, height: 40))?.maxY == 590 && place(CGRect(x: 200, y: 100, width: 500, height: 40))?.minY == 150)
    #expect(place(CGRect(x: 100, y: 0, width: 600, height: 900))?.minX == 710 && place(CGRect(x: 700, y: 0, width: 700, height: 900))?.maxX == 690)
    #expect(place(room) == nil && place(CGRect(x: 2000, y: 0, width: 10, height: 10)) == nil)
    // Never over the text, never off the screen.
    for x in stride(from: -200.0, to: 1400, by: 130) { for y in stride(from: -200.0, to: 900, by: 110) { for w in [30.0, 400, 900] { for h in [20.0, 300, 700] {
        let text = CGRect(x: x, y: y, width: w, height: h)
        if let at = place(text) { #expect(room.contains(at) && !at.intersects(text.intersection(room))) }
    } } } }
    #expect(room.contains(CGRect(origin: PanelPlace.apart(size: card, in: room), size: card)))
}

@Test func whoSpeaksToWhomStays() {
    let text = "em gửi lại lịch, chị xem giúp em nhé"
    #expect(!TextEdit.addsPronouns("Em gửi lịch, chị xem nha", to: text) && TextEdit.addsPronouns("Anh gửi lại lịch, chị xem giúp anh nhé", to: text))
    #expect(!TextEdit.addsPronouns("An anh of tea", to: "A cup of tea for the guests, please"))
    #expect(TextEdit.withoutDashes("It's broken — again—can you look?") == "It's broken, again, can you look?")
}

@Test func samplesOfOnesOwnWritingAreNotCopiedIntoAText() {
    let samples = "ok để em check rồi báo anh nha. có gì mai em làm tiếp"
    #expect(TextEdit.copies(samples, into: "máy sửa ngày 12/3, có gì mai em làm tiếp", of: "máy sẽ được sửa ngày 12/3"))
    #expect(!TextEdit.copies(samples, into: "máy sửa ngày 12/3 nha anh", of: "máy sẽ được sửa ngày 12/3") && !TextEdit.copies("Short.", into: "Short.", of: ""))
}

@Test func theAdviceOnSoundingNaturalFollowsTheText() {
    let vi = AIPromptText.natural(in: "vi", text: "em gửi lịch, chị xem giúp em nhé"), en = AIPromptText.natural(in: "en")
    #expect(vi.contains("“em” and “chị”") && !vi.contains("hope this finds"))
    #expect(en.contains("hope this finds") && !en.contains("vui lòng") && !AIPromptText.natural(in: "ja").contains("vui lòng"))
}

/// What is typed before a ready-made action is picked goes along with it.
@Test func typedWordsGoAlong() {
    let reply = AIAction.reply.request(subject: .selection, note: "say Thursday works")
    #expect(reply.hasPrefix(AIAction.reply.request(subject: .selection)) && reply.contains("“say Thursday works”"))
    #expect(AIAction.reply.request(note: nil) == AIAction.reply.request())
    #expect(AIPrompt.samples[0].request(note: "in English").contains("“in English”") && AIPrompt.samples[0].request(note: nil) == AIPrompt.samples[0].text)
}

/// Key points end with what there is to do; a checklist of its own said nearly the same.
@Test func keyPointsHaveWhatThereIsToDo() {
    #expect(AIAction.all(for: .selection) == [.summarize, .explain, .translate, .keyPoints, .reply, .table])
    #expect(!AIAction.all(for: .several).contains(.checklist))
    #expect(AIAction.keyPoints.request(subject: .selection).contains("☐") && !AIAction.keyPoints.request(subject: .page).contains("☐"))
    let answer = "- **Pool:** closed on Tuesday.\n- **Class:** moves to Wednesday.\n\n## To do\n☐ Tell the group (Lan)"
    #expect(AIGuide.parted(answer).points == "- **Pool:** closed on Tuesday.\n- **Class:** moves to Wednesday.")
    #expect(AIGuide.parted(answer).tasks == "## To do\n☐ Tell the group (Lan)")
    // Said shorter, that part stays as it is.
    #expect(AIGuide(shorter: answer)?.tail == "## To do\n☐ Tell the group (Lan)" && AIGuide(shorter: answer)?.parts.count == 2)
    #expect(AIGuide.parted("- **Pool:** closed.").tasks.isEmpty)
    // A checklist alone is all of it.
    #expect(AIGuide.parted("☐ One\n☐ Two").tasks.isEmpty)
}
