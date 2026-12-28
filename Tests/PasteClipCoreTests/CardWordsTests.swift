import Testing
@testable import PasteClipCore

struct CardWordsTests {
    @Test func withoutEmptyLines() {
        #expect(CardWords.of("Notes\n\n  \nOrder cups\n  two").words == "Notes\nOrder cups\n  two")
        #expect(CardWords.of("").words.isEmpty)
        #expect(CardWords.of(String(repeating: "a", count: 9000)).words.count == 600)
    }

    @Test func whereItWasFound() {
        let long = String(repeating: "word ", count: 100) + "the big freezer box"
        let far = CardWords.of(long, searched: "FREEZER")
        #expect(far.words.hasPrefix("…word") && far.words.count < 90)
        #expect(far.found.map { String(far.words[$0]) } == ["freezer"])
        let near = CardWords.of("A freezer and a Freezer", searched: "freezer")
        #expect(near.words.hasPrefix("A") && near.found.count == 2)
    }

    @Test func withoutAccents() {
        let one = CardWords.of("Mua đường và chanh", searched: "duong chanh")
        #expect(one.found.map { String(one.words[$0]) } == ["đường", "chanh"])
        #expect(CardWords.of("Lemons", searched: "ice").found.isEmpty)
    }
}
