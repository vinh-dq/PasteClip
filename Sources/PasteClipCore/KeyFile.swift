import CryptoKit
import Foundation
import IOKit

/// API keys in a file of the app's own, encrypted for this Mac. The keychain ties an item to the exact
/// build that made it unless an Apple developer team signs the app, so it asked for the login password
/// after every update. This is less than the keychain gives: the file is useless on another Mac or in a
/// backup, and other accounts can't read it, but a program run by this user could work out the key.
public struct KeyFile {
    public let url: URL
    private let machine: String

    /// `machine` is for tests.
    public init(url: URL, machine: String? = nil) {
        self.url = url
        self.machine = machine ?? Self.thisMac
    }

    /// The keys by service; nil when there's no file, or it's another Mac's or damaged.
    public func read() -> [String: String]? {
        guard let data = try? Data(contentsOf: url), data.count > Self.saltLength else { return nil }
        let salt = data.prefix(Self.saltLength)
        guard let box = try? AES.GCM.SealedBox(combined: data.dropFirst(Self.saltLength)),
              let plain = try? AES.GCM.open(box, using: secret(salt)) else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: plain)
    }

    /// False if it couldn't be written, or read back.
    public func write(_ keys: [String: String]) -> Bool {
        let salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        guard let plain = try? JSONEncoder().encode(keys), let sealed = try? AES.GCM.seal(plain, using: secret(salt)).combined else { return false }
        let manager = FileManager.default
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Closed to others from the start, then put in place whole.
        let fresh = url.appendingPathExtension("new")
        try? manager.removeItem(at: fresh)
        guard manager.createFile(atPath: fresh.path, contents: salt + sealed, attributes: [.posixPermissions: 0o600]) else { return false }
        // On the disk for sure, and read back, before what was there goes.
        if let handle = try? FileHandle(forUpdating: fresh) {
            try? handle.synchronize()
            try? handle.close()
        }
        guard KeyFile(url: fresh, machine: machine).read() == keys else { return false }
        // One that can't be read, such as another Mac's, is put aside rather than lost.
        if manager.fileExists(atPath: url.path), read() == nil {
            let aside = url.appendingPathExtension("unreadable")
            try? manager.removeItem(at: aside)
            try? manager.moveItem(at: url, to: aside)
        }
        guard rename(fresh.path, url.path) == 0 else { return false }
        var place = url, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? place.setResourceValues(values)
        return true
    }

    private static let saltLength = 32

    private func secret(_ salt: some DataProtocol) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(machine.utf8)), salt: Data(salt), info: Data("PasteClip API keys".utf8), outputByteCount: 32)
    }

    private static let thisMac: String = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String ?? "PasteClip"
    }()
}
