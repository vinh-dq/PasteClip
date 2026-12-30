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
    /// Answers in place of the services, in tests.
    nonisolated(unsafe) static var testing: URLSession?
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
    /// None or one: a struct can't hold itself.
    /// Off for who takes what there is of a broken answer and asks for the rest by itself.
    var asksAgain = true
    private var backups: [AIClient] = []
    private var tookOver: (@MainActor (Bool) -> Void)?

    public init(service: TranslationService, key: String, model: String = "", thorough: Bool = false) {
        self.service = service
        self.thorough = thorough
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = model.isEmpty ? service.defaultModel ?? "" : model
    }

    /// Whether the service's `model` (its default when empty) looks at pictures. DeepSeek's large one only reads,
    /// and so do most of GLM's, the free ones among them.
    public static func seesPictures(_ service: TranslationService, model: String = "") -> Bool {
        if let other = service.other { return other.seesPictures }
        let model = model.isEmpty ? service.defaultModel ?? "" : model
        return switch service {
        case .deepSeek: model.hasPrefix("deepseek-flash")
        case .glm: model.range(of: #"^glm-(5\.3-flash|5\.[4-9]|[6-9]|\d+(\.\d+)?v)"#, options: [.regularExpression, .caseInsensitive]) != nil
        default: service.isAI
        }
    }

    public var seesPictures: Bool { Self.seesPictures(service, model: model) }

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
            if ["claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-6", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-6", "claude-sonnet-5-5"].contains(model) {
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
            request = URLRequest(url: URL(string: service.base + "/chat/completions")!)
            if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            body = ["model": model, "messages": [["role": "system", "content": instructions]] + turns.map { turn in
                message(turn) { ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\($0)"]] }
            }]
            if thinksLong {
                switch service {
                // A switch instead of a measure.
                case .qwen: body["enable_thinking"] = false
                case .deepSeek: body["thinking"] = ["type": "disabled"]
                default:
                    let canSkipIt = model.range(of: #"^(grok-4\.3|gpt-6(\.\d+)?-(luna|terra))"#, options: .regularExpression) != nil
                    body["reasoning_effort"] = canSkipIt ? "none" : "low"
                }
            }
            if stream { body["stream"] = true }
        }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Models can take a while on a long text, and one on this Mac to load.
        request.timeoutInterval = thorough || service.isLocal ? 240 : 90
        request.httpBody = WebTranslator.json(body)
        return request
    }

    /// Models that think for long before the first word unless told not to: a picture's description took
    /// 6 to 62 seconds that way. Gemini's Lite models hardly think, and those before 3 refuse the setting.
    private var thinksLong: Bool {
        guard !thorough else { return false }
        let models: String? = switch service {
        case .gemini: #"^gemini-(flash|pro|([3-9]|\d\d)(\.\d+)?-(flash|pro))(?!.*lite)"#
        case .openAI: #"^gpt-[5-9](\.\d+)?(-mini|-nano|-luna|-terra|-sol|-astra)?(-\d{4}-\d\d-\d\d)?$"#
        case .deepSeek: #"^deepseek-(flash|v[4-9])"#
        case .grok: #"^grok-(4\.[3-9]$|4\.[3-9]-latest|[5-9])"#
        case .qwen: #"^qwen(3\.[5-9]|[4-9])"#
        case .kimi: #"^kimi-k([3-9]|\d\d)"#
        case .glm: #"^glm-(5\.[3-9]|[6-9])"#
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
              ["generationConfig", "reasoning_effort", "enable_thinking", "thinking"].contains(where: { body.removeValue(forKey: $0) != nil }) else { return nil }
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
        guard service.isAI, !service.isLocal, let host = client.request(instructions: "", turns: [], stream: false).url?.host else { return }
        var request = URLRequest(url: URL(string: "https://\(host)/")!, timeoutInterval: 10)
        request.httpMethod = "HEAD"
        _ = try? await AIConnection.shared.session().data(for: request)
    }

    /// Lost on the way rather than refused: worth asking again over a new connection.
    private static let passing: Set<URLError.Code> = [.networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed]

    /// This one, with another service to ask when it can't answer. `tookOver` is told whose turn it is, before each.
    public func backed(by other: AIClient?, tookOver: @escaping @MainActor (Bool) -> Void) -> AIClient {
        var copy = self
        copy.backups = other.map { [$0] } ?? []
        copy.tookOver = tookOver
        return copy
    }

    /// The answer as it's written: each value is all of it so far. One that's cut off is asked for
    /// again, twice at most, and starts over. `session` is for tests.
    public func answer(instructions: String, turns: [AITurn], session: URLSession? = nil) -> AsyncThrowingStream<String, Error> {
        // One that only reads is no help with a picture.
        let backup = backups.first.flatMap { $0.seesPictures || turns.allSatisfy(\.images.isEmpty) ? $0 : nil }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if let backup {
                        var hasBegun = false
                        try await StandIns.shared.inTurn(service, backup: backup.service, hasBegun: { hasBegun }) { isBackup in
                            await tookOver?(isBackup)
                            try await (isBackup ? backup : self).write(instructions, turns, over: session, tries: 1) {
                                hasBegun = true
                                continuation.yield($0)
                            }
                        }
                    } else {
                        try await write(instructions, turns, over: session, tries: 3) { continuation.yield($0) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Asks this service alone. `tries` is how often a busy one is asked; a lost connection is made anew once at least.
    private func write(_ instructions: String, _ turns: [AITurn], over session: URLSession?, tries: Int, _ update: (String) -> Void) async throws {
        let request = request(instructions: instructions, turns: turns, stream: true)
        do {
            for attempt in 1... {
                let used = session ?? AIConnection.testing ?? AIConnection.shared.session()
                do {
                    return try await stream(request, over: used, lastTry: attempt >= tries, firstTry: attempt == 1, update)
                } catch let error as URLError where Self.passing.contains(error.code) {
                    guard attempt < max(tries, 2) else { throw AIFailure.dropped }
                    AIConnection.shared.renew(after: used)
                } catch is Broken {
                    // By chance, most of the time: the same question is answered in full the next time.
                    AIConnection.shared.renew(after: used)
                } catch is Busy {
                    // Often so for a moment, with the free and cheap models.
                    try await Task.sleep(for: .seconds(0.8 * Double(attempt)))
                }
            }
        } catch let error as URLError {
            throw error.code == .cancelled ? CancellationError() : TranslationFailure.network
        }
    }

    private struct Busy: Error {}
    /// The answer stopped in the middle, without its length being the reason.
    private struct Broken: Error {}

    private func stream(_ request: URLRequest, over session: URLSession, lastTry: Bool, firstTry: Bool, _ update: (String) -> Void) async throws {
        let (bytes, response) = try await session.bytes(for: request)
        if let response = response as? HTTPURLResponse, !(200..<300).contains(response.statusCode) {
            if [500, 503, 529].contains(response.statusCode), !lastTry { throw Busy() }
            var data = Data()
            for try await byte in bytes { data.append(byte); if data.count > 65_536 { break } }
            if let plain = Self.withoutThinking(request, status: response.statusCode, data) {
                return try await stream(plain, over: session, lastTry: lastTry, firstTry: firstTry, update)
            }
            try WebTranslator(service: service, key: key, model: model).check(response, data, target: "")
        }
        var text = ""
        var isCut = false, isBlocked = false, hasEnded = false, isRecited = false
        for try await line in bytes.lines {
            if line.hasPrefix("data:"), Self.endsEarly(line.dropFirst(5)) { isCut = true }
            if line.hasPrefix("data:"), Self.ends(line.dropFirst(5)) { hasEnded = true }
            // Gemini takes some well-known facts for a quotation, one time and not the next.
            if line.contains("\"RECITATION\"") { isRecited = true }
            if line.hasPrefix("data:"), Self.isBlocked(line.dropFirst(5)) { (isCut, isBlocked) = (true, true) }
            let piece: String?
            do { piece = line.hasPrefix("data:") ? try self.piece(of: line.dropFirst(5)) : nil } catch TranslationFailure.server(let message) {
                // Accepted, then given up by the service.
                throw TranslationFailure.unavailable(message)
            }
            guard let piece, !piece.isEmpty else { continue }
            text += piece
            // Until its notes are over, there's nothing to show.
            let answer = Self.withoutNotes(text)
            if !answer.isEmpty { update(answer) }
        }
        text = Self.withoutNotes(text)
        // Every known service says when it's done. One of the user's own may not, and is taken at its word.
        let isBroken = !hasEnded && service.other == nil && !text.isEmpty && asksAgain
        // All of its room went into thinking, which runs away by chance as well.
        if isBroken || isRecited || isCut && !isBlocked && text.isEmpty, firstTry, asksAgain { throw Broken() }
        if isBroken { throw AIFailure.dropped }
        if isBlocked, text.isEmpty { throw AIFailure.declined }
        if isCut { throw AIFailure.cut }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw AIFailure.empty }
    }

    /// An answer without what the model thought before it: some, above all on this Mac, write it in the answer itself.
    static func withoutNotes(_ text: String) -> String {
        let start = text.drop(while: \.isWhitespace)
        guard start.hasPrefix("<think>") else {
            // Perhaps the start of the mark, still being written.
            return !start.isEmpty && start.count < 7 && "<think>".hasPrefix(start) ? "" : text
        }
        guard let end = start.range(of: "</think>") else { return "" }
        return String(start[end.upperBound...].drop(while: \.isWhitespace))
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

    /// Whether an event is the end of an answer, whatever the reason. Words of the answer are never read for it: they'd have
    /// their quotation marks escaped.
    static func ends(_ event: some StringProtocol) -> Bool {
        event.contains("[DONE]") || event.contains("\"message_stop\"")
            || event.range(of: #""(finishReason|finish_reason|stop_reason)"\s*:\s*""#, options: .regularExpression) != nil
    }

    /// Whether an event says the service itself broke the answer off, for what is in it.
    static func isBlocked(_ event: some StringProtocol) -> Bool {
        guard event.contains("finishReason") || event.contains("content_filter"),
              let object = (try? JSONSerialization.jsonObject(with: Data(event.utf8))) as? [String: Any] else { return false }
        return ["SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII", "LANGUAGE"].contains((object["candidates"] as? [[String: Any]])?.first?["finishReason"] as? String)
            || (object["choices"] as? [[String: Any]])?.first?["finish_reason"] as? String == "content_filter"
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
    private var instructions: String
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
        case .web(let client): return client.seesPictures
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
                sent = carrying(turn, room: 9000)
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
        if case .onDevice = engine { answer = AnswerBlock.withoutLoneBullet(answer) }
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
    /// question. `varied` gives another answer than the likeliest one, for asking again. `action` is the ready-made
    /// one it is, and `read` the text macOS read in the pictures, for the model on this Mac, which misreads small print.
    @MainActor
    public func ask(_ request: String, readyMade: Bool, texts: [String], images: [Data] = [], language: String?, known: [String],
                    varied: Bool = false, action: AIAction? = nil, note: String? = nil, read: [String] = [], update: (String) -> Void) async throws -> String {
        var request = request, language = language, isOnDevice = false
        if case .onDevice = engine { isOnDevice = true }
        if isOnDevice, readyMade, let note {
            // At the end of the request, or beside a form, the small model passed over it.
            if action == .reply, let text = texts.first, images.isEmpty { return try await answer(text, saying: note, language: language ?? AILanguage.of(text, known: known), varied: varied, update: update) }
            request = "\(request.replacingOccurrences(of: AIPromptText.added(note), with: ""))\n\nMost important, and before anything said above: \(try await Self.inEnglish(note))"
        }
        if isOnDevice, readyMade, note == nil, let action, var guide = AIGuide(action, texts: texts, pictures: images.count) {
            // The form takes the place of the request, which asks for them unless it's about a page.
            guide.findsTasks = action == .keyPoints && request.contains("☐")
            let expected = language ?? AILanguage.of((texts + read).joined(separator: "\n"), known: known)
            if let answer = try await fill(guide, texts: texts, images: images, read: read, language: expected, varied: varied, update: update) { return answer }
        }
        if isOnDevice, !readyMade {
            // Put in English too, which the small model follows much better.
            let sorted = try await AIConversation(engine: .onDevice, instructions: AIFollowUp.sorting).send(request + " =>", exact: true, update: { _ in })
            let kind = AIFollowUp.parse(sorted, words: request)
            if case .question = kind { language = language ?? AILanguage.of(request, known: known) }
            if let guide = AIGuide(asked: request, english: AIFollowUp.english(sorted, words: request), texts: texts, pictures: images.count),
               let answer = try await fill(guide, texts: texts, images: images, read: read, language: language ?? AILanguage.of(request, known: known), varied: varied, update: update) { return answer }
            if !kind.words.isEmpty, kind.words != request { request += "\n(In English: \(kind.words))" }
            // Told in general which answers are laid out, the small model put bullets in an e-mail too.
            if turns.isEmpty, AIPromptText.asksForText(kind.words.isEmpty ? request : kind.words) {
                instructions = AIPromptText.instructions(language: language)
                session = nil
                request += "\nWrite it in full, in whole sentences, ready to use."
            }
        }
        let expected = language ?? AILanguage.of(texts.joined(separator: "\n"), known: known)
        var message = AIPromptText.message(request, texts: texts, pictures: images.count) + AIPromptText.reading(read)
        if let expected {
            let name = Translator.fullName(of: expected)
            message += "\n\n" + (readyMade ? "Write your answer in \(name)."
                : language == nil ? "If the request is a question, answer in the language of the question. Otherwise write in \(name), unless the request names another language."
                : "Write your answer in \(name), unless the request names another language.")
        }
        let earlier = turns
        let answer = try await send(message, images: images, exact: !varied, update: update)
        // Services do it too, the smaller models: English notes were answered in English though Vietnamese was asked for.
        // What the user typed along may name another language, and a text to use keeps its own.
        guard readyMade, isOnDevice || language != nil && note == nil && action.map({ $0.look != .plain }) == true, let expected, AILanguage.isWrong(answer, expected: expected) else { return answer }
        // Once more from the start, said more strongly.
        session = nil
        turns = earlier
        do {
            return try await send(message + " Every word of it in \(Translator.fullName(of: expected)), no other language.", images: images, exact: true, update: update)
        } catch where !(error is CancellationError) && !isOnDevice {
            // There is an answer, if in the wrong language.
            turns = earlier + [AITurn(.user, message, images: images), AITurn(.assistant, answer)]
            update(answer)
            return answer
        }
    }

    /// A reply that says what the user noted, by Apple's model. It's told to turn the note into a message, with examples:
    /// told to answer the message, it said the note back ("I say thanks."), or the message.
    @MainActor
    private func answer(_ message: String, saying note: String, language: String?, varied: Bool, update: (String) -> Void) async throws -> String {
        let base = language.map(Translator.base(of:)), isVietnamese = base == "vi"
        let words = AILanguage.of(note, known: ["en", "vi"]) == base ? note : try await Self.inEnglish(note)
        let examples = isVietnamese ? """
            Got: Trưa nay đi ăn không bạn?
            Note: bận rồi, hẹn thứ Sáu
            Message: Trưa nay mình bận rồi, thứ Sáu đi được không bạn?

            Got: Anh gửi em bản vẽ phòng khách, em xem nhé.
            Note: cảm ơn, hỏi khi nào bắt đầu làm
            Message: Em nhận được rồi, cảm ơn anh. Khi nào thì mình bắt đầu làm ạ?
            """ : """
            Got: Are you joining us for lunch today?
            Note: say no, ask for Friday
            Message: Sorry, I can't make it today. How about Friday?

            Got: Here is the drawing of the living room, please have a look.
            Note: thank them, ask when the work starts
            Message: Got it, thank you! When does the work start?
            """
        let writer = AIConversation(engine: .onDevice, instructions: """
            A person got a message and noted in a few words what to answer. You write the message they send back: everything in the note, said by them \
            to the one who wrote, in one to three short sentences. You never repeat the message they got, and add nothing that isn't in the note.\
            \(language.map { " Always write in \(Translator.fullName(of: $0))." } ?? "")

            \(examples)
            """)
        let answer = try await writer.send("Got: \(message)\nNote: \(words)\nMessage:", exact: !varied, update: update)
        turns += [AITurn(.user, AIPromptText.message("Write a reply to this that says: \(words)", texts: [message])), AITurn(.assistant, answer)]
        session = nil
        return answer
    }

    /// What the user typed, for Apple's model, which follows English much better.
    @MainActor
    static func inEnglish(_ words: String) async throws -> String {
        guard AILanguage.of(words, known: ["en", "vi"]) != "en" else { return words }
        let english = try await AIConversation(engine: .onDevice, instructions: "You translate into English what a person wants an assistant to do. Answer with the translation only, as short as the original. Leave names and numbers as they are.")
            .send(words, exact: true, update: { _ in })
        return english.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”")))
    }

    /// Something typed in a chat about what goes along with it, for Apple's model: nil when it doesn't ask for a summary or an
    /// explanation, and is to be sent as it is.
    @MainActor
    public func explain(_ request: String, action: AIAction?, typed: Bool, texts: [String], images: [Data], read: [String], language: String?, varied: Bool,
                        update: (String) -> Void) async throws -> String? {
        guard case .onDevice = engine, !texts.isEmpty || !images.isEmpty else { return nil }
        var guide = action.flatMap { AIGuide($0, texts: texts, pictures: images.count) }
        if guide == nil, typed {
            let sorted = try await AIConversation(engine: .onDevice, instructions: AIFollowUp.sorting).send(request + " =>", exact: true, update: { _ in })
            guide = AIGuide(asked: request, english: AIFollowUp.english(sorted, words: request), texts: texts, pictures: images.count)
        }
        guard let guide else { return nil }
        return try await fill(guide, texts: texts, images: images, read: read, language: language, varied: varied, update: update)
    }

    /// The last answer in fewer words, by Apple's model; nil if it's too short for that, or another model answers.
    @MainActor
    public func shorten(_ answer: String, language: String?, varied: Bool, update: (String) -> Void) async throws -> String? {
        guard case .onDevice = engine, let guide = AIGuide(shorter: answer) else { return nil }
        let shorter = try await fill(guide, texts: [answer], images: [], read: [], language: language, varied: varied, update: update)
        return shorter.flatMap { $0.count < answer.count ? $0 : nil }
    }

    /// The last answer in simpler words, in the same way.
    @MainActor
    public func simplify(_ answer: String, language: String?, varied: Bool, update: (String) -> Void) async throws -> String? {
        guard case .onDevice = engine, let guide = AIGuide(simpler: answer) else { return nil }
        return try await fill(guide, texts: [answer], images: [], read: [], language: language, varied: varied, update: update)
    }

    /// Has Apple's model fill in a form. Nil if it couldn't, for something else to be tried.
    @MainActor
    private func fill(_ guide: AIGuide, texts: [String], images: [Data], read: [String], language: String?, varied: Bool, update: (String) -> Void) async throws -> String? {
        if images.count > 1 {
            // One after another: shown together, it mixed them up.
            var parts: [String] = []
            for (i, image) in images.enumerated() {
                let title = "## " + (language.map(Translator.base(of:)) == "vi" ? "Ảnh" : "Picture") + " \(i + 1)\n"
                var one = guide
                (one.least, one.most) = (2, images.count > 3 ? 3 : 5)
                let before = turns
                guard let part = try await fill(one, texts: i == 0 ? texts : [], images: [image], read: i < read.count ? [read[i]] : [], language: language, varied: varied,
                                                update: { update((parts + [title + $0]).joined(separator: "\n\n")) }) else { return nil }
                turns = before
                parts.append(title + part)
            }
            let answer = parts.joined(separator: "\n\n")
            turns += [AITurn(.user, guide.ask, images: images), AITurn(.assistant, answer)]
            return answer
        }
        let name = language.map(Translator.fullName(of:))
        var guide = guide
        guide.language = name
        guide.fit(texts: texts, read: read)
        // Without its words there's less it can tell of a picture; asked for more, it made things up.
        if guide.kind == .picture, !guide.isPage, read.allSatisfy(\.isEmpty) { (guide.least, guide.most) = (1, min(guide.most, 4)) }
        var read = read, stressed = false, varied = varied, long: String?
        // Once more without the words of the picture when it's too much, in the right language, or not stuck.
        for attempt in 0..<4 {
            let message = (guide.parts.isEmpty ? AIPromptText.message(guide.ask, texts: texts, pictures: images.count) + AIPromptText.reading(read)
                : "\(guide.ask)\n\n\(images.isEmpty ? "The text" : "The text in the picture"), in \(guide.parts.count) parts:\n\(AIPromptText.wrapped(guide.numbered))")
                + (name.map { "\n\nWrite all of it in \($0)" + (stressed ? ", topics too, and no word in another language." : ".") } ?? "")
            let turn = AITurn(.user, message, images: images)
            var answer = "", isStuck = false
            do {
                for try await part in guide.answer(turn, varied: varied) {
                    if let cut = AIRunaway.cut(part) { (answer, isStuck) = (cut, true); break }
                    answer = part
                    update(answer)
                }
            } catch AIFailure.tooLong where !read.isEmpty {
                read = []
                guide.fit(texts: texts, read: [])
                (guide.least, guide.most) = (1, min(guide.most, 4))
                continue
            } catch let failure as AIFailure where failure != .empty {
                throw failure
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Ended in the middle of a form: what is there will do.
                if answer.isEmpty { return nil }
            }
            if Task.isCancelled {
                if !answer.isEmpty { turns += [turn, AITurn(.assistant, answer)] }
                throw CancellationError()
            }
            guard !answer.isEmpty else { return nil }
            if attempt < 3, isStuck { varied = true; continue }
            if attempt == 0, !stressed, let language, AILanguage.isWrong(answer, expected: language) { stressed = true; continue }
            if let budget = guide.budget, AIGuide.words(in: AIGuide.parted(answer).points) > budget, long == nil {
                // Longer than it should be: once more with less room, and the shorter of the two.
                long = answer
                guide.words = max(guide.words * 6 / 10, 10)
                continue
            }
            if let first = long, AIGuide.words(in: first) < AIGuide.words(in: answer) { answer = first }
            turns += [turn, AITurn(.assistant, answer)]
            // The next message is told of it in words, not as a form.
            session = nil
            return answer
        }
        return nil
    }

    /// Sends a message about `answer`, the text there is now: words the user typed, or with `asked` a
    /// ready-made request. `source` is what the text was made from, `original` what it's a
    /// translation of. `language` is the one the text
    /// should stay in, nil for its own; `reader` the one to answer a question in when the message
    /// doesn't show it. Returns what came back, and whether it's something said about the text
    /// rather than the text itself. `varied` as for asking. `aside` is given what is said about the text while it's written.
    @MainActor
    public func reply(_ words: String, asked: AIFollowUp? = nil, to answer: String, source: String = "", original: String = "", language: String?, reader: String?,
                      varied: Bool = false, aside: (String) -> Void = { _ in }, update: (String) -> Void) async throws -> (text: String, isAside: Bool) {
        let own = language ?? AILanguage.sure(answer, known: [reader].compactMap { $0 })
        let stay = own.map { "Keep it in \(Translator.fullName(of: $0))" } ?? "Keep its language"
        let readerName = Translator.fullName(of: reader ?? "en")
        guard case .onDevice = engine else {
            let message = """
                The person's message about the text you have now is below. It's a message to you, never a text to translate or repeat.
                - If it asks for a change, answer with the whole text, changed that way and laid out as it is. \(stay), unless the message names another language.
                - If it asks a question or for an explanation, answer it fully and to the point in the language of the message, starting your answer with \(AIFollowUp.asideMark) \
                Explaining the text means saying what it says and means, point by point, not how it was translated. Several points are Markdown bullets.
                - If it asks for something that has nothing to do with the text, do it or answer it from what you know, as a helpful assistant would, in the language of the message, starting with \(AIFollowUp.asideMark) Never remark that the text doesn't say it.

                The message: \(asked.map(\.words) ?? words)\(asked == nil ? "" : " (If this is a question, answer in \(readerName).)")
                """ + (original.isEmpty || original.count > 20_000 ? "" : "\n\nThe text is a translation of this:\n\(AIPromptText.wrapped(original))\n\nThe text you have now:")
            // With nothing said before, such as after a translation service, the text goes along.
            // So it does beside a translation: the version on screen may not be the last one spoken of.
            let text = try await send(turns.isEmpty || !original.isEmpty ? AIPromptText.message(message, texts: [answer]) : message) { part in
                let read = AIFollowUp.read(part)
                if read.isAside { aside(read.text) }
                update(read.text)
            }
            // Some end lines with two spaces, Markdown's sign for a line break.
            let read = AIFollowUp.read(text)
            return (read.text.replacingOccurrences(of: "[ \t]+\n", with: "\n", options: .regularExpression), read.isAside)
        }
        var kind = asked ?? .other
        if asked == nil, AIFollowUp.asksToExplain(words) {
            kind = .question("What does this say, and what does it mean? Go through it point by point.")
        } else if asked == nil {
            let sorted = try await AIConversation(engine: .onDevice, instructions: AIFollowUp.sorting).send(words + " =>", exact: true, update: { _ in })
            kind = AIFollowUp.parse(sorted, words: words)
        }
        let spoken = asked == nil ? AILanguage.of(words, known: [reader].compactMap { $0 }).map(Translator.fullName(of:)) ?? readerName : readerName
        // The conversation about a picture is the only place the model has it.
        let hasPictures = turns.contains { !$0.images.isEmpty }
        // The small model has room for a few pages, not for a long source and its answer.
        let material = source.isEmpty || source.count + answer.count > 6000 ? "" : "What the text was made from:\n\(source)\n\n"
        switch kind {
        // Left to answer it all the same, the small model said that it had closed the window, and named the same breakfast twice.
        case .other: return (AIFollowUp.otherAnswer, true)
        case .change(let change):
            if hasPictures {
                return (try await send("Change this text: \(change) \(stay). Answer with the whole changed text only.\n\nThe text:\n\(answer)", update: update), false)
            }
            // Told everything anew each time: with a long conversation behind it, the small model loses its way.
            let editor = AIConversation(engine: .onDevice, instructions: """
                You edit a person's text. Make the change they ask for, all through the text. \
                Never add anything that isn't in what you were given. Answer with the whole edited text only\(AnswerBlock.hasSigns(answer) || answer.contains("\n- ") ? ", with its headings, bullets, tables and ** signs" : ""). \(stay), unless the change names another language.
                """)
            // "Shorter" alone changes a word or two: it needs a number to go by.
            let change = change.range(of: #"\b(short(er|en)?|summar\w+)\b"#, options: [.regularExpression, .caseInsensitive]) == nil ? change
                : "\(change) Keep only the main points, in at most \(max(answer.split(whereSeparator: \.isWhitespace).count / 2, 5)) words."
            if change.contains("Keep only the main points"), let guide = AIGuide(shorter: answer),
               let shorter = try await AIConversation(engine: .onDevice, instructions: "").fill(guide, texts: [answer], images: [], read: [], language: own, varied: varied, update: update),
               shorter.count < answer.count { return (shorter, false) }
            if asked != nil, change == AISuggestion.simpler.request, let guide = AIGuide(simpler: answer),
               let simpler = try await AIConversation(engine: .onDevice, instructions: "").fill(guide, texts: [answer], images: [], read: [], language: own, varied: varied, update: update) {
                return (simpler, false)
            }
            // "Longer": from what it was made of. Asked to add from it, the model put all of it under the answer.
            if asked != nil, change == AIRefinement.longer.request, !source.isEmpty, AIGuide(shorter: answer) != nil, let guide = AIGuide(.explain, texts: [source], pictures: 0),
               let longer = try await AIConversation(engine: .onDevice, instructions: "").fill(guide, texts: [source], images: [], read: [], language: own, varied: varied, update: update),
               longer.count > answer.count { return (longer, false) }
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
            if hasPictures { return (try await send("\(question)\nAnswer in \(spoken), fully and to the point.", update: update), true) }
            let teacher = AIConversation(engine: .onDevice, instructions: """
                You answer a person's question about a text in \(spoken), fully and to the point: the answer first, then, when there is more than one point to it, a line for each that starts with "- ". \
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

    /// A part of a picture, no larger than models look at.
    static func jpeg(of image: CGImage, showing part: CGRect) -> Data? {
        guard let cut = image.cropping(to: part) else { return nil }
        let scale = min(1, CGFloat(side) / CGFloat(max(cut.width, cut.height)))
        guard scale < 1 else { return jpeg(of: cut) }
        guard let context = CGContext(data: nil, width: max(Int(CGFloat(cut.width) * scale), 1), height: max(Int(CGFloat(cut.height) * scale), 1), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(cut, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        return context.makeImage().flatMap(jpeg(of:))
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
