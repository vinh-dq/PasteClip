import Foundation
import Testing
@testable import PasteClipCore

@Test func linesBrokenForTheirWidthAreJoined() {
    let mail = """
        We are writing to let you know that your subscription will renew
        automatically on January 15 unless you cancel at least 24 hours
        before the end of the current period.

        Thank you for being a customer.
        """
    #expect(TextSegments(mail).text == "We are writing to let you know that your subscription will renew automatically on January 15 "
            + "unless you cancel at least 24 hours before the end of the current period.\n\nThank you for being a customer.")
    let japanese = "明日のリリースですが、テスト環境でログインできない不具合が\n見つかったため、延期させていただきます。\nご確認をお願いいたします。"
    #expect(TextSegments(japanese).text == "明日のリリースですが、テスト環境でログインできない不具合が見つかったため、延期させていただきます。\nご確認をお願いいたします。")
}

@Test func linesThatEndOnPurposeStayApart() {
    for text in [
        "Steps:\n1. Open the settings page\n2. Turn on two-factor authentication\n- Do not share the code\n\nDone!",
        "Expected: the user is logged in and sees the dashboard\nActual: nothing happens at all when the button is tapped",
        "let total = items.map(\\.price).reduce(0, +) // all of them;\nreturn total",
        "Dear team\nplease read this",
        "This is a complete sentence that is long enough to wrap.\nand this one starts small",
        "  indented\n\n\nthree blank lines above",
    ] { #expect(TextSegments(text).text == text) }
}

@Test func listMarkersStayOutOfTheTranslation() {
    let plan = TextSegments("- Fix login\n  1. Open page\n> quoted\nplain")
    #expect(plan.segments.map(\.lead) == ["- ", "  1. ", "> ", ""])
    #expect(plan.segments.map(\.text) == ["Fix login", "Open page", "quoted", "plain"])
    #expect(plan.joined(["Sửa đăng nhập", "Mở trang", "trích dẫn", "thường"]) == "- Sửa đăng nhập\n  1. Mở trang\n> trích dẫn\nthường")
}

@Test func eachLineIsTranslatedFromItsOwnLanguage() {
    let plan = TextSegments("お疲れ様です。\nPlease check the attached report before the meeting.\nCuộc họp lúc 3 giờ chiều nhé.\n\nhttps://example.com/a\nThanks")
    let languages = plan.languages(main: "ja", allowed: ["vi", "en", "ja"])
    #expect(languages == ["ja", "en", "vi", nil, nil, "en"])
}

@Test func aLabelTellsItsLanguage() {
    #expect(InterfaceTerms.language(of: "Billing") == "en")
    #expect(InterfaceTerms.language(of: "Lưu") == "vi")
    #expect(InterfaceTerms.language(of: "設定") == "ja")
    #expect(InterfaceTerms.language(of: "Menu") == nil)
    #expect(InterfaceTerms.language(of: "a longer sentence") == nil)
}
