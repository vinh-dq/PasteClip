import Foundation
import Testing
@testable import PasteClipCore

@Test func aLongLineOfDashesIsReadAtOnce() {
    let dashes = String(repeating: "-", count: 400), start = Date()
    #expect(!AnswerBlock.isRule(dashes + "+" + dashes) && !AnswerBlock.isRule("a | " + dashes))
    #expect(Date().timeIntervalSince(start) < 0.1)
    for rule in ["|---|---|", "--- | :---:", "| :-- | --: |", "---", dashes] { #expect(AnswerBlock.isRule(rule)) }
    for other in ["", "|", "| a | b |", "|-|-|", "- item", "|---||---|", "::--"] { #expect(!AnswerBlock.isRule(other)) }
}
