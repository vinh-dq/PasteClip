import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's language model on this Mac: free, private and offline. It needs macOS 26 with Apple
/// Intelligence on, and looks at pictures from macOS 27.
public enum OnDeviceAI {
    public enum State: Equatable {
        case ready
        /// Apple Intelligence is off in System Settings.
        case turnedOff
        /// macOS hasn't finished getting the model, which it does on its own.
        case downloading
        /// This Mac or this macOS doesn't have it.
        case unsupported
    }

    public static var state: State {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else { return .unsupported }
        switch SystemLanguageModel.default.availability {
        case .available: return .ready
        case .unavailable(.appleIntelligenceNotEnabled): return .turnedOff
        case .unavailable(.modelNotReady): return .downloading
        default: return .unsupported
        }
        #else
        return .unsupported
        #endif
    }

    static var seesPictures: Bool {
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) { return true }
        #endif
        return false
    }

    static func session(instructions: String) throws -> AnyObject {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *), state == .ready else { throw AIFailure.notReady }
        // The guardrails for changing text the user already has, rather than for writing new text:
        // the stricter ones refuse to summarize ordinary news.
        let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
        return LanguageModelSession(model: model, instructions: instructions)
        #else
        throw AIFailure.notReady
        #endif
    }

    /// Loads the model ahead of a question, so the first words don't wait for it.
    public static func prewarm() {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *), state == .ready else { return }
        LanguageModelSession(model: SystemLanguageModel(guardrails: .permissiveContentTransformations)).prewarm()
        #endif
    }

    /// A session that knows what was said in another, and goes on by itself.
    static func fork(_ session: AnyObject?) -> AnyObject? {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *), let session = session as? LanguageModelSession else { return nil }
        return LanguageModelSession(model: SystemLanguageModel(guardrails: .permissiveContentTransformations), transcript: session.transcript)
        #else
        return nil
        #endif
    }

    /// The answer as it's written: each value is all of it so far. `exact` takes the likeliest words
    /// every time, for sorting and editing, where variety is only a chance to go wrong.
    static func answer(_ turn: AITurn, in session: AnyObject?, exact: Bool = false) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            #if canImport(FoundationModels)
            guard #available(macOS 26.0, *), let session = session as? LanguageModelSession else {
                return continuation.finish(throwing: AIFailure.notReady)
            }
            let task = Task {
                do {
                    for try await part in session.streamResponse(to: prompt(for: turn), options: exact ? GenerationOptions(sampling: .greedy) : GenerationOptions()) { continuation.yield(part.content) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: failure(for: error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
            #else
            continuation.finish(throwing: AIFailure.notReady)
            #endif
        }
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private static func prompt(for turn: AITurn) -> Prompt {
        #if compiler(>=6.4)
        if #available(macOS 27.0, *), !turn.images.isEmpty {
            let pictures = turn.images.compactMap(AIPicture.image(from:)).map { Attachment($0) }
            return Prompt {
                turn.text
                for picture in pictures { picture }
            }
        }
        #endif
        return Prompt(turn.text)
    }

    @available(macOS 26.0, *)
    private static func failure(for error: Error) -> Error {
        #if compiler(>=6.4)
        if #available(macOS 27.0, *), let error = error as? LanguageModelError {
            switch error {
            case .contextSizeExceeded: return AIFailure.tooLong
            case .guardrailViolation, .refusal: return AIFailure.declined
            default: return error
            }
        }
        #endif
        guard let error = error as? LanguageModelSession.GenerationError else { return error }
        switch error {
        case .exceededContextWindowSize: return AIFailure.tooLong
        case .guardrailViolation, .refusal: return AIFailure.declined
        case .assetsUnavailable: return AIFailure.notReady
        default: return error
        }
    }
    #endif
}
