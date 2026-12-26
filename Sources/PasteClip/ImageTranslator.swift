import AppKit
import PasteClipCore
import SystemConfiguration
import Translation

/// Translates the text in an image and draws the translation where the text was: with the user's AI, which looks at the
/// picture (`PictureTranslator`), else with the translation service chosen in Settings.
final class ImageTranslator {
    /// The text found in an image: read once, then translated into any language.
    struct Reading {
        let blocks: [TextBlock]
        /// The language of each block, one of those text is read in; nil for one without letters.
        let languages: [String?]
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private let settings: AppSettings
    private let access: AIAccess
    private var keys: APIKeys { access.keys }

    init(settings: AppSettings, access: AIAccess) {
        self.settings = settings
        self.access = access
    }

    /// Who translates now (see `PicturePlan`).
    private var plan: PicturePlan {
        PicturePlan.plan(chosen: settings.pictureService, service: settings.translationService, own: access.usesKey && !access.needsConsent ? access.keyService : nil,
                         usesAI: settings.aiEnabled, standsIn: settings.translationStandIn, isOffline: Self.isOffline)
    }

    /// Who would translate a picture now, in a word.
    var likely: String {
        let plan = plan
        return (plan.model ?? plan.service ?? .apple).shortTitle
    }

    /// Who the user can pick, besides Automatic.
    var choices: [TranslationService] { Self.choices(settings, keys) }

    static func choices(_ settings: AppSettings, _ keys: APIKeys) -> [TranslationService] {
        let ai = settings.aiEnabled ? TranslationService.allCases.filter { $0.isAI && keys.hasKey($0) && AIClient.seesPictures($0, model: settings.translationModels[$0.rawValue] ?? "") } : []
        let service = settings.translationService
        return ai + [.google] + ([.google, .apple].contains(service) || service.isAI ? [] : [service]) + [.apple]
    }

    /// Picks who translates pictures from now on. Picking an AI service agrees to pictures being sent there.
    static func choose(_ service: TranslationService?, in settings: AppSettings) {
        settings.pictureService = service
        if let service, service.isAI, !settings.aiAllowed.contains(service.rawValue) { settings.aiAllowed.append(service.rawValue) }
    }

    private func client(for service: TranslationService) -> AIClient? {
        let key = keys.key(for: service)
        // The small model unless another is named: it answers in a second or two, and the picture makes up for the rest.
        return key.isEmpty && service.needsKey ? nil : AIClient(service: service, key: key, model: settings.translationModels[service.rawValue] ?? "")
    }

    /// Whether this Mac has no network at all, which it knows without asking anyone.
    private static var isOffline: Bool {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        let route = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { SCNetworkReachabilityCreateWithAddress(nil, $0) } }
        var flags = SCNetworkReachabilityFlags()
        guard let route, SCNetworkReachabilityGetFlags(route, &flags) else { return false }
        return !flags.contains(.reachable)
    }

    /// Opens the connection to whoever will translate, while the text is still being read.
    func getReady() {
        guard let model = plan.model.flatMap(client) else { return }
        Task { await PictureTranslator(client: model).warmUp() }
    }

    /// Finds the text in an image. A small image is read at twice its size, which Vision reads
    /// small letters much better at. Its layout (paragraphs, list items, table cells) is read at
    /// the same time, on macOS 26, to tell which lines make up a paragraph.
    @MainActor
    func read(_ image: CGImage) async throws -> Reading {
        let languages = settings.textLanguages
        let reading = await Task.detached(priority: .userInitiated) { () -> Reading in
            let page = await TextRecognizer.page(image, languages: languages)
            let blocks = ImageTranslation.blocks(from: page.lines, size: CGSize(width: image.width, height: image.height), regions: page.regions)
            return Reading(blocks: blocks, languages: ImageTranslation.languages(of: blocks, allowed: languages))
        }.value
        guard !reading.blocks.isEmpty else { throw Failure(message: TextRecognizer.nothingFoundMessage) }
        return reading
    }

    /// The first language in Settings that some of the text isn't in.
    func defaultTarget(for reading: Reading) -> String {
        ImageTranslation.target(for: reading.languages, priority: settings.translationTargets)
    }

    /// A picture with its text translated.
    struct Result {
        var image: CGImage
        /// Where each translation went.
        var spots: [ImageTranslation.Spot]
        /// What went wrong with any language that couldn't be translated; the rest still is.
        var problem: String?
        /// Who translated, in a word.
        var by: String
        /// It wasn't who should have.
        var isStandIn: Bool
    }

    /// `image` with its text in `target`. Text already in that language is left as it is. `progress` gets the picture with what
    /// is translated so far, as a model answers.
    @MainActor
    func translate(_ image: CGImage, reading: Reading, to target: String, progress: @escaping @MainActor (CGImage, [ImageTranslation.Spot]) -> Void) async throws -> Result {
        var reading = reading, translations: [String], problem: String?
        var plan = plan
        let first = plan.model ?? plan.service ?? .apple
        var by = first
        let needed = reading.languages.contains { $0.map { !ImageTranslation.isAlready($0, in: target) } ?? false }
        var answer: PictureTranslator.Answer?
        if let service = plan.model, needed {
            if let model = client(for: service) {
                answer = try await self.answer(of: model, about: reading, in: image, to: target, mayFail: plan.service != nil || plan.mac, progress: progress)
            } else if settings.pictureService == service {
                throw Failure(message: keys.hasKey(service) ? APIKeys.stillInKeychain : "Add an API key for \(service.title) in Settings → Translation")
            }
            plan.model = nil
        }
        if var answer {
            let missing = reading.languages.indices.filter { i in !answer.covers(i) && reading.languages[i].map { !ImageTranslation.isAlready($0, in: target) } == true }
            if !missing.isEmpty, plan.service != nil || plan.mac {
                // What it left out, or didn't get to.
                let left = Reading(blocks: missing.map { reading.blocks[$0] }, languages: missing.map { reading.languages[$0] })
                let others = try await translate(left, to: target, with: plan)
                answer.add(others.texts, at: missing)
                problem = others.problem
            }
            let laid = answer.laid(over: reading.blocks)
            reading = Reading(blocks: laid.blocks, languages: laid.blocks.map { _ in nil })
            translations = laid.translations
        } else {
            let made = try await translate(reading, to: target, with: plan)
            (translations, problem, by) = (made.texts, made.problem, made.by)
        }
        guard translations.contains(where: { !$0.isEmpty }) else {
            throw Failure(message: problem ?? "The text is already in \(Translator.name(of: target))")
        }
        let blocks = reading.blocks
        let rendered = await Task.detached(priority: .userInitiated) {
            ImageTranslation.rendered(image, blocks: blocks, translations: translations, language: target)
        }.value
        guard let rendered else { throw Failure(message: "Couldn't draw the translation") }
        return Result(image: rendered.image, spots: rendered.spots, problem: problem, by: by.shortTitle, isStandIn: by != first)
    }

    /// What the model says, drawn as it comes; nil when nothing came, and a translation service has to do.
    @MainActor
    private func answer(of model: AIClient, about reading: Reading, in image: CGImage, to target: String, mayFail: Bool,
                        progress: @escaping @MainActor (CGImage, [ImageTranslation.Spot]) -> Void) async throws -> PictureTranslator.Answer? {
        let blocks = reading.blocks
        let sketch = Sketch(image, blocks: blocks, target: target, show: progress)
        defer { sketch.stop() }
        do {
            return try await PictureTranslator(client: model).translate(blocks, asked: ImageTranslation.asked(blocks, languages: reading.languages, target: target), in: image, to: target) { answer in
                Task { @MainActor in sketch.draw(answer) }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // With nobody to stand in for it, the user is told why.
            if !mayFail { throw error }
            return nil
        }
    }

    /// Draws a translation while it's being written: always the newest there is, one at a time and not too often, so that
    /// the picture fills in rather than flickers.
    @MainActor
    private final class Sketch {
        private let image: CGImage, blocks: [TextBlock], target: String, show: @MainActor (CGImage, [ImageTranslation.Spot]) -> Void
        private var waiting: PictureTranslator.Answer?, isDrawing = false, isStopped = false

        init(_ image: CGImage, blocks: [TextBlock], target: String, show: @escaping @MainActor (CGImage, [ImageTranslation.Spot]) -> Void) {
            (self.image, self.blocks, self.target, self.show) = (image, blocks, target, show)
            // A page scrolled through takes longer to draw than it's worth.
            isStopped = image.width * image.height > 14_000_000
        }

        func stop() { isStopped = true }

        func draw(_ answer: PictureTranslator.Answer) {
            waiting = answer
            guard !isDrawing, !isStopped else { return }
            isDrawing = true
            Task { @MainActor in
                while let answer = waiting, !isStopped {
                    waiting = nil
                    let (image, blocks, target) = (image, blocks, target)
                    let made = await Task.detached(priority: .userInitiated) { () -> (image: CGImage, spots: [ImageTranslation.Spot])? in
                        let laid = answer.laid(over: blocks)
                        guard laid.translations.contains(where: { !$0.isEmpty }) else { return nil }
                        return ImageTranslation.rendered(image, blocks: laid.blocks, translations: laid.translations, language: target)
                    }.value
                    if let made, !isStopped { show(made.image, made.spots) }
                    try? await Task.sleep(for: .milliseconds(350))
                }
                isDrawing = false
            }
        }
    }

    /// One translation per block, empty for those already in `target`, by the plan's service, or this Mac when it can't be
    /// reached. Blocks go in one request per language, since a service works out one language per request (in one request, the
    /// Japanese in a mostly Vietnamese image would come back untranslated), all at once.
    @MainActor
    private func translate(_ reading: Reading, to target: String, with plan: PicturePlan) async throws -> (texts: [String], problem: String?, by: TranslationService) {
        var groups: [String: [Int]] = [:]
        for (i, language) in reading.languages.enumerated() {
            guard let language, !ImageTranslation.isAlready(language, in: target) else { continue }
            groups[language, default: []].append(i)
        }
        let service = plan.service ?? .apple, mac = plan.mac
        if service == .apple, #unavailable(macOS 26.0) {
            // Before macOS 26 Apple's service only works inside a window's view.
            throw Failure(message: "Translating pictures on this Mac needs macOS 26. Pick another translator in Settings → Translation")
        }
        let key = keys.key(for: service)
        guard !service.needsKey || !key.isEmpty else {
            throw Failure(message: keys.hasKey(service) ? APIKeys.stillInKeychain : "Add an API key for \(service.title) in Settings → Translation")
        }
        let translator = WebTranslator(service: service, key: key, region: settings.microsoftRegion,
                                       model: settings.translationModels[service.rawValue] ?? "", linesOfAnImage: true)
        var results = [String](repeating: "", count: reading.blocks.count)
        var problem: String?, by = service
        let standIn = settings.translationStandIn
        // A button or menu says too little for a service to go by; models see it among the others.
        if !service.isAI {
            for (language, indices) in groups {
                for i in indices {
                    if let term = InterfaceTerms.translation(of: reading.blocks[i].text, to: target) { results[i] = term }
                }
                groups[language] = indices.filter { results[$0].isEmpty }
            }
            groups = groups.filter { !$0.value.isEmpty }
        }
        // A language that fails (not downloaded for Apple's service, say) leaves the others translated.
        await withTaskGroup(of: Swift.Result<(pairs: [(Int, String)], onMac: Bool), Error>.self) { group in
            for (language, indices) in groups {
                let texts = indices.map { reading.blocks[$0].text }
                group.addTask {
                    do {
                        let translated: [String]
                        var onMac = false
                        if service == .apple, #available(macOS 26.0, *) {
                            translated = try await Self.translateWithApple(texts, from: language, to: target)
                        } else {
                            do {
                                translated = try await Self.translate(texts, with: translator, to: target, standIn: standIn)
                            } catch let failure as TranslationFailure where mac && [.limited, .network].contains(failure) {
                                guard #available(macOS 26.0, *), let read = try? await Self.translateWithApple(texts, from: language, to: target) else { throw failure }
                                (translated, onMac) = (read, true)
                            }
                        }
                        return .success((Array(zip(indices, translated)), onMac))
                    } catch {
                        return .failure(error)
                    }
                }
            }
            for await result in group {
                switch result {
                case .success(let made):
                    if made.onMac { by = .apple }
                    for (i, text) in made.pairs { results[i] = service.isAI ? text : ImageTranslation.tidied(text, of: reading.blocks[i].text) }
                case .failure(let error): problem = problem ?? error.localizedDescription
                }
            }
        }
        return (results, problem, by)
    }

    /// Texts in one language: together, one line each, when the service keeps the lines apart;
    /// else each on its own, four at a time.
    private static func translate(_ texts: [String], with translator: WebTranslator, to target: String, standIn: Bool) async throws -> [String] {
        let joined = texts.map { $0.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\n")
        if let parts = ImageTranslation.split(try await translator.translate(joined, to: target, standIn: standIn).result.text, count: texts.count) {
            return parts
        }
        return try await withThrowingTaskGroup(of: (Int, String).self) { group in
            var results = [String](repeating: "", count: texts.count)
            var next = 0
            func add() {
                guard next < texts.count else { return }
                let i = next, text = texts[i]
                next += 1
                group.addTask { (i, try await translator.translate(text, to: target, standIn: standIn).result.text) }
            }
            for _ in 0..<4 { add() }
            while let (i, text) = try await group.next() {
                results[i] = text
                add()
            }
            return results
        }
    }

    @available(macOS 26.0, *)
    private static func translateWithApple(_ texts: [String], from language: String, to target: String) async throws -> [String] {
        let source = Translator.normalized(language) ?? language
        guard let session = await AppleSessions.shared.session(from: source, to: target) else {
            throw Failure(message: "Download \(Translator.name(of: source)) and \(Translator.name(of: target)) for Apple's "
                          + "translation in System Settings, or pick another service")
        }
        let requests = texts.enumerated().map { TranslationSession.Request(sourceText: $1, clientIdentifier: "\($0)") }
        var results = texts
        for response in try await session.translations(from: requests) {
            if let id = response.clientIdentifier, let i = Int(id), results.indices.contains(i) { results[i] = response.targetText }
        }
        return results
    }
}
