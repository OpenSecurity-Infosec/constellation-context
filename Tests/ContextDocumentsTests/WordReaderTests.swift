import ContextDomain
import ContextDocuments
import Foundation
import Testing

private func richDocument() -> Data {
    func item(_ text: String, _ list: Int) -> String {
        "<w:p><w:pPr><w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"\(list)\"/></w:numPr></w:pPr>\(Docx.r(text))</w:p>"
    }
    func cell(_ text: String) -> String { "<w:tc>\(Docx.p(Docx.r(text)))</w:tc>" }
    let body = """
    <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr>\(Docx.r("Quarterly Scope"))</w:p>\
    <w:p>\(Docx.r("Visible intro with "))<w:ins>\(Docx.r("inserted words"))</w:ins>\
    <w:del><w:r><w:delText>SECRETDELETED</w:delText></w:r></w:del>\(Docx.r("SECRETHIDDEN", "<w:vanish/>"))\
    \(Docx.r(" and emoji \u{1F600} and Arabic \u{633}\u{644}\u{627}\u{645}."))\
    <w:r><w:footnoteReference w:id="1"/></w:r><w:r><w:commentReference w:id="0"/></w:r></w:p>\
    \(item("First item", 1))\(item("Second item", 1))\(item("Alpha step", 2))\(item("Beta step", 2))\
    <w:tbl><w:tr><w:trPr><w:tblHeader/></w:trPr>\(cell("Name"))\(cell("When"))</w:tr>\
    <w:tr>\(cell("Window"))\(cell("8 PM"))</w:tr></w:tbl>\
    <w:sectPr><w:headerReference w:type="default" r:id="header1"/><w:footerReference w:type="default" r:id="footer1"/></w:sectPr>
    """
    return Docx.file(body, [
        ("footnotes.xml", Docx.part("footnotes", """
        <w:footnote w:id="0" w:type="separator">\(Docx.p(Docx.r("SEPARATOR")))</w:footnote>\
        <w:footnote w:id="1">\(Docx.p(Docx.r("FOOTNOTETEXT here")))</w:footnote>
        """)),
        ("comments.xml", Docx.part("comments", "<w:comment w:id=\"0\">\(Docx.p(Docx.r("SECRETCOMMENT")))</w:comment>")),
        ("numbering.xml", Docx.part("numbering", """
        <w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/></w:lvl></w:abstractNum>\
        <w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:numFmt w:val="decimal"/></w:lvl></w:abstractNum>\
        <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num><w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num>
        """)),
        ("header1.xml", Docx.part("hdr", Docx.p(Docx.r("HEADERTEXT")))),
        ("footer1.xml", Docx.part("ftr", Docx.p(Docx.r("FOOTERTEXT")))),
    ])
}

@Suite struct WordReaderTests {
    @Test func everythingShownComesThroughInOrder() async throws {
        let opened = try await openWord(richDocument())
        #expect(opened.file.format == .docx && opened.file.kind == .word && !opened.isNameOnly)
        #expect(opened.passagesForPerson.map(\.text) == [
            "Quarterly Scope",
            "Visible intro with inserted words and emoji \u{1F600} and Arabic \u{633}\u{644}\u{627}\u{645}. [footnote 1]",
            "- First item", "- Second item", "1. Alpha step", "2. Beta step", "Name | When", "Window | 8 PM",
            "[footnote 1] FOOTNOTETEXT here", "HEADERTEXT", "FOOTERTEXT",
        ])
        #expect(opened.passagesForPerson.map(\.place) == [
            "Section 1, heading", "Section 1, paragraph 1", "Section 1, paragraph 2", "Section 1, paragraph 3",
            "Section 1, paragraph 4", "Section 1, paragraph 5", "Section 1, table 1, row 1 (header)",
            "Section 1, table 1, row 2", "Footnote 1", "Header", "Footer",
        ])
        #expect(opened.passagesForPerson.allSatisfy { $0.areas.isEmpty })
    }

    @Test func sameIDsOnTwoReadsAndMarksApply() async throws {
        let first = try await openWord(richDocument()), second = try await openWord(richDocument())
        #expect(first.passagesForPerson == second.passagesForPerson)
        let marks = LeaveOut(ids: ["w1#2"], sourceHash: first.file.hash)
        #expect(try !second.textForAI(leaving: marks).contains("intro"))
    }

    @Test func bytesDatesAndFolderUnchanged() async throws {
        let folder = try WordFolder()
        let data = richDocument()
        let url = try folder.add("rich.docx", data)
        let before = try FileManager.default.attributesOfItem(atPath: url.path)
        _ = try await DocumentRegistry.context.open(url)
        #expect(try Data(contentsOf: url) == data)
        let after = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(before[.modificationDate] as? Date == after[.modificationDate] as? Date)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["rich.docx"])
    }

    /// A real file, but from Apple's tool. None from Microsoft Word is here.
    @Test func aFileMadeByTextutilReads() async throws {
        let folder = try WordFolder()
        let html = "<h1>Tide tables</h1><p>Intro from <b>textutil</b>, caf\u{E9}.</p><ul><li>one</li><li>two</li></ul>"
            + "<table><tr><td>Port</td><td>High</td></tr><tr><td>Marlow</td><td>06:10</td></tr></table>"
        let input = try folder.add("probe.html", Data(("<meta charset=utf-8>" + html).utf8))
        let output = folder.url.appendingPathComponent("textutil.docx")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        process.arguments = ["-convert", "docx", "-output", output.path, input.path]
        try process.run()
        while process.isRunning { try await Task.sleep(for: .milliseconds(20)) } // `waitUntilExit` can hang on Swift's shared threads
        #expect(process.terminationStatus == 0)
        let opened = try await DocumentRegistry.context.open(output)
        #expect(opened.file.format == .docx)
        let texts = opened.passagesForPerson.map(\.text)
        #expect(texts.contains("Tide tables"))
        #expect(texts.contains("Intro from textutil, caf\u{E9}."))
        #expect(texts.contains { $0.hasSuffix("one") } && texts.contains { $0.hasSuffix("two") })
        // textutil writes each table cell as a plain paragraph.
        #expect(texts.contains("Port") && texts.contains("06:10"))
        #expect(!texts.contains { $0.hasPrefix("[Left out") || $0.hasPrefix("[Not read") })
    }

    @Test func oldDocStaysOther() async throws {
        // The start of a binary .doc, and of a Word file with a password.
        let ole = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) + Data(repeating: 0, count: 512)
        for name in ["old.doc", "disguised.docx"] {
            let opened = try await openWord(ole, name: name)
            #expect(opened.file.format == .unknown && opened.file.kind == .other && opened.isNameOnly)
        }
    }

    /// Some generators write no relationships. The usual names are used.
    @Test func aFileWithoutRelationshipsStillReads() async throws {
        let entries = [
            ZipBuilder.Entry(name: "word/document.xml", data: Data(Docx.document(Docx.p(Docx.r("hello") + Docx.r("SECRET", "<w:rStyle w:val=\"S\"/>"))).utf8)),
            ZipBuilder.Entry(name: "word/styles.xml", data: Data(Docx.part(
                "styles", "<w:style w:type=\"character\" w:styleId=\"S\"><w:rPr><w:vanish/></w:rPr></w:style>").utf8)),
        ]
        #expect(try await openWord(ZipBuilder.build(entries)).textForAI(leaving: .nothing) == "hello")
    }
}

@Suite struct WordReaderHostileTests {
    private let hello = Data(Docx.document(Docx.p(Docx.r("hello"))).utf8)

    @Test func zipBombIsTooLarge() async throws {
        let body = Docx.p(Docx.r(String(repeating: "a", count: WordReader.largestPart + 1)))
        await expectWordError(.tooLarge(limit: WordReader.largestPart), Docx.file(body))
    }

    @Test func entriesThatLieOrCantBeReadFail() async throws {
        var changes: [(inout ZipBuilder.Entry) -> Void] = []
        changes.append { $0.declaredUncompressed = 10 }
        changes.append { $0.declaredUncompressed = 1_000_000 }
        changes.append { $0.corruptPayload = true }
        changes.append { $0.flags = 1 }
        changes.append { $0.method = 99 }
        for change in changes {
            var entries = Docx.entries(hello, [])
            change(&entries[3])
            await expectWordError(.unreadable, ZipBuilder.build(entries))
        }
    }

    @Test func aCutFileFails() async throws {
        let folder = try WordFolder()
        let good = Docx.file(Docx.p(Docx.r("hello")))
        let file = try DocumentFile(reading: folder.add("cut.docx", Data(good.prefix(good.count / 2))))
        await #expect(throws: DocumentError.unreadable) { _ = try await WordReader().passages(of: file) }
    }

    @Test func brokenXMLFails() async throws {
        let start = "<w:document \(Docx.namespaces)>"
        for xml in [
            start + "<w:body><w:p>", start + "<w:body></w:p></w:document>", start + "</w:document><w:document/>",
            start + "<q:p/></w:document>", start + "<w:p a='1' a='2'/></w:document>", start + "&made;</w:document>\u{1}",
            start + "<w:p><w:r><w:t>&made;</w:t></w:r></w:p></w:document>", "", "words",
            "<document><body><p><r><t>no namespace</t></r></p></body></document>",
            "<?xml version=\"1.0\" encoding=\"UTF-7\"?>" + start + "</w:document>",
            start + String(repeating: "<w:smartTag>", count: 400) + String(repeating: "</w:smartTag>", count: 400) + "</w:document>",
        ] {
            let data = ZipBuilder.build(Docx.entries(Data(xml.utf8), []))
            if xml.isEmpty { #expect(try await openWord(data).isNameOnly) } else { await expectWordError(.unreadable, data) }
        }
    }
}
