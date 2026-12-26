import Foundation

/// The free services limit requests now and then, for everyone on a network at once: Google then answers
/// nothing for a while. The other one stands in, and the limited one is left alone for some minutes.
public final class StandIns: @unchecked Sendable {
    public static let shared = StandIns()
    static let rest: TimeInterval = 600
    private let lock = NSLock()
    private var until: [TranslationService: Date] = [:]

    public func isResting(_ service: TranslationService, now: Date = Date()) -> Bool { lock.withLock { until[service].map { $0 > now } ?? false } }
    /// When a service that couldn't answer is asked again; nil for one that's asked now.
    public func rests(_ service: TranslationService, now: Date = Date()) -> Date? { lock.withLock { until[service].flatMap { $0 > now ? $0 : nil } } }
    func limited(_ service: TranslationService, now: Date = Date(), for rest: TimeInterval = StandIns.rest) { lock.withLock { until[service] = now.addingTimeInterval(rest) } }

    /// Asks one AI service, and the other when that one can't answer: at once, as waiting for a busy service may
    /// take long and lead nowhere. It's then left alone for some minutes. `ask` is told whether it's the backup's
    /// turn; once `hasBegun`, what came is the answer, and nobody starts over.
    func inTurn<T>(_ own: TranslationService, backup: TranslationService, hasBegun: () -> Bool = { false }, _ ask: (Bool) async throws -> T) async throws -> T {
        var failures: [Bool: Error] = [:]
        for isBackup in isResting(own) && !isResting(backup) ? [true, false] : [false, true] {
            let service = isBackup ? backup : own
            do {
                let result = try await ask(isBackup)
                wake(service)
                return result
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                let passes = Self.passes(error)
                // A connection may be back any moment.
                if passes { limited(service, for: error as? TranslationFailure == .network ? 30 : 300) }
                // The user's to put right, such as a key that's refused; or it has written something already.
                if hasBegun() || !isBackup && !passes { throw error }
                failures[isBackup] = error
            }
        }
        let mine = failures[false] ?? TranslationFailure.network
        if mine as? TranslationFailure == .network, failures[true] as? TranslationFailure == .network { throw mine }
        throw TranslationFailure.unavailable("\(own.title): \(mine.localizedDescription)\n\(backup.title), which was to step in: \(failures[true]?.localizedDescription ?? "")")
    }

    /// Whether a failure is the service's trouble of the moment, which another service doesn't share.
    public static func passes(_ error: Error) -> Bool {
        if error as? AIFailure == .dropped { return true }
        return switch error as? TranslationFailure { case .limited, .network, .unavailable: true; default: false }
    }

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
        if let backup = backups.first {
            return try await standIns.inTurn(service, backup: backup.service) { isBackup in
                (try await (isBackup ? backup : self).translate(text, to: target), isBackup ? backup.service : service)
            }
        }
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
