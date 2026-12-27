import Foundation

/// A ready-made wish for how AI answers. What everyone wants of an answer (no filler, no flattery) is in the instructions
/// already; these are what people differ in, each against something models are known to do wrong.
public enum AnswerWish: String, CaseIterable, Identifiable, Codable {
    case short, deep, plainWords, examples, frank, sure, asksFirst, fewerLists
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .short: return "Short"
        case .deep: return "In depth"
        case .plainWords: return "Plain words"
        case .examples: return "Examples"
        case .frank: return "Be frank"
        case .sure: return "Say how sure"
        case .asksFirst: return "Ask me first"
        case .fewerLists: return "Fewer lists"
        }
    }

    /// What it changes, said to the user.
    public var explained: String {
        switch self {
        case .short: return "Only what you asked, but never without a warning you need."
        case .deep: return "The reasons, the exceptions and the usual mistakes too."
        case .plainWords: return "Everyday words. Technical terms are explained the first time."
        case .examples: return "A concrete example where an idea would stay vague."
        case .frank: return "Says when you’re wrong and what could go wrong, instead of agreeing."
        case .sure: return "Tells facts from guesses, and says what it doesn’t know."
        case .asksFirst: return "One quick question when yours could mean different things."
        case .fewerLists: return "Plain paragraphs. Lists only for steps, tables only to compare."
        }
    }

    /// The one it can't go together with.
    public var opposite: AnswerWish? {
        switch self {
        case .short: return .deep
        case .deep: return .short
        default: return nil
        }
    }

    /// `wishes` with this one put on or taken off, in the order they are shown.
    public func toggled(in wishes: [AnswerWish]) -> [AnswerWish] {
        let on = !wishes.contains(self)
        return Self.allCases.filter { $0 == self ? on : wishes.contains($0) && !(on && $0 == opposite) }
    }

    /// What the model is told.
    var instruction: String {
        switch self {
        // Told only to be brief, models let mistakes in a question stand: there was no room to put them right.
        case .short: return "Answer in as few words as the question needs, without what they didn't ask for. Never leave out that something in the question is wrong, a warning, or a condition that changes the answer."
        case .deep: return "Go into depth: the reasons, how it works, the exceptions and what people often get wrong, not only the result."
        case .plainWords: return "Use everyday words and short sentences. Explain a technical term or an abbreviation in a few words the first time, or do without it."
        case .examples: return "Where an idea would stay abstract, give one concrete example with names or numbers."
        case .frank: return "Be frank: say at once when they are wrong or a plan has a weak point, why, and what you would do instead. Don't give way because they insist, only for a better reason. When they are right, say so just as plainly, and look for no faults that don't matter. Stay kind: no lecturing and no irony."
        case .sure: return "Where it matters, tell apart what is certain, what is likely and what you don't know. Never make up a number, a name, a source or a link; a rough idea is welcome when you have one, said to be rough. Say what may have changed since you were trained and where to check it."
        case .asksFirst: return "If the right answer depends on something important they didn't say, ask only that, in one question with two or three likely answers to pick from, and wait. If the question is clear enough, answer at once."
        case .fewerLists: return "Write short plain paragraphs, without headings or bold words. Use a list only for steps to follow, and a table only for things to compare."
        }
    }

    /// Whether it goes with something ready-made. A summary has no examples of its own, and nothing is asked before it.
    func fits(_ action: AIAction) -> Bool {
        switch action {
        case .explain, .findCause: return ![.asksFirst, .frank].contains(self)
        case .summarize, .describe: return [.plainWords, .fewerLists].contains(self)
        case .keyPoints, .compare, .checklist: return self == .plainWords
        default: return false
        }
    }
}

/// Who the user is and how they like their answers, said once for every question.
public struct AboutYou: Equatable {
    public var who: String
    public var wishes: [AnswerWish]
    /// What none of the ready-made ones say.
    public var own: String

    public init(who: String = "", wishes: [AnswerWish] = [], own: String = "") {
        (self.who, self.wishes, self.own) = (who, wishes, own)
    }

    /// The most that is sent of each text: it goes along with every question, which should stay quick.
    public static let limit = 600

    /// Followed less closely, each of them, the more there are at once.
    public static let many = 4

    public var isEmpty: Bool { trimmed(who).isEmpty && wishes.isEmpty && trimmed(own).isEmpty }

    private func trimmed(_ text: String) -> String { String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.limit)) }

    /// Added to what a model is told; empty when there's nothing to say, or the answer is a text to use as it is.
    /// `action` is the ready-made one that is asked for, nil for a question of the user's own.
    public func instructions(for action: AIAction?) -> String {
        if let action, action.look == .plain { return "" }
        let who = trimmed(who), own = trimmed(own), wishes = AnswerWish.allCases.filter { wish in wishes.contains(wish) && action.map(wish.fits) != false }
        let how = wishes.map(\.instruction) + (own.isEmpty ? [] : ["In their own words: “\(own)”"])
        guard !who.isEmpty || !how.isEmpty else { return "" }
        var all = ""
        if !who.isEmpty {
            // Told more loosely, models began every answer with "As someone who runs a shop…".
            all += "\n\nWho the person is, in their own words: “\(who)”. Let it decide which words, depth and examples fit them, and only where it matters to the question. "
                + "Never mention it, and don't turn the answer towards it."
        }
        if !how.isEmpty {
            all += "\n\nHow the person wants to be answered. This goes before the rules above where they differ, and what they ask for in a message goes before this:\n" + how.map { "- \($0)" }.joined(separator: "\n")
                + "\nIt is about how you talk to them, not about a text you write for them to send or use."
        }
        return all
    }
}
