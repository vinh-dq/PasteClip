import Foundation
import Testing
@testable import PasteClipCore

@Test func versionsCompareByNumber() {
    #expect(AppRelease.isNewer("2.10.0", than: "2.9.1") && AppRelease.isNewer("2.1", than: "2.0.9") && AppRelease.isNewer("3", than: "2.9"))
    #expect(!AppRelease.isNewer("2.1.0", than: "2.1") && !AppRelease.isNewer("2.0.0", than: "2.0.0") && !AppRelease.isNewer("1.14.0", than: "2.0.0"))
}

@Test func readsAReleaseFromItsAddress() {
    func release(_ address: String) -> AppRelease? { AppRelease(page: URL(string: address)!) }
    let found = release("https://github.com/a/b/releases/tag/v2.1.0")
    #expect(found?.version == "2.1.0" && found?.download.absoluteString == "https://github.com/a/b/releases/download/v2.1.0/PasteClip-2.1.0.zip")
    for other in ["https://github.com/a/b/releases", "https://github.com/a/b/releases/tag/nightly", "https://example.com/a/b/releases/tag/v2.1.0", "http://github.com/a/b/releases/tag/v2.1.0", "https://github.com/login"] {
        #expect(release(other) == nil)
    }
}

@Test func anAppThatIsNotTheDevelopersIsNotInstalled() throws {
    let folder = Scratch.folder(), manager = FileManager.default
    func app(_ name: String, _ version: String) throws -> URL {
        let app = folder.appendingPathComponent("\(name)/PasteClip.app"), contents = app.appendingPathComponent("Contents")
        try manager.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try manager.copyItem(atPath: "/usr/bin/true", toPath: contents.appendingPathComponent("MacOS/PasteClip").path)
        (["CFBundleExecutable": "PasteClip", "CFBundleIdentifier": "test.pasteclip", "CFBundleShortVersionString": version] as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"), atomically: true)
        try run("/usr/bin/codesign", ["--force", "-s", "-", app.path])
        return app
    }
    func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
    }
    let mine = try app("mine", "1.0"), other = try app("other", "2.0"), zip = folder.appendingPathComponent("other.zip"), text = folder.appendingPathComponent("text.zip"), empty = folder.appendingPathComponent("empty.zip")
    try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", other.path, zip.path])
    try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", other.appendingPathComponent("Contents/Info.plist").path, empty.path])
    try Data("no zip".utf8).write(to: text)
    let installer = AppInstaller(app: mine, version: "1.0")
    #expect(throws: AppUpdateError.otherDeveloper) { try installer.install(zip) }
    #expect(throws: AppUpdateError.noApp) { try installer.install(empty) }
    #expect(throws: AppUpdateError.damaged) { try installer.install(text) }
    #expect(NSDictionary(contentsOf: mine.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String == "1.0")
}
