/// Walking up and down cards that lie in rows, in groups that each start a row of their own (the days of History).
public enum GridWalk {
    /// The card a row below (`down`) or above the one at `index`: in the same column, or the last of a shorter row.
    /// Where there's no such row it stays. `groups` are how many cards each group has, in their order.
    public static func step(from index: Int, down: Bool, groups: [Int], columns: Int) -> Int {
        let columns = max(columns, 1), groups = groups.filter { $0 > 0 }
        var first = 0
        for (g, count) in groups.enumerated() {
            guard index >= first + count else {
                let place = index - first, row = place / columns, column = place % columns, lastRow = (count - 1) / columns
                if down {
                    if row < lastRow { return first + min(place + columns, count - 1) }
                    guard g + 1 < groups.count else { return index }
                    return first + count + min(column, groups[g + 1] - 1)
                }
                if row > 0 { return index - columns }
                guard g > 0 else { return index }
                let before = groups[g - 1]
                return first - before + min((before - 1) / columns * columns + column, before - 1)
            }
            first += count
        }
        return index
    }

    /// How many cards of at least `least` go side by side in `width`.
    public static func columns(in width: Double, least: Double, gap: Double) -> Int { max(1, Int((width + gap) / (least + gap))) }
}
