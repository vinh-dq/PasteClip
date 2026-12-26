import Foundation

/// An AI service the user set up by its address: one PasteClip doesn't know by name, or an app running a
/// model on this Mac. It takes requests the way OpenAI does, which most of them offer.
public struct OtherService: Codable, Equatable, Identifiable {
    /// Also the raw value of its `TranslationService`, under which its key and model are kept.
    public let id: String
    public var name: String
    /// Up to the version, without a slash at the end: "https://ai.example.com/v1".
    public var address: String
    public var seesPictures: Bool

    static let prefix = "other-"
    public static func newID() -> String { prefix + UUID().uuidString }

    public init(id: String = newID(), name: String, address: String, seesPictures: Bool = false) {
        self.id = id
        self.name = name
        self.address = address
        self.seesPictures = seesPictures
    }

    /// Whether it's the same server, whatever the path: a key given for one isn't for another to see.
    public func isSamePlace(as other: OtherService) -> Bool {
        func place(_ address: String) -> [String] {
            let url = URLComponents(string: address), scheme = url?.scheme?.lowercased() ?? ""
            return [scheme, url?.host?.lowercased() ?? address, "\(url?.port ?? (scheme == "https" ? 443 : 80))"]
        }
        return place(address) == place(other.address)
    }

    public var host: String { URL(string: address)?.host ?? address }
    /// It runs on this Mac, so nothing sent to it leaves it.
    public var isLocal: Bool { Self.isLocal(URL(string: address)?.host) }

    private static func isLocal(_ host: String?) -> Bool {
        host.map { ["localhost", "127.0.0.1", "::1", "[::1]"].contains($0.lowercased()) } ?? false
    }

    /// The address as it's used, from what was typed or copied out of a guide; nil if it can't be one.
    /// Only this Mac may go without https: a key and clips would cross the network for all to read.
    public static func address(from typed: String) -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.contains("://") {
            let host = text.prefix { $0 != ":" && $0 != "/" }
            text = (isLocal(String(host)) ? "http://" : "https://") + text
        }
        // Guides often give the whole address of one request.
        while let end = ["/", "/chat/completions", "/models"].first(where: { text.lowercased().hasSuffix($0) }) { text.removeLast(end.count) }
        guard let parts = URLComponents(string: text), let host = parts.host, !host.isEmpty, parts.url != nil,
              parts.query == nil, parts.fragment == nil, parts.user == nil, parts.password == nil else { return nil }
        switch parts.scheme?.lowercased() {
        case "https": return text
        case "http": return isLocal(host) ? text : nil
        default: return nil
        }
    }
}

/// The services set up by address, where every `TranslationService` can look itself up.
final class OtherServices {
    static let shared = OtherServices()
    private let lock = NSLock()
    private var kept: [OtherService] = []
    /// Those tried out before they're saved. In no list.
    private var drafts: [String: OtherService] = [:]

    var all: [OtherService] { lock.withLock { kept } }
    func keep(_ services: [OtherService]) { lock.withLock { kept = services } }
    func tryOut(_ service: OtherService) { lock.withLock { drafts[service.id] = service } }
    subscript(id: String) -> OtherService? { lock.withLock { kept.first { $0.id == id } ?? drafts[id] } }
}

extension TranslationService {
    /// What the user set up, for a service of their own; nil for the others, and once it's removed.
    public var other: OtherService? {
        if case .other(let id) = self { OtherServices.shared[id] } else { nil }
    }

    public var isLocal: Bool { self == .apple || other?.isLocal == true }

    /// Something to test `service` with, under a name of its own, before anything is saved.
    public static func tryingOut(_ service: OtherService) -> TranslationService {
        let draft = OtherService(name: service.name, address: service.address, seesPictures: service.seesPictures)
        OtherServices.shared.tryOut(draft)
        return .other(draft.id)
    }

    /// Where a service that takes OpenAI's requests is found.
    var base: String {
        switch self {
        case .deepSeek: "https://api.deepseek.com"
        case .grok: "https://api.x.ai/v1"
        case .qwen: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"
        case .kimi: "https://api.moonshot.ai/v1"
        case .glm: "https://api.z.ai/api/paas/v4"
        // Removed in the middle of something: nowhere, rather than to someone else.
        case .other: other?.address ?? "https://removed.invalid"
        default: "https://api.openai.com/v1"
        }
    }
}
