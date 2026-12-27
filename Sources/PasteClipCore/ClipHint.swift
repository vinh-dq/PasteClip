import Foundation

/// What is most likely wanted of a text, told from the text itself, on this Mac and at once. Everything else stays where it
/// was: a wrong guess costs nothing but a button that isn't used.
public struct ClipHint: Equatable {
    public let action: AIAction
    /// What it was told by, beside the button: “looks like an error”.
    public let why: String

    init(_ action: AIAction, _ why: String) { (self.action, self.why) = (action, why) }

    /// Longer than this, a text is mostly wanted shorter.
    static let long = 1500

    /// `languages` are those the user works with, their own first. Nil when nothing stands out.
    public static func of(_ text: String, languages: [String]) -> ClipHint? {
        // The end as well: that's where a log says what went wrong.
        let size = text.utf8.count, start = String(text.prefix(4000)), sample = size > 4000 ? start + "\n" + text.suffix(2000) : start
        guard sample.contains(where: \.isLetter) else { return nil }
        if isError(sample) { return ClipHint(.findCause, "looks like an error") }
        if isData(size < 200_000 ? text : start) { return ClipHint(.table, "looks like data") }
        if isCode(start) { return ClipHint(.explain, "looks like code") }
        if isMessage(sample), size < 6000 { return ClipHint(.reply, "looks like a message") }
        if text.prefix(long + 1).count > long { return ClipHint(.summarize, "it’s long") }
        if let own = languages.first, start.count(where: \.isLetter) >= 12, let language = AILanguage.of(start, known: languages),
           Translator.base(of: language) != Translator.base(of: own) {
            return ClipHint(.translate, "it’s in \(Translator.name(of: language))")
        }
        return nil
    }

    /// The words in a picture tell less, as they're read without their layout: only an error stands out.
    public static func ofPicture(reading text: String) -> ClipHint? {
        isError(String(text.prefix(6000))) ? ClipHint(.findCause, "shows an error") : nil
    }

    /// What programs write when something fails, not a person writing about it.
    static func isError(_ text: String) -> Bool {
        text.contains(#/
            Traceback\ \(most\ recent\ call\ last\)
            | \b[A-Za-z_][\w.$]*(?:Error|Exception)\b(?::|\ at\ |\ in\ |\n|$)
            | (?m:^\s+at\ [\w$.<>\[\]\ ]+\s?\(.*\))
            | (?m:^(?:\S+\s+){0,4}\[?(?:ERROR|FATAL|CRITICAL|SEVERE)\]?[\s:|])
            | (?m:^(?:\S+:\s*)?(?:(?i:fatal|syntax|uncaught|compile|runtime|internal\ server)\s)?(?i:error)(?:\[\w+\]|\s\w*\d+)?:\s)
            | :\d+:\d+:\ error:
            | (?m:^fatal:\ )
            | npm\ ERR!
            | \b(?i:exit(?:ed\ with)?\ (?:code|status))\ [1-9]
            | \b(?:HTTP(?:/[\d.]+)?|(?i:status(?:\ code)?):?)\ [45]\d\d\b
            | \b(?:404\ Not\ Found|50[0234]\ (?:Internal|Bad|Service|Gateway))
            | Segmentation\ fault | command\ not\ found | (?i:permission\ denied) | \bECONN[A-Z]+\b
        /#)
    }

    /// Rows: a list in JSON, or lines with as many tabs or commas each.
    static func isData(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("["), let rows = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [[String: Any]] { return rows.count > 1 }
        let lines = trimmed.split(whereSeparator: \.isNewline).prefix(30)
        guard lines.count > 2 else { return false }
        for (separator, least) in [("\t", 1), (";", 2), (",", 2)] as [(Character, Int)] {
            let counts = lines.map { line in line.count { $0 == separator } }
            // Sentences have commas too, each followed by a space, and seldom as many in every line.
            if counts[0] >= least, Set(counts).count == 1, separator == "\t" || !lines.contains(where: { $0.contains("\(separator) ") || $0.hasSuffix(String(separator)) }) { return true }
        }
        return false
    }

    static func isCode(_ text: String) -> Bool {
        let lines = text.split(whereSeparator: \.isNewline)
        guard lines.count > 1 else { return false }
        let coded = lines.count { line in
            let words = line.drop(while: \.isWhitespace)
            return line.last.map { "{};".contains($0) } == true || words.hasPrefix("//") || words.hasPrefix("</")
                || words.contains(#/^(?:(?:public|private|static|async|export|final)\s+)*(?:func|function|def|class|struct|enum|import|const|let|var|return|if|for|while|SELECT|FROM|WHERE|INSERT|UPDATE)\b.*[(){}=:*;"']/#)
        }
        return coded * 2 >= lines.count
    }

    /// Someone is spoken to: a greeting before it, or a farewell after it.
    static func isMessage(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.contains(#/^(?i:(?:hi|hello|hey|dear|good\ (?:morning|afternoon|evening))\b[^\n.]{0,40}[,!\n]|(?:hi|hello|hey|dear)\ (?:all|team|everyone|there)\b|(?:em|anh|chị|mình)?\s?chào\s|(?:dạ|kính\ gửi|alo)\s|(?:anh|chị|em|bạn|mọi\ người)\s(?:ơi|[^\s]{1,8}\sơi)\b)/#)
            || text.contains(#/(?:お世話になっ|お疲れ様|お疲れさま|こんにちは|よろしくお願い|ご確認(?:ください|をお願い))/#)
            || text.contains(#/(?i:(?:kind|best|warm)\ regards|many\ thanks|thanks\ in\ advance|sincerely|let\ me\ know|could\ you\ (?:please)?|trân\ trọng|cảm\ ơn\ (?:anh|chị|em|bạn|mọi\ người)|nhé[.!?]?$|giúp\ (?:em|mình|anh|chị)\ (?:với|nhé))/#)
    }
}
