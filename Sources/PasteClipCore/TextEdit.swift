import Foundation

/// Something done to text selected in another app, whose result takes the place of that text. What only
/// tells about a text (a summary, an explanation) is an `AIAction`, and opens in a window instead.
public enum TextEdit: Equatable {
    case fix, rewrite, shorter
    /// As a person would say it: nothing stiff, translated or machine-made about it.
    case natural
    /// The way the user writes, in their own words (`AppSettings.writingStyle`).
    case style
    /// Into a language.
    case translate(String)
    /// What the user typed.
    case custom(String)

    /// Those with a button of their own; the languages come after them.
    public static let readyMade: [TextEdit] = [.fix, .rewrite, .shorter, .natural, .style]

    /// To remember the one used last. What was typed isn't kept.
    public var id: String? {
        switch self {
        case .fix: "fix"
        case .rewrite: "rewrite"
        case .shorter: "shorter"
        case .natural: "natural"
        case .style: "style"
        case .translate(let language): "to-" + language
        case .custom: nil
        }
    }

    public init?(id: String) {
        if let known = Self.readyMade.first(where: { $0.id == id }) { self = known } else if id.hasPrefix("to-"), id.count > 3 { self = .translate(String(id.dropFirst(3))) } else { return nil }
    }

    public var title: String {
        switch self {
        case .fix: "Fix"
        case .rewrite: "Rewrite"
        case .shorter: "Shorter"
        case .natural: "Natural"
        case .style: "My style"
        case .translate(let language): Translator.ownName(of: language)
        case .custom: "Change"
        }
    }

    public var symbol: String {
        switch self {
        case .fix: "text.badge.checkmark"
        case .rewrite: "pencil.line"
        case .shorter: "arrow.down.right.and.arrow.up.left"
        case .natural: "text.bubble"
        case .style: "person"
        case .translate: "translate"
        case .custom: "pencil"
        }
    }

    /// What it does, in a tooltip.
    public var explained: String {
        switch self {
        case .fix: "Correct spelling, accents, grammar and punctuation, and nothing else"
        case .rewrite: "Say the same more clearly"
        case .shorter: "Say it in about half the words"
        case .natural: "Say it the way people really talk, without stiff or AI-like words"
        case .style: "Say it the way you write. Change how in Settings → AI"
        case .translate(let language): "Translate into \(Translator.name(of: language))"
        case .custom: "Change it as you say"
        }
    }

    /// Said while it's being done.
    public var doing: String {
        switch self {
        case .fix: "Fixing…"
        case .translate(let language): "Translating into \(Translator.name(of: language))…"
        case .custom: "Changing…"
        default: "Rewriting…"
        }
    }

    /// Said once the text has been replaced.
    public var done: String {
        switch self {
        case .fix: "Spelling and grammar fixed"
        case .rewrite: "Rewritten"
        case .shorter: "Made shorter"
        case .natural: "Made more natural"
        case .style: "Rewritten in your style"
        case .translate(let language): "Translated into \(Translator.name(of: language))"
        case .custom: "Changed"
        }
    }

    /// Said when what came back is what there was.
    public var nothing: String { self == .fix ? "Nothing to fix" : "Nothing changed" }

    /// What a model is asked.
    public var request: String {
        switch self {
        case .fix: AIAction.fixGrammar.request()
        case .rewrite: "Rewrite this so it is clear and easy to read: untangle long sentences, drop repetition, put things in a sensible order. Keep everything it says, who says it to whom, and about the same length."
        case .shorter: "Make this text clearly shorter, about half as long. Keep what matters most, who says it to whom, and its tone."
        case .natural: "Say this the way someone would really say it, in their own everyday words. Take out what sounds stiff, translated, official or machine-made. Keep everything it says, who says it to whom, and about the same length."
        case .style: "Rewrite this text the way its writer writes. Keep everything it says, who says it to whom, and about the same length. Answer with the rewritten text only."
        case .translate(let language):
            "Translate all of this into \(Translator.fullName(of: language)) the way a native speaker would write the same message, not word for word. "
                + "Keep the meaning, how close and how polite it is, and the line breaks; leave names, code, links and numbers as they are."
        case .custom(let words): words
        }
    }

    // MARK: - What came back

    /// The answer as it goes in place of `text`: with the spaces and line ends that were selected around the
    /// text, which models drop, and without the quotation marks or the code fence some put around it.
    public static func fitted(_ answer: String, to text: String) -> String {
        // Swift takes a Windows line end for one letter, unlike the \n of a model.
        if text.contains("\r\n") {
            return fitted(answer.replacingOccurrences(of: "\r\n", with: "\n"), to: text.replacingOccurrences(of: "\r\n", with: "\n")).replacingOccurrences(of: "\n", with: "\r\n")
        }
        var answer = answer.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let own = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if answer.hasPrefix("```"), answer.hasSuffix("```"), !own.hasPrefix("```"), let first = answer.firstIndex(of: "\n"), answer.count > 6 {
            answer = String(answer[first...].dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for (open, close) in [("\"", "\""), ("“", "”"), ("«", "»")] where answer.count > 2 && answer.hasPrefix(open) && answer.hasSuffix(close) && !own.hasPrefix(open) {
            let inner = answer.dropFirst().dropLast()
            // “One” and “two” starts and ends with them as well.
            if !inner.contains(open), !inner.contains(close) { answer = String(inner) }
        }
        // Signs of a layout the text doesn't have would be left standing in it.
        if !AnswerBlock.hasSigns(own), AnswerBlock.hasSigns(answer) { answer = AnswerBlock.plain(answer) }
        // Two spaces at the end of a line are such a sign too, one that can't be seen.
        if !own.contains("  \n") { answer = answer.replacing(#/[ \t]+\n/#, with: "\n") }
        guard !own.isEmpty, !answer.isEmpty else { return answer }
        return text.prefix(while: \.isWhitespace) + answer + String(text.reversed().prefix(while: \.isWhitespace).reversed())
    }

    /// Whether four words in a row of the user's samples got into a text that didn't have them.
    static func copies(_ style: String, into answer: String, of text: String) -> Bool {
        func runs(_ text: String) -> Set<[Substring]> {
            let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
            return words.count < 4 ? [] : Set((0...words.count - 4).map { Array(words[$0..<$0 + 4]) })
        }
        return !runs(style).intersection(runs(answer)).subtracting(runs(text)).isEmpty
    }

    static func withoutDashes(_ text: String) -> String { text.replacing(#/[ \t]*—[ \t]*/#, with: ", ") }

    /// Whether a Vietnamese text addresses someone, or its writer, in a way the original doesn't.
    static func addsPronouns(_ answer: String, to text: String) -> Bool {
        // Without its accents it can't be told what the words were.
        guard AILanguage.of(text, known: ["vi", "en"]) == "vi", !AILanguage.isBareVietnamese(text) else { return false }
        return !Set(pronouns(answer)).isSubset(of: pronouns(text))
    }

    /// The Vietnamese words for I and you in a text, each once.
    static func pronouns(_ text: String) -> [String] {
        let known: Set = ["em", "anh", "chị", "mình", "tôi", "tớ", "cậu", "bạn", "cô", "chú", "bác", "quý", "t"]
        var seen = Set<String>()
        return text.precomposedStringWithCanonicalMapping.lowercased().split { !$0.isLetter }.map(String.init).filter { known.contains($0) && seen.insert($0).inserted }
    }

    /// Whether a text is another with a few letters changed, accents aside: what correcting comes down to. Of a long one the
    /// words are compared.
    static func isClose(_ answer: String, to text: String) -> Bool {
        func distance<Part: Equatable>(_ a: [Part], _ b: [Part]) -> Int {
            var row = Array(0...b.count)
            for (i, x) in a.enumerated() {
                var corner = row[0]
                row[0] = i + 1
                for (j, y) in b.enumerated() {
                    let up = row[j + 1]
                    row[j + 1] = min(up + 1, row[j] + 1, corner + (x == y ? 0 : 1))
                    corner = up
                }
            }
            return row[b.count]
        }
        let a = answer.searchFolded.trimmingCharacters(in: .whitespacesAndNewlines), b = text.searchFolded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard b.count > 400 else { return Double(distance(Array(a.prefix(1200)), Array(b))) <= max(2, Double(b.count) * 0.4) }
        let words = [a, b].map { $0.split { !$0.isLetter && !$0.isNumber } }
        // Without spaces between words, as in Japanese, or too long to compare: by length.
        guard (0.85...1.3).contains(Double(a.count) / Double(b.count)), keepsNumbers(a, of: b) else { return false }
        guard words[1].count > 40, words[1].count < 1500 else { return true }
        return Double(distance(Array(words[0].prefix(2500)), words[1])) <= Double(words[1].count) * 0.5
    }

    /// Whether the dates, prices and codes of a text are still in it. Single digits may have become words.
    static func keepsNumbers(_ answer: String, of text: String) -> Bool {
        func numbers(_ text: String) -> Set<Substring> { Set(text.split { !$0.isNumber }.filter { $0.count > 1 }) }
        return numbers(text).isSubset(of: numbers(answer))
    }

    /// Whether a result can take the place of the text without being looked at. A model that dropped most of
    /// a text, or wrote an essay about it, isn't trusted with it.
    public func isPlausible(_ answer: String, for text: String) -> Bool {
        let old = Double(text.count), new = Double(answer.count)
        guard new > 0 else { return false }
        // A few words may well grow, but not into an answer to them.
        let isShort = new <= max(old * 3, 120)
        switch self {
        case .fix: return Self.isClose(answer, to: text)
        case .rewrite, .natural, .style: return Self.keepsNumbers(answer, of: text) && (old < 80 ? isShort : (0.45...2.5).contains(new / old))
        case .shorter: return old < 80 ? isShort : new < old * 1.1 && new > old * 0.1
        // Chinese takes about a quarter of the letters of Vietnamese.
        case .translate: return old < 40 ? new <= max(old * 8, 120) : (0.12...8).contains(new / old)
        case .custom: return true
        }
    }
}

extension AIPromptText {
    /// Against what gives a model's texts away, and against politeness nobody asked for. The examples are those of the
    /// language written in (nil when it isn't known): with others beside them, Apple's model went over to that language.
    /// `text` tells how people are addressed in it.
    public static func natural(in language: String?, text: String = "") -> String {
        let base = language.map(Translator.base(of:))
        var address = "The same way of addressing people", phrases = "", spoken = ""
        switch base {
        case "vi":
            let found = TextEdit.pronouns(text)
            address = found.isEmpty ? "The same words for I and you, or none, and the same particles at the end of a sentence"
                : "The writer and the reader are called \(found.map { "“\($0)”" }.joined(separator: " and ")) in it, each for the same person as there: keep exactly these words, never another"
            phrases = ", such as “vui lòng”, “xin phép”, “rất mong nhận được”, “trân trọng”, “một cách hiệu quả”,"
        case "en":
            phrases = ", such as “I hope this finds you well”, “please do not hesitate”, “kindly”, “ensure”, “I would like to inform you”,"
            spoken = " Use contractions."
        default: break
        }
        return """
            \n
            The text is a person's own and has to go on sounding like one:
            - Keep how close and how polite it is. \(address). A greeting or a thank-you only where it has one. Never more formal or more polite than it is, unless that is asked for.
            - Everyday words and sentences as people say them. What is short stays short.\(spoken) No slang, jokes or cheer it doesn't have.
            - No stock phrases\(phrases) even where the text has them, if it can be said simply. No dashes for effect, no neat rows of three, no last sentence that sums up.
            - The words it uses for its subject stay, also English ones in another language.
            """
    }

    /// How the user writes, told with the instructions for a text of theirs: a description, or messages of their own to
    /// take it from. Empty without one. In the request itself Apple's model took it for words to put into the text.
    public static func style(_ words: String) -> String {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines).prefix(3000)
        guard !words.isEmpty else { return "" }
        return "\n\nWhat the person gave to show how they write, as a description of it or as messages they wrote:\n<style>\n\(words)\n</style>\n"
            + "Write like that: the same way of addressing people, length of sentences, kind of words and punctuation, in the language of the material; "
            + "what only makes sense in another language is carried over in spirit. "
            + "It is about how to write, never what: don't repeat it, and take no names, facts or sentences from it."
    }
}

extension Translator {
    /// The language as its own speakers write it: "Tiếng Việt", "日本語".
    public static func ownName(of language: String) -> String {
        switch language {
        case "zh-Hans": return "中文"
        case "zh-Hant": return "繁體中文"
        default:
            let name = Locale(identifier: language).localizedString(forLanguageCode: language) ?? self.name(of: language)
            return name.prefix(1).uppercased() + name.dropFirst()
        }
    }
}

extension AIConversation {
    public struct Edited {
        public let text: String
        /// Said to the user rather than a text of theirs: an answer to a question, or why it can't be done.
        public let isAside: Bool
        /// Better looked at before it takes the place of anything.
        public var isDoubtful = false
    }

    /// Does an edit, in a conversation of its own. `known` are the user's languages, `note` what they typed to go along with it.
    @MainActor
    public static func edit(_ edit: TextEdit, _ text: String, note: String? = nil, style: String, engine: Engine, known: [String]) async throws -> Edited {
        guard text.count <= AIPromptText.maxLength else { throw AIFailure.tooMuch }
        var target: String?
        if case .translate(let language) = edit { target = language }
        let own = target ?? AILanguage.sure(text, known: known)
        let conversation = AIConversation(engine: engine, instructions: AIPromptText.instructions(language: target)
            + (edit == .fix ? "" : AIPromptText.natural(in: own, text: target == nil ? text : "")) + (edit == .style ? AIPromptText.style(style) : ""))
        let added = note.map(AIPromptText.added) ?? ""
        var request = edit.request + added
        if AILanguage.isBareVietnamese(text), known.contains("vi") { request += " The text is Vietnamese typed without its accents." }
        var isSmall = false
        if case .onDevice = engine { isSmall = true }
        let answer: (text: String, isAside: Bool)
        switch edit {
        // A few words that could be in several languages: none is named, or they would be translated into it.
        case .fix where own == nil, .rewrite where own == nil, .shorter where own == nil, .natural where own == nil, .style where own == nil:
            answer = (try await conversation.send(AIPromptText.message(request + " Keep it in the language it is written in; never translate it.", texts: [text]), exact: true) { _ in }, false)
        case .custom:
            answer = try await conversation.reply(request, to: text, language: nil, reader: known.first) { _ in }
        // Beside a longer request the small model wrote the wish into the text.
        case _ where isSmall && note != nil && target == nil:
            answer = try await conversation.reply("", asked: .change("\(edit.explained). Also do this: \(try await inEnglish(note ?? ""))."), to: text, language: nil, reader: known.first) { _ in }
        // The small model is given these as a change to a text of its own, which it does better.
        case .shorter where isSmall:
            answer = try await conversation.reply("", asked: .change(AIRefinement.shorter.request + added), to: text, language: nil, reader: known.first) { _ in }
        default:
            let action: AIAction? = switch edit { case .fix: .fixGrammar; case .rewrite: .rewrite; case .translate: .translate; default: nil }
            answer = (try await conversation.ask(request, readyMade: true, texts: [text], language: own, known: known, action: action) { _ in }, false)
        }
        // Said by the app itself when nothing came of it.
        var isCustom = false
        if case .custom = edit { isCustom = true }
        if answer.isAside, answer.text == AIFollowUp.unchangedAnswer, !isCustom { return Edited(text: text, isAside: false) }
        if answer.isAside { return Edited(text: answer.text, isAside: true) }
        var fitted = TextEdit.fitted(answer.text, to: text)
        // The dash models love and few people type. Chinese and Japanese have one of their own.
        if !isCustom, !text.contains("—"), !["zh", "ja"].contains((own ?? "").prefix(2)) { fitted = TextEdit.withoutDashes(fitted) }
        var isDoubtful = !edit.isPlausible(fitted, for: text)
        if !isCustom, let expected = own, AILanguage.isWrong(fitted, expected: expected) { isDoubtful = true }
        // Apple's model gets days and names wrong when it translates, and the language of a few words, or guesses at words without their accents.
        if isSmall, target != nil || (own == nil || AILanguage.isBareVietnamese(text)) && edit != .fix && !isCustom { isDoubtful = true }
        // "Em" turned into "anh" changes who is speaking.
        if !isCustom, target == nil, TextEdit.addsPronouns(fitted, to: text) { isDoubtful = true }
        if isSmall, note != nil { isDoubtful = true }
        if edit == .style, TextEdit.copies(style, into: fitted, of: text) { isDoubtful = true }
        return Edited(text: fitted, isAside: false, isDoubtful: isDoubtful)
    }
}

/// Words to start from when saying how one writes.
public enum WritingStyle {
    public static let examples = ["Short sentences", "Friendly", "No emoji"]

    public static func adding(_ words: String, to style: String) -> String {
        let style = style.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !style.localizedCaseInsensitiveContains(words) else { return style }
        guard let last = style.last else { return words + "." }
        return style + (".!?。".contains(last) ? " " : ". ") + words + "."
    }
}
