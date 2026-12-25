import Compression
import ContextDomain
import Foundation

/// Reads `.docx` files: the zip parts are inflated here and `word/document.xml`
/// (plus footnotes, endnotes, headers and footers) is parsed with `XMLParser`.
///
/// Chosen over `NSAttributedString` with the officeOpenXML type after testing
/// both on the same files: that importer leaves hidden (`w:vanish`) text in
/// `string` as if it were normal, drops footnotes and headers/footers, gives
/// no reliable heading level, and flattens table cells into separate lines.
/// Parsing the parts ourselves keeps rows, headings and lists, and lets us
/// exclude tracked deletions and hidden text before anything reaches an AI.
///
/// Everything is bounded: the whole zip, each part, the inflated size of each
/// entry (declared sizes are not trusted), XML depth and total text. Nothing
/// is fetched from the network and nothing is written beside the file.
public struct WordReader: DocumentReader {
    /// Whole `.docx` file, read once through `DocumentFile.data(limit:)`.
    public static let largestFile = 50 * 1_048_576
    /// `word/document.xml` and each header, footer or footnote part.
    public static let largestPart = 10 * 1_048_576
    /// `word/numbering.xml` and `word/styles.xml`.
    static let largestAuxiliaryPart = 5 * 1_048_576
    static let largestDirectory = 4 * 1_048_576
    static let largestTextCharacters = 5_000_000
    static let largestXMLDepth = 100
    static let maximumEntries = 10_000
    static let maximumHeaderFooterParts = 20

    public init() {}

    public var formats: Set<DocumentFormat> { [.docx] }

    public func passages(of file: DocumentFile) async throws -> [Passage] {
        // Parsing is CPU work on possibly hostile input: keep it off the
        // main thread and honour cancellation through `Task.detached`.
        try await Task.detached(priority: .userInitiated) { try Self.read(file) }.value
    }

    private static func read(_ file: DocumentFile) throws -> [Passage] {
        let bytes = [UInt8](try file.data(limit: largestFile))
        let parts = try ZipParts.extract(from: bytes)

        guard let document = parts["word/document.xml"], !document.isEmpty else {
            throw DocumentError.unreadable
        }
        let numbering = parts["word/numbering.xml"].flatMap { try? NumberingParser.parse($0) } ?? [:]
        let headingStyles = parts["word/styles.xml"].flatMap { try? StylesParser.parse($0) } ?? [:]
        // Footnotes are content: a part that will not parse fails the read
        // instead of losing them quietly. Numbering and styles only affect
        // presentation, so those fall back to bullets and plain paragraphs.
        let footnotes: [String: String]
        if let data = parts["word/footnotes.xml"] { footnotes = try SimpleTextParser.footnotes(data) } else { footnotes = [:] }
        let endnotes: [String: String]
        if let data = parts["word/endnotes.xml"] { endnotes = try SimpleTextParser.footnotes(data) } else { endnotes = [:] }

        let body = try BodyParser.parse(
            document, footnotes: footnotes, endnotes: endnotes,
            numbering: numbering, headingStyles: headingStyles)
        var passages = body.passages

        let headers = parts.keys.filter { $0.hasPrefix("word/header") && $0.hasSuffix(".xml") }.sorted()
        let footers = parts.keys.filter { $0.hasPrefix("word/footer") && $0.hasSuffix(".xml") }.sorted()
        guard headers.count <= maximumHeaderFooterParts, footers.count <= maximumHeaderFooterParts else {
            throw DocumentError.unreadable
        }
        for (index, name) in headers.enumerated() {
            for text in try SimpleTextParser.paragraphs(parts[name] ?? Data()) {
                passages.append(Passage(
                    id: Passage.id("w", 1, passages.count + 1),
                    text: text,
                    place: headers.count > 1 ? "Header \(index + 1)" : "Header"))
            }
        }
        for (index, name) in footers.enumerated() {
            for text in try SimpleTextParser.paragraphs(parts[name] ?? Data()) {
                passages.append(Passage(
                    id: Passage.id("w", 1, passages.count + 1),
                    text: text,
                    place: footers.count > 1 ? "Footer \(index + 1)" : "Footer"))
            }
        }
        return passages
    }
}

/// The zip entries a Word reader needs, inflated under strict limits.
private enum ZipParts {
    static func extract(from bytes: [UInt8]) throws -> [String: Data] {
        let entries = try directory(bytes)
        var parts: [String: Data] = [:]
        for entry in entries where isNeeded(entry.name) {
            guard parts[entry.name] == nil else { throw DocumentError.unreadable }
            parts[entry.name] = try inflate(entry, from: bytes)
        }
        return parts
    }

    static func isNeeded(_ name: String) -> Bool {
        switch name {
        case "word/document.xml", "word/footnotes.xml", "word/endnotes.xml",
             "word/numbering.xml", "word/styles.xml":
            return true
        default:
            return (name.hasPrefix("word/header") || name.hasPrefix("word/footer"))
                && name.hasSuffix(".xml")
        }
    }

    private struct Entry {
        let name: String
        let flags: Int
        let method: Int
        let compressedSize: Int
        let uncompressedSize: Int
        let localOffset: Int
    }

    private static func directory(_ bytes: [UInt8]) throws -> [Entry] {
        let tailCount = min(bytes.count, 22 + 65_535)
        guard tailCount >= 22 else { throw DocumentError.unreadable }
        let tailStart = bytes.count - tailCount
        let tail = Array(bytes[tailStart...])
        guard let end = stride(from: tailCount - 22, through: 0, by: -1).first(where: {
            tail.number($0, 4) == 0x0605_4b50 && $0 + 22 + tail.number($0 + 20, 2) == tailCount
        }) else { throw DocumentError.unreadable }

        let entryCount = tail.number(end + 10, 2)
        let directoryLength = tail.number(end + 12, 4)
        let directoryStart = tail.number(end + 16, 4)
        // Zip64 puts 0xFFFF / 0xFFFFFFFF here. The recognizer already calls
        // such files "other"; fail closed if we are asked to read one anyway.
        guard entryCount != 0xFFFF, directoryLength != 0xFFFF_FFFF, directoryStart != 0xFFFF_FFFF,
              entryCount <= WordReader.maximumEntries,
              directoryLength <= WordReader.largestDirectory,
              directoryStart >= 0, directoryStart + directoryLength <= tailStart + end
        else { throw DocumentError.unreadable }
        guard directoryStart + directoryLength <= bytes.count else { throw DocumentError.unreadable }

        let directory = Array(bytes[directoryStart..<(directoryStart + directoryLength)])
        var entries: [Entry] = []
        var at = 0
        for _ in 0..<entryCount {
            guard at + 46 <= directoryLength, directory.number(at, 4) == 0x0201_4b50 else {
                throw DocumentError.unreadable
            }
            let flags = directory.number(at + 8, 2)
            let method = directory.number(at + 10, 2)
            let compressedSize = directory.number(at + 20, 4)
            let uncompressedSize = directory.number(at + 24, 4)
            let nameLength = directory.number(at + 28, 2)
            let extraLength = directory.number(at + 30, 2)
            let commentLength = directory.number(at + 32, 2)
            let diskStart = directory.number(at + 34, 2)
            let localOffset = directory.number(at + 42, 4)
            let next = at + 46 + nameLength + extraLength + commentLength
            guard diskStart == 0, next <= directoryLength,
                  compressedSize != 0xFFFF_FFFF, uncompressedSize != 0xFFFF_FFFF,
                  localOffset != 0xFFFF_FFFF
            else { throw DocumentError.unreadable }
            let nameBytes = directory[(at + 46)..<(at + 46 + nameLength)]
            let name = String(decoding: nameBytes, as: UTF8.self)
            entries.append(Entry(
                name: name, flags: flags, method: method,
                compressedSize: compressedSize, uncompressedSize: uncompressedSize,
                localOffset: localOffset))
            at = next
        }
        guard at == directoryLength else { throw DocumentError.unreadable }
        return entries
    }

    private static func inflate(_ entry: Entry, from bytes: [UInt8]) throws -> Data {
        // Password-protected (traditional zip encryption) entries and
        // unsupported compression methods are refused, never guessed at.
        guard entry.flags & 0x1 == 0, entry.method == 0 || entry.method == 8 else {
            throw DocumentError.unreadable
        }
        let limit = partLimit(for: entry.name)
        guard entry.uncompressedSize <= limit else {
            throw DocumentError.tooLarge(limit: limit)
        }
        let offset = entry.localOffset
        guard offset + 30 <= bytes.count, bytes.number(offset, 4) == 0x0403_4b50 else {
            throw DocumentError.unreadable
        }
        let nameLength = bytes.number(offset + 26, 2)
        let extraLength = bytes.number(offset + 28, 2)
        let localMethod = bytes.number(offset + 8, 2)
        let nameStart = offset + 30
        guard localMethod == entry.method,
              nameStart + nameLength + extraLength <= bytes.count,
              Array(bytes[nameStart..<(nameStart + nameLength)]) == Array(entry.name.utf8)
        else { throw DocumentError.unreadable }
        let dataStart = nameStart + nameLength + extraLength
        let dataEnd = dataStart + entry.compressedSize
        guard dataEnd <= bytes.count else { throw DocumentError.unreadable }
        let compressed = Array(bytes[dataStart..<dataEnd])

        if entry.method == 0 {
            guard compressed.count == entry.uncompressedSize else { throw DocumentError.unreadable }
            return Data(compressed)
        }
        return Data(try inflateRawDeflate(compressed, declared: entry.uncompressedSize, limit: limit))
    }

    private static func partLimit(for name: String) -> Int {
        switch name {
        case "word/numbering.xml", "word/styles.xml": WordReader.largestAuxiliaryPart
        default: WordReader.largestPart
        }
    }

    /// Raw DEFLATE (zip method 8) through the Compression framework, which
    /// speaks raw DEFLATE for `COMPRESSION_ZLIB`. Output is capped while
    /// inflating, so an entry that lies about its size is caught by the
    /// mismatch between what was produced and what was declared.
    private static func inflateRawDeflate(_ compressed: [UInt8], declared: Int, limit: Int) throws -> [UInt8] {
        let source = compressed
        let sourceCount = source.count
        var output: [UInt8] = []
        output.reserveCapacity(min(declared, limit))
        var failure: DocumentError?

        source.withUnsafeBufferPointer { sourceBuffer in
            guard let sourceBase = sourceBuffer.baseAddress else { failure = .unreadable; return }
            var chunk = [UInt8](repeating: 0, count: 65_536)
            chunk.withUnsafeMutableBufferPointer { destinationBuffer in
                guard let destinationBase = destinationBuffer.baseAddress else {
                    failure = .unreadable; return
                }
                var stream = compression_stream(
                    dst_ptr: destinationBase, dst_size: destinationBuffer.count,
                    src_ptr: sourceBase, src_size: sourceCount, state: nil)
                guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
                        == COMPRESSION_STATUS_OK
                else { failure = .unreadable; return }
                defer { compression_stream_destroy(&stream) }
                stream.src_ptr = sourceBase
                stream.src_size = sourceCount

                var steps = 0
                while failure == nil {
                    steps += 1
                    guard steps <= 1_000_000 else { failure = .unreadable; break }
                    stream.dst_ptr = destinationBase
                    stream.dst_size = destinationBuffer.count
                    let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    let produced = destinationBuffer.count - stream.dst_size
                    if produced > 0 {
                        output.append(contentsOf: destinationBuffer[0..<produced])
                        if output.count > limit {
                            failure = .tooLarge(limit: limit)
                            break
                        }
                    }
                    if status == COMPRESSION_STATUS_END { break }
                    if status != COMPRESSION_STATUS_OK { failure = .unreadable; break }
                    if produced == 0 { failure = .unreadable; break }
                }
                if failure == nil {
                    if output.count != declared || stream.src_size != 0 {
                        failure = .unreadable
                    }
                }
            }
        }
        if let failure { throw failure }
        return output
    }
}

private extension [UInt8] {
    /// Little-endian number. The caller has checked the bounds.
    func number(_ at: Int, _ count: Int) -> Int {
        (0..<count).reduce(0) { $0 | Int(self[at + $1]) << (8 * $1) }
    }
}

/// XML helpers shared by the three parsers below. Prefixes are stripped, so
/// `w:p`, `w:pPr` and a renamed prefix all read the same.
private enum XMLPart {
    static func localName(_ name: String) -> String {
        name.split(separator: ":", maxSplits: 1).last.map(String.init) ?? name
    }

    static func attribute(_ name: String, in attributes: [String: String]) -> String? {
        attributes.first { localName($0.key) == name }?.value
    }

    /// Word parts never carry a DOCTYPE. Reject one outright: entities are
    /// never resolved here, and a document type in a `.docx` part is hostile.
    static func parser(for data: Data, delegate: XMLParserDelegate) throws -> XMLParser {
        let forbidden = Data("<!DOCTYPE".utf8)
        let entity = Data("<!ENTITY".utf8)
        guard data.range(of: forbidden) == nil, data.range(of: entity) == nil else {
            throw DocumentError.unreadable
        }
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        return parser
    }

    static func isHeadingStyle(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let normalized = raw.lowercased().filter { $0.isLetter || $0.isNumber }
        if normalized == "title" { return true }
        guard normalized.hasPrefix("heading") else { return false }
        let rest = normalized.dropFirst("heading".count)
        return rest.count == 1 && rest.first?.isNumber == true
    }
}

/// Parses `word/document.xml` into passages: one per paragraph, one per
/// table row. Tracked deletions, moved-from ranges, field instructions and
/// hidden (`w:vanish`) runs never contribute text. Comments live in their
/// own part, which is never opened, so they cannot leak in as normal text.
private final class BodyParser: NSObject, XMLParserDelegate {
    private(set) var passages: [Passage] = []
    private var failure: DocumentError?
    private var depth = 0
    private var excludedDepth = 0
    private var textCharacters = 0
    private var currentSection: String?
    private var tableCounter = 0
    private var listCounters: [String: Int] = [:]

    private let footnotes: [String: String]
    private let endnotes: [String: String]
    private let numbering: [String: [Int: String]]
    private let headingStyles: [String: Bool]

    private struct Paragraph {
        var text = ""
        var style: String?
        var outlineLevel: Int?
        var listID: String?
        var listLevel = 0
        var inCell = false
    }

    private struct Table {
        var index: Int
        var row = 0
        var cells: [String] = []
        var inRow = false
        var rowIsHeader = false
    }

    private struct Cell {
        var paragraphs: [String] = []
    }

    private var paragraphs: [Paragraph] = []
    private var tables: [Table] = []
    private var cells: [Cell] = []
    private var hiddenRuns: [Bool] = []
    private var elementStack: [String] = []

    init(footnotes: [String: String], endnotes: [String: String],
         numbering: [String: [Int: String]], headingStyles: [String: Bool]) {
        self.footnotes = footnotes
        self.endnotes = endnotes
        self.numbering = numbering
        self.headingStyles = headingStyles
    }

    static func parse(_ data: Data, footnotes: [String: String], endnotes: [String: String],
                      numbering: [String: [Int: String]], headingStyles: [String: Bool]) throws -> BodyParser {
        let delegate = BodyParser(
            footnotes: footnotes, endnotes: endnotes, numbering: numbering, headingStyles: headingStyles)
        let parser = try XMLPart.parser(for: data, delegate: delegate)
        guard parser.parse(), delegate.failure == nil else {
            throw delegate.failure ?? DocumentError.unreadable
        }
        return delegate
    }

    // MARK: - Text intake

    private var isExcluded: Bool {
        excludedDepth > 0 || hiddenRuns.last == true
    }

    private func appendText(_ text: String) {
        guard !isExcluded, !paragraphs.isEmpty, failure == nil else { return }
        textCharacters += text.count
        guard textCharacters <= WordReader.largestTextCharacters else {
            failure = .tooLarge(limit: WordReader.largestTextCharacters)
            return
        }
        paragraphs[paragraphs.count - 1].text += text
    }

    private func appendReference(id: String?, table: [String: String]) {
        guard !isExcluded, let id, let text = table[id], !text.isEmpty else { return }
        appendText(" [footnote: \(text)]")
    }

    // MARK: - XMLParserDelegate

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let local = XMLPart.localName(elementName)
        elementStack.append(local)
        depth += 1
        if depth > WordReader.largestXMLDepth {
            failure = .unreadable
            parser.abortParsing()
            return
        }
        switch local {
        case "del", "moveFrom", "moveFromRangeStart", "instrText", "delText":
            excludedDepth += 1
        case "r":
            hiddenRuns.append(false)
        case "vanish", "webHidden", "hidden":
            if elementStack.contains("rPr"), !hiddenRuns.isEmpty {
                hiddenRuns[hiddenRuns.count - 1] = true
            }
        case "p":
            paragraphs.append(Paragraph(inCell: !cells.isEmpty))
        case "pStyle":
            if !paragraphs.isEmpty {
                paragraphs[paragraphs.count - 1].style =
                    XMLPart.attribute("val", in: attributeDict) ?? paragraphs.last?.style
            }
        case "outlineLvl":
            if !paragraphs.isEmpty, let value = XMLPart.attribute("val", in: attributeDict) {
                paragraphs[paragraphs.count - 1].outlineLevel = Int(value)
            }
        case "numId":
            if !paragraphs.isEmpty {
                paragraphs[paragraphs.count - 1].listID = XMLPart.attribute("val", in: attributeDict)
            }
        case "ilvl":
            if !paragraphs.isEmpty, let value = XMLPart.attribute("val", in: attributeDict) {
                paragraphs[paragraphs.count - 1].listLevel = Int(value) ?? 0
            }
        case "tbl":
            tableCounter += 1
            tables.append(Table(index: tableCounter))
        case "tr":
            if !tables.isEmpty {
                tables[tables.count - 1].row += 1
                tables[tables.count - 1].inRow = true
                tables[tables.count - 1].rowIsHeader = false
                tables[tables.count - 1].cells = []
            }
        case "tblHeader":
            if !tables.isEmpty, tables[tables.count - 1].inRow {
                tables[tables.count - 1].rowIsHeader = true
            }
        case "tc":
            cells.append(Cell())
        case "tab":
            appendText("\t")
        case "br", "cr":
            appendText("\n")
        case "footnoteReference":
            appendReference(id: XMLPart.attribute("id", in: attributeDict), table: footnotes)
        case "endnoteReference":
            appendReference(id: XMLPart.attribute("id", in: attributeDict), table: endnotes)
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        let local = XMLPart.localName(elementName)
        depth = max(0, depth - 1)
        if elementStack.last == local { elementStack.removeLast() }

        switch local {
        case "del", "moveFrom", "moveFromRangeStart", "instrText", "delText":
            excludedDepth = max(0, excludedDepth - 1)
        case "r":
            if !hiddenRuns.isEmpty { hiddenRuns.removeLast() }
        case "p":
            finishParagraph()
        case "tc":
            finishCell()
        case "tr":
            finishRow()
        case "tbl":
            if !tables.isEmpty { tables.removeLast() }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        appendText(string)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        appendText(String(decoding: CDATABlock, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        if failure == nil { failure = .unreadable }
    }

    // MARK: - Finishing pieces

    private func finishParagraph() {
        guard !paragraphs.isEmpty else { return }
        let paragraph = paragraphs.removeLast()
        let raw = paragraph.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        let text = listPrefix(for: paragraph) + raw
        if paragraph.inCell {
            if !cells.isEmpty {
                cells[cells.count - 1].paragraphs.append(text)
            }
            return
        }
        let heading = isHeading(paragraph)
        let place: String
        if heading {
            currentSection = raw
            place = "Section: \(raw)"
        } else if let currentSection {
            place = "Section: \(currentSection)"
        } else {
            place = "Document"
        }
        passages.append(Passage(id: Passage.id("w", 1, passages.count + 1), text: text, place: place))
    }

    private func finishCell() {
        guard !cells.isEmpty else { return }
        let cell = cells.removeLast()
        if !tables.isEmpty, tables[tables.count - 1].inRow {
            let joined = cell.paragraphs.joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            tables[tables.count - 1].cells.append(joined)
        }
    }

    private func finishRow() {
        guard !tables.isEmpty, tables[tables.count - 1].inRow else { return }
        let table = tables[tables.count - 1]
        tables[tables.count - 1].inRow = false
        let text = table.cells.joined(separator: " | ")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var place = "Table \(table.index), row \(table.row)"
        if table.rowIsHeader { place += " (header)" }
        else if let currentSection { place = "Section: \(currentSection); " + place }
        passages.append(Passage(id: Passage.id("w", 1, passages.count + 1), text: text, place: place))
    }

    private func isHeading(_ paragraph: Paragraph) -> Bool {
        if XMLPart.isHeadingStyle(paragraph.style) { return true }
        if let style = paragraph.style, headingStyles[style] == true { return true }
        if let level = paragraph.outlineLevel, (0...8).contains(level) { return true }
        return false
    }

    private func listPrefix(for paragraph: Paragraph) -> String {
        guard let listID = paragraph.listID else { return "" }
        let level = paragraph.listLevel
        let format = numbering[listID]?[level]
        switch format {
        case "decimal", "lowerLetter", "upperLetter", "lowerRoman", "upperRoman":
            let key = "\(listID):\(level)"
            let next = (listCounters[key] ?? 0) + 1
            listCounters[key] = next
            for other in listCounters.keys where other.hasPrefix("\(listID):") {
                if let otherLevel = Int(other.split(separator: ":").last ?? ""), otherLevel > level {
                    listCounters[other] = 0
                }
            }
            switch format {
            case "lowerLetter": return "\(letter(next, upper: false)). "
            case "upperLetter": return "\(letter(next, upper: true)). "
            case "lowerRoman": return "\(roman(next).lowercased()). "
            case "upperRoman": return "\(roman(next)). "
            default: return "\(next). "
            }
        default:
            return "- "
        }
    }

    private func letter(_ number: Int, upper: Bool) -> String {
        var n = max(1, number)
        var text = ""
        while n > 0 {
            n -= 1
            guard let scalar = UnicodeScalar((upper ? 65 : 97) + n % 26) else { break }
            text = String(Character(scalar)) + text
            n /= 26
        }
        return text
    }

    private func roman(_ number: Int) -> String {
        let table: [(Int, String)] = [
            (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"),
            (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I"),
        ]
        var remaining = max(1, number)
        var text = ""
        for (value, symbol) in table {
            while remaining >= value { text += symbol; remaining -= value }
        }
        return text
    }
}

/// Plain paragraphs from a small part: a header, a footer, or one footnote
/// or endnote. The same exclusions as the body apply.
private final class SimpleTextParser: NSObject, XMLParserDelegate {
    private(set) var paragraphs: [String] = []
    private(set) var notes: [String: String] = [:]
    private var failure: DocumentError?
    private var depth = 0
    private var excludedDepth = 0
    private var textCharacters = 0
    private var hiddenRuns: [Bool] = []
    private var elementStack: [String] = []
    private var currentParagraph: String?
    private var currentNoteID: String?
    private var currentNoteSkipped = false
    private var currentNoteParagraphs: [String] = []
    private let collectNotes: Bool

    init(collectNotes: Bool) { self.collectNotes = collectNotes }

    static func paragraphs(_ data: Data) throws -> [String] {
        let delegate = SimpleTextParser(collectNotes: false)
        try run(data, delegate)
        return delegate.paragraphs
    }

    static func footnotes(_ data: Data) throws -> [String: String] {
        let delegate = SimpleTextParser(collectNotes: true)
        try run(data, delegate)
        return delegate.notes
    }

    private static func run(_ data: Data, _ delegate: SimpleTextParser) throws {
        guard !data.isEmpty else { return }
        let parser = try XMLPart.parser(for: data, delegate: delegate)
        guard parser.parse(), delegate.failure == nil else {
            throw delegate.failure ?? DocumentError.unreadable
        }
    }

    private var isExcluded: Bool { excludedDepth > 0 || hiddenRuns.last == true }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let local = XMLPart.localName(elementName)
        elementStack.append(local)
        depth += 1
        if depth > WordReader.largestXMLDepth {
            failure = .unreadable; parser.abortParsing(); return
        }
        switch local {
        case "del", "moveFrom", "moveFromRangeStart", "instrText", "delText":
            excludedDepth += 1
        case "r":
            hiddenRuns.append(false)
        case "vanish", "webHidden", "hidden":
            if elementStack.contains("rPr"), !hiddenRuns.isEmpty {
                hiddenRuns[hiddenRuns.count - 1] = true
            }
        case "p":
            currentParagraph = ""
        case "footnote", "endnote":
            let type = XMLPart.attribute("type", in: attributeDict)
            currentNoteSkipped = type == "separator" || type == "continuationSeparator"
            currentNoteID = XMLPart.attribute("id", in: attributeDict)
            currentNoteParagraphs = []
        case "tab":
            appendText("\t")
        case "br", "cr":
            appendText("\n")
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        let local = XMLPart.localName(elementName)
        depth = max(0, depth - 1)
        if elementStack.last == local { elementStack.removeLast() }
        switch local {
        case "del", "moveFrom", "moveFromRangeStart", "instrText", "delText":
            excludedDepth = max(0, excludedDepth - 1)
        case "r":
            if !hiddenRuns.isEmpty { hiddenRuns.removeLast() }
        case "p":
            let text = (currentParagraph ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            currentParagraph = nil
            guard !text.isEmpty else { break }
            if collectNotes, currentNoteID != nil {
                currentNoteParagraphs.append(text)
            } else if !collectNotes {
                paragraphs.append(text)
            }
        case "footnote", "endnote":
            if collectNotes, !currentNoteSkipped, let id = currentNoteID, !currentNoteParagraphs.isEmpty {
                notes[id] = currentNoteParagraphs.joined(separator: " ")
            }
            currentNoteID = nil
            currentNoteParagraphs = []
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { appendText(string) }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        appendText(String(decoding: CDATABlock, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        if failure == nil { failure = .unreadable }
    }

    private func appendText(_ text: String) {
        guard !isExcluded, currentParagraph != nil, failure == nil else { return }
        textCharacters += text.count
        guard textCharacters <= WordReader.largestTextCharacters else {
            failure = .tooLarge(limit: WordReader.largestTextCharacters); return
        }
        currentParagraph? += text
    }
}

/// `word/numbering.xml`: numId -> level -> number format ("bullet", "decimal", …).
private final class NumberingParser: NSObject, XMLParserDelegate {
    private var abstracts: [String: [Int: String]] = [:]
    private var numberingToAbstract: [String: String] = [:]
    private var currentAbstract: String?
    private var currentNumber: String?
    private var currentLevel: Int?
    private var failure: DocumentError?

    static func parse(_ data: Data) throws -> [String: [Int: String]] {
        let delegate = NumberingParser()
        let parser = try XMLPart.parser(for: data, delegate: delegate)
        guard parser.parse(), delegate.failure == nil else {
            throw delegate.failure ?? DocumentError.unreadable
        }
        var result: [String: [Int: String]] = [:]
        for (numberID, abstractID) in delegate.numberingToAbstract {
            result[numberID] = delegate.abstracts[abstractID] ?? [:]
        }
        return result
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch XMLPart.localName(elementName) {
        case "abstractNum":
            currentAbstract = XMLPart.attribute("abstractNumId", in: attributeDict)
            if let id = currentAbstract { abstracts[id] = abstracts[id] ?? [:] }
        case "lvl":
            currentLevel = XMLPart.attribute("ilvl", in: attributeDict).flatMap(Int.init)
        case "numFmt":
            if let abstract = currentAbstract, let level = currentLevel,
               let format = XMLPart.attribute("val", in: attributeDict) {
                abstracts[abstract, default: [:]][level] = format
            }
        case "num":
            currentNumber = XMLPart.attribute("numId", in: attributeDict)
        case "abstractNumId":
            if let number = currentNumber, let abstract = XMLPart.attribute("val", in: attributeDict) {
                numberingToAbstract[number] = abstract
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        switch XMLPart.localName(elementName) {
        case "abstractNum": currentAbstract = nil; currentLevel = nil
        case "lvl": currentLevel = nil
        case "num": currentNumber = nil
        default: break
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        if failure == nil { failure = .unreadable }
    }
}

/// `word/styles.xml`: style ids that are headings, by style name or outline level.
private final class StylesParser: NSObject, XMLParserDelegate {
    private(set) var headingStyleIDs: [String: Bool] = [:]
    private var currentStyle: String?
    private var currentIsHeading = false
    private var failure: DocumentError?

    static func parse(_ data: Data) throws -> [String: Bool] {
        let delegate = StylesParser()
        let parser = try XMLPart.parser(for: data, delegate: delegate)
        guard parser.parse(), delegate.failure == nil else {
            throw delegate.failure ?? DocumentError.unreadable
        }
        return delegate.headingStyleIDs
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch XMLPart.localName(elementName) {
        case "style":
            currentStyle = XMLPart.attribute("styleId", in: attributeDict)
            currentIsHeading = false
        case "name":
            if XMLPart.isHeadingStyle(XMLPart.attribute("val", in: attributeDict)) {
                currentIsHeading = true
            }
        case "outlineLvl":
            if let level = XMLPart.attribute("val", in: attributeDict).flatMap(Int.init),
               (0...8).contains(level) {
                currentIsHeading = true
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        if XMLPart.localName(elementName) == "style" {
            if let style = currentStyle { headingStyleIDs[style] = currentIsHeading }
            currentStyle = nil
            currentIsHeading = false
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        if failure == nil { failure = .unreadable }
    }
}
