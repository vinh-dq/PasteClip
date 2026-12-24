import Foundation
import Testing
@testable import PasteClipCore

@Test func keysAreKeptForThisMacOnly() throws {
    let url = Scratch.folder().appendingPathComponent("api-keys"), file = KeyFile(url: url, machine: "A")
    #expect(file.read() == nil)
    let keys = ["gemini": "AIza-secret", "openAI": "sk-1"]
    #expect(file.write(keys) && file.read() == keys)
    let data = try Data(contentsOf: url)
    #expect(data.range(of: Data("secret".utf8)) == nil && data.range(of: Data("gemini".utf8)) == nil)
    #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
    #expect(KeyFile(url: url, machine: "B").read() == nil)
    // Never the same twice, and still closed to others when written over.
    #expect(file.write(keys))
    #expect(try Data(contentsOf: url) != data)
    #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
    #expect(file.write([:]) && file.read() == [:])
    // Damaged or cut short.
    for bad in [Data(), Data([1, 2, 3]), data.prefix(40), data.dropLast(), Data(repeating: 7, count: 90)] {
        try bad.write(to: url)
        #expect(file.read() == nil)
    }
    // Written over, the one that couldn't be read is put aside.
    let bad = try Data(contentsOf: url)
    #expect(file.write(keys) && file.read() == keys)
    #expect(try Data(contentsOf: url.appendingPathExtension("unreadable")) == bad)
}
