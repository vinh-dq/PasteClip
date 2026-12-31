import Foundation
import Testing
@testable import PasteClipCore

@Test func requestsWithKeysAreNotSaved() throws {
    #expect(URLSession.unsaved.configuration.urlCache?.diskCapacity ?? 0 == 0)
    #expect(WebTranslator(service: .gemini, key: "made-up").usedSession === URLSession.unsaved)
    #expect(WebTranslator(service: .bing).usedSession === BingSession.shared.urlSession)
    let folder = Scratch.folder(), manager = FileManager.default
    try manager.createDirectory(at: folder.appendingPathComponent("fsCachedData"), withIntermediateDirectories: true)
    for name in ["Cache.db", "Cache.db-wal", "Cache.db-shm", "fsCachedData/a", "models"] { try Data("x".utf8).write(to: folder.appendingPathComponent(name)) }
    SavedRequests.remove(from: folder)
    #expect(try manager.contentsOfDirectory(atPath: folder.path) == ["models"])
}
