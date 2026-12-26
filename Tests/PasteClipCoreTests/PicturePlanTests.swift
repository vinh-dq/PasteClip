import Testing
@testable import PasteClipCore

private func plan(_ chosen: TranslationService? = nil, service: TranslationService = .google, own: TranslationService? = nil, usesAI: Bool = true, standsIn: Bool = true,
                  isOffline: Bool = false) -> PicturePlan {
    .plan(chosen: chosen, service: service, own: own, usesAI: usesAI, standsIn: standsIn, isOffline: isOffline)
}

@Test func automaticAsksTheUsersModelThenAServiceThenThisMac() {
    #expect(plan(own: .gemini) == PicturePlan(model: .gemini, service: .google, mac: true))
    #expect(plan(service: .claude) == PicturePlan(model: .claude, service: .google, mac: true))
    #expect(plan() == PicturePlan(service: .google, mac: true))
    #expect(plan(service: .deepL, own: .gemini) == PicturePlan(model: .gemini, service: .deepL, mac: true))
    #expect(plan(own: .gemini, isOffline: true) == PicturePlan(mac: true))
    // AI turned off, and nobody to stand in.
    #expect(plan(own: .gemini, usesAI: false) == PicturePlan(service: .google, mac: true))
    #expect(plan(service: .gemini, standsIn: false) == PicturePlan(model: .gemini))
}

@Test func picturesStayOnThisMacWhenItWasChosen() {
    for own in [nil, TranslationService.gemini] {
        #expect(plan(.apple, own: own) == PicturePlan(mac: true))
        #expect(plan(.apple, service: .gemini, own: own) == PicturePlan(mac: true))
        // Text is translated here: pictures aren't sent anywhere either, unless the user says so.
        #expect(plan(service: .apple, own: own) == PicturePlan(mac: true))
    }
}

@Test func aTranslatorPickedForPicturesIsUsed() {
    #expect(plan(.google, own: .gemini) == PicturePlan(service: .google, mac: true))
    #expect(plan(.gemini, service: .bing) == PicturePlan(model: .gemini, service: .bing, mac: true))
    #expect(plan(.gemini, standsIn: false) == PicturePlan(model: .gemini))
    // Its pick is kept while AI is off, and something else does it.
    #expect(plan(.gemini, usesAI: false) == PicturePlan(service: .google, mac: true))
}
