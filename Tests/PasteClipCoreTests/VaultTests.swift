import AppKit
import Testing
@testable import PasteClipCore

private func png(_ width: Int, _ height: Int) throws -> Data {
    try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?.representation(using: .png, properties: [:]))
}

/// Every file of a folder, below it too.
private func files(in folder: URL) -> [URL] {
    (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { !$0.hasDirectoryPath }
}

@Test func sealedDataOpensOnlyOnItsMacAndWhole() throws {
    let here = Vault(machine: "here"), there = Vault(machine: "there")
    for count in [0, 1, 255, 256, 257, 70_000] {
        let data = Data((0..<count).map { UInt8($0 % 251) }), sealed = try here.seal(data)
        #expect(here.open(sealed) == data && there.open(sealed) == nil)
        #expect(try here.seal(data) != sealed)
        for bad in [sealed.dropLast(), sealed + [0], sealed.prefix(30)] { #expect(here.open(Data(bad)) == nil) }
        for at in [20, 25, 320, sealed.count - 1] where at < sealed.count {
            var bad = sealed
            bad[at] ^= 1
            #expect(here.open(bad) == nil, "byte \(at) of \(count)")
        }
    }
    // The start of one file with the rest of another.
    let a = try here.seal(Data(repeating: 1, count: 600)), b = try here.seal(Data(repeating: 2, count: 600))
    #expect(here.open(a.prefix(305) + b.dropFirst(305)) == nil)
    #expect(here.open(Data("plain".utf8)) == Data("plain".utf8))
}

@Test func aSealedPictureTellsItsSize() throws {
    let url = Scratch.folder().appendingPathExtension("png"), picture = try png(37, 21)
    defer { try? FileManager.default.removeItem(at: url) }
    try picture.write(to: url)
    #expect(Vault.shared.pngSize(at: url) == nil && Vault.shared.picture(at: url) != nil)
    #expect(Vault.shared.sealFile(url) && Vault.shared.isSealed(url))
    #expect(Vault.shared.pngSize(at: url) == CGSize(width: 37, height: 21) && Vault.shared.read(url) == picture)
    #expect(Vault.shared.picture(at: url).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?.width == 37)
    #expect(CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } == nil)
}

/// Whatever is added to what PasteClip saves: nothing of it can be read in its folder.
@Test func nothingSavedCanBeReadOnTheDisk() throws {
    let folder = Scratch.folder(), pb = Scratch.pasteboard(), store = ClipStore(directory: folder, pasteboard: pb)
    store.recognizesText = false
    pb.clearContents()
    pb.setString("a lemon word", forType: .string)
    pb.setString("<b>a lemon word</b>", forType: .html)
    pb.setData(Data("lemon of its own".utf8), forType: .init("com.example.own"))
    store.poll()
    store.addText("typed lemon", title: "lemon title", html: "<i>typed lemon</i>")
    store.addImage(try png(3, 3), base: try png(3, 3), spotlights: [.zero])
    _ = store.createPinboard(name: "lemon board", colorIndex: 1)
    store.updateText(store.items[1], NSAttributedString(string: "changed lemon"))
    store.flush()
    let notes = NoteStore(directory: folder), timers = TimerStore(directory: folder)
    notes.add(text: "lemon note")
    timers.add(name: "lemon timer", minutes: 5)
    notes.flush()
    timers.flush()
    let all = files(in: folder)
    #expect(all.count >= 8)
    for file in all { #expect(Vault.shared.isSealed(file), "\(file.lastPathComponent)") }
    #expect(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int == 0o700)
    let again = ClipStore(directory: folder, pasteboard: Scratch.pasteboard())
    #expect(again.items.map(\.text) == store.items.map(\.text) && again.pinboards == store.pinboards)
    #expect(again.formattedText(for: again.items[2])?.string == "a lemon word")
    #expect(again.image(for: again.items[0])?.representations.first?.pixelsWide == 3)
    #expect(NoteStore(directory: folder).notes.map(\.text) == ["lemon note"] && TimerStore(directory: folder).tasks.map(\.name) == ["lemon timer"])
}

@Test func filesFromBeforeAreSealedAndNothingIsLost() async throws {
    let folder = Scratch.folder(), images = folder.appendingPathComponent("images"), rich = folder.appendingPathComponent("rich")
    for one in [images, rich] { try FileManager.default.createDirectory(at: one, withIntermediateDirectories: true) }
    var words = ClipItem(kind: .text, text: "from before"), picture = ClipItem(kind: .image, imageFile: "a.png")
    (words.richFile, words.richType, words.title) = ("a.html", "html", "Old")
    picture.date = words.date.addingTimeInterval(-5)
    let shot = try png(9, 5)
    try shot.write(to: images.appendingPathComponent("a.png"))
    try Data("<b>from before</b>".utf8).write(to: rich.appendingPathComponent("a.html"))
    // Cut short in the middle, the last time.
    try Data("half".utf8).write(to: images.appendingPathComponent("a.png.sealing"))
    // One macOS is writing at that moment.
    try Data("being written".utf8).write(to: images.appendingPathComponent(".dat.nosync1"))
    try JSONEncoder().encode([words, picture]).write(to: folder.appendingPathComponent("history.json"))
    try JSONEncoder().encode([Pinboard(name: "Work", colorIndex: 1)]).write(to: folder.appendingPathComponent("pinboards.json"))
    try Data("damaged long ago".utf8).write(to: folder.appendingPathComponent("history.json.2026.bak"))
    try Data("not a clip".utf8).write(to: folder.appendingPathComponent("api-keys"))
    let store = ClipStore(directory: folder, pasteboard: Scratch.pasteboard())
    store.recognizesText = false
    #expect(store.items.map(\.id) == [words.id, picture.id] && !store.isFromAnotherMac)
    store.start()
    await waitUntil(5) { files(in: folder).allSatisfy { Vault.shared.isSealed($0) || ["api-keys", ".dat.nosync1"].contains($0.lastPathComponent) } }
    #expect(Set(files(in: folder).map(\.lastPathComponent)) == ["a.png", "a.html", "history.json", "pinboards.json", "history.json.2026.bak", "api-keys", ".dat.nosync1"])
    #expect(try Data(contentsOf: images.appendingPathComponent(".dat.nosync1")) == Data("being written".utf8))
    #expect(try Data(contentsOf: folder.appendingPathComponent("api-keys")) == Data("not a clip".utf8))
    #expect(Vault.shared.read(images.appendingPathComponent("a.png")) == shot)
    #expect(Vault.shared.read(folder.appendingPathComponent("history.json.2026.bak")) == Data("damaged long ago".utf8))
    let again = ClipStore(directory: folder, pasteboard: Scratch.pasteboard())
    #expect(again.items == store.items && again.items.first?.title == "Old" && again.pinboards.map(\.name) == ["Work"])
    #expect(again.formattedText(for: again.items[0])?.string == "from before")
}

@Test func clipsOfAnotherMacAreKeptAside() throws {
    let folder = Scratch.folder(), history = folder.appendingPathComponent("history.json")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let sealed = try Vault(machine: "another").seal(JSONEncoder().encode([ClipItem(kind: .text, text: "over there")]))
    try sealed.write(to: history)
    let store = ClipStore(directory: folder, pasteboard: Scratch.pasteboard())
    #expect(store.items.isEmpty && store.isFromAnotherMac)
    store.addText("here")
    store.flush()
    let kept = files(in: folder).filter { $0.pathExtension == "bak" }
    #expect(kept.count == 1 && (try? Data(contentsOf: kept[0])) == sealed)
    let again = ClipStore(directory: folder, pasteboard: Scratch.pasteboard())
    #expect(again.items.map(\.text) == ["here"] && !again.isFromAnotherMac)
}

@Test func otherAppsGetPicturesTheyCanRead() throws {
    let pb = Scratch.pasteboard(), store = ClipStore(directory: Scratch.folder(), pasteboard: pb), one = try png(8, 8), two = try png(6, 6)
    store.recognizesText = false
    let clips = [try #require(store.addImage(one)), try #require(store.addImage(two))]
    store.copyToPasteboard(clips)
    let urls = try #require(pb.readObjects(forClasses: [NSURL.self]) as? [URL])
    #expect(try urls.map { try Data(contentsOf: $0) } == [one, two])
    store.copyToPasteboard(clips[0])
    #expect(pb.data(forType: .png) == one)
    urls.forEach { try? FileManager.default.removeItem(at: $0) }
}
