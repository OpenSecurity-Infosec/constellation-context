import Compression
import ContextDomain
import Foundation
import Testing
@testable import ContextDocuments

/// A temp folder, removed when the test ends. Files are dated in the past,
/// so a write by the reader would show up as a new modification date.
private final class WordFolder {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("ctx-word-\(UUID().uuidString)", isDirectory: true)

    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    func add(_ name: String, _ data: Data) throws -> URL {
        let file = url.appendingPathComponent(name)
        try data.write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: file.path)
        return file
    }
}

/// Builds minimal zips in memory, with knobs for hostile entries.
private enum ZipBuilder {
    struct Entry {
        var name: String
        var data: Data
        var method = 8
        var flags = 0
        var declaredUncompressed: Int?
        var declaredCompressed: Int?
        var corruptPayload = false
    }

    static func deflate(_ data: Data) -> Data {
        guard !data.isEmpty else { return Data() }
        let plain = [UInt8](data)
        var encoded = [UInt8](repeating: 0, count: plain.count + plain.count / 2 + 65_536)
        let count = encoded.withUnsafeMutableBufferPointer { destination in
            plain.withUnsafeBufferPointer { source in
                compression_encode_buffer(
                    destination.baseAddress!, destination.count,
                    source.baseAddress!, plain.count, nil, COMPRESSION_ZLIB)
            }
        }
        return Data(encoded.prefix(count))
    }

    static func build(_ entries: [Entry]) -> Data {
        func pack(_ fields: [(Int, Int)]) -> Data {
            var data = Data()
            for (value, width) in fields {
                for byte in 0..<width { data.append(UInt8(truncatingIfNeeded: value >> (8 * byte))) }
            }
            return data
        }
        var out = Data(), directory = Data()
        for entry in entries {
            let payload: Data = entry.method == 8 ? deflate(entry.data) : entry.data
            let stored = entry.corruptPayload ? Data(repeating: 0xFF, count: payload.count) : payload
            let compressedSize = entry.declaredCompressed ?? stored.count
            let uncompressedSize = entry.declaredUncompressed ?? entry.data.count
            let name = Data(entry.name.utf8)
            let common = pack([
                (20, 2), (entry.flags, 2), (entry.method, 2), (0, 4), (0, 4),
                (compressedSize, 4), (uncompressedSize, 4), (name.count, 2), (0, 2),
            ])
            directory.append(pack([(0x0201_4B50, 4), (20, 2)]))
            directory.append(common)
            directory.append(pack([(0, 2), (0, 2), (0, 2), (0, 4), (out.count, 4)]))
            directory.append(name)
            out.append(pack([(0x0403_4B50, 4)]))
            out.append(common)
            out.append(name)
            out.append(stored)
        }
        let start = out.count
        out.append(directory)
        out.append(pack([(0x0605_4B50, 4), (0, 2), (0, 2), (entries.count, 2), (entries.count, 2)]))
        out.append(pack([(directory.count, 4), (start, 4), (0, 2)]))
        return out
    }

    static func docx(document: String, extra: [(String, String)] = []) -> Data {
        let contentTypes = #"<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>"#
        var entries = [
            Entry(name: "[Content_Types].xml", data: Data(contentTypes.utf8), method: 0),
            Entry(name: "word/document.xml", data: Data(document.utf8)),
        ]
        for (name, xml) in extra { entries.append(Entry(name: name, data: Data(xml.utf8))) }
        return build(entries)
    }
}

private let wordNamespace = #"xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships""#

private func richDocument() -> Data {
    let document = """
    <?xml version="1.0" encoding="UTF-8"?>
    <w:document \(wordNamespace)><w:body>\
    <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Quarterly Scope</w:t></w:r></w:p>\
    <w:p><w:r><w:t>Visible intro with </w:t></w:r><w:ins><w:r><w:t>inserted words</w:t></w:r></w:ins>\
    <w:del><w:r><w:delText>SECRETDELETED</w:delText></w:r></w:del>\
    <w:r><w:rPr><w:vanish/></w:rPr><w:t>SECRETHIDDEN</w:t></w:r>\
    <w:r><w:t> and emoji \u{1F600} and Arabic \u{633}\u{644}\u{627}\u{645}.</w:t></w:r>\
    <w:r><w:footnoteReference w:id="1"/></w:r><w:r><w:commentReference w:id="0"/></w:r></w:p>\
    <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>First item</w:t></w:r></w:p>\
    <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>Second item</w:t></w:r></w:p>\
    <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="2"/></w:numPr></w:pPr><w:r><w:t>Alpha step</w:t></w:r></w:p>\
    <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="2"/></w:numPr></w:pPr><w:r><w:t>Beta step</w:t></w:r></w:p>\
    <w:tbl><w:tr><w:trPr><w:tblHeader/></w:trPr>\
    <w:tc><w:p><w:r><w:t>Name</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>When</w:t></w:r></w:p></w:tc></w:tr>\
    <w:tr><w:tc><w:p><w:r><w:t>Window</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>8 PM</w:t></w:r></w:p></w:tc></w:tr></w:tbl>\
    </w:body></w:document>
    """
    let footnotes = """
    <?xml version="1.0"?><w:footnotes \(wordNamespace)>\
    <w:footnote w:id="0" w:type="separator"><w:p><w:r><w:t>SEPARATOR</w:t></w:r></w:p></w:footnote>\
    <w:footnote w:id="1"><w:p><w:r><w:t>FOOTNOTETEXT here</w:t></w:r></w:p></w:footnote></w:footnotes>
    """
    let comments = """
    <?xml version="1.0"?><w:comments \(wordNamespace)>\
    <w:comment w:id="0"><w:p><w:r><w:t>SECRETCOMMENT</w:t></w:r></w:p></w:comment></w:comments>
    """
    let numbering = """
    <?xml version="1.0"?><w:numbering \(wordNamespace)>\
    <w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/></w:lvl></w:abstractNum>\
    <w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:numFmt w:val="decimal"/></w:lvl></w:abstractNum>\
    <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>\
    <w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num></w:numbering>
    """
    let header = "<?xml version=\"1.0\"?><w:hdr \(wordNamespace)><w:p><w:r><w:t>HEADERTEXT</w:t></w:r></w:p></w:hdr>"
    let footer = "<?xml version=\"1.0\"?><w:ftr \(wordNamespace)><w:p><w:r><w:t>FOOTERTEXT</w:t></w:r></w:p></w:ftr>"
    return ZipBuilder.docx(document: document, extra: [
        ("word/footnotes.xml", footnotes), ("word/comments.xml", comments),
        ("word/numbering.xml", numbering), ("word/header1.xml", header), ("word/footer1.xml", footer),
    ])
}

private func wordRegistry() -> DocumentRegistry {
    DocumentRegistry.standard.adding(WordReader())
}

private func expectQuickError(_ error: DocumentError, _ body: () async throws -> Void,
                              sourceLocation: SourceLocation = #_sourceLocation) async {
    let start = Date()
    await #expect(throws: error, sourceLocation: sourceLocation) { try await body() }
    #expect(Date().timeIntervalSince(start) < 10, sourceLocation: sourceLocation)
}

@Suite struct WordReaderTests {
    @Test func tableKeepsRowsColumnsAndHeaderName() async throws {
        let folder = try WordFolder()
        let url = try folder.add("rich.docx", richDocument())
        let opened = try await wordRegistry().open(url)
        #expect(opened.file.format == .docx)
        #expect(opened.file.kind == .word)
        let rows = opened.passagesForPerson.filter { $0.place.contains("Table 1") }
        #expect(rows.map(\.text) == ["Name | When", "Window | 8 PM"])
        #expect(rows.first?.place.contains("row 1") == true)
        #expect(rows.first?.place.contains("header") == true)
        #expect(rows.last?.place.contains("row 2") == true)
        #expect(rows.allSatisfy { $0.areas.isEmpty })
    }

    @Test func headingListFootnoteEmojiRTLHeaderFooterComeThrough() async throws {
        let folder = try WordFolder()
        let url = try folder.add("rich.docx", richDocument())
        let opened = try await wordRegistry().open(url)
        let texts = opened.passagesForPerson.map(\.text)
        #expect(texts.contains("Quarterly Scope"))
        let heading = try #require(opened.passagesForPerson.first)
        #expect(heading.place == "Section: Quarterly Scope")
        let intro = try #require(opened.passagesForPerson.first { $0.text.contains("Visible intro") })
        #expect(intro.place == "Section: Quarterly Scope")
        #expect(intro.text.contains("inserted words"))
        #expect(intro.text.contains("\u{1F600}"))
        #expect(intro.text.contains("\u{633}\u{644}\u{627}\u{645}"))
        #expect(intro.text.contains("FOOTNOTETEXT here"))
        #expect(texts.contains("- First item"))
        #expect(texts.contains("- Second item"))
        #expect(texts.contains("1. Alpha step"))
        #expect(texts.contains("2. Beta step"))
        #expect(texts.contains("HEADERTEXT"))
        #expect(texts.contains("FOOTERTEXT"))
        #expect(opened.passagesForPerson.first { $0.text == "HEADERTEXT" }?.place == "Header")
        #expect(opened.passagesForPerson.first { $0.text == "FOOTERTEXT" }?.place == "Footer")
    }

    @Test func deletedHiddenAndCommentTextNeverReachTheAI() async throws {
        let folder = try WordFolder()
        let url = try folder.add("rich.docx", richDocument())
        let opened = try await wordRegistry().open(url)
        let forPerson = opened.passagesForPerson.map(\.text).joined(separator: "\n")
        let forAI = try opened.textForAI(leaving: .nothing)
        for secret in ["SECRETDELETED", "SECRETHIDDEN", "SECRETCOMMENT", "SEPARATOR"] {
            #expect(!forPerson.contains(secret), "\(secret) reached the person")
            #expect(!forAI.contains(secret), "\(secret) reached the AI")
        }
        #expect(forAI.contains("inserted words"))
    }

    @Test func sameIDsOnTwoReads() async throws {
        let folder = try WordFolder()
        let url = try folder.add("rich.docx", richDocument())
        let first = try await wordRegistry().open(url)
        let second = try await wordRegistry().open(url)
        #expect(first.passagesForPerson.map(\.id) == second.passagesForPerson.map(\.id))
        #expect(first.passagesForPerson == second.passagesForPerson)
        #expect(Set(first.passagesForPerson.map(\.id)).count == first.passagesForPerson.count)
    }

    @Test func bytesDatesAndFolderUnchanged() async throws {
        let folder = try WordFolder()
        let data = richDocument()
        let url = try folder.add("rich.docx", data)
        let before = try FileManager.default.attributesOfItem(atPath: url.path)
        _ = try await wordRegistry().open(url)
        #expect(try Data(contentsOf: url) == data)
        let after = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(before[.modificationDate] as? Date == after[.modificationDate] as? Date)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["rich.docx"])
    }

    @Test func textutilConvertedFileReads() async throws {
        let folder = try WordFolder()
        let input = try folder.add("probe.txt", Data("Intro paragraph from textutil.\n\n- one\n- two\n".utf8))
        let output = folder.url.appendingPathComponent("textutil.docx")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        process.arguments = ["-convert", "docx", "-output", output.path, input.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let opened = try await wordRegistry().open(output)
        #expect(opened.file.format == .docx)
        let text = try opened.textForAI(leaving: .nothing)
        #expect(text.contains("Intro paragraph from textutil."))
        #expect(text.contains("- one"))
        #expect(text.contains("- two"))
    }

    @Test func oldDocStaysOther() async throws {
        let folder = try WordFolder()
        // OLE compound header, as in a legacy binary .doc (and in encrypted
        // modern Word files). Not a zip, so never .docx here.
        let ole = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) + Data(repeating: 0, count: 512)
        for name in ["old.doc", "disguised.docx"] {
            let url = try folder.add(name, ole)
            let opened = try await wordRegistry().open(url)
            #expect(opened.file.format == .unknown)
            #expect(opened.file.kind == .other)
            #expect(opened.isNameOnly)
        }
    }
}

@Suite struct WordReaderHostileTests {
    private func document(_ body: String) -> String {
        "<?xml version=\"1.0\"?><w:document \(wordNamespace)><w:body>\(body)</w:body></w:document>"
    }

    @Test func zipBombIsTooLarge() async throws {
        let folder = try WordFolder()
        let body = "<w:p><w:r><w:t>" + String(repeating: "a", count: WordReader.largestPart + 1) + "</w:t></w:r></w:p>"
        let url = try folder.add("bomb.docx", ZipBuilder.docx(document: document(body)))
        await expectQuickError(.tooLarge(limit: WordReader.largestPart)) {
            _ = try await wordRegistry().open(url)
        }
    }

    @Test func entryLyingAboutItsSizeFails() async throws {
        let folder = try WordFolder()
        let xml = document("<w:p><w:r><w:t>" + String(repeating: "A", count: 100_000) + "</w:t></w:r></w:p>")
        let entries = [
            ZipBuilder.Entry(name: "[Content_Types].xml", data: Data("<Types/>".utf8), method: 0),
            ZipBuilder.Entry(name: "word/document.xml", data: Data(xml.utf8), declaredUncompressed: 10),
        ]
        let url = try folder.add("lying.docx", ZipBuilder.build(entries))
        await expectQuickError(.unreadable) {
            _ = try await wordRegistry().open(url)
        }
    }

    @Test func entityTricksFail() async throws {
        let folder = try WordFolder()
        let xml = """
        <?xml version="1.0"?><!DOCTYPE w:document [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>\
        <w:document \(wordNamespace)><w:body><w:p><w:r><w:t>&xxe;</w:t></w:r></w:p></w:body></w:document>
        """
        let url = try folder.add("entity.docx", ZipBuilder.docx(document: xml))
        await expectQuickError(.unreadable) {
            _ = try await wordRegistry().open(url)
        }
    }

    @Test func deepNestingFailsQuickly() async throws {
        let folder = try WordFolder()
        let deep = String(repeating: "<w:smartTag>", count: 400)
            + "<w:p><w:r><w:t>deep</w:t></w:r></w:p>"
            + String(repeating: "</w:smartTag>", count: 400)
        let url = try folder.add("deep.docx", ZipBuilder.docx(document: document(deep)))
        await expectQuickError(.unreadable) {
            _ = try await wordRegistry().open(url)
        }
    }

    @Test func truncatedAndCorruptFilesFail() async throws {
        let folder = try WordFolder()
        let good = ZipBuilder.docx(document: document("<w:p><w:r><w:t>hello</w:t></w:r></w:p>"))

        // Truncated zip, read directly: thrown by the reader itself.
        let truncatedURL = try folder.add("truncated.docx", Data(good.prefix(good.count / 2)))
        let truncatedFile = try DocumentFile(reading: truncatedURL)
        await expectQuickError(.unreadable) {
            _ = try await WordReader().passages(of: truncatedFile)
        }

        // Valid zip shape, corrupt deflate payload.
        let corrupt = ZipBuilder.build([
            ZipBuilder.Entry(name: "[Content_Types].xml", data: Data("<Types/>".utf8), method: 0),
            ZipBuilder.Entry(
                name: "word/document.xml",
                data: Data(document("<w:p><w:r><w:t>hello</w:t></w:r></w:p>").utf8),
                corruptPayload: true),
        ])
        let corruptURL = try folder.add("corrupt.docx", corrupt)
        await expectQuickError(.unreadable) {
            _ = try await wordRegistry().open(corruptURL)
        }
    }

    @Test func passwordProtectedAndUnsupportedEntriesFail() async throws {
        let folder = try WordFolder()
        let xml = document("<w:p><w:r><w:t>hello</w:t></w:r></w:p>")
        let encrypted = ZipBuilder.build([
            ZipBuilder.Entry(name: "[Content_Types].xml", data: Data("<Types/>".utf8), method: 0),
            ZipBuilder.Entry(name: "word/document.xml", data: Data(xml.utf8), flags: 0x1),
        ])
        let encryptedURL = try folder.add("encrypted.docx", encrypted)
        await expectQuickError(.unreadable) {
            _ = try await wordRegistry().open(encryptedURL)
        }

        let unsupported = ZipBuilder.build([
            ZipBuilder.Entry(name: "[Content_Types].xml", data: Data("<Types/>".utf8), method: 0),
            ZipBuilder.Entry(name: "word/document.xml", data: Data(xml.utf8), method: 99),
        ])
        let unsupportedURL = try folder.add("unsupported.docx", unsupported)
        await expectQuickError(.unreadable) {
            _ = try await wordRegistry().open(unsupportedURL)
        }
    }

    @Test func malformedXMLFails() async throws {
        let folder = try WordFolder()
        let url = try folder.add(
            "broken.docx", ZipBuilder.docx(document: "<w:document \(wordNamespace)><w:body><w:p>"))
        await expectQuickError(.unreadable) {
            _ = try await wordRegistry().open(url)
        }
    }
}
