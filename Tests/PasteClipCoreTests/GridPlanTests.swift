import CoreGraphics
import Testing
@testable import PasteClipCore

struct GridPlanTests {
    private let plan = GridPlan(groups: [(5, true), (0, true), (2, true)], width: 674, cardHeight: 100, leastWidth: 200)

    @Test func places() {
        #expect(plan.columns == 3 && plan.count == 7)
        #expect(plan.frame(of: 0) == CGRect(x: 7, y: 33, width: 640.0 / 3, height: 100))
        // The day after begins a row of its own, under its heading.
        #expect(plan.frame(of: 4)?.minY == 143 && plan.groups[1].heading == 253 && plan.frame(of: 5)?.minY == 277)
        let height: CGFloat = 393
        #expect(plan.height == height)
        #expect(plan.frame(of: 7) == nil && plan.frame(of: -1) == nil)
    }

    @Test func whatIsInSight() {
        #expect(plan.cards(from: 0, to: 100) == 0..<3)
        #expect(plan.cards(from: 140, to: 300) == 3..<7)
        #expect(plan.cards(from: 0, to: 9000) == 0..<7)
        #expect(plan.cards(from: 134, to: 142).isEmpty)
        #expect(plan.cards(from: 5000, to: 6000).isEmpty)
        // As each card's own place says, wherever one looks.
        for top in stride(from: CGFloat(0), to: 400, by: 7) {
            let seen = (0..<7).filter { let f = plan.frame(of: $0)!; return f.minY < top + 50 && f.maxY > top }
            #expect(Array(plan.cards(from: top, to: top + 50)) == seen, "at \(top)")
        }
    }

    @Test func under() {
        #expect(plan.index(at: CGPoint(x: 10, y: 40)) == 0)
        #expect(plan.index(at: CGPoint(x: 10, y: 136)) == nil)
        #expect(plan.index(at: CGPoint(x: 600, y: 200)) == nil)
        #expect(GridPlan(groups: [], width: 0, cardHeight: 100, leastWidth: 200).index(at: .zero) == nil)
    }
}
