import CoreGraphics
import Foundation
import Testing
@testable import PasteClipCore

private func block(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, height: CGFloat = 20, lines: Int = 1) -> TextBlock {
    TextBlock(text: text, rect: CGRect(x: x, y: y, width: width, height: height * CGFloat(lines)), lineHeight: height, lineCount: lines)
}

private func picture(_ width: Int, _ height: Int) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

@Test func onlyWhatMayBeOneSentenceIsOfferedToBeJoined() {
    let blocks = [block("Volunteers run the front desk on", 20, 100, 300), block("Sundays", 22, 128, 80),
                  // A label over what it's about; entries of a list; a sentence that ends.
                  block("Leave at the door", 20, 200, 140), block("The courier takes a photo so you know", 20, 224, 330),
                  block("• Bring a blanket and something to eat", 20, 300, 320), block("• Dogs are welcome", 20, 326, 160),
                  block("The gate is closed for the whole week.", 20, 400, 320), block("Use the other one", 20, 426, 160)]
    #expect(ImageTranslation.joinable(blocks).map { [$0.0, $0.1] } == [[0, 1]])
    let whole = ImageTranslation.union(of: [blocks[0], blocks[1]])
    #expect(whole.text == "Volunteers run the front desk on Sundays" && whole.lineCount == 2 && whole.rect == CGRect(x: 20, y: 100, width: 300, height: 48))
    #expect(whole.firstLine == "Volunteers run the front desk on")
}

@Test func anAnswerIsReadWhileItComes() {
    let pieces = ["2 left", "Save", "Volunteers run the front desk on", "Sundays", "Lakeside Books"], halves = [(2, 3)]
    func read(_ text: String, whole: Bool = false) -> PictureTranslator.Answer { PictureTranslator.answer(in: text, isWhole: whole, count: 5, halves: halves, pieces: pieces) }
    // The line being written doesn't count yet.
    #expect(read("1| Còn 2\n2| Lư").texts == [0: "Còn 2"])
    let all = read("1| Còn 2\n2| Lưu\n3+4| Chủ nhật có người trực quầy\n5| =", whole: true)
    #expect(all.texts == [0: "Còn 2", 1: "Lưu", 2: "Chủ nhật có người trực quầy", 4: ""] && all.joined == [[2, 3]])
    #expect((0..<5).allSatisfy(all.covers))
    let blocks = pieces.enumerated().map { block($1, 20, CGFloat($0) * 30, 200) }, laid = all.laid(over: blocks)
    #expect(laid.blocks.count == 4 && laid.translations == ["Còn 2", "Lưu", "Chủ nhật có người trực quầy", ""])
    // What doesn't belong together isn't put together, a number nobody asked about is passed over, and so is an essay.
    let odd = read("1+2| Còn 2, lưu\n9| Gì đó\n2| " + String(repeating: "dài ", count: 80), whole: true)
    #expect(odd.texts.isEmpty && odd.joined.isEmpty && !odd.covers(0))
    // Fences, other bars, a translation over two lines, the original said again.
    #expect(read("```\n1｜ Còn\n2 cái\n**5| Lakeside Books\n```", whole: true).texts == [0: "Còn 2 cái", 4: ""])
}

@Test func aLongPictureIsAskedAboutInParts() {
    let size = CGSize(width: 800, height: 9000)
    let blocks = (0..<120).map { block("Line number \($0) of a long page.", 20, CGFloat($0) * 72, 400) }
    let parts = PictureTranslator.parts(of: Array(0..<120), blocks: blocks, joinable: [(27, 28)], size: size)
    #expect(parts.count > 4 && parts.flatMap { $0 } == Array(0..<120) && parts.allSatisfy { $0.count <= PictureTranslator.mostBlocks })
    #expect(parts.contains { $0.contains(27) && $0.contains(28) })
    // Each part comes with the stretch of the picture it's on.
    let view = PictureTranslator.view(of: parts[1].map { blocks[$0] }, in: picture(800, 9000))
    #expect(view.width == 800 && view.height < 2400 && parts[1].allSatisfy { view.contains(blocks[$0].rect) })
    #expect(PictureTranslator.view(of: blocks, in: picture(900, 600)) == CGRect(x: 0, y: 0, width: 900, height: 600))
    // A usual screenshot goes in one.
    #expect(PictureTranslator.parts(of: Array(0..<30), blocks: blocks, joinable: [], size: CGSize(width: 1400, height: 900)).count == 1)
    #expect(PictureTranslator.parts(of: [], blocks: blocks, joinable: [], size: size).isEmpty)
}

@Test func theModelIsToldWhatItNeeds() {
    let message = PictureTranslator.message(["2 left", "two\nlines"], halves: [(0, 1)])
    #expect(message == "1| 2 left\n2| two lines\n\nMay be halves: 1+2")
    let seeing = PictureTranslator.instructions(for: "vi", sees: true), blind = PictureTranslator.instructions(for: "vi", sees: false)
    #expect(seeing.contains("Vietnamese") && seeing.contains("what the picture shows") && !blind.contains("You get the picture"))
    // A long text surely in the target isn't sent; a short one is, as its language is a guess.
    let blocks = [block("Hôm nay cả nhà đi chơi công viên từ sáng", 0, 0, 300), block("Menu", 0, 40, 60), block("Good morning", 0, 80, 90), block("1,100", 0, 120, 50)]
    #expect(ImageTranslation.asked(blocks, languages: ["vi-VT", "vi-VT", "en-US", nil], target: "vi") == [1, 2])
}

/// A model at work: what it writes comes in pieces, after a pause.
private final class SlowModel: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var pieces: [String] = []
    nonisolated(unsafe) static var pause = 0.0
    nonisolated(unsafe) static var bodies: [Data] = []
    private var isStopped = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { isStopped = true }
    override func startLoading() {
        if let stream = request.httpBodyStream {
            stream.open()
            var data = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(buffer, count: n) }
            Self.bodies.append(data)
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!, cacheStoragePolicy: .notAllowed)
        let pieces = Self.pieces, pause = Self.pause
        DispatchQueue.global().async { [self] in
            for piece in pieces {
                Thread.sleep(forTimeInterval: pause)
                if isStopped { return }
                let event: [String: Any] = ["candidates": [["content": ["parts": [["text": piece]]]]]]
                client?.urlProtocol(self, didLoad: Data("data: ".utf8) + (try! JSONSerialization.data(withJSONObject: event)) + Data("\n\n".utf8))
            }
            client?.urlProtocol(self, didLoad: Data("data: {\"candidates\":[{\"finishReason\":\"STOP\"}]}\n\n".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

@Test func aPictureIsTranslatedAsTheModelWrites() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SlowModel.self]
    var translator = PictureTranslator(client: AIClient(service: .gemini, key: "k"))
    translator.session = URLSession(configuration: configuration)
    let blocks = [block("2 left", 20, 20, 60), block("Save", 20, 60, 50), block("Kids go free!", 20, 100, 120)]
    final class Seen: @unchecked Sendable { let lock = NSLock(); var counts: [Int] = []; func add(_ n: Int) { lock.withLock { counts.append(n) } } }
    let seen = Seen()
    SlowModel.pieces = ["1| Còn 2\n", "2| Lưu\n3| Trẻ em ", "miễn phí!"]
    SlowModel.pause = 0.03
    SlowModel.bodies = []
    let answer = try await translator.translate(blocks, asked: [0, 1, 2], in: picture(400, 200), to: "vi") { seen.add($0.texts.count) }
    #expect(answer.texts == [0: "Còn 2", 1: "Lưu", 2: "Trẻ em miễn phí!"])
    #expect(seen.counts == [1, 2, 3])
    // The picture goes along with the pieces.
    let sent = String(decoding: try #require(SlowModel.bodies.first), as: UTF8.self)
    #expect(sent.contains("inline_data") && sent.contains("Kids go free!"))
    // One that doesn't start in time is given up, for a service to do it; one that stops half way leaves what it wrote.
    translator.patience = .milliseconds(80)
    SlowModel.pause = 0.6
    await #expect(throws: PictureTranslator.Failure.slow) { try await translator.translate(blocks, asked: [0, 1, 2], in: picture(400, 200), to: "vi") { _ in } }
    SlowModel.pause = 0.4
    translator.patience = .seconds(2)
    translator.lull = .milliseconds(150)
    let half = try await translator.translate(blocks, asked: [0, 1, 2], in: picture(400, 200), to: "vi") { _ in }
    #expect(half.texts == [0: "Còn 2"] && !half.covers(1))
    var filled = half
    filled.add(["Lưu", "Trẻ em miễn phí!"], at: [1, 2])
    #expect(filled.texts.count == 3)
}

@Test func whatIsWrittenSeveralTimesIsAskedAboutOnce() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [RepeatedModel.self]
    var translator = PictureTranslator(client: AIClient(service: .gemini, key: "k"))
    translator.session = URLSession(configuration: configuration)
    let blocks = [block("お買い得", 20, 20, 60), block("数量", 200, 60, 50), block("お買い得", 20, 100, 60), block("お買い得", 200, 150, 60)]
    let answer = try await translator.translate(blocks, asked: [0, 1, 2, 3], in: picture(400, 200), to: "vi") { _ in }
    #expect(answer.texts == [0: "Giá tốt", 1: "Số lượng", 2: "Giá tốt", 3: "Giá tốt"])
}

/// Knows two pieces and no third.
private final class RepeatedModel: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((#"data: {"candidates":[{"content":{"parts":[{"text":"1| Giá tốt\n2| Số lượng"}]},"finishReason":"STOP"}]}"# + "\n\n").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Test func theMarkForAsItIsIsNeverPartOfATranslation() {
    func answer(_ text: String) -> [Int: String] { PictureTranslator.answer(in: text, isWhole: true, count: 2, halves: [], pieces: ["SAMPLE", "数量"]).texts }
    #expect(answer("1| =SAMPLE\n2| = Số lượng") == [0: "", 1: "Số lượng"])
}

@Test func yenDoNotBecomeDong() {
    func money(_ words: String, _ original: String) -> String { PictureTranslator.inItsCurrency(words, of: original) }
    #expect(money("0đ～2.999đ", "0円～2999円") == "0 yên～2.999 yên")
    #expect(money("3.241 đồng (đã gồm thuế 3.500 VND)", "3,241円（税込3,500円）") == "3.241 yên (đã gồm thuế 3.500 yên)")
    // Words that begin with the letter, and prices that are in đồng.
    #expect(money("Mua 2 được giảm 500 yên", "2点で500円引き") == "Mua 2 được giảm 500 yên")
    #expect(money("2 đĩa 500 yên", "2皿500円") == "2 đĩa 500 yên")
    #expect(money("50.000đ", "50,000ドン") == "50.000đ")
}

@Test func aFewCharactersThatRanOverMayBeHalfOfTheLineAbove() {
    #expect(ImageTranslation.joinable([block("レンジで温めるだ", 20, 20, 160), block("け！", 20, 42, 40)]).count == 1)
    #expect(ImageTranslation.joinable([block("お買い得", 20, 20, 80), block("数量", 20, 42, 40)]).isEmpty)
}

/// Breaks off after one line, then answers what is asked next.
private final class BusyModel: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var asked: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var data = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        if let stream = request.httpBodyStream { stream.open(); while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(buffer, count: n) } }
        Self.asked.append(String(decoding: data, as: UTF8.self))
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        let events = Self.asked.count == 1
            ? [#"{"candidates":[{"content":{"parts":[{"text":"1| Còn 2\n"}]}}]}"#, #"{"error":{"code":503,"message":"This model is currently experiencing high demand."}}"#]
            : [#"{"candidates":[{"content":{"parts":[{"text":"1| Lưu\n2| Trẻ em miễn phí!"}]},"finishReason":"STOP"}]}"#]
        for event in events { client?.urlProtocol(self, didLoad: Data("data: \(event)\n\n".utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Test func whatABusyModelLeftOutIsAskedForOnceMore() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [BusyModel.self]
    var translator = PictureTranslator(client: AIClient(service: .gemini, key: "k"))
    translator.session = URLSession(configuration: configuration)
    BusyModel.asked = []
    let blocks = [block("2 left", 20, 20, 60), block("Save", 20, 60, 50), block("Kids go free!", 20, 100, 120)]
    let answer = try await translator.translate(blocks, asked: [0, 1, 2], in: picture(400, 200), to: "vi") { _ in }
    #expect(answer.texts == [0: "Còn 2", 1: "Lưu", 2: "Trẻ em miễn phí!"])
    // Only the rest, the second time.
    #expect(BusyModel.asked.count == 2 && BusyModel.asked.last?.contains("2 left\\n") == false)
}

@Test func aTitleIsNoHalfOfTheTextUnderIt() {
    #expect(ImageTranslation.joinable([block("Heads up: the key expires soon", 20, 20, 280), block("Rotate it before the weekend or the nightly job will stop", 20, 42, 380)]).isEmpty)
    #expect(ImageTranslation.joinable([block("Rotate it before the weekend or the", 20, 20, 380), block("nightly job will stop", 20, 42, 200)]).count == 1)
}

@Test func theLastHalfOfASentenceIsNotLeftInTheOriginal() {
    let pieces = ["P麺処ひばり西山店（持ち帰り", "対応店）", "青葉県東町市西区西山5条6丁目2-8", "ひばり"]
    func answer(_ text: String) -> PictureTranslator.Answer { PictureTranslator.answer(in: text, isWhole: true, count: 4, halves: [(0, 1)], pieces: pieces) }
    // “As it is” for the end of a line translated already: the two are one.
    #expect(answer("1| Hibari Nishiyama (bán mang đi)\n2| =\n4| =").joined == [[0, 1]])
    // A whole address left in Japanese is no answer; a logo's few letters are.
    let left = answer("1| Hibari Nishiyama (bán mang đi)\n2| =\n3| =\n4| =")
    #expect(!left.covers(2) && left.covers(3))
}

@Test func whoeverBeginsFirstIsHeard() async throws {
    final class Count: @unchecked Sendable { let lock = NSLock(); var n = 0; func next() -> Int { lock.withLock { n += 1; return n } } }
    func run(_ delays: [Double], fails: Set<Int> = []) async throws -> (String, Int) {
        let count = Count()
        var last = ""
        for try await text in PictureTranslator.first(after: .milliseconds(60), {
            let i = count.next()
            return AsyncThrowingStream { c in
                let task = Task {
                    try? await Task.sleep(for: .seconds(delays[i - 1]))
                    if fails.contains(i) { return c.finish(throwing: AIFailure.dropped) }
                    c.yield("\(i)"); c.yield("\(i)\(i)"); c.finish()
                }
                c.onTermination = { _ in task.cancel() }
            }
        }) { last = text }
        return (last, count.n)
    }
    #expect(try await run([0.01, 0]) == ("11", 1))
    #expect(try await run([1.5, 0.01]) == ("22", 2))
    // One fails while the other is still thinking.
    #expect(try await run([0.12, 0.2], fails: [1]) == ("22", 2))
    await #expect(throws: AIFailure.dropped) { _ = try await run([0.12, 0.2], fails: [1, 2]) }
}
