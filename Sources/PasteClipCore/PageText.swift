import Foundation
import NaturalLanguage

/// The words of a web page, for a question about a link. Loaded straight from the site, without its cookies, scripts or
/// pictures, and only when the user asks about a link. Where that gives nothing to read, a browser is asked.
public struct PageText: Codable, Equatable, Sendable {
    /// Where it was found, after any redirects.
    public var url: URL
    public var title: String?
    public var text: String

    public init(url: URL, title: String?, text: String) {
        (self.url, self.title, self.text) = (url, title, text)
    }

    /// Also right for languages written without spaces.
    public var words: Int {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var count = 0
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { _, _ in
            count += 1
            return true
        }
        return count
    }

    /// As it goes to a model.
    public var material: String { [title, text].compactMap { $0 }.joined(separator: "\n\n") }

    /// The site, as people name it.
    public static func site(_ url: URL) -> String {
        let host = url.host() ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The link a copied text is, when it's nothing else.
    public static func link(in text: String) -> URL? {
        // The bytes first, whose number is known: counting the letters of a megabyte takes 15 ms, and this is asked often.
        guard text.utf8.count < 16_000, text.count < 4000 else { return nil }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return ClipKind.isLink(text) ? URL(string: text) : isBareAddress(text) ? URL(string: "https://" + text) : nil
    }

    /// Endings that are hardly ever anything but a site. Others, such as .md, .app, .id or .it, are also those of files and
    /// of names in code, and count only after www. or before a path.
    private static let endings: Set = ["com", "org", "net", "edu", "gov", "info", "io", "dev", "co", "vn", "jp", "kr", "cn", "tw", "hk", "sg", "th", "uk", "de", "fr", "es", "nl", "eu", "au", "nz", "ca", "br"]
    private static let otherEndings: Set = ["app", "ai", "me", "id", "it", "my", "to", "in", "at", "be", "ch", "se", "no", "fi", "dk", "pl", "pt", "cz", "tr", "ru", "us", "tv", "gg", "xyz", "site", "online", "shop", "blog", "cloud", "tech", "news", "page", "wiki", "example"]

    /// A site as people write it, without https://.
    static func isBareAddress(_ text: String) -> Bool {
        guard let found = text.wholeMatch(of: #/((?:[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?\.)+)([A-Za-z]{2,})(:\d{2,5})?([/?#][^\s]*)?/#) else { return false }
        let ending = String(found.2)
        if found.1.lowercased().hasPrefix("www.") { return true }
        // System.Net and the like.
        guard ending == ending.lowercased() else { return false }
        return endings.contains(ending) || otherEndings.contains(ending) && (found.4?.count ?? 0) > 1
    }

    public enum Failure: LocalizedError, Equatable {
        case signIn, blocked, gone, down, scripted, kind, tooLarge, insecure, offline, slow, unreachable

        /// Each says what to do instead, when there's something.
        public var errorDescription: String? {
            switch self {
            case .signIn: "Needs signing in. Copy its text and paste it here instead."
            case .blocked: "The site doesn't let apps read it. Copy its text and paste it here instead."
            case .gone: "There's no page at this address."
            case .down: "The site isn't working right now. Try again later."
            case .scripted: "No text was found on this page. Copy it and paste it here instead."
            case .kind: "Not a page with text. Download it and add the file instead."
            case .tooLarge: "This page is too large to read."
            case .insecure: "The site has no secure connection. Copy its text and paste it here instead."
            case .offline: "No internet connection."
            case .slow: "The site took too long to answer. Try again."
            case .unreachable: "The site can't be reached. Check the address."
            }
        }
    }

    // MARK: - Loading

    public static let mostBytes = 12 << 20

    /// macOS lets apps load secure pages only, and nearly every site has one at the same address.
    static func secure(_ link: URL) -> URL? {
        var address = URLComponents(url: link, resolvingAgainstBaseURL: true)
        if address?.scheme?.lowercased() == "http" { address?.scheme = "https" }
        return address?.url
    }

    public static func load(_ link: URL, languages: [String] = [], session given: URLSession? = nil) async throws -> PageText {
        guard let url = secure(link) else { throw Failure.unreachable }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) PasteClip", forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,text/plain;q=0.9,application/pdf;q=0.8,*/*;q=0.5", forHTTPHeaderField: "Accept")
        let session = given ?? {
            // Nothing is remembered from one page to the next.
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForResource = 25
            return URLSession(configuration: configuration)
        }()
        defer { if given == nil { session.finishTasksAndInvalidate() } }
        let data: Data, response: URLResponse
        do { (data, response) = try await PageLoad().run(request, over: session) } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .timedOut: throw Failure.slow
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: throw Failure.offline
            case .appTransportSecurityRequiresSecureConnection, .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid: throw Failure.insecure
            // An old site at an address that was http has no secure one.
            case .cannotConnectToHost where link.scheme?.lowercased() == "http": throw Failure.insecure
            default: throw Failure.unreachable
            }
        }
        let type = response.mimeType?.lowercased() ?? "text/html"
        if type == "application/pdf" || type == "application/octet-stream" && url.pathExtension.lowercased() == "pdf" {
            guard (response as? HTTPURLResponse).map({ $0.statusCode < 400 }) ?? true else { throw Failure.blocked }
            return try await pdf(data, response: response, asked: url, languages: languages)
        }
        return try read(data, response: response, asked: url)
    }

    private static func pdf(_ data: Data, response: URLResponse, asked: URL, languages: [String]) async throws -> PageText {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = asked.lastPathComponent.isEmpty || asked.lastPathComponent == "/" ? "Document" : asked.lastPathComponent
        // Never the site's own name for the file on the disk.
        let file = folder.appendingPathComponent("page.pdf")
        try data.write(to: file)
        guard let text = try? await DocumentText.read(file, languages: languages.isEmpty ? TextRecognizer.defaultLanguages : languages) else { throw Failure.kind }
        return PageText(url: response.url ?? asked, title: name, text: text)
    }

    /// What came back, as words or as the reason there are none.
    static func read(_ data: Data, response: URLResponse, asked: URL) throws -> PageText {
        let found = response.url ?? asked, type = response.mimeType?.lowercased() ?? "text/html"
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        if isSignIn(found), !isSignIn(asked) { throw Failure.signIn }
        switch status {
        case 401, 407: throw Failure.signIn
        case 404, 410: throw Failure.gone
        case 500...: if status != 503 { throw Failure.down }
        default: break
        }
        guard type.hasPrefix("text/") || type.contains("html") || type.contains("xml") || type.contains("json") else { throw Failure.kind }
        let source = decoded(data, charset: response.textEncodingName)
        guard type.contains("html") else {
            guard status < 400 else { throw Failure.blocked }
            let text = source.replacing(#/\s*\n\s*\n(\s*\n)+/#, with: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw Failure.scripted }
            return PageText(url: found, title: found.lastPathComponent.isEmpty ? nil : found.lastPathComponent, text: text)
        }
        return try read(html: source, status: status, found: found, asked: asked)
    }

    /// The same for a page as a browser has it, after its scripts.
    public static func read(html source: String, status: Int, found: URL, asked: URL) throws -> PageText {
        if isSignIn(found), !isSignIn(asked) { throw Failure.signIn }
        let page = HTMLText(source)
        // A sign-in form in place of the page. One beside an article is only the site's own corner.
        if page.asksPassword, page.text.count < 1500, !page.hasArticle { throw Failure.signIn }
        guard status < 400 else { throw status == 503 ? Failure.down : Failure.blocked }
        if let title = page.title?.lowercased(), page.text.count < 1500, title.hasPrefix("just a moment") || title.contains("attention required") || title.contains("are you a robot") { throw Failure.blocked }
        // The same check in another language.
        if page.text.count < 1500, source.contains("_cf_chl_opt") { throw Failure.blocked }
        guard page.text.count >= 80 else { throw Failure.scripted }
        return PageText(url: found, title: page.title, text: page.text)
    }

    /// An address people are sent to when they aren't signed in.
    static func isSignIn(_ url: URL) -> Bool {
        let host = url.host()?.lowercased() ?? "", path = url.path().lowercased()
        if host.firstMatch(of: #/^(accounts?|login|signin|sso|auth|id|idp|identity)\./#) != nil, host != "id.wikipedia.org" { return true }
        return path.firstMatch(of: #/(^|/)(login|log-in|signin|sign-in|sign_in|sso|saml2?|oauth2?|authorize|servicelogin|auth)([/.]|$)/#) != nil
    }

    /// By what the site says, then the page itself; most say nothing wrong.
    static func decoded(_ data: Data, charset: String?) -> String {
        var data = data
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { data = data.dropFirst(3) } else if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            if let text = String(data: data, encoding: .utf16) { return text }
        }
        let head = String(decoding: data.prefix(4096), as: UTF8.self)
        let named = charset ?? head.firstMatch(of: #/(?i)<meta[^>]+charset\s*=\s*["']?\s*([\w-]+)/#).map { String($0.1) }
        if let named {
            let known = CFStringConvertIANACharSetNameToEncoding(named as CFString)
            if known != kCFStringEncodingInvalidId, let text = String(data: data, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(known))) { return text }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }
}

/// One request whose answer is given up once it's larger than any page of text.
private final class PageLoad: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var data = Data()
    private var failure: Error?
    private var done: CheckedContinuation<(Data, URLResponse), Error>?

    // Only touched on the session's queue, which runs one thing at a time, once the task has started.
    func run(_ request: URLRequest, over session: URLSession) async throws -> (Data, URLResponse) {
        let task = session.dataTask(with: request)
        task.delegate = self
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                done = $0
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        guard response.expectedContentLength > Int64(PageText.mostBytes) else { return .allow }
        failure = PageText.Failure.tooLarge
        return .cancel
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive part: Data) {
        data += part
        guard data.count > PageText.mostBytes else { return }
        failure = PageText.Failure.tooLarge
        dataTask.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = failure ?? error { done?.resume(throwing: error) } else if let response = task.response { done?.resume(returning: (data, response)) } else {
            done?.resume(throwing: PageText.Failure.unreachable)
        }
        done = nil
    }
}

/// Pages read lately, in memory only: Summarize, then Key points of the same link load it once.
public actor PageReader {
    public static let shared = PageReader()
    private var known: [(link: URL, page: PageText, read: Date)] = []
    private var running: [URL: Task<PageText, Error>] = [:]
    /// Opens a page as Safari would, scripts and all; for those that can't be read without.
    private var browser: (@Sendable (URL) async throws -> PageText)?

    public func use(_ browser: @escaping @Sendable (URL) async throws -> PageText) { self.browser = browser }

    public func page(_ link: URL, languages: [String] = []) async throws -> PageText {
        known.removeAll { Date().timeIntervalSince($0.read) > 600 }
        if let page = known.first(where: { $0.link == link })?.page { return page }
        let task = running[link] ?? Task { [browser] in
            try await Self.read(link, by: { try await PageText.load($0, languages: languages) }, or: browser)
        }
        running[link] = task
        defer { running[link] = nil }
        let page = try await task.value
        if !known.contains(where: { $0.link == link }) { known = (known + [(link, page, Date())]).suffix(12) }
        return page
    }

    /// The browser only once the quick way finds nothing: it takes seconds, and runs what the site put in its page.
    static func read(_ link: URL, by load: (URL) async throws -> PageText, or browser: ((URL) async throws -> PageText)?) async throws -> PageText {
        do { return try await load(link) } catch let failure as PageText.Failure where failure == .scripted || failure == .blocked {
            guard let browser, let url = PageText.secure(link), url.pathExtension.lowercased() != "pdf" else { throw failure }
            do { return try await browser(url) } catch PageText.Failure.kind { throw failure }
        }
    }
}
