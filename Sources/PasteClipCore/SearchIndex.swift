import Foundation

/// The words of clips made ready for searching: without accents and capitals, as plain bytes. Working that out for every
/// clip at each letter typed held the search field up, a quarter of a second for one clip a megabyte long.
public final class SearchIndex: @unchecked Sendable {
    private struct Entry {
        let title: String?, text: String?, secret: String?, files: [String]?, ocr: String?, source: String?
        let words: [UInt8]

        /// Strings that share their storage, as those of an unchanged clip do, compare at once.
        func isOf(_ item: ClipItem) -> Bool {
            title == item.title && text == item.text && secret == item.secret && files == item.filePaths && ocr == item.ocrText && source == item.sourceName
        }
    }

    private var entries: [UUID: Entry] = [:]
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "search-index", qos: .utility)

    public init() {}

    /// Gets these clips ready in the background, and forgets those that are gone.
    public func prepare(_ items: [ClipItem]) {
        queue.async { [self] in
            for item in items { _ = words(of: item) }
            let kept = Set(items.map(\.id))
            lock.withLock { entries = entries.filter { kept.contains($0.key) } }
        }
    }

    func words(of item: ClipItem) -> [UInt8] {
        if let entry = lock.withLock({ entries[item.id] }), entry.isOf(item) { return entry.words }
        // Not under the lock: a long clip being made ready doesn't keep the others waiting.
        let entry = Entry(title: item.title, text: item.text, secret: item.secret, files: item.filePaths, ocr: item.ocrText, source: item.sourceName,
                          words: Self.bytes(item.searchableText))
        lock.withLock { entries[item.id] = entry }
        return entry.words
    }

    /// Composed the same way on both sides: names of files come with their accents apart.
    static func bytes(_ text: String) -> [UInt8] { Array(text.searchFolded.precomposedStringWithCanonicalMapping.utf8) }

    static func terms(_ text: String) -> [[UInt8]] { text.split(whereSeparator: \.isWhitespace).map { bytes(String($0)) }.filter { !$0.isEmpty } }

    static func contains(_ words: [UInt8], _ term: [UInt8]) -> Bool {
        words.withUnsafeBytes { all in
            term.withUnsafeBytes { part in
                guard let start = all.baseAddress, let wanted = part.baseAddress else { return part.isEmpty }
                return memmem(start, all.count, wanted, part.count) != nil
            }
        }
    }
}
