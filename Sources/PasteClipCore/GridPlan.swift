import CoreGraphics

/// Where each card of the shelf's grid lies: groups (the days of History) one under the other, each under a heading if it has one,
/// in rows of as many cards as fit. Every card is as high, so any place is worked out without laying out the others.
public struct GridPlan: Equatable {
    public struct Group: Equatable {
        public let first: Int, count: Int
        /// Where its heading and its cards begin, from the top.
        public let heading: CGFloat?, cards: CGFloat
    }

    public let groups: [Group], columns: Int, height: CGFloat, card: CGSize
    private let gap: CGFloat, edge: CGFloat

    public init(groups counts: [(count: Int, hasHeading: Bool)], width: CGFloat, cardHeight: CGFloat, leastWidth: CGFloat, gap: CGFloat = 10, edge: CGFloat = 7, top: CGFloat = 9, bottom: CGFloat = 16, heading: CGFloat = 14) {
        let room = max(width - 2 * edge, 1)
        columns = GridWalk.columns(in: room, least: leastWidth, gap: gap)
        card = CGSize(width: max((room - CGFloat(columns - 1) * gap) / CGFloat(columns), 1), height: cardHeight)
        (self.gap, self.edge) = (gap, edge)
        var y = top, first = 0, made: [Group] = []
        for (count, hasHeading) in counts where count > 0 {
            let start = y
            if hasHeading { y += heading + gap }
            made.append(Group(first: first, count: count, heading: hasHeading ? start : nil, cards: y))
            y += CGFloat((count - 1) / columns + 1) * (cardHeight + gap)
            first += count
        }
        groups = made
        height = made.isEmpty ? 0 : y - gap + bottom
    }

    public var count: Int { groups.last.map { $0.first + $0.count } ?? 0 }

    public func frame(of index: Int) -> CGRect? {
        guard index >= 0, let group = groups.first(where: { index < $0.first + $0.count }) else { return nil }
        let place = index - group.first
        return CGRect(origin: CGPoint(x: edge + CGFloat(place % columns) * (card.width + gap), y: group.cards + CGFloat(place / columns) * (card.height + gap)), size: card)
    }

    /// Those with something between two heights.
    public func cards(from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
        var range: Range<Int>?
        for group in groups {
            let rows = (group.count - 1) / columns + 1, step = card.height + gap
            guard group.cards < bottom, group.cards + CGFloat(rows) * step - gap > top else { continue }
            let from = max(0, Int(((top - group.cards + gap) / step).rounded(.down))), to = min(rows - 1, Int(((bottom - group.cards) / step).rounded(.down)))
            guard from <= to else { continue }
            let here = group.first + from * columns..<min(group.first + (to + 1) * columns, group.first + group.count)
            range = range.map { $0.lowerBound..<here.upperBound } ?? here
        }
        return range ?? 0..<0
    }

    public func index(at point: CGPoint) -> Int? { cards(from: point.y, to: point.y + 0.5).first { frame(of: $0)?.contains(point) == true } }
}
