import Foundation

/// The free services limit requests now and then, for everyone on a network at once: Google then answers
/// nothing for a while. The other one stands in, and the limited one is left alone for some minutes.
public final class StandIns: @unchecked Sendable {
    public static let shared = StandIns()
    static let rest: TimeInterval = 600
    private let lock = NSLock()
    private var until: [TranslationService: Date] = [:]

    public func isResting(_ service: TranslationService, now: Date = Date()) -> Bool { lock.withLock { until[service].map { $0 > now } ?? false } }
    func limited(_ service: TranslationService, now: Date = Date()) { lock.withLock { until[service] = now.addingTimeInterval(Self.rest) } }
    /// The user wants it tried again.
    public func wake(_ service: TranslationService) { lock.withLock { until[service] = nil } }

    /// Who will likely be asked, to get ready for it.
    public func likely(for service: TranslationService, standIn: Bool) -> TranslationService {
        guard standIn, isResting(service), let other = Self.other(than: service), !isResting(other) else { return service }
        return other
    }

    /// Who can take over from a service: only among those that need no key, so nothing is paid for.
    static func other(than service: TranslationService) -> TranslationService? {
        switch service {
        case .google: .bing
        case .bing: .google
        default: nil
        }
    }
}

extension WebTranslator {
    /// Translates, with the other free service when this one is limiting requests and `standIn` allows
    /// it. Returns who did it.
    public func translate(_ text: String, to target: String, standIn: Bool) async throws -> (result: TranslationResult, by: TranslationService) {
        guard standIn, let next = StandIns.other(than: service) else { return (try await translate(text, to: target), service) }
        var other = self
        other.service = next
        let order = standIns.isResting(service) && !standIns.isResting(next) ? [other, self] : [self, other]
        var first: Error?
        for translator in order {
            do {
                let result = try await translator.translate(text, to: target)
                standIns.wake(translator.service)
                return (result, translator.service)
            } catch let error as TranslationFailure {
                if error == .limited { standIns.limited(translator.service) }
                // Without a connection the other one can't be reached either.
                if error == .network { throw error }
                // Said about the service the user chose.
                if translator.service == service || first == nil { first = error }
            }
        }
        throw first ?? TranslationFailure.limited
    }
}
