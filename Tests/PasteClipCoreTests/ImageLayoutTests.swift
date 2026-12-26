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

@Test func aPhotoHeldAskewKeepsItsParagraphs() {
    // Three lines of one paragraph, all turned by the same 3 degrees or so.
    func turned(_ text: String, y: CGFloat, width: CGFloat) -> TextRecognizer.Line { line(text, CGRect(x: 100, y: y, width: width, height: 24), tilt: -width * 0.052) }
    let blocks = ImageTranslation.blocks(from: [turned("They nest under the boards from March", y: 200, width: 480),
                                                turned("to June. Keep dogs close and don't feed", y: 230, width: 500), turned("them bread.", y: 260, width: 130)], size: page)
    #expect(blocks.map(\.text) == ["They nest under the boards from March to June. Keep dogs close and don't feed them bread."])
    #expect(abs((blocks.first?.angle ?? 0) + 0.052) < 0.01)
}

@Test func aFewWordsReadUnevenlyAreNotTurned() {
    let blocks = ImageTranslation.blocks(from: [line("Children under ten sit in the middle. Jackets come in four sizes, try", CGRect(x: 28, y: 317, width: 542, height: 20)),
                                                line("yours on first.", CGRect(x: 27, y: 341, width: 112, height: 15), tilt: 7),
                                                line("The tea room closes half an hour before the pier does on a weekday.", CGRect(x: 28, y: 400, width: 537, height: 18))], size: page)
    #expect(blocks.count == 2)
    #expect(blocks.allSatisfy { $0.angle == 0 })
}

@Test func aLabelAndItsValueAreNextToEachOther() {
    let blocks = ImageTranslation.blocks(from: [line("41 GB", CGRect(x: 170, y: 48, width: 45, height: 16)), line("Used", CGRect(x: 24, y: 50, width: 37, height: 16)),
                                                line("7 GB", CGRect(x: 170, y: 70, width: 45, height: 16)), line("Free", CGRect(x: 24, y: 71, width: 33, height: 16))], size: page)
    #expect(blocks.map(\.text) == ["Used", "41 GB", "Free", "7 GB"])
}

/// A page drawn with the system's fonts, `scale` pixels to the point.
private func drawn(_ size: CGSize, _ draw: () -> Void) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(origin: .zero, size: size))
    context.translateBy(x: 0, y: size.height)
    context.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return try #require(context.makeImage())
}

/// The box around everything that isn't white in part of an image.
private func inkBox(_ image: CGImage, in area: CGRect) throws -> CGRect {
    let part = try #require(image.cropping(to: area)), rep = NSBitmapImageRep(cgImage: part)
    var box = CGRect.null
    for y in 0..<part.height { for x in 0..<part.width where (rep.colorAt(x: x, y: y)?.brightnessComponent ?? 1) < 0.6 { box = box.union(CGRect(x: x, y: y, width: 1, height: 1)) } }
    return box.offsetBy(dx: area.minX, dy: area.minY)
}

@Test func translationsStandOnTheOriginalsLineWhateverBoxVisionGave() throws {
    let font = NSFont.systemFont(ofSize: 24)
    let image = try drawn(CGSize(width: 600, height: 120)) {
        ("Name" as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: [.font: font])
        ("Date" as NSString).draw(at: CGPoint(x: 340, y: 40), withAttributes: [.font: font])
    }
    // Two boxes for one row, one of them too high up and too far left.
    let blocks = [TextBlock(text: "Name", rect: CGRect(x: 36, y: 36, width: 74, height: 30), lineHeight: 30, lineCount: 1),
                  TextBlock(text: "Date", rect: CGRect(x: 341, y: 42, width: 60, height: 27), lineHeight: 27, lineCount: 1)]
    let made = try #require(ImageTranslation.render(image, blocks: blocks, translations: ["HHH", "HHH"], language: "vi"))
    let first = try inkBox(made, in: CGRect(x: 0, y: 0, width: 300, height: 120)), second = try inkBox(made, in: CGRect(x: 300, y: 0, width: 300, height: 120))
    let before = try inkBox(image, in: CGRect(x: 0, y: 0, width: 300, height: 120))
    #expect(abs(first.maxY - second.maxY) <= 1 && abs(first.height - second.height) <= 1)
    #expect(abs(first.maxY - before.maxY) <= 1 && abs(first.minX - before.minX) <= 2)
}

@Test func aLongTranslationInACellTakesTwoLinesRatherThanSqueezedLetters() throws {
    let image = try drawn(CGSize(width: 400, height: 160)) {
        ("可租借" as NSString).draw(at: CGPoint(x: 30, y: 60), withAttributes: [.font: NSFont.systemFont(ofSize: 22)])
        NSColor.lightGray.setFill()
        // The hairline to the next cell.
        CGRect(x: 124, y: 0, width: 1, height: 160).fill()
    }
    let block = TextBlock(text: "可租借", rect: CGRect(x: 30, y: 60, width: 67, height: 28), lineHeight: 28, lineCount: 1)
    let made = try #require(ImageTranslation.render(image, blocks: [block], translations: ["Có sẵn cho thuê"], language: "vi"))
    let ink = try inkBox(made, in: CGRect(x: 0, y: 0, width: 123, height: 160))
    #expect(ink.height > 32 && ink.maxX < 123)
    // Nothing of it past the line.
    #expect(try inkBox(made, in: CGRect(x: 126, y: 0, width: 270, height: 160)).isNull)
}

@Test func kanjiAmongJapaneseIsJapanese() {
    func block(_ text: String, _ y: CGFloat) -> TextBlock { TextBlock(text: text, rect: CGRect(x: 0, y: y, width: 100, height: 20), lineHeight: 20, lineCount: 1) }
    let all = ["en-US", "ja-JP", "zh-Hans"]
    #expect(ImageTranslation.languages(of: [block("標準", 0), block("文字サイズ", 30), block("設定", 60)], allowed: all) == ["ja-JP", "ja-JP", "ja-JP"])
    // Characters Japanese doesn't have, and a picture without any Japanese.
    #expect(ImageTranslation.languages(of: [block("设置", 0), block("文字サイズ", 30)], allowed: all).first == "zh-Hans")
    #expect(ImageTranslation.languages(of: [block("設定", 0), block("欢迎光临本店", 30)], allowed: ["zh-Hans", "en-US"]) == ["zh-Hans", "zh-Hans"])
}

@Test func labelsFromALanguageWithoutCapitalsGetOne() {
    #expect(ImageTranslation.tidied("kết nối", of: "接続") == "Kết nối")
    #expect(ImageTranslation.tidied("•đồ uống", of: "•음료") == "• Đồ uống")
    #expect(ImageTranslation.tidied("iPhone của tôi", of: "私のアイフォン") == "iPhone của tôi")
    #expect(ImageTranslation.tidied("và thế là", of: "and so") == "và thế là")
    #expect(ImageTranslation.tidied("tình trạng", of: "Condition") == "Tình trạng")
}

@Test func columnsOfWritingAreFoundAndCutBetweenCharacters() throws {
    let image = try drawn(CGSize(width: 200, height: 640)) {
        for x in [30, 110] { for i in 0..<20 { ("国" as NSString).draw(at: CGPoint(x: CGFloat(x), y: 10 + CGFloat(i) * 30), withAttributes: [.font: NSFont.systemFont(ofSize: 26)]) } }
    }
    let columns = TextRecognizer.standing(in: image)
    #expect(columns.count == 2)
    let pieces = TextRecognizer.pieces(of: try #require(columns.first), in: image)
    #expect(pieces.count == 3 && pieces.allSatisfy { $0.height < 260 })
    // Lines of ordinary writing are no columns.
    let lines = try drawn(CGSize(width: 400, height: 60)) { ("Nothing to see here" as NSString).draw(at: CGPoint(x: 10, y: 10), withAttributes: [.font: NSFont.systemFont(ofSize: 24)]) }
    #expect(TextRecognizer.standing(in: lines).isEmpty)
}

@Test func anAddressBrokenAtTheEdgeIsOne() {
    // A shop's name, then its address broken in the middle of a number, twice.
    func shop(_ y: CGFloat) -> [TextRecognizer.Line] {
        [line("しろくま食堂 北野駅前本店の二号店", CGRect(x: 160, y: y, width: 396, height: 27), .hanAndKana), line("青葉県東町市中央区南7条西12丁目40", CGRect(x: 157, y: y + 47, width: 410, height: 23), .hanAndKana),
         line("35-23", CGRect(x: 158, y: y + 80, width: 100, height: 21))]
    }
    let blocks = ImageTranslation.blocks(from: shop(100) + shop(300), size: page)
    #expect(blocks.map(\.lineCount) == [1, 2, 1, 2])
}

@Test func aBoxAsLargeAsItsButtonLeavesTheButton() throws {
    let button = CGRect(x: 60, y: 30, width: 280, height: 84), orange = NSColor(srgbRed: 0.86, green: 0.42, blue: 0.16, alpha: 1)
    let image = try drawn(CGSize(width: 400, height: 150)) {
        orange.setFill()
        NSBezierPath(roundedRect: button, xRadius: 42, yRadius: 42).fill()
        let label = "カートに追加" as NSString, look: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 26, weight: .bold), .foregroundColor: NSColor.white]
        label.draw(at: CGPoint(x: 200 - label.size(withAttributes: look).width / 2, y: 54), withAttributes: look)
    }
    let block = TextBlock(text: "カートに追加", rect: button, lineHeight: 84, lineCount: 1)
    let made = NSBitmapImageRep(cgImage: try #require(ImageTranslation.render(image, blocks: [block], translations: ["Mua"], language: "vi")))
    func isOrange(_ x: Int, _ y: Int) -> Bool { (made.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)).map { abs($0.redComponent - 0.86) < 0.05 && abs($0.blueComponent - 0.16) < 0.05 } ?? false }
    #expect(isOrange(80, 72) && isOrange(130, 72) && isOrange(320, 72) && isOrange(200, 34))
    // White on it, in its middle, no larger than it was.
    let inked = (90..<310).filter { x in (50..<96).contains { (made.colorAt(x: x, y: $0)?.usingColorSpace(.sRGB)?.blueComponent ?? 0) > 0.8 } }
    let first = try #require(inked.first), last = try #require(inked.last)
    #expect(abs(CGFloat(first + last) / 2 - 200) < 5 && last - first < 70, "\(first) \(last)")
}

@Test func labelsSideBySideDoNotRunIntoEachOther() throws {
    let font = NSFont.systemFont(ofSize: 24), names = ["送料無料", "数量限定", "人気商品"]
    var rects: [CGRect] = []
    let image = try drawn(CGSize(width: 520, height: 90)) {
        for (i, name) in names.enumerated() {
            let size = (name as NSString).size(withAttributes: [.font: font]), rect = CGRect(origin: CGPoint(x: 60 + CGFloat(i) * 150, y: 30), size: size)
            (name as NSString).draw(at: rect.origin, withAttributes: [.font: font])
            rects.append(rect)
        }
    }
    let blocks = zip(names, rects).map { TextBlock(text: $0, rect: $1, lineHeight: $1.height, lineCount: 1) }
    let made = try #require(ImageTranslation.rendered(image, blocks: blocks, translations: Array(repeating: "Miễn phí vận chuyển", count: 3), language: "vi"))
    for (a, b) in zip(made.spots, made.spots.dropFirst()) { #expect(a.rect.maxX <= b.rect.minX + 6, "\(a.rect) \(b.rect)") }
}

@Test func whatComesInFromBesideStaysWhereItIs() throws {
    let image = try drawn(CGSize(width: 400, height: 120)) {
        NSColor(srgbRed: 0.8, green: 0.1, blue: 0.1, alpha: 1).setFill()
        // A badge that the text's box reaches into.
        CGRect(x: 0, y: 0, width: 62, height: 120).fill()
        ("秋の新作どら焼き" as NSString).draw(at: CGPoint(x: 66, y: 40), withAttributes: [.font: NSFont.systemFont(ofSize: 24)])
    }
    let block = TextBlock(text: "秋の新作どら焼き", rect: CGRect(x: 58, y: 38, width: 210, height: 34), lineHeight: 34, lineCount: 1)
    let made = NSBitmapImageRep(cgImage: try #require(ImageTranslation.render(image, blocks: [block], translations: ["Mới"], language: "vi")))
    for y in stride(from: 30, to: 85, by: 5) { #expect((made.colorAt(x: 58, y: y)?.usingColorSpace(.sRGB)?.greenComponent ?? 1) < 0.2, "row \(y)") }
}

@Test func aLinkWithSomethingAfterItStays() {
    #expect(ImageTranslation.isAddress("https://shop.example.com/default/sk/ パン"))
    #expect(!ImageTranslation.isAddress("https://shop.example.com/help をご覧ください。営業時間は十時から"))
    #expect(!ImageTranslation.isAddress("詳しくは https://shop.example.com"))
}

@Test func theMinusButtonBesideANumberOfArticlesIsNoPartOfItsLabel() throws {
    let font = NSFont.systemFont(ofSize: 26)
    let label = "数量：" as NSString, width = label.size(withAttributes: [.font: font]).width
    let image = try drawn(CGSize(width: 300, height: 100)) {
        label.draw(at: CGPoint(x: 20, y: 34), withAttributes: [.font: font])
        NSColor.systemOrange.setFill()
        NSBezierPath(ovalIn: CGRect(x: 20 + width + 14, y: 24, width: 52, height: 52)).fill()
    }
    // As Vision reads it, in its coordinates.
    let read = TextRecognizer.Line(text: "数量：一", box: CGRect(x: 20 / 300, y: 0.22, width: (width + 68) / 300, height: 0.56), script: .hanAndKana)
    let made = TextRecognizer.withoutButton(read, in: image)
    #expect(made.text == "数量：")
    #expect(made.box.maxX * 300 < 20 + width + 4)
    #expect(made.box.minX == read.box.minX)
    // A word that ends in a long vowel stays whole.
    #expect(TextRecognizer.withoutButton(TextRecognizer.Line(text: "メニュー", box: read.box, script: .hanAndKana), in: image).text == "メニュー")
}

@Test func aSpaceVisionHasNoPlaceForStillParts() {
    // Two tabs with a space between them, whose place isn't known; the character after it was given all of the gap.
    let text = Array("ポテト 点心餃"), places: [(CGFloat, CGFloat)?] = [(0, 10), (10, 20), (20, 30), nil, (30, 70), (70, 80), (80, 90)]
    let cuts = TextRecognizer.gaps(in: text, at: places) { from, to in from == 30 ? [61, 65, 69] : [from + 1, to - 1] }
    #expect(cuts.map(\.after) == [3] && cuts.first?.right == 30)
}

@Test func aLineBesideABadgeKeepsItsDistance() throws {
    let image = try drawn(CGSize(width: 400, height: 100)) {
        NSColor.purple.setFill()
        CGRect(x: 20, y: 34, width: 30, height: 30).fill()
        ("本店の案内" as NSString).draw(at: CGPoint(x: 62, y: 34), withAttributes: [.font: NSFont.systemFont(ofSize: 24)])
    }
    // The box begins at the badge's edge.
    let block = TextBlock(text: "本店の案内", rect: CGRect(x: 51, y: 34, width: 133, height: 30), lineHeight: 30, lineCount: 1)
    let made = try #require(ImageTranslation.render(image, blocks: [block], translations: ["Hướng dẫn"], language: "vi"))
    #expect(try inkBox(made, in: CGRect(x: 51, y: 20, width: 300, height: 60)).minX > 57)
}
