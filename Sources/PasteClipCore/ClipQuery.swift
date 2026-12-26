import Foundation

public enum TypeFilter: String, CaseIterable, Identifiable {
    case all, text, link, image, file, color
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All Types"
        case .text: return "Text"
        case .link: return "Links"
        case .image: return "Images"
        case .file: return "Files"
        case .color: return "Colors"
        }
    }

    public func matches(_ item: ClipItem) -> Bool {
        switch self {
        case .all: return true
        case .text: return item.kind == .text
        case .link: return item.kind == .link
        case .image: return item.isImage
        case .file: return item.kind == .file
        case .color: return item.kind == .color
        }
    }
}

public enum DateRange: String, CaseIterable, Identifiable {
    case any, today, week, month
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .any: return "Any Time"
        case .today: return "Today"
        case .week: return "Last 7 Days"
        case .month: return "Last 30 Days"
        }
    }

    public func contains(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        switch self {
        case .any: return true
        case .today: return calendar.isDate(date, inSameDayAs: now)
        case .week: return date >= now.addingTimeInterval(-7 * 86_400)
        case .month: return date >= now.addingTimeInterval(-30 * 86_400)
        }
    }
}

extension String {
    /// Without accents and capitals, so "da nang" finds "Đà Nẵng".
    public var searchFolded: String {
        folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).plainD
    }

    /// đ is a letter of its own to Unicode, not a d with an accent, so folding leaves it.
    fileprivate var plainD: String {
        replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "D")
    }
}

/// What the shelf is showing: history or one pinboard, narrowed by search and filters.
public struct ClipQuery: Equatable {
    public var text = ""
    public var type = TypeFilter.all
    public var sourceBundleID: String?
    public var dateRange = DateRange.any
    /// nil shows the whole history.
    public var pinboardID: UUID?

    public init() {}

    public var hasFilters: Bool { type != .all || sourceBundleID != nil || dateRange != .any }

    public func matches(_ item: ClipItem, now: Date = Date()) -> Bool {
        matches(item, now: now, terms: SearchIndex.terms(text), index: SearchIndex())
    }

    /// Every word must appear somewhere, ignoring case and accents.
    private func matches(_ item: ClipItem, now: Date, terms: [[UInt8]], index: SearchIndex) -> Bool {
        if let pinboardID, item.pinboardID != pinboardID { return false }
        guard type.matches(item), dateRange.contains(item.date, now: now) else { return false }
        if let sourceBundleID, item.sourceBundleID != sourceBundleID { return false }
        guard !terms.isEmpty else { return true }
        let words = index.words(of: item)
        return terms.allSatisfy { SearchIndex.contains(words, $0) }
    }

    /// `index` remembers the words of the clips from one search to the next.
    public func apply(_ items: [ClipItem], index: SearchIndex = SearchIndex()) -> [ClipItem] {
        let now = Date(), terms = SearchIndex.terms(text)
        let found = items.filter { matches($0, now: now, terms: terms, index: index) }
        // A pinboard keeps the order the user arranged; history stays newest first.
        guard pinboardID != nil else { return found }
        return found.enumerated()
            .sorted { ($0.element.boardKey, $0.offset) < ($1.element.boardKey, $1.offset) }
            .map(\.element)
    }
}
