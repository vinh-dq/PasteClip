import AppKit
import Testing
@testable import PasteClipCore

struct HTMLLookTests {
    private func look(_ html: String) -> NSAttributedString { HTMLLook.text(from: html, size: 13) }
    private func font(_ text: NSAttributedString, _ words: String) -> NSFont? {
        let at = (text.string as NSString).range(of: words).location
        return at == NSNotFound ? nil : text.attribute(.font, at: at, effectiveRange: nil) as? NSFont
    }

    @Test func aChatMessage() {
        let text = look("""
            <meta charset='utf-8'><b data-stringify-type="bold">Hello all</b><br><ul><li>Bring <img data-stringify-type="emoji" data-stringify-emoji=":white_check_mark:" \
            src="https://a.slack-edge.com/production-standard-emoji-assets/14.0/apple-medium/2705@2x.png" alt=":white_check_mark:"> cups &amp; ask <a href="https://example.com/mai">@Mai</a></li><li>Two</li></ul>
            """)
        #expect(text.string == "Hello all\n•\tBring ✅ cups & ask @Mai\n•\tTwo" || text.string == "Hello all\n\n•\tBring ✅ cups & ask @Mai\n•\tTwo")
        #expect(font(text, "Hello")?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        #expect(font(text, "cups")?.fontDescriptor.symbolicTraits.contains(.bold) == false)
        #expect(font(text, "cups")?.pointSize == 13)
        #expect(text.attribute(.link, at: (text.string as NSString).range(of: "@Mai").location, effectiveRange: nil) as? URL == URL(string: "https://example.com/mai"))
        #expect(!text.containsAttachments)
    }

    @Test(arguments: [("https://x/emoji/2705@2x.png", "✅"), ("https://x/emoji-assets/1f447.png", "👇"), ("https://x/emoji/1f1fb-1f1f3@2x.png", "🇻🇳"), ("https://x/emoji/2764.png", "❤️")])
    func emoji(address: String, sign: String) { #expect(HTMLLook.emoji(at: address) == sign) }

    @Test func noEmoji() {
        #expect(HTMLLook.emoji(at: "https://x/photos/2705.png") == nil)
        #expect(HTMLLook.emoji(at: "https://x/emoji/party-parrot.gif") == nil)
        #expect(look("a <img alt=\"A long description of a photo\" src=\"https://x/p.png\"> b").string == "a b")
    }

    @Test func codeKeepsItsLines() {
        let text = look("<pre>let a = 1\n  let b = 2</pre><p>After</p>")
        #expect(text.string == "let a = 1\n  let b = 2\n\nAfter")
        #expect(font(text, "let b")?.isFixedPitch == true)
    }

    @Test func numbersStylesAndRubbish() {
        #expect(look("<ol start=3><li>c<li>d</ol>").string == "3.\tc\n4.\td")
        #expect(look("<b style=\"font-weight:normal\">plain</b><style>p{}</style><script>x<y</script>").string == "plain")
        #expect(font(look("<b style=\"font-weight:normal\">plain</b>"), "plain")?.fontDescriptor.symbolicTraits.contains(.bold) == false)
        #expect(look("1 < 2 </nothing> & <b>x").string == "1 < 2 & x")
        #expect(look("").string.isEmpty)
        #expect(look("<table><tr><td>a</td><td>b</td></tr><tr><td>c</td></tr></table>").string == "a\tb\nc")
    }

    @Test func colours() {
        let text = look("<span style=\"color:#d00000\">red</span> <span style=\"color: rgb(29, 28, 29)\">grey</span>")
        #expect((text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)?.usingColorSpace(.sRGB)?.redComponent ?? 0 > 0.8)
        #expect(text.attribute(.foregroundColor, at: 5, effectiveRange: nil) as? NSColor == .textColor)
    }

    /// A table to be changed keeps its cells, and nothing is fetched for it.
    @MainActor @Test func aTableToChange() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("look-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ClipStore(directory: folder, pasteboard: NSPasteboard(name: .init("look-\(UUID().uuidString)")))
        let item = try #require(store.addText("Cup\t2.50", html: "<table background=\"http://127.0.0.1:9/a.png\"><tr><td>Cup<img src=\"http://127.0.0.1:9/b.png\"></td><td>2.50</td></tr></table>"))
        let text = try #require(store.formattedText(for: item))
        #expect(text.string.contains("Cup") && text.string.contains("2.50") && !text.containsAttachments)
        let style = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        #expect(style?.textBlocks.isEmpty == false)
        #expect(store.reading(of: item)?(13.5)?.string == "Cup\t2.50")
    }

    /// Read a clip at a time in the background, a long page mustn't keep the next ones waiting.
    @Test func aLongPageIsReadFast() {
        let html = "<ul>" + (1...8000).map { "<li><b>Point \($0)</b> of the plan <a href=\"https://example.com/\($0)\">here</a></li>" }.joined() + "</ul>"
        let start = Date(), text = look(html)
        let took = Date().timeIntervalSince(start)
        print("8000 points: \(Int(took * 1000)) ms")
        #expect(text.string.hasSuffix("8000 of the plan here") && took < 3)
    }

    /// Changing a clip copied from a page and saving it mustn't cost it its looks.
    @MainActor @Test func editingKeepsHighlights() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("look-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ClipStore(directory: folder, pasteboard: NSPasteboard(name: .init("look-\(UUID().uuidString)")))
        let html = "<p>Bring <span style=\"background-color:#ffff00\">forty cups</span> <span style=\"font-size:20px;color:#888888\">please</span> <img alt=\":lemon:\" src=\"https://127.0.0.1:9/emoji/1f34b.png\"></p>"
        let item = try #require(store.addText("Bring forty cups please", html: html)), text = try #require(store.formattedText(for: item)), all = text.string as NSString
        #expect(text.string.contains("🍋") && !text.containsAttachments)
        #expect(text.attribute(.backgroundColor, at: all.range(of: "forty").location, effectiveRange: nil) != nil)
        #expect((text.attribute(.font, at: all.range(of: "please").location, effectiveRange: nil) as? NSFont)?.pointSize ?? 0 > 14)
        #expect((text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.familyName == "Helvetica")
        // Without a mark at its start, as some apps write it.
        let wide = try #require(ClipStore.attributedString(from: "<b>Đường</b> và chanh".data(using: .utf16LittleEndian)!, type: "html"))
        #expect(wide.string == "Đường và chanh")
    }
}

@Test(arguments: [("https://example.com", true), ("HTTP://example.com", true), ("mailto:an@example.com", true), ("tel:123", true),
                  ("file:///System/Applications/Calculator.app", false), ("ssh://example.com", false), ("shortcuts://run-shortcut?name=x", false), ("example", false)])
func onlyOrdinaryLinksOpen(_ link: String, _ opens: Bool) { #expect(URL(string: link)?.isSafeLink == opens) }
