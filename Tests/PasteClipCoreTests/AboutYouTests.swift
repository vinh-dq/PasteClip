import Foundation
import Testing
@testable import PasteClipCore

@Test func nothingSaidAboutTheUserAddsNothing() {
    #expect(AboutYou().isEmpty && AboutYou(who: " \n", own: "  ").isEmpty && AboutYou(who: " \n").instructions(for: nil).isEmpty)
    #expect(!AboutYou(wishes: [.short]).isEmpty)
}

@Test func aTextToUseIsNeverChangedByWishes() {
    let about = AboutYou(who: "I sell lemonade.", wishes: AnswerWish.allCases, own: "Prices in euros.")
    for action in AIAction.allCases where action.look == .plain { #expect(about.instructions(for: action).isEmpty, "\(action)") }
    // In a chat a text can be asked for in words.
    #expect(about.instructions(for: nil).contains("not about a text you write for them"))
}

@Test func onlyWishesThatFitGoWithSomethingReadyMade() {
    let about = AboutYou(who: "I sell lemonade.", wishes: AnswerWish.allCases)
    func has(_ wish: AnswerWish, _ action: AIAction?) -> Bool { about.instructions(for: action).contains(wish.instruction) }
    #expect(AnswerWish.allCases.allSatisfy { has($0, nil) })
    #expect(has(.plainWords, .summarize) && !has(.examples, .summarize) && !has(.short, .summarize) && !has(.asksFirst, .explain) && has(.examples, .explain))
    // The boxes and tables of these are asked for by name.
    #expect(!has(.fewerLists, .keyPoints) && !has(.fewerLists, .compare) && about.instructions(for: .keyPoints).contains("lemonade"))
}

@Test func shortAndInDepthTakeEachOthersPlace() {
    let short = AnswerWish.short.toggled(in: [.frank])
    #expect(short == [.short, .frank] && AnswerWish.deep.toggled(in: short) == [.deep, .frank] && AnswerWish.deep.toggled(in: [.deep, .frank]) == [.frank])
    #expect(AnswerWish.allCases.count == 8 && AnswerWish.short.instruction.contains("wrong"))
}

@Test func whatIsSentStaysSmall() {
    let long = String(repeating: "a", count: 5000), all = AboutYou(who: long, wishes: AnswerWish.allCases, own: long).instructions(for: nil)
    #expect(all.count < 2 * AboutYou.limit + 3000)
    #expect(AboutYou(who: "I sell lemonade.", wishes: [.short, .frank, .sure]).instructions(for: nil).count < 1700)
}

@Test func whatIsSaidAboutTheUserIsKept() {
    let defaults = Scratch.defaults(), settings = AppSettings(defaults: defaults)
    #expect(settings.usesAboutYou && settings.aboutYou.isEmpty && !settings.aboutYouSeen)
    settings.aboutYou = AboutYou(who: "I sell lemonade.", wishes: [.plainWords, .sure], own: "Prices in euros.")
    settings.usesAboutYou = false
    let again = AppSettings(defaults: defaults)
    #expect(again.aboutYou == settings.aboutYou && !again.usesAboutYou)
}
