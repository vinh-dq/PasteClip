import Foundation

/// Who translates the text of a picture, in the order they're tried: a model that looks at the picture, a translation service
/// that gets only the text, and Apple's translation on this Mac. Measured on made-up signs, menus and tables, Apple's language
/// model was both the slowest and the most often wrong (a left-luggage sign became a laundry), so it isn't among them.
public struct PicturePlan: Equatable {
    /// The service whose model sees the picture.
    public var model: TranslationService?
    /// The service that gets the text, when there's no model or for what it left out.
    public var service: TranslationService?
    /// Whether this Mac translates: alone, or when the others can't be reached.
    public var mac: Bool

    public init(model: TranslationService? = nil, service: TranslationService? = nil, mac: Bool = false) {
        (self.model, self.service, self.mac) = (model, service, mac)
    }

    /// - `chosen`: who the user picked for pictures; nil is Automatic.
    /// - `service`: the one text is translated with.
    /// - `own`: the AI service the user's key is for, once they've agreed to things being sent there.
    /// - `usesAI`: AI is turned on.
    /// - `standsIn`: another service may do it when one can't.
    public static func plan(chosen: TranslationService?, service: TranslationService, own: TranslationService?, usesAI: Bool, standsIn: Bool, isOffline: Bool) -> PicturePlan {
        // Who gets the text when a model can't, and who does it without one.
        let plain: TranslationService? = service == .apple ? nil : service.isAI ? .google : service
        if let chosen, usesAI || !chosen.isAI {
            // Chosen for its privacy: then nothing leaves this Mac, whatever happens.
            if chosen == .apple { return PicturePlan(mac: true) }
            if chosen.isAI { return PicturePlan(model: chosen, service: standsIn ? plain : nil, mac: standsIn) }
            return PicturePlan(service: chosen, mac: standsIn)
        }
        // Who translates on this Mac doesn't expect their pictures to be sent anywhere.
        if service == .apple || isOffline { return PicturePlan(mac: true) }
        if service.isAI {
            guard usesAI else { return PicturePlan(service: service, mac: standsIn) }
            return PicturePlan(model: service, service: standsIn ? plain : nil, mac: standsIn)
        }
        return PicturePlan(model: usesAI ? own : nil, service: service, mac: standsIn)
    }
}

extension TranslationService {
    /// As it's said in a menu or a few words.
    public var shortTitle: String {
        switch self {
        case .google: "Google"
        case .bing: "Bing"
        case .apple: "This Mac"
        default: title
        }
    }
}
