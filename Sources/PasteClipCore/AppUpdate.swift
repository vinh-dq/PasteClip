import Foundation
import Security

/// A version of PasteClip published on GitHub.
public struct AppRelease: Equatable {
    public let version: String
    public let page: URL
    /// The app, zipped, as `scripts/release.sh` names it.
    public let download: URL

    /// Leads to the page of the latest release, whose address has its version. Read instead of GitHub's
    /// API, which answers 60 times an hour for a whole network: an office used that up.
    public static let latest = URL(string: "https://github.com/classmethod-dn-labs/cmdn-tool-pasteclip/releases/latest")!

    /// From `…/releases/tag/v2.1.0`.
    public init?(page: URL) {
        let tag = page.lastPathComponent, number = tag.trimmingPrefix("v")
        guard page.scheme == "https", page.host == "github.com", page.deletingLastPathComponent().lastPathComponent == "tag",
              number.first?.isNumber == true, number.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) else { return nil }
        version = String(number)
        self.page = page
        download = page.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("download/\(tag)/PasteClip-\(number).zip")
    }

    /// 2.10.0 comes after 2.9.1, and 2.1 is 2.1.0.
    public static func isNewer(_ version: String, than other: String) -> Bool {
        let parts = { (text: String) in text.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 } }
        var a = parts(version), b = parts(other)
        while a.count < b.count { a.append(0) }
        while b.count < a.count { b.append(0) }
        return b.lexicographicallyPrecedes(a)
    }

    public static func fetchLatest() async throws -> AppRelease {
        var request = URLRequest(url: latest, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "HEAD"
        request.setValue("PasteClip", forHTTPHeaderField: "User-Agent")
        let response: URLResponse
        do { (_, response) = try await URLSession.shared.data(for: request) } catch { throw AppUpdateError.offline }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200:
            guard let release = response.url.flatMap(AppRelease.init(page:)) else { throw AppUpdateError.unreadable }
            return release
        // GitHub says so of a private repository too.
        case 401, 404: throw AppUpdateError.membersOnly
        case 403, 429: throw AppUpdateError.busy
        default: throw AppUpdateError.offline
        }
    }

    /// The zip in a folder of its own; the installer checks what's in it. The caller removes the folder.
    public func fetch() async throws -> URL {
        let file: URL, response: URLResponse
        do { (file, response) = try await URLSession.shared.download(from: download) } catch { throw AppUpdateError.offline }
        defer { try? FileManager.default.removeItem(at: file) }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: break
        case 404: throw AppUpdateError.unreadable
        default: throw AppUpdateError.offline
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PasteClip-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let zip = folder.appendingPathComponent("PasteClip.zip")
        try FileManager.default.moveItem(at: file, to: zip)
        return zip
    }
}

public enum AppUpdateError: LocalizedError, Equatable {
    case offline, busy, membersOnly, unreadable, damaged, noApp, otherDeveloper
    case notNewer(String), needsMacOS(String), wrongPlace, needsAdmin, notAllowed

    public var errorDescription: String? {
        switch self {
        case .offline: "Couldn't reach GitHub. Check your connection and try again."
        case .busy: "GitHub gets too many requests from this network. Try again later."
        case .membersOnly: "Only members can see the releases. Download the new version on GitHub, then choose the file below."
        case .unreadable: "This release has no app to install. Look on GitHub."
        case .damaged: "The file is damaged. Download it again."
        case .noApp: "There's no PasteClip in this file. Choose the .dmg or .zip from GitHub."
        case .otherDeveloper: "This app isn't signed by PasteClip's developer, so it wasn't installed."
        case .notNewer(let version): "The file has version \(version), which isn't newer than yours."
        case .needsMacOS(let version): "The new version needs macOS \(version) or later."
        case .wrongPlace: "Move PasteClip to the Applications folder, open it from there and try again."
        case .needsAdmin: "Your account can't change this folder. Ask an administrator to put the new PasteClip in it."
        case .notAllowed: "macOS didn't let PasteClip replace itself. Quit it, then drag the new one into Applications."
        }
    }
}

/// Puts a downloaded PasteClip in the place of the one that's running.
public struct AppInstaller {
    let app: URL
    let version: String
    let requirement: SecRequirement?

    /// Goes by the app itself: only one signed by the same developer may take its place.
    public init(app: URL, version: String) {
        self.app = app
        self.version = version
        var code: SecStaticCode?, requirement: SecRequirement?
        if SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code {
            SecCodeCopyDesignatedRequirement(code, [], &requirement)
        }
        self.requirement = requirement
    }

    /// From a .zip or .dmg; the version installed. Nothing changes if it throws. Slow: not on the main thread.
    public func install(_ file: URL) throws -> String {
        let manager = FileManager.default
        // Run straight from a disk image or the Downloads folder, macOS opens a copy somewhere read-only.
        guard !app.path.contains("/AppTranslocation/"), !app.path.hasPrefix("/Volumes/") else { throw AppUpdateError.wrongPlace }
        guard manager.isWritableFile(atPath: app.deletingLastPathComponent().path) else { throw AppUpdateError.needsAdmin }
        // On the same disk, so that taking its place is one step.
        guard let folder = try? manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true) else { throw AppUpdateError.notAllowed }
        defer { try? manager.removeItem(at: folder) }
        let fresh = folder.appendingPathComponent("new/PasteClip.app")
        try unpack(file, to: fresh, in: folder)
        let found = try check(fresh)
        // Chosen by the user and signed by the developer: macOS needn't ask about it again.
        Self.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", fresh.path])
        do { _ = try manager.replaceItemAt(app, withItemAt: fresh) } catch { throw AppUpdateError.notAllowed }
        return found
    }

    private func unpack(_ file: URL, to fresh: URL, in folder: URL) throws {
        let source: URL
        if file.pathExtension.lowercased() == "dmg" {
            source = folder.appendingPathComponent("disk")
            guard Self.run("/usr/bin/hdiutil", ["attach", file.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", source.path]) else { throw AppUpdateError.damaged }
        } else {
            source = folder.appendingPathComponent("zip")
            guard Self.run("/usr/bin/ditto", ["-x", "-k", file.path, source.path]) else { throw AppUpdateError.damaged }
        }
        defer { if file.pathExtension.lowercased() == "dmg" { Self.run("/usr/bin/hdiutil", ["detach", source.path, "-force"]) } }
        let app = source.appendingPathComponent("PasteClip.app")
        // A link could lead anywhere.
        guard (try? app.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])).map({ $0.isDirectory == true && $0.isSymbolicLink != true }) == true else { throw AppUpdateError.noApp }
        guard Self.run("/usr/bin/ditto", [app.path, fresh.path]) else { throw AppUpdateError.damaged }
    }

    /// Signed by the same developer and whole, newer, and fit for this Mac.
    private func check(_ fresh: URL) throws -> String {
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard let requirement, SecStaticCodeCreateWithPath(fresh as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else { throw AppUpdateError.otherDeveloper }
        let info = NSDictionary(contentsOf: fresh.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        let found = info["CFBundleShortVersionString"] as? String ?? "0"
        guard AppRelease.isNewer(found, than: version) else { throw AppUpdateError.notNewer(found) }
        if let needed = info["LSMinimumSystemVersion"] as? String {
            let mac = ProcessInfo.processInfo.operatingSystemVersion
            if AppRelease.isNewer(needed, than: "\(mac.majorVersion).\(mac.minorVersion).\(mac.patchVersion)") { throw AppUpdateError.needsMacOS(needed) }
        }
        return found
    }

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
