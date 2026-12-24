import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One message of a conversation with a model.
public struct AITurn: Equatable {
    public enum Role: String { case user, assistant }
    public var role: Role
    public var text: String
    /// JPEG pictures shown with the message.
    public var images: [Data]

    public init(_ role: Role, _ text: String, images: [Data] = []) {
        self.role = role
        self.text = text
        self.images = images
    }
}

/// Why there's no answer.
public enum AIFailure: LocalizedError, Equatable {
    case tooLong, tooMuch, declined, notReady, cannotSee, empty, dropped, cut

    public var errorDescription: String? {
        switch self {
        case .tooLong: return "This is too long for the model on this Mac."
        case .tooMuch: return "That's too much text to ask about at once."
        case .declined: return "The model declined to answer this."
        case .notReady: return "The model on this Mac isn't ready yet."
        case .cannotSee: return "This model can't look at pictures, and there's no text to read in this one."
        case .dropped: return "The connection dropped before the answer came. Try again."
        case .cut: return "The answer is longer than the service gives at once. Try with less text."
        case .empty: return "No answer came back. Try again."
        }
    }
}

/// The connections AI requests use, apart from the app's shared ones. Those remember for months that
/// a service speaks HTTP/3, and on some networks that connection dies silently while the model
/// thinks and nothing is sent: the answer was lost after some 6 seconds, again and again. A session
/// that remembers nothing starts on HTTP/2, which held up.
final class AIConnection: @unchecked Sendable {
    static let shared = AIConnection()
    private let lock = NSLock()
    private var current = AIConnection.make()
    private var lastUsed = Date()

    private static func make() -> URLSession { URLSession(configuration: .ephemeral) }

    /// The open one, or a new one after a pause, when it has likely been closed or could have moved to HTTP/3.
    func session() -> URLSession {
        lock.withLock {
            if Date().timeIntervalSince(lastUsed) > 60 { replace() }
            lastUsed = Date()
            return current
        }
    }

    /// Leaves a connection that failed; answers still coming over it aren't cut off.
    func renew(after failed: URLSession) {
        lock.withLock { if current === failed { replace() } }
    }

    private func replace() {
        // A request that has just been handed it may not have started yet: one started on a closed session crashes.
        let old = current
        DispatchQueue.global().asyncAfter(deadline: .now() + 120) { old.finishTasksAndInvalidate() }
        current = Self.make()
    }
}

/// Talks to an AI provider with the user's own key.
public struct AIClient {
    public let service: TranslationService
    let key: String
    let model: String
    /// Left to think as long as it does by itself.
    let thorough: Bool

    public init(service: TranslationService, key: String, model: String = "", thorough: Bool = false) {
        self.service = service
        self.thorough = thorough
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = model.isEmpty ? service.defaultModel ?? "" : model
    }

    /// Whether the service's models look at pictures. DeepSeek's chat models only read.
    public static func seesPictures(_ service: TranslationService) -> Bool { service.isAI && service != .deepSeek }

    func request(instructions: String, turns: [AITurn], stream: Bool) -> URLRequest {
        var request: URLRequest
        var body: [String: Any]
        switch service {
        case .claude:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            body = ["model": model, "max_tokens": 32000, "system": instructions, "messages": turns.map { turn in
                message(turn) { ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": $0]] }
            }]
            // Current models think before answering; this work needs little of it.
            if !thorough, model.range(of: #"^claude-(opus|sonnet|haiku|fable|mythos)-5"#, options: .regularExpression) != nil {
                body["output_config"] = ["effort": "low"]
            }
            // If a model declines the text, the API can retry on another one.
            if ["claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5"].contains(model) {
                request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
                body["fallbacks"] = "default"
            }
            if stream { body["stream"] = true }
        case .gemini:
            let name = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
            let method = stream ? "streamGenerateContent?alt=sse" : "generateContent"
            request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(name):\(method)")!)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            body = [
                "system_instruction": ["parts": [["text": instructions]]],
                "contents": turns.map { turn -> [String: Any] in
                    let pictures: [[String: Any]] = turn.images.map {
                        ["inline_data": ["mime_type": "image/jpeg", "data": $0.base64EncodedString()]]
                    }
                    return ["role": turn.role == .user ? "user" : "model", "parts": pictures + [["text": turn.text]]]
                },
            ]
            if thinksLong { body["generationConfig"] = ["thinkingConfig": ["thinkingLevel": "low"]] }
        default:
            let endpoint = ["deepSeek": "https://api.deepseek.com/chat/completions",
                            "grok": "https://api.x.ai/v1/chat/completions"][service.rawValue] ?? "https://api.openai.com/v1/chat/completions"
            request = URLRequest(url: URL(string: endpoint)!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            body = ["model": model, "messages": [["role": "system", "content": instructions]] + turns.map { turn in
                message(turn) { ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\($0)"]] }
            }]
            if thinksLong { body["reasoning_effort"] = "low" }
            if stream { body["stream"] = true }
        }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Models can take a while on a long text.
        request.timeoutInterval = thorough ? 240 : 90
        request.httpBody = WebTranslator.json(body)
        return request
    }

    /// Models that think for long before the first word unless told not to: a picture's description took
    /// 6 to 62 seconds that way. Gemini's Lite models hardly think, and those before 3 refuse the setting.
    private var thinksLong: Bool {
        guard !thorough else { return false }
        let models: String? = switch service {
        case .gemini: #"^gemini-(flash|pro|([3-9]|\d\d)(\.\d+)?-(flash|pro))(?!.*lite)"#
        case .openAI: #"^gpt-5(\.\d+)?(-mini|-nano)?(-\d{4}-\d\d-\d\d)?$"#
        default: nil
        }
        return models.map { model.range(of: $0, options: .regularExpression) != nil } ?? false
    }

    /// The same request without the thinking setting, when that's what the service refused: the user can
    /// name any model, and the next one may not take it. Nil if it was refused for something else.
    static func withoutThinking(_ request: URLRequest, status: Int, _ data: Data) -> URLRequest? {
        guard status == 400, let message = WebTranslator.errorMessage(in: data),
              message.range(of: "thinking|reasoning", options: [.regularExpression, .caseInsensitive]) != nil,
              var body = request.httpBody.flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any],
              body.removeValue(forKey: "generationConfig") != nil || body.removeValue(forKey: "reasoning_effort") != nil else { return nil }
        var request = request
        request.httpBody = WebTranslator.json(body)
        return request
    }

    /// A message as Claude and OpenAI take it: plain text, or parts when there are pictures.
    private func message(_ turn: AITurn, picture: (String) -> [String: Any]) -> [String: Any] {
        guard !turn.images.isEmpty else { return ["role": turn.role.rawValue, "content": turn.text] }
        let parts = turn.images.map { picture($0.base64EncodedString()) } + [["type": "text", "text": turn.text]]
        return ["role": turn.role.rawValue, "content": parts]
    }

    /// Opens the connection ahead of a question. Nothing of the user's goes with it.
    public static func warmUp(_ service: TranslationService) async {
        let client = AIClient(service: service, key: "")
        guard service.isAI, let host = client.request(instructions: "", turns: [], stream: false).url?.host else { return }
        var request = URLRequest(url: URL(string: "https://\(host)/")!, timeoutInterval: 10)
        request.httpMethod = "HEAD"
        _ = try? await AIConnection.shared.session().data(for: request)
    }

    /// Lost on the way rather than refused: worth asking again over a new connection.
    private static let passing: Set<URLError.Code> = [.networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed]

    /// The answer as it's written: each value is all of it so far. One that's cut off is asked for
    /// again, twice at most, and starts over. `session` is for tests.
    public func answer(instructions: String, turns: [AITurn], session: URLSession? = nil) -> AsyncThrowingStream<String, Error> {
        let request = request(instructions: instructions, turns: turns, stream: true)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for attempt in 0... {
                        let used = session ?? AIConnection.shared.session()
                        do {
                            try await stream(request, over: used, lastTry: attempt == 2) { continuation.yield($0) }
                            break
                        } catch let error as URLError where Self.passing.contains(error.code) {
                            guard attempt < 2 else { throw AIFailure.dropped }
                            AIConnection.shared.renew(after: used)
                        } catch is Busy {
                            // Often so for a moment, with the free and cheap models.
                            try await Task.sleep(for: .seconds(0.8 * Double(attempt + 1)))
                        }
                    }
                    continuation.finish()
                } catch let error as URLError {
                    continuation.finish(throwing: error.code == .cancelled ? CancellationError() : TranslationFailure.network)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct Busy: Error {}

    private func stream(_ request: URLRequest, over session: URLSession, lastTry: Bool, _ update: (String) -> Void) async throws {
        let (bytes, response) = try await session.bytes(for: request)
        if let response = response as? HTTPURLResponse, !(200..<300).contains(response.statusCode) {
            if [500, 503, 529].contains(response.statusCode), !lastTry { throw Busy() }
            var data = Data()
            for try await byte in bytes { data.append(byte); if data.count > 65_536 { break } }
            if let plain = Self.withoutThinking(request, status: response.statusCode, data) {
                return try await stream(plain, over: session, lastTry: lastTry, update)
            }
            try WebTranslator(service: service, key: key, model: model).check(response, data, target: "")
        }
        var text = ""
        var isCut = false
        for try await line in bytes.lines {
            if line.hasPrefix("data:"), Self.endsEarly(line.dropFirst(5)) { isCut = true }
            guard line.hasPrefix("data:"), let piece = try piece(of: line.dropFirst(5)), !piece.isEmpty else { continue }
            text += piece
            update(text)
        }
        if isCut { throw AIFailure.cut }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw AIFailure.empty }
    }

    /// Whether an event says the answer ends for its length: half a text isn't to pass for all of it.
    static func endsEarly(_ event: some StringProtocol) -> Bool {
        // Most events are a few words of the answer: only those that name a reason are read twice.
        guard event.contains("max_tokens") || event.contains("MAX_TOKENS") || event.contains("\"length\""),
              let object = (try? JSONSerialization.jsonObject(with: Data(event.utf8))) as? [String: Any] else { return false }
        return (object["delta"] as? [String: Any])?["stop_reason"] as? String == "max_tokens"
            || (object["candidates"] as? [[String: Any]])?.first?["finishReason"] as? String == "MAX_TOKENS"
            || (object["choices"] as? [[String: Any]])?.first?["finish_reason"] as? String == "length"
    }

    /// The text in one event of a streamed answer; nil for an event without any.
    func piece(of event: some StringProtocol) throws -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(event.utf8))) as? [String: Any] else { return nil }
        if let error = object["error"] as? [String: Any] {
            throw TranslationFailure.server(error["message"] as? String ?? "The service stopped answering.")
        }
        if let message = object["error"] as? String { throw TranslationFailure.server(message) }
        switch service {
        case .claude:
            let delta = object["delta"] as? [String: Any]
            if delta?["stop_reason"] as? String == "refusal" { throw AIFailure.declined }
            return delta?["text"] as? String
        case .gemini:
            if (object["promptFeedback"] as? [String: Any])?["blockReason"] != nil { throw AIFailure.declined }
            let candidate = (object["candidates"] as? [[String: Any]])?.first
            let parts = (candidate?["content"] as? [String: Any])?["parts"] as? [[String: Any]]
            // Thinking models send their notes along, marked as such.
            return parts?.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
        default:
            let delta = (object["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any]
            if let refusal = delta?["refusal"] as? String, !refusal.isEmpty { throw AIFailure.declined }
            return delta?["content"] as? String
        }
    }
}

/// A conversation about some clips: the first message holds them, the next ones change the answer.
public final class AIConversation {
    public enum Engine {
        case onDevice
        case web(AIClient)
    }

    public let engine: Engine
    private let instructions: String
    private var turns: [AITurn] = []
    /// The on-device session, which keeps what was said by itself.
    private var session: AnyObject?

    /// `turns` is what was said before, for one that goes on.
    public init(engine: Engine, instructions: String, turns: [AITurn] = []) {
        self.engine = engine
        self.instructions = instructions
        self.turns = turns
    }

    /// Whether pictures can be shown to the model, rather than only the text read in them.
    public var seesPictures: Bool {
        switch engine {
        case .onDevice: return OnDeviceAI.seesPictures
        case .web(let client): return AIClient.seesPictures(client.service)
        }
    }

    /// Sends a message and calls `update` with the answer so far. Returns the whole answer.
    @MainActor
    public func send(_ text: String, images: [Data] = [], exact: Bool = false, update: (String) -> Void) async throws -> String {
        let turn = AITurn(.user, text, images: images)
        var answer = ""
        switch engine {
        case .onDevice:
            var sent = turn
            if session == nil {
                session = try OnDeviceAI.session(instructions: instructions)
                // Going on from another model, or from another day: what was said comes along.
                sent = carrying(turn, room: 5000)
            }
            do {
                for try await part in OnDeviceAI.answer(sent, in: session, exact: exact) {
                    answer = part
                    if AIRunaway.cut(answer) != nil { break }
                    update(answer)
                }
                if AIRunaway.cut(answer) != nil {
                    // Once more from the start, not taking the likeliest word each time, which is what gets it stuck.
                    session = try OnDeviceAI.session(instructions: instructions)
                    for try await part in OnDeviceAI.answer(carrying(turn, room: 5000), in: session) {
                        answer = part
                        guard let cut = AIRunaway.cut(answer) else { update(answer); continue }
                        answer = cut
                        // It would go on from what it wrote.
                        session = nil
                        break
                    }
                }
            } catch AIFailure.tooLong where !turns.isEmpty {
                // A long conversation outgrows the small model: it goes on knowing the latest of it.
                session = try OnDeviceAI.session(instructions: instructions)
                for try await part in OnDeviceAI.answer(carrying(turn, room: 1500), in: session, exact: exact) {
                    answer = part
                    update(answer)
                }
            }
        case .web(let client):
            for try await part in client.answer(instructions: instructions, turns: turns + [turn]) {
                answer = part
                update(answer)
            }
        }
        if Task.isCancelled {
            // Stopped by the reader, who keeps what was written: the next message may be about it.
            if !answer.isEmpty { turns += [turn, AITurn(.assistant, answer)] }
            throw CancellationError()
        }
        answer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { throw AIFailure.empty }
        // Kept only once answered, so a message that failed isn't sent again with the next one.
        turns += [turn, AITurn(.assistant, answer)]
        return answer
    }

    /// A message with the latest of what was said before it, for a session that doesn't know it.
    private func carrying(_ turn: AITurn, room: Int) -> AITurn {
        guard !turns.isEmpty else { return turn }
        let said = turns.suffix(8).map { "\($0.role == .user ? "Person" : "You"): \($0.text.prefix(room / 2))" }.joined(separator: "\n")
        return AITurn(.user, "Said before in this conversation:\n\(said.suffix(room))\n\nNow, answer only this: \(turn.text)",
                      images: turns.flatMap(\.images).suffix(2) + turn.images)
    }

    /// Asks the first thing about some clips. `readyMade` is one of the app's own actions rather than
    /// words the user wrote. `language` is the one to answer in; nil for the clips' own, or that of a
    /// question. `varied` gives another answer than the likeliest one, for asking again.
    @MainActor
    public func ask(_ request: String, readyMade: Bool, texts: [String], images: [Data] = [], language: String?, known: [String],
                    varied: Bool = false, update: (String) -> Void) async throws -> String {
        var request = request, language = language, isOnDevice = false
        if case .onDevice = engine { isOnDevice = true }
        if isOnDevice, !readyMade {
            // Put in English too, which the small model follows much better.
            let sorted = try await AIConversation(engine: .onDevice, instructions: AIFollowUp.sorting).send(request + " =>", exact: true, update: { _ in })
            let kind = AIFollowUp.parse(sorted, words: request)
            if case .question = kind { language = language ?? AILanguage.of(request, known: known) }
            if !kind.words.isEmpty, kind.words != request { request += "\n(In English: \(kind.words))" }
        }
        let expected = language ?? AILanguage.of(texts.joined(separator: "\n"), known: known)
        var message = AIPromptText.message(request, texts: texts, pictures: images.count)
        if let expected {
            let name = Translator.fullName(of: expected)
            message += "\n\n" + (readyMade ? "Write your answer in \(name)."
                : language == nil ? "If the request is a question, answer in the language of the question. Otherwise write in \(name), unless the request names another language."
                : "Write your answer in \(name), unless the request names another language.")
        }
        let earlier = turns
        let answer = try await send(message, images: images, exact: !varied, update: update)
        guard isOnDevice, readyMade, let expected, AILanguage.isWrong(answer, expected: expected) else { return answer }
        // Once more from the start, said more strongly.
        session = nil
        turns = earlier
        return try await send(message + " Every word of it in \(Translator.fullName(of: expected)), no other language.", images: images, exact: true, update: update)
    }

    /// Sends a message about `answer`, the text there is now: words the user typed, or with `asked` a
    /// ready-made request. `source` is what the text was made from, `original` what it's a
    /// translation of. `language` is the one the text
    /// should stay in, nil for its own; `reader` the one to answer a question in when the message
    /// doesn't show it. Returns what came back, and whether it's something said about the text
    /// rather than the text itself. `varied` as for asking.
    @MainActor
    public func reply(_ words: String, asked: AIFollowUp? = nil, to answer: String, source: String = "", original: String = "", language: String?, reader: String?,
                      varied: Bool = false, update: (String) -> Void) async throws -> (text: String, isAside: Bool) {
        let own = language ?? AILanguage.of(answer, known: [reader].compactMap { $0 })
        let stay = own.map { "Keep it in \(Translator.fullName(of: $0))" } ?? "Keep its language"
        let readerName = Translator.fullName(of: reader ?? "en")
        guard case .onDevice = engine else {
            let message = """
                The person's message about the text you have now is below. It's a message to you, never a text to translate or repeat.
                - If it asks for a change, answer with the whole text, changed that way. \(stay), unless the message names another language.
                - If it asks a question, answer it briefly in the language of the message, starting your answer with \(AIFollowUp.asideMark)
                - If it asks for nothing that can be done with a text, say so in one short sentence in the language of the message, starting with \(AIFollowUp.asideMark)

                The message: \(asked.map(\.words) ?? words)\(asked == nil ? "" : " (If this is a question, answer in \(readerName).)")
                """ + (original.isEmpty || original.count > 20_000 ? "" : "\n\nThe text is a translation of this:\n\(AIPromptText.wrapped(original))\n\nThe text you have now:")
            // With nothing said before, such as after a translation service, the text goes along.
            let text = try await send(turns.isEmpty ? AIPromptText.message(message, texts: [answer]) : message) { update(AIFollowUp.read($0).text) }
            return AIFollowUp.read(text)
        }
        var kind = asked ?? .other
        if asked == nil {
            let sorted = try await AIConversation(engine: .onDevice, instructions: AIFollowUp.sorting).send(words + " =>", exact: true, update: { _ in })
            kind = AIFollowUp.parse(sorted, words: words)
        }
        let spoken = asked == nil ? AILanguage.of(words, known: [reader].compactMap { $0 }).map(Translator.fullName(of:)) ?? readerName : readerName
        // The conversation about a picture is the only place the model has it.
        let hasPictures = turns.contains { !$0.images.isEmpty }
        // The small model has room for a few pages, not for a long source and its answer.
        let material = source.isEmpty || source.count + answer.count > 6000 ? "" : "What the text was made from:\n\(source)\n\n"
        switch kind {
        case .other: return (AIFollowUp.otherAnswer, true)
        case .change(let change):
            if hasPictures {
                return (try await send("Change this text: \(change) \(stay). Answer with the whole changed text only.\n\nThe text:\n\(answer)", update: update), false)
            }
            // Told everything anew each time: with a long conversation behind it, the small model loses its way.
            let editor = AIConversation(engine: .onDevice, instructions: """
                You edit a person's text. Make the change they ask for, all through the text. \
                Never add anything that isn't in what you were given. Answer with the whole edited text only. \(stay), unless the change names another language.
                """)
            // "Shorter" alone changes a word or two: it needs a number to go by.
            let change = change.range(of: #"\b(short(er|en)?|summar\w+)\b"#, options: [.regularExpression, .caseInsensitive]) == nil ? change
                : "\(change) Keep only the main points, in at most \(max(answer.split(whereSeparator: \.isWhitespace).count / 2, 5)) words."
            let needsMore = change.range(of: #"\b(longer|details?|add|include|mention|missing)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            let order = "\(needsMore ? material : "")The change: \(change)\n\nThe text:\n\(answer)"
            var edited = AIFollowUp.withoutEcho(try await editor.send(order, exact: !varied, update: update))
            // A ready-made change never asks for another language.
            if asked != nil, let own, AILanguage.isWrong(edited, expected: own) {
                edited = AIFollowUp.withoutEcho(try await AIConversation(engine: .onDevice, instructions: "You edit a person's text. Write only in \(Translator.fullName(of: own)). Answer with the whole edited text only.")
                    .send(order, exact: true, update: update))
            }
            return AIFollowUp.isSame(edited, answer) ? (AIFollowUp.unchangedAnswer, true) : (edited, false)
        case .question(let question):
            if hasPictures { return (try await send("\(question)\nAnswer briefly in \(spoken).", update: update), true) }
            let teacher = AIConversation(engine: .onDevice, instructions: """
                You answer a person's question about a text in \(spoken), in two or three plain sentences, without lists or Markdown signs. \
                If the text doesn't say, answer from what you know, and say so if you don't know.
                """)
            return (try await teacher.send("\(material)\(original.isEmpty || original.count + answer.count > 6000 ? "" : "The original:\n\(original)\n\n")\(original.isEmpty ? "The text" : "Its translation, the text the question is about"):\n\(answer)\n\nThe question: \(asked == nil ? "\(words) (\(question))" : question)", exact: !varied, update: update), true)
        }
    }
}

/// Pictures made small enough to send.
public enum AIPicture {
    /// The longest side models look at; anything larger is only slower and dearer.
    static let side = 1568

    public static func jpeg(at url: URL) -> Data? { CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(jpeg(from:)) }

    /// From a picture in any format macOS reads, such as one on the clipboard.
    public static func jpeg(from data: Data) -> Data? { CGImageSourceCreateWithData(data as CFData, nil).flatMap(jpeg(from:)) }

    /// The text in a picture, for a model that can't look at it.
    public static func text(in data: Data, languages: [String]) async -> String? {
        guard let image = image(from: data) else { return nil }
        return await TextRecognizer.textWithTables(in: image, languages: languages)
    }

    private static func jpeg(from source: CGImageSource) -> Data? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side,
              ] as CFDictionary) else { return nil }
        return jpeg(of: image)
    }

    static func jpeg(of image: CGImage) -> Data? {
        // JPEG has no transparency: see-through parts would come out black, hiding dark text.
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        let data = NSMutableData()
        guard let flat = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, flat, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    static func image(from jpeg: Data) -> CGImage? {
        CGImageSourceCreateWithData(jpeg as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }
}
