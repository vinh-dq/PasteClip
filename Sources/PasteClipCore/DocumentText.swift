import AppKit
import Compression
import PDFKit

/// The text of a document, for asking about it: PDF (scanned pages are read by Vision), Word, Excel and
/// PowerPoint, rich text. Tables keep their rows, with a tab between the cells.
public enum DocumentText {
    public enum Failure: LocalizedError, Equatable {
        /// Apple's own formats, and Excel's old one: what to save it as instead.
        case export(String, to: String)
        case locked(String), empty(String), unreadable(String)

        public var errorDescription: String? {
            switch self {
            case .export(let name, let format): "\(name) can't be read as it is. Export it as \(format), and add that."
            case .locked(let name): "\(name) is protected with a password."
            case .empty(let name): "There's no text in \(name)."
            case .unreadable(let name): "\(name) couldn't be read."
            }
        }
    }

    /// Whether a file is one of the kinds read here, or one there's something to say about.
    public static func handles(_ url: URL) -> Bool {
        ["pdf", "docx", "docm", "doc", "rtf", "rtfd", "odt", "xlsx", "xlsm", "xls", "pptx", "ppt", "numbers", "pages", "key"].contains(url.pathExtension.lowercased())
    }

    /// Scanned pages read at most: each takes about a second.
    static let scannedPages = 30

    public static func read(_ url: URL, languages: [String]) async throws -> String {
        let name = url.lastPathComponent
        let text: String
        switch url.pathExtension.lowercased() {
        case "numbers": throw Failure.export(name, to: "Excel or CSV")
        case "pages", "key", "ppt": throw Failure.export(name, to: "PDF")
        case "xls": throw Failure.export(name, to: "Excel (.xlsx)")
        case "pdf": text = try await pdf(url, languages: languages)
        case "xlsx", "xlsm": text = try sheets(archive(url))
        case "docx", "docm": text = try word(archive(url))
        case "pptx": text = try slides(archive(url))
        default:
            guard let read = try? NSAttributedString(url: url, options: [:], documentAttributes: nil) else { throw Failure.unreadable(name) }
            text = read.string
        }
        let tidy = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tidy.isEmpty else { throw Failure.empty(name) }
        return tidy
    }

    // MARK: - PDF

    private static func pdf(_ url: URL, languages: [String]) async throws -> String {
        guard let document = PDFDocument(url: url) else { throw Failure.unreadable(url.lastPathComponent) }
        guard !document.isLocked else { throw Failure.locked(url.lastPathComponent) }
        var pages: [String] = [], scanned = 0
        for i in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: i) else { continue }
            var text = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.count < 10, scanned < scannedPages, let image = picture(of: page) {
                scanned += 1
                text = await TextRecognizer.textWithTables(in: image, languages: languages) ?? text
            }
            if !text.isEmpty { pages.append(document.pageCount > 1 ? "Page \(i + 1)\n\(text)" : text) }
        }
        return pages.joined(separator: "\n\n")
    }

    private static func picture(of page: PDFPage) -> CGImage? {
        let box = page.bounds(for: .cropBox)
        let turned = page.rotation % 180 != 0
        let size = turned ? CGSize(width: box.height, height: box.width) : box.size
        let scale = min(2.5, 3000 / max(size.width, size.height, 1))
        guard size.width > 0, size.height > 0,
              let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)
        return context.makeImage()
    }

    // MARK: - Office

    private static func archive(_ url: URL) throws -> ZipArchive {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw Failure.unreadable(url.lastPathComponent) }
        // A protected Office file isn't an archive but the old kind of container.
        if data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { throw Failure.locked(url.lastPathComponent) }
        guard let archive = ZipArchive(data) else { throw Failure.unreadable(url.lastPathComponent) }
        return archive
    }

    static func word(_ archive: ZipArchive) throws -> String {
        guard let xml = archive.file("word/document.xml") else { throw Failure.unreadable("The document") }
        var text = "", cells: [String] = [], cell = "", depth = 0, inText = false
        func add(_ part: String) { if depth > 0 { cell += part } else { text += part } }
        XMLReader.read(xml) { name, _ in
            switch name {
            case "t": inText = true
            case "tab": add(depth > 0 ? " " : "\t")
            case "br", "cr": add(depth > 0 ? " " : "\n")
            case "tbl": depth += 1
            default: break
            }
        } text: { if inText { add($0) } } end: { name in
            switch name {
            case "t": inText = false
            case "p": add(depth > 0 ? " " : "\n")
            // A table in a cell is read as part of that cell.
            case "tc" where depth == 1: cells.append(oneLine(cell)); cell = ""
            case "tr" where depth == 1: text += cells.joined(separator: "\t") + "\n"; cells = []
            case "tbl":
                depth -= 1
                if depth == 0 { text += "\n" }
            default: break
            }
        }
        return text
    }

    static func slides(_ archive: ZipArchive) throws -> String {
        let names = archive.names.filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return names.enumerated().compactMap { i, name in
            guard let xml = archive.file(name) else { return nil }
            var text = "", inText = false
            XMLReader.read(xml) { name, _ in if name == "t" { inText = true } } text: { if inText { text += $0 } } end: { name in
                if name == "t" { inText = false } else if name == "p" { text += "\n" }
            }
            let tidy = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return tidy.isEmpty ? nil : "Slide \(i + 1)\n\(tidy)"
        }.joined(separator: "\n\n")
    }

    static func sheets(_ archive: ZipArchive) throws -> String {
        guard let workbook = archive.file("xl/workbook.xml") else { throw Failure.unreadable("The workbook") }
        var sheets: [(name: String, id: String)] = [], targets: [String: String] = [:]
        var from1904 = false
        XMLReader.read(workbook) { name, values in
            // Hidden ones aren't what the user sees, or may not know is there.
            if name == "sheet", values["state"] == nil || values["state"] == "visible" { sheets.append((values["name"] ?? "", values["r:id"] ?? values["id"] ?? "")) }
            if name == "workbookPr" { from1904 = ["1", "true"].contains(values["date1904"] ?? "") }
        }
        if let rels = archive.file("xl/_rels/workbook.xml.rels") {
            XMLReader.read(rels) { name, values in if name == "Relationship", let id = values["Id"] { targets[id] = values["Target"] } }
        }
        let shared = strings(archive), dates = dateStyles(archive)
        let parts = sheets.compactMap { sheet -> String? in
            guard let target = targets[sheet.id], let xml = archive.file(target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target) else { return nil }
            let rows = rows(xml, shared: shared, dates: dates, from1904: from1904)
            return rows.isEmpty ? nil : (sheets.count > 1 ? "Sheet: \(sheet.name)\n" : "") + rows.joined(separator: "\n")
        }
        return parts.joined(separator: "\n\n")
    }

    private static func strings(_ archive: ZipArchive) -> [String] {
        guard let xml = archive.file("xl/sharedStrings.xml") else { return [] }
        var all: [String] = [], one = "", inText = false, inReading = false
        XMLReader.read(xml) { name, _ in
            if name == "si" { one = "" } else if name == "t" { inText = true } else if name == "rPh" { inReading = true }
        } text: { if inText, !inReading { one += $0 } } end: { name in
            if name == "si" { all.append(one) } else if name == "t" { inText = false } else if name == "rPh" { inReading = false }
        }
        return all
    }

    /// Which cell styles show a number as a date.
    private static func dateStyles(_ archive: ZipArchive) -> Set<Int> {
        guard let xml = archive.file("xl/styles.xml") else { return [] }
        var formats: Set<Int> = Set(14...22).union(45...47), styles: Set<Int> = [], count = 0, inCells = false
        XMLReader.read(xml) { name, values in
            switch name {
            case "numFmt":
                let code = (values["formatCode"] ?? "").replacing(#/"[^"]*"|\[[^\]]*\]|\\./#, with: "").lowercased()
                if let id = Int(values["numFmtId"] ?? ""), code.contains(where: { "ymdhs".contains($0) }), !code.contains("0"), !code.contains("#") { formats.insert(id) }
            case "cellXfs": inCells = true
            case "xf" where inCells:
                if let id = Int(values["numFmtId"] ?? ""), formats.contains(id) { styles.insert(count) }
                count += 1
            default: break
            }
        } end: { if $0 == "cellXfs" { inCells = false } }
        return styles
    }

    private static func rows(_ xml: Data, shared: [String], dates: Set<Int>, from1904: Bool) -> [String] {
        var rows: [String] = [], row: [String] = [], column = 0, type = "", style = 0, value = "", inValue = false
        XMLReader.read(xml) { name, values in
            switch name {
            case "row": row = []
            case "c":
                column = values["r"].map(Self.column) ?? row.count
                type = values["t"] ?? ""
                style = Int(values["s"] ?? "") ?? 0
                value = ""
            case "v", "t": inValue = true
            default: break
            }
        } text: { if inValue { value += $0 } } end: { name in
            switch name {
            case "v", "t": inValue = false
            case "c":
                var text = value
                if type == "s" { text = Int(value).flatMap { shared.indices.contains($0) ? shared[$0] : nil } ?? "" }
                else if type == "b" { text = value == "1" ? "TRUE" : "FALSE" }
                else if type.isEmpty || type == "n", dates.contains(style), let number = Double(value) { text = date(number + (from1904 ? 1462 : 0)) }
                guard !text.isEmpty, (0..<1000).contains(column) else { return }
                while row.count <= column { row.append("") }
                row[column] = oneLine(text)
            case "row": if row.contains(where: { !$0.isEmpty }) { rows.append(row.joined(separator: "\t")) }
            default: break
            }
        }
        return rows
    }

    /// "AB12" → 27.
    static func column(_ reference: String) -> Int {
        reference.unicodeScalars.prefix(4).prefix { ("A"..."Z").contains($0) }.reduce(0) { $0 * 26 + Int($1.value) - 64 } - 1
    }

    /// Excel counts days from the end of 1899.
    static func date(_ days: Double) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = days < 1 ? "HH:mm" : days == days.rounded() ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: ((days - 25_569) * 86_400).rounded()))
    }

    private static func oneLine(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}

/// Reads the parts of an XML file as they come. Names are without their prefix.
private final class XMLReader: NSObject, XMLParserDelegate {
    private let start: (String, [String: String]) -> Void, text: (String) -> Void, end: (String) -> Void

    private init(start: @escaping (String, [String: String]) -> Void, text: @escaping (String) -> Void, end: @escaping (String) -> Void) {
        (self.start, self.text, self.end) = (start, text, end)
    }

    static func read(_ data: Data, start: (String, [String: String]) -> Void, text: (String) -> Void = { _ in }, end: (String) -> Void = { _ in }) {
        withoutActuallyEscaping(start) { start in withoutActuallyEscaping(text) { text in withoutActuallyEscaping(end) { end in
            let reader = XMLReader(start: start, text: text, end: end), parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = reader
            parser.parse()
            parser.delegate = nil
        } } }
    }

    private func local(_ name: String) -> String { name.split(separator: ":").last.map(String.init) ?? name }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) { start(local(name), attributes) }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text(string) }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { end(local(name)) }
}

/// Just enough of a zip file to read the files in an Office document.
struct ZipArchive {
    private struct Entry { let offset, packed, size: Int; let method: Int }
    private let bytes: Data
    private var entries: [String: Entry] = [:]
    /// Larger than any real part of a document: a small file made to unpack into gigabytes is left alone.
    private static let most = 200 << 20

    var names: [String] { Array(entries.keys) }

    init?(_ data: Data) {
        bytes = data.startIndex == 0 ? data : Data(data)
        // The end record, after which there may be a comment.
        guard bytes.count >= 22, let end = stride(from: bytes.count - 22, through: max(0, bytes.count - 65_557), by: -1).first(where: { number($0, 4) == 0x0605_4b50 }) else { return nil }
        var at = number(end + 16, 4)
        for _ in 0..<number(end + 10, 2) {
            guard at + 46 <= bytes.count, number(at, 4) == 0x0201_4b50 else { break }
            let length = number(at + 28, 2)
            guard at + 46 + length <= bytes.count else { break }
            let name = String(decoding: bytes[(at + 46)..<(at + 46 + length)], as: UTF8.self)
            entries[name] = Entry(offset: number(at + 42, 4), packed: number(at + 20, 4), size: number(at + 24, 4), method: number(at + 10, 2))
            at += 46 + length + number(at + 30, 2) + number(at + 32, 2)
        }
    }

    private func number(_ at: Int, _ length: Int) -> Int {
        guard at >= 0, at + length <= bytes.count else { return 0 }
        return (0..<length).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
    }

    func file(_ name: String) -> Data? {
        guard let entry = entries[name], entry.size <= Self.most, number(entry.offset, 4) == 0x0403_4b50 else { return nil }
        let start = entry.offset + 30 + number(entry.offset + 26, 2) + number(entry.offset + 28, 2)
        guard start + entry.packed <= bytes.count else { return nil }
        let packed = bytes.subdata(in: start..<(start + entry.packed))
        guard entry.method != 0 else { return packed }
        guard entry.method == 8, entry.size > 0, !packed.isEmpty else { return entry.size == 0 ? Data() : nil }
        var out = Data(count: entry.size)
        let written = out.withUnsafeMutableBytes { to in
            packed.withUnsafeBytes { from in
                compression_decode_buffer(to.bindMemory(to: UInt8.self).baseAddress!, entry.size, from.bindMemory(to: UInt8.self).baseAddress!, packed.count, nil, COMPRESSION_ZLIB)
            }
        }
        return written == entry.size ? out : nil
    }
}
