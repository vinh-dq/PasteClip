import AppKit
import PasteClipCore
import Security

/// API keys for the AI and translation services, in one encrypted file (`KeyFile`). Up to 2.0 they were
/// in the login keychain, which asked for the password after every update; they move out of it the first
/// time one is needed, and macOS asks one last time then.
final class APIKeys: ObservableObject {
    private static let keychainService = "PasteClip Translation"
    private static let account = "keys"
    /// Which services had a key in the keychain, kept apart so nobody had to read it to know.
    private static let savedKey = "translationKeysSaved"

    /// Services with a saved key.
    @Published private(set) var saved: Set<TranslationService>
    private var keys: [TranslationService: String]
    private let file: KeyFile
    /// The keys are still in the keychain.
    private var isInKeychain: Bool
    /// When the user last said no to moving them: one action can need a key several times.
    private var refusedAt: Date?
    private var isMoving = false
    /// Said when a key is saved but can't be had: nothing is wrong with the key.
    static let stillInKeychain = "The key is still in the keychain. Try again in a minute, and click Continue."

    init(directory: URL) {
        file = KeyFile(url: directory.appendingPathComponent("api-keys"))
        let own = file.read()
        var found = own.map(Self.known)
        // The earliest builds kept them in a plain file.
        let plain = directory.appendingPathComponent("api-keys.json")
        if let old = (try? Data(contentsOf: plain)).flatMap({ try? JSONDecoder().decode([String: String].self, from: $0) }),
           file.write(old.merging(file.read() ?? [:]) { $1 }) {
            try? FileManager.default.removeItem(at: plain)
            found = file.read().map(Self.known)
        }
        keys = found ?? [:]
        saved = Set(keys.keys)
        isInKeychain = false
        // Another folder, for trying things out, has nothing to do with the user's own keys.
        guard own == nil, directory.standardizedFileURL == Self.home.standardizedFileURL else { return }
        let names = (UserDefaults.standard.stringArray(forKey: Self.savedKey) ?? (Self.accounts() ?? []).filter { $0 != Self.account }).compactMap(TranslationService.init(rawValue:))
        guard !names.isEmpty else { return }
        saved.formUnion(names)
        isInKeychain = true
    }

    private static var home: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PasteClip", isDirectory: true)
    }

    private static func known(_ names: [String: String]) -> [TranslationService: String] {
        Dictionary(uniqueKeysWithValues: names.compactMap { name, key in TranslationService(rawValue: name).map { ($0, key) } })
    }

    var needsMoving: Bool { isInKeychain }
    /// Whether it's set up to be used. One of the user's own is, with or without a key.
    func hasKey(_ service: TranslationService) -> Bool { saved.contains(service) || service.other != nil }
    func hasSavedKey(_ service: TranslationService) -> Bool { saved.contains(service) }

    /// Empty if there is none, or if it's still in the keychain and macOS was told no.
    func key(for service: TranslationService) -> String {
        guard saved.contains(service), moveOut() else { return "" }
        return keys[service] ?? ""
    }

    /// Services that can be used now: those without a key, and those with one saved.
    var available: [TranslationService] {
        TranslationService.allCases.filter { !$0.needsKey || saved.contains($0) }
    }

    /// Saves `key`, or removes the saved one when it's empty. False if it couldn't be written, in which
    /// case nothing changes.
    @discardableResult
    func set(_ key: String, for service: TranslationService) -> Bool {
        guard moveOut() else { return false }
        var updated = keys
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        updated[service] = key.isEmpty ? nil : key
        return keep(updated)
    }

    private func keep(_ updated: [TranslationService: String]) -> Bool {
        guard file.write(Dictionary(uniqueKeysWithValues: updated.map { ($0.key.rawValue, $0.value) })) else { return false }
        keys = updated
        let names = Set(updated.keys)
        if saved != names { saved = names }
        return true
    }

    // MARK: - Out of the keychain

    /// At the first launch after the update, rather than in the middle of a translation. Said no to, it
    /// waits until a key is needed.
    func moveOutOnce() {
        let key = "askedToMoveKeys"
        guard isInKeychain, !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        moveOut()
    }

    /// Brings the keys over once, after saying why macOS asks. True when there's nothing left to bring.
    @discardableResult
    private func moveOut() -> Bool {
        guard isInKeychain else { return true }
        // Asked from one place while the question from another is still open.
        guard !isMoving else { return false }
        isMoving = true
        defer { isMoving = false }
        if let refusedAt, Date().timeIntervalSince(refusedAt) < 60 { return false }
        refusedAt = Date()
        let alert = NSAlert()
        alert.messageText = "macOS will ask for your password one last time"
        alert.informativeText = "PasteClip used to keep your API keys in the keychain, which asks again after every update. "
            + "It now keeps them encrypted in a file of its own on this Mac. In the next window, enter your login password and click Allow."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        // Not told what's there isn't the same as nothing being there: then all stays as it is.
        guard let accounts = Self.accounts() else { return false }
        var merged = keys
        // One item for all of them, and one for each in the earliest versions.
        for account in accounts {
            guard let data = Self.read(account) else { return false }
            if account == Self.account {
                guard let held = try? JSONDecoder().decode([String: String].self, from: data) else { return false }
                merged.merge(Self.known(held)) { $1 }
            } else if let service = TranslationService(rawValue: account), merged[service] == nil {
                merged[service] = String(data: data, encoding: .utf8)
            }
        }
        guard keep(merged) else { return false }
        isInKeychain = false
        // Only now that the file has been read back.
        for account in accounts { SecItemDelete(Self.query(account) as CFDictionary) }
        UserDefaults.standard.removeObject(forKey: Self.savedKey)
        return true
    }

    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: keychainService, kSecAttrAccount: account]
    }

    private static func read(_ account: String) -> Data? {
        var query = query(account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    /// The accounts of PasteClip's items, the shared one last so it wins. macOS tells them without
    /// asking; nil if it didn't.
    private static func accounts() -> [String]? {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: keychainService,
                                      kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitAll]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { return nil }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }.sorted { $1 == account && $0 != account }
    }
}
