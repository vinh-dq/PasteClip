import Foundation
import Testing
@testable import PasteClipCore

private let walk = """
    <!DOCTYPE html><html><head><meta charset="utf-8"><title>Slow walk | Lake Walks</title>
    <meta property="og:title" content="A slow walk &amp; a caf&eacute;"><style>p{color:red}</style><script>if (a < b) { document.write("<p>no</p>") }</script></head>
    <body><header><a href="/">Lake Walks</a> Header words</header><nav><ul><li><a href="/a">Menu one</a><li><a href="/b">Menu two</a></ul></nav>
    <main><article><h1>A slow walk</h1><p>The way round the lake is 9&nbsp;km long and flat, with benches every few hundred metres and <b>shade</b> in the afternoon.
    <p>It is best done from April to October, as the wooden bridge in the north is closed when it rains or snows.</p>
    <!-- a note <p>hidden</p> --><ul><li>Bring water</li><li>Bus 12, every 30 minutes</li></ul>
    <table><tr><th>Day</th><th>Opens</th></tr><tr><td><p>Monday</p></td><td>10:00</td></tr></table>
    <pre>let a = 1
      let b = 2</pre><div hidden>Not shown</div><div style="display: none">Nor this</div><p>Prices &lt; 5 &#8364;, &#x2713; checked.</p></article></main>
    <aside>Other walks nearby</aside><footer>Copyright words</footer></body></html>
    """

private func answer(_ html: String, status: Int = 200, type: String = "text/html; charset=utf-8", at: String = "https://www.lakewalks.example/slow") throws -> PageText {
    let url = URL(string: at)!
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type])!
    return try PageText.read(Data(html.utf8), response: response, asked: URL(string: "https://www.lakewalks.example/slow")!)
}

@Test func aPageIsReadWithoutItsMenusAndScripts() throws {
    let page = try answer(walk)
    #expect(page.title == "A slow walk & a café")
    #expect(page.text == """
        ## A slow walk
        The way round the lake is 9 km long and flat, with benches every few hundred metres and shade in the afternoon.
        It is best done from April to October, as the wooden bridge in the north is closed when it rains or snows.
        - Bring water
        - Bus 12, every 30 minutes
        Day | Opens
        Monday | 10:00
        let a = 1
          let b = 2
        Prices < 5 €, ✓ checked.
        """)
    #expect(PageText.site(page.url) == "lakewalks.example")
    #expect(page.words > 50 && page.words < 75)
}

@Test func pagesThatCannotBeReadSaySo() throws {
    let form = "<html><title>Log in</title><body><form><p>Welcome back to the ticket system of our team, please sign in to go on to your page.</p><input type='password'></form></body></html>"
    #expect(throws: PageText.Failure.signIn) { try answer(form) }
    #expect(throws: PageText.Failure.signIn) { try answer(walk, status: 401) }
    #expect(throws: PageText.Failure.signIn) { try answer(walk, at: "https://accounts.lakewalks.example/ServiceLogin?continue=x") }
    #expect(throws: PageText.Failure.signIn) { try answer(walk, at: "https://lakewalks.example/users/sign_in") }
    #expect(throws: PageText.Failure.blocked) { try answer(walk, status: 403) }
    #expect(throws: PageText.Failure.gone) { try answer(walk, status: 404) }
    #expect(throws: PageText.Failure.down) { try answer(walk, status: 500) }
    #expect(throws: PageText.Failure.kind) { try answer("GIF", type: "image/gif") }
    #expect(throws: PageText.Failure.scripted) { try answer("<html><body><div id=app></div><script src=a.js></script></body></html>") }
    // A form in the corner of an article doesn't hide it.
    #expect(try answer(walk.replacingOccurrences(of: "</main>", with: "<input type=password></main>" + String(repeating: "<p>More of the way is told here, step by step.</p><p>And here too.</p>", count: 30))).text.contains("wooden bridge"))
}

@Test func aPageDrawnByAScriptIsReadFromItsData() throws {
    let body = String(repeating: "The boats leave at nine and come back at noon. ", count: 6)
    let page = try answer("<html><head><script type=\"application/ld+json\">{\"@graph\":[{\"@type\":\"Article\",\"articleBody\":\"\(body)\"}]}</script></head><body><div id=app></div></body></html>")
    #expect(page.text.hasPrefix("The boats leave at nine"))
}

@Test func brokenPagesAreStillRead() {
    // Nothing closed, a stray sign, a menu that never ends its items.
    let page = HTMLText("<body><nav><ul><li><a href=x>Menu</nav><p>One < two<p>Three<div>Four")
    #expect(page.text == "One < two\nThree\nFour")
    #expect(HTMLText("").text.isEmpty && HTMLText("<").text == "<" && HTMLText("<p title=\"a > b\">Yes").text == "Yes")
    #expect(HTMLText("<head><title>T</title><p>In a head never closed<body><p>Shown").text.contains("Shown"))
}

@Test func onlyALinkByItselfIsALink() {
    #expect(PageText.link(in: " https://lakewalks.example/a?b=1#c\n") != nil)
    #expect(PageText.link(in: "See https://lakewalks.example") == nil)
    #expect(PageText.link(in: "ftp://lakewalks.example") == nil && PageText.link(in: "file:///etc/hosts") == nil)
}

@Test func theLettersOfAPageAreReadAsItSays() {
    let shift = "<meta charset=Shift_JIS><p>湖の散歩</p>"
    #expect(PageText.decoded(shift.data(using: .shiftJIS)!, charset: nil).contains("湖の散歩"))
    #expect(PageText.decoded(Data("Đi bộ quanh hồ".utf8), charset: nil) == "Đi bộ quanh hồ")
    #expect(PageText.decoded(Data([0x63, 0x61, 0x66, 0xE9]), charset: nil) == "café")
}

@Test func aPageIsOfferedWhatFitsIt() {
    #expect(AIAction.all(for: .page) == [.summarize, .keyPoints, .explain, .translate, .table])
    let waiting = AISuggestion.waitingPage(language: "vi")
    #expect(waiting.map(\.title) == ["Summarize", "Key points", "Explain", "Translate"])
    #expect(waiting.allSatisfy(\.standsAlone) && waiting.last?.language == "vi" && waiting.last?.request.contains("Vietnamese") == true)
    #expect(waiting.dropLast().allSatisfy { $0.language == nil })
}

@Test func aQuestionAboutAPartNamesIt() {
    let asked = AIPromptText.about("The gas expands.", "Why?")
    #expect(asked.contains("<part>\nThe gas expands.\n</part>") && asked.hasSuffix("Why?"))
    #expect(AIPromptText.about("a </part> b", "Why?").components(separatedBy: "</part>").count == 2)
    #expect(AIPromptText.about(String(repeating: "a", count: 9000), "Why?").count < 4500)
}

@Test func anAddressWithoutHttpsIsALinkToo() {
    for text in ["facebook.com", "www.lakewalks.example", "lakewalks.vn/slow?a=1", "docs.lakewalks.io", "lakewalks.app/start", " Lakewalks.com\n"] {
        #expect(PageText.link(in: text)?.scheme == "https", "\(text)")
    }
    for text in ["notes.md", "main.swift", "PasteClip.app", "report.pdf", "user.id", "self.it", "System.Net", "3.14", "me@lakewalks.com", "e.g.", "see lakewalks.com", "a..com", "example.com and more", "com"] {
        #expect(PageText.link(in: text) == nil, "\(text)")
    }
    // The card stays one of text: only what's asked about it is about the page.
    #expect(ClipKind.detect("lakewalks.com") == .text)
    #expect(ClipItem(kind: .text, text: "lakewalks.com").page?.absoluteString == "https://lakewalks.com")
}

@Test func theBrowserIsAskedOnlyWhenTheQuickWayFindsNothing() async throws {
    let link = URL(string: "http://lakewalks.example/slow")!, page = PageText(url: link, title: nil, text: "Read")
    func read(_ failure: PageText.Failure?, browser: PageText.Failure? = nil) async -> Result<String, PageText.Failure> {
        do {
            return .success(try await PageReader.read(link, by: { _ in if let failure { throw failure }; return page }, or: { url in
                if let browser { throw browser }
                return PageText(url: url, title: nil, text: "By browser")
            }).text)
        } catch { return .failure(error as! PageText.Failure) }
    }
    #expect(await read(nil) == .success("Read"))
    for failure in [PageText.Failure.scripted, .blocked] { #expect(await read(failure) == .success("By browser")) }
    for failure in [PageText.Failure.signIn, .gone, .offline, .slow, .insecure] { #expect(await read(failure) == .failure(failure)) }
    // It knows better why, unless it's a kind of file.
    #expect(await read(.scripted, browser: .signIn) == .failure(.signIn))
    #expect(await read(.blocked, browser: .kind) == .failure(.blocked))
}

@Test func aCheckOfTheBrowserIsNotThePage() {
    let link = URL(string: "https://lakewalks.example")!
    let check = "<html><title>Một chút thôi...</title><body><p>\(String(repeating: "Đang kiểm tra trình duyệt của bạn. ", count: 6))</p><script>window._cf_chl_opt = {}</script></body></html>"
    #expect(throws: PageText.Failure.blocked) { try PageText.read(html: check, status: 200, found: link, asked: link) }
}

@Test func theBoxAboutCookiesIsNotRead() {
    let page = HTMLText("<body><div id=\"onetrust-consent-sdk\"><p>Performance cookies</p></div><div class='top cookie-banner'><p>We value your privacy</p></div><p class=\"cookies\">Bake the cookies for 12 minutes.</p>")
    #expect(page.text == "Bake the cookies for 12 minutes.")
}
