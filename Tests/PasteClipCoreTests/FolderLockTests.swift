import Foundation
import Testing
@testable import PasteClipCore

@Test func onlyOnePasteClipUsesAFolder() {
    let folder = Scratch.folder()
    var first = FolderLock(folder, waiting: 0)
    #expect(first != nil && FolderLock(folder, waiting: 0) == nil)
    #expect(FolderLock(Scratch.folder(), waiting: 0) != nil)
    first = nil
    #expect(FolderLock(folder, waiting: 0) != nil)
}
