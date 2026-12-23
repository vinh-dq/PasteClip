import AppKit
import Foundation
import Testing
@testable import PasteClipCore

private func line(_ text: String, _ rect: CGRect, _ script: TextRecognizer.Script = .latin, tilt: CGFloat = 0) -> TextRecognizer.Line {
    func unit(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x / 1000, y: 1 - y / 1000) }
    return TextRecognizer.Line(text: text, box: CGRect(x: rect.minX / 1000, y: 1 - rect.maxY / 1000, width: rect.width / 1000, height: rect.height / 1000),
                               script: script, quad: [unit(rect.minX, rect.minY), unit(rect.maxX, rect.minY + tilt),
                                                      unit(rect.maxX, rect.maxY + tilt), unit(rect.minX, rect.maxY)])
}

private let page = CGSize(width: 1000, height: 1000)

/// A picture drawn with y going down, and the blocks to translate on it.
private func picture(_ width: Int, _ height: Int, _ draw: () -> Void) throws -> CGImage {
    let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return try #require(ctx.makeImage())
}

private func write(_ text: String, at point: NSPoint, size: CGFloat, bold: Bool = false, _ colour: NSColor = .black) -> CGRect {
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular), .foregroundColor: colour]
    (text as NSString).draw(at: point, withAttributes: attributes)
    return CGRect(origin: point, size: (text as NSString).size(withAttributes: attributes))
}

@Test func labelsGetTheWordAppsUseForThem() {
    #expect(InterfaceTerms.translation(of: "On", to: "vi") == "Bật")
    #expect(InterfaceTerms.translation(of: "Billing", to: "vi") == "Thanh toán")
    #expect(InterfaceTerms.translation(of: "お気に入り", to: "vi") == "Yêu thích")
    #expect(InterfaceTerms.translation(of: "カートに入れる", to: "en") == "Add to cart")
    #expect(InterfaceTerms.translation(of: "Đăng xuất", to: "ja") == "サインアウト")
    #expect(InterfaceTerms.translation(of: "Status:", to: "vi") == "Trạng thái:")
    #expect(InterfaceTerms.translation(of: "SIGN OUT", to: "vi") == "ĐĂNG XUẤT")
    // Only whole labels, and only into the languages it has.
    #expect(InterfaceTerms.translation(of: "On the table", to: "vi") == nil)
    #expect(InterfaceTerms.translation(of: "Save", to: "fr") == nil)
    // Said the same in both: nothing to put in its place.
    #expect(InterfaceTerms.translation(of: "Email", to: "vi") == nil)
}

@Test func aShortWordWithUnevenCornersIsNotTurned() {
    let blocks = ImageTranslation.blocks(from: [line("Billing", CGRect(x: 40, y: 100, width: 80, height: 27), tilt: 5),
                                                line("A sign hung at an angle", CGRect(x: 40, y: 400, width: 400, height: 30), tilt: 60)], size: page)
    #expect(blocks[0].angle == 0)
    #expect(blocks[1].angle > 0.1)
}

@Test func aSentenceEndingWithItsLineDoesNotEndTheParagraph() {
    let first = CGRect(x: 40, y: 100, width: 900, height: 30), second = CGRect(x: 40, y: 145, width: 890, height: 30)
    let text = "When a team grows beyond ten people, talking costs more than the work."
    let lines = [line(text, first), line("Every decision needs a meeting, and every meeting makes another one.", second)]
    // Vision gave each a region of its own.
    let regions = lines.map(\.box)
    #expect(ImageTranslation.blocks(from: lines, size: page, regions: regions).count == 1)
    // A list's entries as long stay apart.
    let list = [line("• " + text, first), line("• Every decision needs a meeting, and every meeting makes another one.", second)]
    #expect(ImageTranslation.blocks(from: list, size: page, regions: regions).count == 2)
}

@Test func aJapaneseLineAndTheEnglishOneUnderItStayApart() {
    let lines = [line("年末大感謝セールをただいま全店で開催中です", CGRect(x: 40, y: 100, width: 500, height: 24), .hanAndKana),
                 line("Release settings and options", CGRect(x: 40, y: 130, width: 300, height: 24))]
    #expect(ImageTranslation.blocks(from: lines, size: page).count == 2)
}

@Test func digitsAmongJapaneseAreKeptFromTheJapanesePass() {
    typealias Word = TextRecognizer.Word
    func made(_ text: String, _ script: TextRecognizer.Script, _ words: [Word]) -> TextRecognizer.Line {
        var line = line(text, CGRect(x: 0, y: 100, width: 1000, height: 40), script)
        line.words = words
        return line
    }
    let latin = made("iti# 50 T# 1", .latin, [Word(text: "iti#", minX: 0, maxX: 0.3), Word(text: "50", minX: 0.32, maxX: 0.4),
                                             Word(text: "T#", minX: 0.42, maxX: 0.6), Word(text: "1", minX: 0.62, maxX: 0.64)])
    let japanese = made("毛ガニ 500g前後 2杯セット", .hanAndKana, [Word(text: "毛ガニ", minX: 0, maxX: 0.3), Word(text: "前後", minX: 0.45, maxX: 0.6),
                                                          Word(text: "杯セット", minX: 0.66, maxX: 1)])
    #expect(TextRecognizer.merge([[latin], [japanese]]).map(\.text) == ["毛ガニ 500g前後 2杯セット"])
    // Accents only the Latin pass reads still come from it.
    let vietnamese = made("Tên: Nguyễn #Ă", .latin, [Word(text: "Tên:", minX: 0, maxX: 0.2), Word(text: "Nguyễn", minX: 0.22, maxX: 0.5),
                                                     Word(text: "#Ă", minX: 0.55, maxX: 0.7)])
    let mixed = made("Ten: Nguyen 東京", .hanAndKana, [Word(text: "東京", minX: 0.55, maxX: 0.7)])
    #expect(TextRecognizer.merge([[vietnamese], [mixed]]).map(\.text) == ["Tên: Nguyễn 東京"])
}

@Test func aButtonsTranslationIsInItsMiddle() throws {
    var rect = CGRect.zero, under = CGRect.zero
    let image = try picture(500, 140) {
        // A line starting where the button's text does, which isn't what the button goes by.
        under = write("Everything here", at: NSPoint(x: 60, y: 10), size: 16)
        NSColor.systemBlue.setFill()
        NSBezierPath(roundedRect: NSRect(x: 40, y: 60, width: 200, height: 44), xRadius: 8, yRadius: 8).fill()
        let width = ("Press here now to go" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 16)]).width
        rect = write("Press here now to go", at: NSPoint(x: 140 - width / 2, y: 72), size: 16, .white)
    }
    let blocks = [TextBlock(text: "Everything here", rect: under, lineHeight: under.height, lineCount: 1),
                  TextBlock(text: "Press here now to go", rect: rect, lineHeight: rect.height, lineCount: 1)]
    let result = try #require(ImageTranslation.render(image, blocks: blocks, translations: ["", "Go"]))
    let rep = NSBitmapImageRep(cgImage: result)
    func white(_ x: Int, _ y: Int) -> Bool { (rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 0) > 0.7 }
    let inked = (50..<230).filter { x in (68..<98).contains { white(x, $0) } }
    let first = try #require(inked.first), last = try #require(inked.last)
    let middle = CGFloat(first + last) / 2
    #expect(abs(middle - 140) < 4)
}

@Test func theBoxAPieceOfCodeSitsOnGoesWithIt() throws {
    var rect = CGRect.zero
    let image = try picture(500, 80) {
        // The box reaches further above the letters than the letters' own surroundings.
        NSColor(srgbRed: 0.86, green: 0.86, blue: 0.9, alpha: 1).setFill()
        NSRect(x: 176, y: 19, width: 90, height: 34).fill()
        rect = write("Check whether AUTH_TTL is set", at: NSPoint(x: 30, y: 26), size: 20)
    }
    let block = TextBlock(text: "Check whether AUTH_TTL is set", rect: rect, lineHeight: rect.height, lineCount: 1)
    let result = try #require(ImageTranslation.render(image, blocks: [block], translations: ["."]))
    let rep = NSBitmapImageRep(cgImage: result)
    for y in [20, 22, 50, 52] {
        #expect((rep.colorAt(x: 220, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 0) > 0.97, "row \(y)")
    }
}

@Test func aLongTranslationWrapsWhereThereIsRoomBelow() throws {
    let long = "This much longer translation could never fit on the one line that the original took up"
    func made(below: Bool) throws -> ImageTranslation.Spot {
        var rect = CGRect.zero, next = CGRect.zero
        let image = try picture(480, 120) {
            rect = write("The original took one line up", at: NSPoint(x: 20, y: 10), size: 18)
            if below { next = write("Right below it is another", at: NSPoint(x: 20, y: 34), size: 18) }
        }
        var blocks = [TextBlock(text: "The original took one line up", rect: rect, lineHeight: rect.height, lineCount: 1)]
        if below { blocks.append(TextBlock(text: "Right below it is another", rect: next, lineHeight: next.height, lineCount: 1)) }
        return try #require(ImageTranslation.rendered(image, blocks: blocks, translations: [long, ""])?.spots.first)
    }
    #expect(try made(below: false).rect.height > 40)
    #expect(try made(below: true).rect.height < 34)
}

@Test func boldLettersAreToldFromRegularOnes() throws {
    for size in [13, 18, 28] as [CGFloat] {
        for (text, bold) in [("Release settings", true), ("Release settings", false), ("年末大感謝セール", true), ("年末大感謝セール", false)] {
            var rect = CGRect.zero
            let image = try picture(600, 80) { rect = write(text, at: NSPoint(x: 20, y: 20), size: size * 2, bold: bold) }
            let ctx = try #require(CGContext(data: nil, width: 600, height: 80, bitsPerComponent: 8, bytesPerRow: 2400,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 600, height: 80))
            let data = try #require(ctx.data)
            let pixels = ImageTranslation.Pixels(data: data.assumingMemoryBound(to: UInt8.self), width: 600, height: 80, bytesPerRow: 2400)
            var block = TextBlock(text: text, rect: rect, lineHeight: rect.height, lineCount: 1)
            block.lineHeight = try #require(pixels.fontSize(of: block, background: pixels.background(around: block)))
            #expect(pixels.colours(around: block).bold == bold, "\(text) \(size) pt, bold: \(bold)")
        }
    }
}

@Test func anAIServiceIsToldTheTextIsAnImagesLines() throws {
    let translator = WebTranslator(service: .openAI, key: "k", linesOfAnImage: true)
    let body = try #require(translator.request(for: "Save\nCancel", to: "vi").httpBody)
    #expect(String(decoding: body, as: UTF8.self).contains("exactly one line for each line"))
}
