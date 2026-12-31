import CryptoKit
import Foundation
import ImageIO

/// What PasteClip keeps on the disk, encrypted for this Mac (AES-256-GCM): clips, their pictures and formatting, pinboards,
/// notes, timers and chats. The key is worked out from the Mac's own number, as for `KeyFile`, so nothing has to be typed and
/// a backup put back on the same Mac can be read; on another Mac it can't. A file that got into other hands, or a program
/// searching files for passwords, finds nothing readable. A program run by this user that knows PasteClip could still work the
/// key out: only the keychain with a developer certificate would keep that one off.
public struct Vault: Sendable {
    public static let shared = Vault(machine: KeyFile.thisMac)

    /// What a sealed file starts with. One without it is from up to 2.8.0, or the user's own, and is read as it is.
    private static let mark = Data("PasteClip sealed 1\n".utf8)
    /// The start is sealed by itself: how large a picture is stands there, and is asked of hundreds of them while scrolling.
    private static let headLength = 256, boxExtra = 28
    private let key: SymmetricKey

    init(machine: String) {
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(machine.utf8)), salt: Data("PasteClip files 1".utf8),
                                     info: Data("PasteClip files".utf8), outputByteCount: 32)
    }

    // MARK: - Sealing

    public static func isSealed(_ data: Data) -> Bool { data.starts(with: mark) }

    func seal(_ data: Data) throws -> Data {
        guard let head = try AES.GCM.seal(data.prefix(Self.headLength).padded(to: Self.headLength), using: key).combined,
              // Tied to its head, and to how much of that is the file's own.
              let rest = try AES.GCM.seal(data.dropFirst(Self.headLength), using: key, authenticating: head + Self.bytes(of: min(data.count, Self.headLength))).combined else { throw CocoaError(.fileWriteUnknown) }
        return Self.mark + Self.bytes(of: min(data.count, Self.headLength)) + head + rest
    }

    /// Nil when it's another Mac's, or damaged. What isn't sealed comes back as it is.
    func open(_ data: Data) -> Data? {
        guard Self.isSealed(data) else { return data }
        let start = data.startIndex + Self.mark.count, headEnd = start + 2 + Self.headLength + Self.boxExtra
        guard data.endIndex >= headEnd + Self.boxExtra, let head = openHead(data) else { return nil }
        guard let box = try? AES.GCM.SealedBox(combined: data[headEnd...]),
              let rest = try? AES.GCM.open(box, using: key, authenticating: data[(start + 2)..<headEnd] + data[start..<(start + 2)]) else { return nil }
        return head + rest
    }

    private func openHead(_ data: Data) -> Data? {
        let start = data.startIndex + Self.mark.count, boxStart = start + 2, end = boxStart + Self.headLength + Self.boxExtra
        guard data.endIndex >= end, let box = try? AES.GCM.SealedBox(combined: data[boxStart..<end]), let head = try? AES.GCM.open(box, using: key) else { return nil }
        let count = Int(data[start]) << 8 | Int(data[start + 1])
        return count <= head.count ? head.prefix(count) : nil
    }

    private static func bytes(of count: Int) -> Data { Data([UInt8(count >> 8), UInt8(count & 255)]) }

    // MARK: - Files

    /// A file of PasteClip's, or any other, as it was before it was sealed.
    public func read(_ url: URL) -> Data? { (try? Data(contentsOf: url, options: .mappedIfSafe)).flatMap(open) }

    public func write(_ data: Data, to url: URL) throws { try seal(data).write(to: url, options: .atomic) }

    /// For ImageIO. The user's own pictures are left to it: it reads of a large one only what it needs.
    public func picture(at url: URL) -> CGImageSource? {
        isSealed(url) ? read(url).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) } : CGImageSourceCreateWithURL(url as CFURL, nil)
    }

    /// How large a sealed PNG is, from its first bytes; nil for any other file.
    public func pngSize(at url: URL) -> CGSize? {
        guard let start = Self.start(of: url, Self.mark.count + 2 + Self.headLength + Self.boxExtra), Self.isSealed(start),
              let head = openHead(start), ClipStore.isPNG(head), head.count >= 24 else { return nil }
        func number(_ at: Int) -> Int { head.dropFirst(at).prefix(4).reduce(0) { $0 << 8 | Int($1) } }
        return CGSize(width: number(16), height: number(20))
    }

    public func isSealed(_ url: URL) -> Bool { Self.start(of: url, Self.mark.count).map(Self.isSealed) ?? false }

    private static func start(of url: URL, _ count: Int) -> Data? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        return try? file.read(upToCount: count)
    }

    // MARK: - Files from before

    /// Seals the files of a folder that aren't yet. Only for those written once and never changed: one being saved meanwhile
    /// would be put back as it was.
    public func sealFiles(in folder: URL, where isWanted: (URL) -> Bool) {
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])) ?? [] {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            // Left by a run that was cut short: its file is there, before or after.
            if url.pathExtension == Self.half { try? FileManager.default.removeItem(at: url) } else if isWanted(url), !isSealed(url) { sealFile(url) }
        }
    }
    private static let half = "sealing"

    /// The file stays as it was until the sealed one is on the disk and has been read back.
    @discardableResult
    func sealFile(_ url: URL) -> Bool {
        let fresh = url.appendingPathExtension(Self.half)
        defer { try? FileManager.default.removeItem(at: fresh) }
        guard let plain = try? Data(contentsOf: url), !Self.isSealed(plain), let sealed = try? seal(plain), (try? sealed.write(to: fresh)) != nil else { return false }
        if let file = try? FileHandle(forUpdating: fresh) {
            try? file.synchronize()
            try? file.close()
        }
        guard read(fresh) == plain else { return false }
        // Both change places in one step, which fails when the file has been deleted meanwhile: it mustn't come back.
        return renamex_np(fresh.path, url.path, UInt32(RENAME_SWAP)) == 0
    }
}

private extension Data {
    func padded(to count: Int) -> Data { self + Data(count: Swift.max(0, count - self.count)) }
}
