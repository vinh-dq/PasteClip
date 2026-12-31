import Foundation

/// Keys, tokens and passwords in a copied text, told by their looks, on this Mac. Services give their keys a beginning of
/// their own, so that they can be found when they leak; the rest goes by the name before it. A password standing alone looks
/// like any other word and isn't found.
public enum Secrets {
    public struct Found: Equatable {
        /// What it is, for the clip's name: "API key", ".env", "Private key", "Password".
        public let name: String
        /// What of the text is covered, in order, none over another.
        let covers: [NSRange]
    }

    /// Further on, a text isn't looked through: that is felt when copying, and no key stands alone there.
    static let limit = 20_000
    /// A longer text is worth more than the key in it: it's covered, but not deleted early.
    static let shortEnough = 10_000

    // MARK: - What they look like

    private static func pattern(_ text: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression { try! NSRegularExpression(pattern: text, options: options) }

    /// Each with a beginning only that service uses. The first group is what stays to be read, to know which it is.
    private static let keys = pattern(#"(?<![A-Za-z0-9_-])(?:"# + [
        // AI
        #"(sk-(?:proj|svcacct|admin|None)-)[\w-]{20,}"#, #"(sk-ant-[a-z0-9]+-)[\w-]{20,}"#, #"(sk-or-v1-)[a-f0-9]{32,}"#, #"(sk-)[A-Za-z0-9]{32,}"#,
        #"(AIza)[\w-]{35}"#, #"(AQ\.)[\w-]{40,}"#, #"(gsk_|xai-|pplx-)[A-Za-z0-9]{40,}"#, #"(hf_|r8_)[A-Za-z0-9]{30,}"#,
        // Code and its packages
        #"(gh[pousr]_)[A-Za-z0-9]{36,}"#, #"(github_pat_)\w{60,}"#, #"(gl(?:pat|dt|rt|ptt|cbt|ft|soat|oas|agent|imt|ffct)-)[\w.-]{20,}"#,
        #"(npm_)[A-Za-z0-9]{36}"#, #"(pypi-)[\w-]{50,}"#, #"(dckr_[a-z]+_)[\w-]{20,}"#, #"(PMAK-)[a-f0-9]{24}-[a-f0-9]{34}"#,
        // Clouds
        #"((?:AKIA|ASIA|ABIA|ACCA))[A-Z2-7]{16}"#, #"(ABSK)[A-Za-z0-9+/]{100,}={0,2}"#, #"(GOCSPX-)[\w-]{28}"#, #"(ya29\.)[\w-]{20,}"#, #"(do[opr]_v1_)[a-f0-9]{64}"#,
        #"(dapi)[a-f0-9]{32}"#, #"(hv[sb]\.)[\w-]{24,}"#, #"(HRKU-)[\w-]{36,}"#, #"(sb_secret_|sbp_)[\w-]{20,}"#, #"(pscale_(?:tkn|pw|oauth)_)[\w=.-]{32,}"#,
        // Messages
        #"(xox[abeoprs]-)[\w-]{10,}"#, #"(xapp-\d-)[\w-]{10,}"#, #"(SG\.)[\w-]{16,}\.[\w-]{16,}"#, #"(SK)[0-9a-f]{32}"#, #"(key-)[a-f0-9]{32}"#, #"()[a-f0-9]{32}-us\d{1,2}"#,
        #"(\d{8,10}:)AA[\w-]{33}"#, #"()[MNO][\w-]{23,25}\.[\w-]{6}\.[\w-]{27,38}"#, #"(EAA)[A-Za-z0-9]{80,}"#,
        // Money, work and the rest
        #"((?:sk|rk)_(?:live|test|prod)_)[A-Za-z0-9]{10,}"#, #"(whsec_)[A-Za-z0-9+/=]{20,}"#, #"(shp(?:at|ca|pa|ss)_)[a-fA-F0-9]{32}"#, #"(sq0(?:atp|csp)-)[\w-]{22,}"#,
        #"(lin_api_)[A-Za-z0-9]{40}"#, #"(ntn_)[A-Za-z0-9]{40,}"#, #"(secret_)[A-Za-z0-9]{43}"#, #"(ATATT3)[\w=-]{50,}"#, #"(fig[dour]_)[\w-]{40,}"#, #"(pat[A-Za-z0-9]{14}\.)[a-f0-9]{64}"#,
        #"(gl(?:sa|c)_)[\w+/=]{32,}"#, #"(sntry[su]_)[\w+/=]{40,}"#, #"(AGE-SECRET-KEY-1)[A-Z0-9]{58}"#, #"(ops_)eyJ[\w-]{50,}"#
    ].joined(separator: "|") + ")(?![A-Za-z0-9])")
    private static let webhook = pattern(#"(hooks\.slack\.com/(?:services|workflows|triggers)/)[\w/+-]{20,}"#)
    /// Who is signed in, as sites send it: two pieces that begin as JSON does, and a signature.
    private static let signedIn = pattern(#"(?<![\w-])(eyJ)[\w-]{8,4000}\.eyJ[\w-]{8,9000}\.[\w-]{10,2000}"#)
    private static let header = pattern(#"(?i)(\b(?:bearer|basic)\s+)[a-z0-9._~+/-]{20,}=*"#)
    private static let privateKey = pattern(#"-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----([\s\S]*?)(?:-----END [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----|\z)"#)
    /// postgres://user:password@host
    private static let address = pattern(#"(?<=[A-Za-z0-9])://[^\s:/@]{0,100}:([^\s@/]{3,300})@[^\s/]"#)

    /// NAME=value, as in a .env file.
    private static let setting = pattern(#"^[ \t]*(?:export[ \t]+|set[ \t]+)?([A-Z][A-Z0-9_]*)=(?:"([^"\n]*)"|'([^'\n]*)'|([^\s#]*))[ \t]*(?:#.*)?$"#, .anchorsMatchLines)
    private static let settingNames = pattern(#"(?:PASSWORD|PASSWD|PASSPHRASE|PWD|PASS|SECRET|TOKEN|CREDENTIALS?|KEY|KEY_BASE|KEY_ID|(?:DATABASE|REDIS|MONGO(?:DB)?)_UR[IL]|DSN|SECRET_[A-Z0-9_]+|PAT)$"#)
    /// Names that end the same and are nobody's secret.
    private static let openNames = pattern(#"^(?:OLD)?PWD$|PUBLIC|PUBLISHABLE|(?:PRIMARY|FOREIGN|PARTITION|SORT|CACHE|TRANSLATION)_KEY$|_PATH$|_FILE$"#)

    // Every repeat here has an end: without one a long text can take minutes, in which copying stands still.
    /// The same in JSON, YAML and code: name, sign, value. The value itself has to look like a secret.
    private static let named = pattern(#"(?i)(password|passwd|pwd|passphrase|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|auth[_-]?key|account[_-]?key|encryption[_-]?key|signing[_-]?key|credentials?)["']?[ \t]{0,20}(:=|=>|[:=])[ \t]{0,20}(?:"([^"\n]{8,500})"|'([^'\n]{8,500})'|([^\s"',;(){}\[\]<>]{8,500})(?=[\s,;}]|$))"#, .anchorsMatchLines)
    /// Written down for a person, in a short note only: a long text with such lines is a manual or test cases.
    private static let label = pattern(#"^[ \t•*-]*(?:password|passwd|pass|pwd|pw|passcode|mật khẩu|mat khau|パスワード|密码|비밀번호)[ \t]*[:：=][ \t]*(\S{6,})[ \t]*$"#, [.caseInsensitive, .anchorsMatchLines])
    private static let labelledNote = 600

    /// Stands where a secret goes, but is none.
    private static let standIn = pattern(#"^(?:~?/.*|\.{1,2}/.*|https?://[^@]*|x{3,}|\*{3,}|•+|\.{3,}|<.*>|\$.*|%.*%|\{\{.*|your[-_ ].*|my[-_].*|(?:change|replace|insert|enter)[-_ ]?(?:me|this|here|your).*|example.*|placeholder|null|nil|none|true|false|undefined|required|optional|string|todo|process\.env.*|os\.(?:environ|getenv).*|(?:env|secrets|vars|config|self|this|var|local|settings)\..*)$"#, .caseInsensitive)

    // MARK: - Finding

    /// Nil when there's nothing to cover.
    public static func find(in text: String) -> Found? {
        // Nothing shorter is one, and most clips are gone past at once.
        guard text.utf8.count >= 8 else { return nil }
        let start = text.utf16.count > limit ? String(text.utf16.prefix(limit)) ?? String(text.prefix(limit)) : text
        let words = start as NSString, all = NSRange(location: 0, length: words.length)
        var covers: [NSRange] = [], name: String?
        func add(_ range: NSRange, _ what: String) {
            guard range.location != NSNotFound, range.length > 0, !covers.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { return }
            covers.append(range)
            name = name ?? what
        }
        for found in privateKey.matches(in: start, range: all) {
            let inside = found.range(at: 1)
            // Without the empty lines round it, so that its first and last line stay lines.
            if let place = trimmed(inside, in: words) { add(place, "Private key") }
        }
        /// All but how it begins and its last four, by which people know their keys apart.
        func addKey(_ found: NSTextCheckingResult, _ what: String) {
            let lead = (1..<found.numberOfRanges).lazy.map(found.range(at:)).first { $0.location != NSNotFound }?.length ?? 0
            let length = found.range.length - lead, tail = length >= 16 ? 4 : 0
            add(NSRange(location: found.range.location + lead, length: length - tail), what)
        }
        for found in keys.matches(in: start, range: all) { addKey(found, "API key") }
        for found in webhook.matches(in: start, range: all) { addKey(found, "Webhook") }
        for found in signedIn.matches(in: start, range: all) { addKey(found, "Token") }
        for found in header.matches(in: start, range: all) { addKey(found, "Token") }
        for found in address.matches(in: start, range: all) where !isStandIn(words.substring(with: found.range(at: 1))) { add(found.range(at: 1), "Password") }

        // Lines NAME=value. Two or more of them, and nothing else, are a .env file.
        let settings = setting.matches(in: start, range: all)
        for found in settings {
            let key = words.substring(with: found.range(at: 1))
            guard settingNames.firstMatch(in: key, range: NSRange(location: 0, length: key.utf16.count)) != nil,
                  openNames.firstMatch(in: key, range: NSRange(location: 0, length: key.utf16.count)) == nil else { continue }
            guard let place = group(in: found, from: 2), place.length >= 4 else { continue }
            let value = words.substring(with: place), isPassword = ["PASS", "PWD"].contains(where: key.contains)
            guard !isStandIn(value), isPassword || value.count >= 8 && Double(value) == nil else { continue }
            // One that has a key or an address's password found in it already shows the rest.
            add(place, isPassword ? "Password" : "Secret")
        }
        for found in named.matches(in: start, range: all) {
            guard let place = group(in: found, from: 3) else { continue }
            let value = words.substring(with: place), key = words.substring(with: found.range(at: 1)), isPassword = key.lowercased().hasPrefix("pass") || key.lowercased() == "pwd"
            // "Password: …" in a long text, as below; not in quotes, after = or in capitals, as files of settings have it.
            if isPassword, words.length > labelledNote, found.range(at: 5).location != NSNotFound, words.substring(with: found.range(at: 2)) == ":", key != key.uppercased() { continue }
            if !isStandIn(value), looksRandom(value) { add(place, isPassword ? "Password" : "Secret") }
        }
        if words.length <= labelledNote {
            for found in label.matches(in: start, range: all) {
                let value = words.substring(with: found.range(at: 1))
                if !isStandIn(value), looksRandom(value) { add(found.range(at: 1), "Password") }
            }
        }
        guard let name else { return nil }
        let lines = start.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) && $0.drop(while: \.isWhitespace).first != "#" }
        return Found(name: settings.count >= 2 && settings.count == lines.count ? ".env" : name, covers: covers.sorted { $0.location < $1.location })
    }

    private static func group(in found: NSTextCheckingResult, from first: Int) -> NSRange? {
        (first..<found.numberOfRanges).lazy.map(found.range(at:)).first { $0.location != NSNotFound }
    }

    private static func trimmed(_ range: NSRange, in words: NSString) -> NSRange? {
        let ink = CharacterSet.whitespacesAndNewlines.inverted
        let first = words.rangeOfCharacter(from: ink, range: range), last = words.rangeOfCharacter(from: ink, options: .backwards, range: range)
        return first.location == NSNotFound ? nil : NSRange(location: first.location, length: NSMaxRange(last) - first.location)
    }

    private static func isStandIn(_ value: String) -> Bool { standIn.firstMatch(in: value, range: NSRange(location: 0, length: value.utf16.count)) != nil }

    /// Letters with digits, or with signs that names in code don't have: not a word, a name or a call.
    private static func looksRandom(_ value: String) -> Bool {
        let hasLetter = value.contains(where: \.isLetter), hasDigit = value.contains(where: \.isNumber)
        let hasSign = value.contains { !$0.isLetter && !$0.isNumber && !"._-/ ".contains($0) }
        return hasLetter && (hasDigit || hasSign) && !value.contains("(") && !value.contains(" ")
    }

    // MARK: - Covering

    static let dots = "••••••••"
    /// Covered again and again as cards are drawn.
    private static let known: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 200
        return cache
    }()

    /// The text as it's shown. The dots don't tell how long what they cover is.
    public static func covered(_ text: String) -> String {
        if let known = known.object(forKey: text as NSString) { return known as String }
        let made = replacing(text) { _ in dots }
        known.setObject(made as NSString, forKey: text as NSString)
        return made
    }

    /// The text for a service: nothing of a key is left, not even how it ends.
    public static func removed(from text: String) -> String {
        guard let found = find(in: text) else { return text }
        let words = text as NSString
        // One key and nothing else.
        if found.covers.count == 1, let only = found.covers.first, !words.substring(with: only).contains("\n"), text.split(whereSeparator: \.isWhitespace).count == 1, found.name != "Password", !text.contains("=") { return "[\(found.name)]" }
        return replacing(text, whole: true) { _ in "[hidden]" }
    }

    private static func replacing(_ text: String, whole: Bool = false, _ with: (NSRange) -> String) -> String {
        guard let found = find(in: text) else { return text }
        let made = NSMutableString(string: text)
        for range in found.covers.reversed() {
            var range = range
            // Up to where the key ends.
            while whole, NSMaxRange(range) < made.length, let next = UnicodeScalar(made.character(at: NSMaxRange(range))), next.isASCII, CharacterSet.alphanumerics.contains(next) || next == "_" || next == "-" { range.length += 1 }
            made.replaceCharacters(in: range, with: with(range))
        }
        return made as String
    }
}

extension ClipItem {
    /// What of it may be seen: with its secrets covered, unless the user said it has none.
    public var shownText: String? { secret == nil ? text : text.map(Secrets.covered) }

    /// For a service, without them.
    public var withoutSecrets: ClipItem {
        guard secret != nil, let text else { return self }
        var item = self
        item.text = Secrets.removed(from: text)
        return item
    }
}
