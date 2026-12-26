import Foundation
@testable import PasteClipCore
import Testing

/// The services a user sets up are known to the whole app, so these take turns.
@Suite(.serialized) struct OtherServiceTests {
    private func settings() -> (AppSettings, UserDefaults) {
        let defaults = UserDefaults(suiteName: "other-\(UUID().uuidString)")!
        return (AppSettings(defaults: defaults), defaults)
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
    }

    @Test func anAddressIsTakenAsGuidesGiveIt() {
        #expect(OtherService.address(from: " https://ai.example.com/v1/ ") == "https://ai.example.com/v1")
        #expect(OtherService.address(from: "https://ai.example.com/v1/chat/completions") == "https://ai.example.com/v1")
        #expect(OtherService.address(from: "ai.example.com/api/v1/models") == "https://ai.example.com/api/v1")
        #expect(OtherService.address(from: "localhost:8080/v1") == "http://localhost:8080/v1")
        #expect(OtherService.address(from: "http://127.0.0.1:1234/v1") == "http://127.0.0.1:1234/v1")
    }

    @Test func onlyThisMacGoesWithoutHTTPS() {
        for bad in ["", "   ", "http://ai.example.com/v1", "http://192.168.1.5:8080/v1", "http://localhost.example.com/v1", "http://localhost@example.com/v1",
                    "ftp://ai.example.com", "file:///tmp/x", "https://", "https://a b.com", "https://user:pass@example.com/v1", "https://example.com/v1?key=1"] {
            #expect(OtherService.address(from: bad) == nil, "\(bad)")
        }
        #expect(OtherService(name: "", address: "http://localhost:8080/v1").isLocal && !OtherService(name: "", address: "https://ai.example.com").isLocal)
    }

    @Test func aKeyIsForOneServerOnly() {
        func same(_ a: String, _ b: String) -> Bool { OtherService(name: "", address: a).isSamePlace(as: OtherService(name: "", address: b)) }
        #expect(same("https://ai.example.com/v1", "https://AI.example.com:443/api/v2"))
        for other in ["https://ai.example.org/v1", "https://ai.example.com.evil.example/v1", "https://ai.example.com:8443/v1", "http://localhost/v1"] {
            #expect(!same("https://ai.example.com/v1", other), "\(other)")
        }
        #expect(!same("http://localhost:8080/v1", "http://localhost:1234/v1"))
    }

    @Test func requestsGoToItsAddressWithAKeyOnlyIfThereIsOne() throws {
        let service = TranslationService.tryingOut(OtherService(name: "Mine", address: "https://ai.example.com/v1", seesPictures: true))
        let request = AIClient(service: service, key: "k", model: "sample").request(instructions: "", turns: [AITurn(.user, "x")], stream: true)
        #expect(request.url?.absoluteString == "https://ai.example.com/v1/chat/completions" && request.value(forHTTPHeaderField: "Authorization") == "Bearer k")
        #expect(try body(request)["model"] as? String == "sample" && body(request)["reasoning_effort"] == nil)
        #expect(WebTranslator(service: service, key: "").modelsRequest().url?.absoluteString == "https://ai.example.com/v1/models")
        #expect(WebTranslator(service: service, key: "").modelsRequest().value(forHTTPHeaderField: "Authorization") == nil)
        #expect(AIClient.seesPictures(service) && !TranslationService.allCases.contains(service))
        // A key is never sent to another service once this one is gone.
        #expect(AIClient(service: .other("other-gone"), key: "k").request(instructions: "", turns: [], stream: false).url?.host == "removed.invalid")
    }

    @Test func itIsKeptAndTakenOutWhole() throws {
        let (settings, defaults) = settings()
        var mine = OtherService(name: "Mine", address: "https://ai.example.com/v1")
        let service = TranslationService.other(mine.id)
        settings.keep(mine)
        settings.aiService = service
        settings.translationService = service
        settings.pictureService = service
        settings.translationModels[mine.id] = "sample"
        settings.aiAllowed = [mine.id]
        let again = AppSettings(defaults: defaults)
        #expect(again.otherServices == [mine] && again.aiService == service && again.translationService == service && service.title == "Mine")
        #expect(TranslationService.allCases.last == service)

        mine.name = "Renamed"
        again.keep(mine)
        #expect(again.aiAllowed == [mine.id] && again.otherServices.count == 1)
        // Somewhere else now: agreed to anew.
        mine.address = "https://ai.example.org/v1"
        again.keep(mine)
        #expect(again.aiAllowed.isEmpty)

        again.removeOther(mine.id)
        #expect(again.otherServices.isEmpty && again.aiService == nil && again.translationService == .google && again.pictureService == nil && again.translationModels.isEmpty)
        #expect(service.other == nil && !TranslationService.allCases.contains(service))
    }

    @Test func namesOfServicesStayAsTheyWereSaved() {
        for name in ["google", "bing", "apple", "googleCloud", "deepL", "microsoft", "openAI", "claude", "gemini", "deepSeek", "grok", "qwen", "kimi", "glm", "other-1"] {
            #expect(TranslationService(rawValue: name)?.rawValue == name)
        }
        #expect(TranslationService(rawValue: "nothing") == nil)
    }

    @Test func theNewServicesAreToldToThinkLittle() throws {
        func sent(_ service: TranslationService, _ model: String = "", thorough: Bool = false) throws -> [String: Any] {
            try body(AIClient(service: service, key: "k", model: model, thorough: thorough).request(instructions: "", turns: [AITurn(.user, "x")], stream: true))
        }
        #expect(try sent(.qwen)["enable_thinking"] as? Bool == false && sent(.qwen, thorough: true)["enable_thinking"] == nil)
        #expect(try sent(.kimi)["reasoning_effort"] as? String == "low" && sent(.glm)["reasoning_effort"] as? String == "low")
        #expect(try sent(.glm, "glm-4.6")["reasoning_effort"] == nil && sent(.qwen, "qwen-plus")["enable_thinking"] == nil)
        #expect(WebTranslator(service: .qwen, key: "k").modelsRequest().url?.host == "dashscope-intl.aliyuncs.com")
        #expect(WebTranslator(service: .kimi, key: "k").modelsRequest().url?.absoluteString == "https://api.moonshot.ai/v1/models")
        #expect(WebTranslator(service: .glm, key: "k").modelsRequest().url?.absoluteString == "https://api.z.ai/api/paas/v4/models")
    }

    @Test func modelsThatOnlyReadArentSentPictures() {
        for model in ["", "glm-5.3-flash", "glm-5.3-flashx", "glm-5.4", "glm-4.6v-flash", "glm-5v"] { #expect(AIClient.seesPictures(.glm, model: model), "\(model)") }
        for model in ["glm-4.7-flash", "glm-4.5-flash", "glm-4.7-flashx", "glm-5.3", "glm-5.2"] { #expect(!AIClient.seesPictures(.glm, model: model), "\(model)") }
        #expect(!AIConversation(engine: .web(AIClient(service: .glm, key: "k", model: "glm-4.7-flash")), instructions: "").seesPictures)
        #expect(AIClient.seesPictures(.qwen) && AIClient.seesPictures(.kimi))
    }

    @Test func aUsedUpFreeQuotaIsntABadKey() throws {
        let qwen = WebTranslator(service: .qwen, key: "k")
        let refused = try #require(HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: 403, httpVersion: nil, headerFields: nil))
        let quota = Data(#"{"error":{"message":"The free tier of the model has been exhausted.","code":"AllocationQuota.FreeTierOnly"}}"#.utf8)
        #expect { try qwen.check(refused, quota, target: "vi") } throws: { $0.localizedDescription.hasPrefix("The free quota for qwen3.8-flash is used up.") }
        #expect(throws: TranslationFailure.badKey) { try qwen.check(refused, Data(#"{"error":{"message":"Access denied"}}"#.utf8), target: "vi") }
    }

    @Test func whatAModelThoughtIsNotPartOfItsAnswer() {
        #expect(AIClient.withoutNotes("<think>hm</think>\n\nXin chào") == "Xin chào")
        #expect(AIClient.withoutNotes("<thi") == "" && AIClient.withoutNotes("\n<think>still") == "")
        #expect(AIClient.withoutNotes("Use <think> here") == "Use <think> here" && AIClient.withoutNotes("<b>x</b>") == "<b>x</b>")
    }
}
