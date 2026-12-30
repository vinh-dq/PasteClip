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

@Test func theLinesOfAnAnswerAreToldApart() {
    let answer = "The gist.\n\n## Costs\n- **Rent:** 4 million\n  * by card\n2) Then this\n- [ ] Call\n☐ Pay\n---\n> said\n-5 °C\n2026. A year"
    #expect(AnswerLine.all(in: answer) == [.words("The gist."), .empty, .heading("Costs"), .point(mark: "-", depth: 0, "**Rent:** 4 million"),
                                           .point(mark: "-", depth: 1, "by card"), .point(mark: "2.", depth: 0, "Then this"), .point(mark: "☐", depth: 0, "Call"),
                                           .point(mark: "☐", depth: 0, "Pay"), .words("said"), .words("-5 °C"), .words("2026. A year")])
    #expect(AnswerBlock.plain("## Costs\n- **Rent:** `4`\n• two\n  - three") == "Costs\n- Rent: 4\n• two\n  - three")
    // A whole answer in a box meant for code is still an answer; code stays code.
    #expect(AnswerBlock.all(in: "Hi\n```\n## A\n- b\n```", markdown: true) == [.text("Hi"), .text("## A\n- b")])
    #expect(AnswerBlock.all(in: "```\nls -l\n- b\n```", markdown: true) == [.code("ls -l\n- b", language: "")])
}

@Test func whatIsMadeOfAMarkdownFileKeepsItsSigns() {
    #expect(AnswerBlock.hasSigns("# Title\ntext") && AnswerBlock.hasSigns("a **b**") && AnswerBlock.hasSigns("| a | b |"))
    #expect(!AnswerBlock.hasSigns("- milk\n- bread\n2 * 3 # note"))
}

@Test func aTableFitsItsRoom() {
    #expect(AnswerBlock.columns(ideal: [100, 100], least: [50, 50], room: 400) == [200, 200])
    let tight = AnswerBlock.columns(ideal: [100, 700], least: [80, 120], room: 400)
    #expect(abs(tight.reduce(0, +) - 400) < 0.01 && tight[0] >= 80 && tight[1] > tight[0])
    #expect(AnswerBlock.columns(ideal: [300, 300], least: [250, 250], room: 400) == [250, 250])
}

@Test func anAnswerIsCopiedWithItsLook() {
    let copy = AnswerCopy("The gist & more.\n\n## Costs\n- **Rent:** 4 < 5\n  - by card\n- Food\n1. First\n2. `ls`\n\n| A | B |\n|---|---|\n| 1 | **2** |", markdown: true)
    #expect(copy.html == """
        <meta charset="utf-8">
        <p>The gist &amp; more.</p><h3>Costs</h3><ul><li><b>Rent:</b> 4 &lt; 5<ul><li>by card</li></ul></li><li>Food</li></ul><ol><li>First</li><li><code>ls</code></li></ol>
        <table border="1" cellpadding="6" style="border-collapse:collapse"><tr><th align="left">A</th><th align="left">B</th></tr><tr><td>1</td><td><b>2</b></td></tr></table>
        """)
    #expect(copy.plain.contains("- Rent: 4 < 5\n  - by card") && copy.plain.hasSuffix("A\tB\n1\t2"))
    #expect(AnswerCopy("Only words.\nAnd more.", markdown: true).html == nil && AnswerCopy("a **b**", markdown: false) == AnswerCopy(code: "a **b**"))
    #expect(AnswerCopy("☐ Call Hoa\n    - deep", markdown: true).html?.hasSuffix("<p>☐ Call Hoa</p><ul><li><ul><li><ul><li>deep</li></ul></li></ul></li></ul>") == true)
}

@Test func whatIsOfferedUnderAnAnswerFitsIt() {
    let summary = "The gist.\n- **Place:** the hall in the park\n- **Time:** from nine to six\n- **Cost:** four million", mail = "Dear all,\nthe meeting is moved to Friday at nine, in the same room as before."
    func titles(_ answer: String, _ action: AIAction?, chat: Bool = false) -> [String] { AISuggestion.after(answer, of: action, inChat: chat, languages: ["vi", "en"]).map(\.title) }
    #expect(titles(summary, .summarize) == ["Shorter", "More detail", "Simpler", "In Vietnamese"])
    #expect(titles(summary, .keyPoints) == ["Shorter", "As a table", "Simpler", "In Vietnamese"])
    #expect(!AISuggestion.after(summary, of: .keyPoints, inChat: false, languages: ["vi"], small: true).map(\.title).contains("As a table"))
    #expect(AIGuide.laidOut(gist: "", points: [("safety of the hall", "Safety: two people from the clinic.")]) == "- **Safety of the hall:** Two people from the clinic.")
    #expect(titles(mail, .reply) == ["Longer", "More natural", "Friendlier"] && titles(mail, nil) == titles(mail, .reply))
    #expect(titles("Paris.", nil, chat: true).first == "More detail" && titles(summary, nil, chat: true).first == "Shorter")
    #expect(AISuggestion.after("Cuộc họp dời sang thứ Sáu lúc chín giờ sáng, vẫn ở phòng cũ.", of: .summarize, inChat: false, languages: ["vi", "en"]).last?.language == "en")
}

@Test func codeInAListIsCopiedWithoutItsInset() {
    #expect(AnswerBlock.all(in: "1. Run:\n   ```bash\n   ls\n     -l\n   ```", markdown: true).last == .code("ls\n  -l", language: "bash"))
    #expect(AnswerBlock.all(in: "```\n  a\nb\n```", markdown: true) == [.code("  a\nb", language: "")])
}

@Test func aTranslationIsLaidOutOnlyWhenTheModelDidIt() {
    let list = "- Cups: 20\n- Lemons: 40", table = "| Thing | Number |\n|---|---|\n| Cups | 20 |"
    #expect(AnswerBlock.isLaidOut(table, from: list) && AnswerBlock.isLaidOut("## Shopping\n" + list, from: list) && AnswerBlock.isLaidOut("**Cups:** 20", from: list))
    #expect(AnswerBlock.isLaidOut("- [ ] Buy cups\n- [ ] Call Hoa", from: "Buy cups. Call Hoa.") && AnswerBlock.isLaidOut("See [the map](https://example.com)", from: "See the map"))
    #expect(!AnswerBlock.isLaidOut("Thing,Number\nCups,20", from: list) && !AnswerBlock.isLaidOut("Hi all,\n- one dash", from: "Hi"))
    // Signs the text came with are its own.
    #expect(!AnswerBlock.isLaidOut(list, from: "• Cốc: 20\n• Chanh: 40") && !AnswerBlock.isLaidOut(table, from: "| A | B |\n|---|---|\n| c | d |"))
    #expect(!AnswerBlock.isLaidOut("**Bold** move", from: "**Mutig**") && !AnswerBlock.isLaidOut("a | b\n---\nc", from: "x"))
}

@Test func aTableDrawnWithSignsIsATable() {
    let drawn = "Here:\n+------+----+\n| Cups | 20 |\n+------+----+\n| Lemons | 40 |\n+------+----+\nDone"
    #expect(AnswerBlock.all(in: drawn, markdown: true) == [.text("Here:"), .table([["Cups", "20"], ["Lemons", "40"]]), .text("Done")])
    #expect(AnswerBlock.isLaidOut(drawn, from: "Cups 20"))
    #expect(AnswerBlock.all(in: "+--+\nno table", markdown: true) == [.text("+--+\nno table")])
}
