import PasteClipCore
import WebKit

/// Reads a page the way Safari would, for those with nothing to read until their scripts have run. Never on screen, says
/// it's PasteClip, signed in nowhere, and forgets everything once the words are there.
@MainActor
final class PageBrowser: NSObject, WKNavigationDelegate, WKUIDelegate {
    /// Each is a browser of its own: more at once would weigh on the Mac.
    private static let mostAtOnce = 3
    private static var running = 0
    private static let patience: Duration = .seconds(20)

    static func read(_ link: URL) async throws -> PageText {
        while running >= mostAtOnce { try await Task.sleep(for: .milliseconds(150)) }
        running += 1
        defer { running -= 1 }
        let browser = PageBrowser()
        defer { browser.close() }
        return try await browser.read(link)
    }

    private let view: WKWebView
    private var status = 200
    private var failure: Error?

    private override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.applicationNameForUserAgent = "PasteClip"
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Tall, as many pages only fill in what would be in sight.
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 2400), configuration: configuration)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
    }

    private func close() {
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
    }

    private func read(_ link: URL) async throws -> PageText {
        let clock = ContinuousClock(), end = clock.now + Self.patience
        view.load(URLRequest(url: link, timeoutInterval: 15))
        var best: PageText?, same = 0, since: ContinuousClock.Instant?, last: Error = PageText.Failure.scripted
        while clock.now < end {
            try await Task.sleep(for: .milliseconds(500))
            if let failure { if let best { return best } else { throw failure } }
            // Out of the page's own reach, so it can't answer for itself.
            guard let found = try? await view.callAsyncJavaScript("return [document.readyState, document.documentElement.outerHTML.slice(0, \(PageText.mostBytes))]", contentWorld: .defaultClient) as? [String],
                  found.count == 2, let url = view.url else { continue }
            let status = status
            let read = await Task.detached { Result { try PageText.read(html: found[1], status: status, found: url, asked: link) } }.value
            switch read {
            case .success(let page):
                // Done once nothing has been added for a while; some never stop changing.
                same = page.text.count == best?.text.count ? same + 1 : 0
                since = since ?? clock.now
                best = page
                if same >= 4, found[0] == "complete" || same >= 8 { return page }
                if let since, clock.now - since > .seconds(9) { return page }
            case .failure(let error):
                // Often only for now: a check of the browser, or a page still empty.
                last = error
                same = 0
                if error as? PageText.Failure == .signIn, found[0] == "complete" { throw error }
            }
        }
        if let best { return best }
        throw last
    }

    // MARK: - What it may do

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Never opens another app, a file or a window.
        guard action.targetFrame != nil, !action.shouldPerformDownload else { return .cancel }
        return ["https", "http", "about", "blob", "data"].contains(action.request.url?.scheme?.lowercased() ?? "") ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame else { return response.canShowMIMEType ? .allow : .cancel }
        status = (response.response as? HTTPURLResponse)?.statusCode ?? 200
        guard response.response.mimeType?.contains("html") == true else {
            failure = PageText.Failure.kind
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failure = failure ?? PageText.Failure.scripted }

    private func failed(_ error: Error) {
        // Given up for another address of its own.
        guard (error as NSError).code != NSURLErrorCancelled, (error as NSError).domain == NSURLErrorDomain else { return }
        failure = failure ?? PageText.Failure.unreachable
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }
}
