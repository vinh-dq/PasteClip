import AppKit
import Foundation
import Testing
@testable import PasteClipCore

private func file(_ base64: String, _ name: String) throws -> URL {
    let url = Scratch.folder().appendingPathComponent(name)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try #require(Data(base64Encoded: base64)).write(to: url)
    return url
}

/// Three sheets (one hidden), shared and rich text, a gap, an empty row, a yes, and a date beside the same number.
private let workbook = "UEsDBBQAAAAIANtVmF298hhXbwAAAMYAAAAPAAAAeGwvd29ya2Jvb2sueG1ssynPL8pOys/PVqjIzckrtiqyVSpSsrMpzkhNLSmG0gp5ibmptkrOicWpxUoKYCHPFFslQyWFIqtMIKPIM8VQSR9VsX9OCpJSIyC7JLEEKJ6RmZKSmoek0whdpwtQHbI1xkiKjUGK9WGO04e53Q4AUEsDBBQAAAAIANtVmF3jSFfaUgAAAMsAAAAaAAAAeGwvX3JlbHMvd29ya2Jvb2sueG1sLnJlbHOzCUrNSSzJzM8rzsgsKLazQeYqeKbYKhV5phgqKYQkFqWnltgqlecXZRdnpKaWFOuDKUO9itwcJX3s+oxw6zPCp88YoU+/IkcfXa8xTK8+qtsBUEsDBBQAAAAIANtVmF3V2lBHPQAAAGIAAAAUAAAAeGwvc2hhcmVkU3RyaW5ncy54bWyzKS4usbMpzrSzKbHzdLHRB3L0QTwQLgIJHplwpDkvXQEiUwQVzMt4uGttAUIsIAMkWgEVAPHAhuiDDAcAUEsDBBQAAAAIANtVmF0ffJaNfwAAABUBAAANAAAAeGwvc3R5bGVzLnhtbLMpLqnMSQ3OSE0tsbPJK811yy0phjEUIJRniq2SobmBkkJaflFuYolzfkqqrVJKin5urn4lECjpY1VviKpeWUdZ2UCtsDS/xFohJbGyGMIE6dWH25qcmpMTDHJORBqQV5GGbJ4JWCmqChAPU6kBSCWqZnNsYoZwE8Fm6CMFBABQSwMEFAAAAAgA21WYXS/bgb6HAAAA7QAAABgAAAB4bC93b3Jrc2hlZXRzL3NoZWV0MS54bWxdj8EKwjAMhu8+RcgDLHa7ZgF1R8GDTzBH0aK00pbt9W2t1OkpCV+Sj58X5+/hpnUUfpdhjKOwdwv4HhUKT7nZKYTYY0jzLFumWZimDzsUZuzDWH2OPu2YIBxFNXB6artpGzi6KxjLlCyUYT6mJKmmFqn2XbV2K6v6te4Lu/yx8pRWUeib8AVQSwMEFAAAAAgA21WYXWddZmI5AAAAUAAAABgAAAB4bC93b3Jrc2hlZXRzL3NoZWV0Mi54bWyzKc8vyi7OSE0tsbMBUy6JJYl2NkX55XY2yQpFtkqOhkp2NmV2hsY2+mV2NvrJQAyW1EdSrY8wBABQSwMEFAAAAAgA21WYXZY1seJKAAAAeQAAABgAAAB4bC93b3Jrc2hlZXRzL3NoZWV0My54bWyzKc8vyi7OSE0tsbMBUy6JJYl2NkX55XY2yQpFtkqOhkoKxbZKhkp2NmV2JmbGFiY2+mV2NvrJUHkniLwRFnl9sCn6SMbqI2wDAFBLAQIUAxQAAAAIANtVmF298hhXbwAAAMYAAAAPAAAAAAAAAAAAAACAAQAAAAB4bC93b3JrYm9vay54bWxQSwECFAMUAAAACADbVZhd40hX2lIAAADLAAAAGgAAAAAAAAAAAAAAgAGcAAAAeGwvX3JlbHMvd29ya2Jvb2sueG1sLnJlbHNQSwECFAMUAAAACADbVZhd1dpQRz0AAABiAAAAFAAAAAAAAAAAAAAAgAEmAQAAeGwvc2hhcmVkU3RyaW5ncy54bWxQSwECFAMUAAAACADbVZhdH3yWjX8AAAAVAQAADQAAAAAAAAAAAAAAgAGVAQAAeGwvc3R5bGVzLnhtbFBLAQIUAxQAAAAIANtVmF0v24G+hwAAAO0AAAAYAAAAAAAAAAAAAACAAT8CAAB4bC93b3Jrc2hlZXRzL3NoZWV0MS54bWxQSwECFAMUAAAACADbVZhdZ11mYjkAAABQAAAAGAAAAAAAAAAAAAAAgAH8AgAAeGwvd29ya3NoZWV0cy9zaGVldDIueG1sUEsBAhQDFAAAAAgA21WYXZY1seJKAAAAeQAAABgAAAAAAAAAAAAAAIABawMAAHhsL3dvcmtzaGVldHMvc2hlZXQzLnhtbFBLBQYAAAAABwAHANQBAADrAwAAAAA="
/// A paragraph, a table with two paragraphs in a cell, and a paragraph.
private let document = "UEsDBBQAAAAIANtVmF0B2N99jAAAALQBAAARAAAAd29yZC9kb2N1bWVudC54bWyzKbdKyU8uzU3NK1GoyM3JK7Yqt1UqV7KzKbdKyk+pBNEFIKIIRJTYBRekJivY6IOYILIIScpQzwBFQh+qsyQpB0xBlCWjm+jpgkWXPkwlpvrgktSCYtxa9OE24bAvxFnXkDQbDfUU/AtS87B6DlmdkZ5CcGJZKkG36cPDBFm3a14Kdp2QaNBHxJMdAFBLAQIUAxQAAAAIANtVmF0B2N99jAAAALQBAAARAAAAAAAAAAAAAACAAQAAAAB3b3JkL2RvY3VtZW50LnhtbFBLBQYAAAAAAQABAD8AAAC7AAAAAAA="

@Test func aWorkbookIsReadSheetBySheet() async throws {
    let text = try await DocumentText.read(file(workbook, "a.xlsx"), languages: ["en-US"])
    #expect(text == "Sheet: Cases\nID\t\t1. Open 2. Log in\nĐăng nhập\tTRUE\n\nSheet: Dates\n2026-12-28\t46384")
    #expect(DocumentText.column("A1") == 0 && DocumentText.column("AB12") == 27)
    #expect(DocumentText.date(46384.5) == "2026-12-28 12:00" && DocumentText.date(0.25) == "06:00")
}

@Test func aWordDocumentKeepsItsTables() async throws {
    let text = try await DocumentText.read(file(document, "a.docx"), languages: ["en-US"])
    #expect(text == "Spec 1.0\nID\tSteps\nTC-1\t1. Open 2. Save\n\nEnd")
}

@Test func documentsThatCannotBeReadSayWhatToDo() async throws {
    let odd = try file(Data("not a document".utf8).base64EncodedString(), "b.xlsx")
    await #expect(throws: DocumentText.Failure.unreadable("b.xlsx")) { try await DocumentText.read(odd, languages: []) }
    let old = try file(Data([0xD0, 0xCF, 0x11, 0xE0, 0]).base64EncodedString(), "c.docx")
    await #expect(throws: DocumentText.Failure.locked("c.docx")) { try await DocumentText.read(old, languages: []) }
    await #expect(throws: DocumentText.Failure.export("d.numbers", to: "Excel or CSV")) { try await DocumentText.read(URL(fileURLWithPath: "/d.numbers"), languages: []) }
    // Cut short in the middle: no crash.
    let data = try #require(Data(base64Encoded: workbook))
    for length in stride(from: 0, to: data.count, by: 37) { if let zip = ZipArchive(data.prefix(length)) { zip.names.forEach { _ = zip.file($0) } } }
    var broken = [UInt8](data)
    for i in stride(from: 5, to: broken.count, by: 11) { broken[i] ^= 0xFF }
    if let zip = ZipArchive(Data(broken)) { zip.names.forEach { _ = zip.file($0) } }
}

@Test func answersAreShownInTheirParts() {
    let answer = "## Result\nUse **this** `name`:\n```python\na = 2 ** 3 ** 2\n```\n| ID | Note |\n|---|:---:|\n| 1 | a \\| b |\n| 2 |\nDone"
    #expect(AnswerBlock.all(in: answer, markdown: true) == [.text("## Result\nUse **this** `name`:"), .code("a = 2 ** 3 ** 2", language: "python"),
                                                            .table([["ID", "Note"], ["1", "a | b"], ["2", ""]]), .text("Done")])
    #expect(AnswerBlock.plain(answer) == "Result\nUse this name:\n\na = 2 ** 3 ** 2\n\nID\tNote\n1\ta | b\n2\t\n\nDone")
    // Text made from a clip keeps its own signs; rows with tabs are a table there too.
    #expect(AnswerBlock.all(in: "**a**\nx\ty\n1\t2", markdown: false) == [.text("**a**"), .table([["x", "y"], ["1", "2"]])])
    #expect(AnswerBlock.all(in: "a | b\nc\td", markdown: true) == [.text("a | b\nc\td")])
    #expect(AnswerBlock.all(in: "```\n| a | b |\n|---|---|\n| 1 | x<br>y |\n```", markdown: true) == [.table([["a", "b"], ["1", "x y"]])])
    // Still being written.
    #expect(AnswerBlock.all(in: "Look:\n```\nlet a", markdown: true) == [.text("Look:"), .code("let a", language: "")])
}
