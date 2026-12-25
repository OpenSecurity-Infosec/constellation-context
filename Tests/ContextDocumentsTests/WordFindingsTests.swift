import ContextDomain
import ContextDocuments
import Foundation
import Testing

/// One test, at least, for each thing the first review of this reader found.
/// They use the public interface only, so they also run on the old code.
@Suite struct WordHiddenTextTests {
    private func styles(_ body: String) -> (String, String) { ("styles.xml", Docx.part("styles", body)) }
    private func style(_ id: String, _ kind: String, _ content: String, base: String? = nil, attributes: String = "") -> String {
        "<w:style w:type=\"\(kind)\" w:styleId=\"\(id)\" \(attributes)>"
            + (base.map { "<w:basedOn w:val=\"\($0)\"/>" } ?? "") + "\(content)</w:style>"
    }
    private let vanish = "<w:rPr><w:vanish/></w:rPr>"

    @Test func aCharacterStyleItsParentsAndLoopsHide() async throws {
        let sheet = styles(style("Base", "character", vanish) + style("Middle", "character", "", base: "Base")
            + style("Child", "character", "", base: "Middle") + style("Back", "character", "<w:rPr><w:vanish w:val=\"0\"/></w:rPr>", base: "Base")
            + style("LoopA", "character", "", base: "LoopB") + style("LoopB", "character", vanish, base: "LoopA")
            + style("LoopC", "character", "", base: "LoopD") + style("LoopD", "character", "", base: "LoopC"))
        func run(_ style: String, _ more: String = "") -> String { Docx.p(Docx.r("[\(style)\(more.isEmpty ? "" : "+")]", "<w:rStyle w:val=\"\(style)\"/>\(more)")) }
        let text = try await wordText(
            Docx.p(Docx.r("plain")) + run("Base") + run("Middle") + run("Child") + run("CHILD") + run("LoopA") + run("LoopB")
                + run("Back") + run("LoopC") + run("Unknown") + run("Child", "<w:vanish w:val=\"0\"/>"), [sheet])
        // The loop that hides is a doubt, so the file mentions it.
        #expect(text.hasPrefix("plain\n[Back]\n[LoopC]\n[Unknown]\n[Child+]\n[Left out:"))
    }

    @Test func aParagraphStyleHides() async throws {
        let sheet = styles(style("Quiet", "paragraph", vanish) + style("Quieter", "paragraph", "", base: "Quiet"))
        let text = try await wordText(
            "<w:p><w:pPr><w:pStyle w:val=\"Quieter\"/></w:pPr>\(Docx.r("SECRET"))\(Docx.r("shown", "<w:vanish w:val=\"0\"/>"))</w:p>", [sheet])
        #expect(text == "shown")
    }

    @Test func theDefaultStyleAndDocumentDefaultsHide() async throws {
        let body = Docx.p(Docx.r("SECRET")) + Docx.p(Docx.r("shown", "<w:vanish w:val=\"off\"/>"))
        for sheet in ["<w:docDefaults><w:rPrDefault>\(vanish)</w:rPrDefault></w:docDefaults>",
                      style("Normal", "paragraph", vanish, attributes: "w:default=\"1\"")] {
            #expect(try await wordText(body, [styles(sheet)]) == "shown")
        }
    }

    @Test func aTableStyleHides() async throws {
        let sheet = styles(style("T", "table", "<w:tblStylePr w:type=\"firstRow\">\(vanish)</w:tblStylePr>"))
        let text = try await wordText(
            "<w:tbl><w:tblPr><w:tblStyle w:val=\"T\"/></w:tblPr><w:tr><w:tc>\(Docx.p(Docx.r("SECRET")))</w:tc></w:tr></w:tbl>"
                + Docx.p(Docx.r("after")), [sheet])
        #expect(text == "after")
    }

    @Test func unreadableStylesFailTheFile() async throws {
        for bad in ["<w:styles", "<w:styles xmlns:w=\"urn:made-up\"/>", Docx.part("styles", "&made;<w:x a=\"&made;\"/>") + "<"] {
            await expectWordError(.unreadable, Docx.file(Docx.p(Docx.r("SECRET")), [("styles.xml", bad)]))
        }
        // Named in the relationships, but not in the file.
        var entries = Docx.entries(Data(Docx.document(Docx.p(Docx.r("SECRET"))).utf8), [("styles.xml", Data("x".utf8))])
        entries.removeLast()
        await expectWordError(.unreadable, ZipBuilder.build(entries))
    }

    /// Word finds the style sheet by relationship, whatever its name.
    @Test func theStylesTheFileNamesAreUsed() async throws {
        let sheet = Docx.part("styles", style("S", "character", vanish))
        var entries = Docx.entries(
            Data(Docx.document(Docx.p(Docx.r("shown") + Docx.r("SECRET", "<w:rStyle w:val=\"S\"/>"))).utf8),
            [("styles.xml", Data(Docx.part("styles", "").utf8))])
        entries[2].data = Docx.relationships([("a", "styles", "real/look.xml")])
        entries.append(.init(name: "word/real/look.xml", data: Data(sheet.utf8)))
        #expect(try await openWord(ZipBuilder.build(entries)).textForAI(leaving: .nothing) == "shown")
    }

    @Test func deletedFieldCodeStaysOut() async throws {
        let deleted = "<w:del><w:r><w:delInstrText>SECRET</w:delInstrText></w:r></w:del><w:r><w:delInstrText>SECRET</w:delInstrText></w:r>"
        let text = try await wordText(
            Docx.p(Docx.r("shown") + deleted + "<w:r><w:footnoteReference w:id=\"1\"/></w:r>"),
            [("footnotes.xml", Docx.part("footnotes", "<w:footnote w:id=\"1\">\(Docx.p(Docx.r("note") + deleted))</w:footnote>"))])
        #expect(!text.contains("SECRET"))
        #expect(text.contains("shown") && text.contains("note"))
    }

    @Test func deletedRowsAndCellsStayOut() async throws {
        func cell(_ text: String, _ properties: String = "") -> String {
            "<w:tc><w:tcPr>\(properties)</w:tcPr>\(Docx.p(Docx.r(text)))</w:tc>"
        }
        let text = try await wordText("""
        <w:tbl><w:tr>\(cell("Port"))\(cell("SECRET", "<w:cellDel w:id=\"1\"/>"))\(cell("Tide"))</w:tr>\
        <w:tr><w:trPr><w:del w:id="2"/></w:trPr>\(cell("SECRET"))</w:tr>\
        <w:tr><w:trPr><w:ins w:id="3"/></w:trPr>\(cell("Marlow"))\(cell("low"))</w:tr></w:tbl>
        """)
        #expect(text == "Port | Tide\nMarlow | low")
    }

    @Test func aTextBoxInAHiddenRunStaysOut() async throws {
        let box = Docx.textBox(Docx.p(Docx.r("SECRET")))
        let text = try await wordText(
            Docx.p("<w:r><w:rPr><w:vanish/></w:rPr>\(box)</w:r>" + Docx.r("shown"))
                + Docx.p("<w:r>\(box.replacingOccurrences(of: "name=\"a\"", with: "name=\"a\" hidden=\"1\""))</w:r>")
                + Docx.p("<w:r><w:pict><v:shape style=\"width:1pt; visibility: hidden\"><v:textbox><w:txbxContent>"
                    + "\(Docx.p(Docx.r("SECRET")))</w:txbxContent></v:textbox></v:shape></w:pict></w:r>"))
        #expect(text == "shown")
    }

    @Test func onlyTheResultOfTheOutermostFieldCounts() async throws {
        // IF { MERGEFIELD Salary } > 50000 "yes" "no", with old results inside.
        let nested = Docx.mark("begin") + Docx.code(" IF ") + Docx.mark("begin") + Docx.code("MERGEFIELD Salary")
            + Docx.mark("separate") + Docx.r("SECRET 90000") + Docx.mark("end") + Docx.code("&gt; 50000")
            + Docx.mark("separate") + Docx.r("Band A") + Docx.mark("end")
        let link = Docx.mark("begin") + Docx.code("TOC") + Docx.mark("separate") + Docx.mark("begin") + Docx.code("HYPERLINK")
            + Docx.mark("separate") + Docx.r("Chapter") + Docx.mark("end") + Docx.mark("end")
        let simple = "<w:fldSimple w:instr=\"SECRETCODE\">\(Docx.r("simple"))</w:fldSimple>"
        let silent = Docx.mark("begin") + Docx.code("SE") + Docx.code("T pay") + Docx.mark("separate") + Docx.r("SECRET") + Docx.mark("end")
            + "<w:fldSimple w:instr=\"XE x\">\(Docx.r("SECRET"))</w:fldSimple>"
        #expect(try await wordText(Docx.p(nested + Docx.r(".") + link + Docx.r(".") + simple + silent)) == "Band A.Chapter.simple")
        // Over several paragraphs, and never closed.
        let open = try await wordText(Docx.p(Docx.r("before") + Docx.mark("begin")) + Docx.p(Docx.r("SECRET")))
        #expect(open.hasPrefix("before\n[Left out:") && !open.contains("SECRET"))
    }

    /// Two ways to pretend that code is a result.
    @Test func fieldMarksThatDontCountAreIgnored() async throws {
        let deleted = Docx.p(Docx.mark("begin") + "<w:del>\(Docx.mark("separate"))</w:del>" + Docx.r("SECRET") + Docx.mark("end") + Docx.r("shown"))
        let boxed = Docx.p(Docx.mark("begin") + "<w:r>\(Docx.textBox(Docx.p(Docx.mark("separate") + Docx.mark("end"))))</w:r>"
            + Docx.r("SECRET") + Docx.mark("end") + Docx.r("shown"))
        #expect(try await wordText(deleted + boxed) == "shown\nshown")
    }

    @Test func onlyHeadersASectionShowsAreRead() async throws {
        func reference(_ type: String, _ id: String) -> String { "<w:headerReference w:type=\"\(type)\" r:id=\"\(id)\"/>" }
        func header(_ number: Int, _ text: String) -> (String, String) { ("header\(number).xml", Docx.part("hdr", Docx.p(Docx.r(text)))) }
        let parts = [header(1, "SECRET unused"), header(2, "SECRET first"), header(3, "SECRET even"), header(4, "Running title")]
        let references = reference("first", "header2") + reference("even", "header3") + reference("default", "header4")
        let body = Docx.p(Docx.r("body")) + "<w:sectPr>\(references)</w:sectPr>"
        #expect(try await wordText(body, parts) == "body\nRunning title")
        // Turned on, by the section and by the settings.
        let all = try await wordText(
            body.replacingOccurrences(of: "</w:sectPr>", with: "<w:titlePg/></w:sectPr>"),
            parts + [("settings.xml", Docx.part("settings", "<w:evenAndOddHeaders/>"))])
        #expect(all == "body\nSECRET first\nRunning title\nSECRET even")
        // A later section with a first page takes the one named before it.
        let later = try await wordText(
            "<w:p><w:pPr><w:sectPr>\(references)</w:sectPr></w:pPr>\(Docx.r("one"))</w:p><w:sectPr><w:titlePg/></w:sectPr>", parts)
        #expect(later == "one\nRunning title\nSECRET first")
    }

    @Test func aDecoyDocumentOpensAsOther() async throws {
        var entries = Docx.entries(Data(Docx.document(Docx.p(Docx.r("SECRET decoy"))).utf8), [], main: "word/real.xml")
        entries.append(.init(name: "word/real.xml", data: Data(Docx.document(Docx.p(Docx.r("real"))).utf8)))
        let renamed = entries.map { entry in
            var entry = entry
            if entry.name == "_rels/.rels" { entry.name = "_Rels/.RELS" }
            return entry
        }
        for list in [entries, renamed] {
            let opened = try await openWord(ZipBuilder.build(list))
            #expect(opened.file.kind == .other && opened.isNameOnly)
        }
    }

    @Test func aPlaceNeverQuotesTheFile() async throws {
        let body = "<w:p><w:pPr><w:pStyle w:val=\"Heading1\"/></w:pPr>\(Docx.r("SECRET merger"))</w:p>\(Docx.p(Docx.r("one")))"
            + "<w:tbl><w:tr><w:tc>\(Docx.p(Docx.r("two")))</w:tc></w:tr></w:tbl>"
        let opened = try await openWord(Docx.file(body))
        let kept = try opened.passagesForAI(leaving: LeaveOut(ids: ["w1#1"], sourceHash: opened.file.hash))
        #expect(kept.map(\.text) == ["one", "two"])
        #expect(kept.map(\.place) == ["Section 1, paragraph 1", "Section 1, table 1, row 1"])
    }

    // MARK: Found while repairing

    @Test func textWordNeverShowsIsLeftOutAndSaidSo() async throws {
        let cases = [
            // Another namespace, which Word passes over.
            "<x:p><x:r><x:t>SECRET</x:t></x:r></x:p>", Docx.p("<x:r><x:t>SECRET</x:t></x:r>"), Docx.p("<w:made><w:t>SECRET</w:t></w:made>"),
            // Text of a cell that is merged into the one above.
            "<w:tbl><w:tr><w:tc><w:tcPr><w:vMerge/></w:tcPr>\(Docx.p(Docx.r("SECRET")))</w:tc></w:tr></w:tbl>",
            // Text that isn't in a run.
            Docx.p("<w:t>SECRET</w:t>"),
            // A math phantom.
            Docx.p("<m:oMath><m:phant><m:e><m:r><m:t>SECRET</m:t></m:r></m:e></m:phant></m:oMath>"),
        ]
        for body in cases {
            let opened = try await openWord(Docx.file(body + Docx.p(Docx.r("shown"))))
            #expect(opened.passagesForPerson.count == 2, "\(body)")
            #expect(opened.passagesForPerson.first?.text == "shown", "\(body)")
            #expect(opened.passagesForPerson.last?.id == "n1#1" && opened.passagesForPerson.last?.text.hasPrefix("[Left out:") == true)
        }
    }

    @Test func deletedMathStaysOut() async throws {
        let math = "<m:oMath><m:r><w:del w:id=\"1\"><w:rPr/></w:del><m:t>SECRET</m:t></m:r><m:r><w:rPr><w:vanish/></w:rPr><m:t>SECRET</m:t></m:r>"
            + "<m:r><m:rPr/><w:rPr/><m:t>x+1</m:t></m:r></m:oMath>"
        #expect(try await wordText(Docx.p(math)) == "x+1")
    }

    /// Properties after the text they hide, or wrapped so they look absent.
    @Test func misplacedPropertiesFailTheFile() async throws {
        for body in [
            Docx.p("<w:r><w:t>SECRET</w:t><w:rPr><w:vanish/></w:rPr></w:r>"),
            Docx.p("<w:r><mc:AlternateContent><mc:Choice Requires=\"wps\"><w:rPr><w:vanish/></w:rPr></mc:Choice></mc:AlternateContent><w:t>SECRET</w:t></w:r>"),
            Docx.p("<w:r><w:rPr><x:any><w:vanish/></x:any></w:rPr><w:t>SECRET</w:t></w:r>"),
            "<w:tbl><w:tr><w:tc>\(Docx.p(Docx.r("SECRET")))</w:tc><w:trPr><w:del/></w:trPr></w:tr></w:tbl>",
        ] { await expectWordError(.unreadable, Docx.file(body)) }
    }

    @Test func aDeletedNoteStaysOut() async throws {
        let note = ("footnotes.xml", Docx.part("footnotes", "<w:footnote w:id=\"1\">\(Docx.p(Docx.r("SECRET")))</w:footnote>"))
        let text = try await wordText(Docx.p(Docx.r("shown") + "<w:del><w:r><w:footnoteReference w:id=\"1\"/></w:r></w:del>"), [note])
        #expect(text == "shown")
    }
}

@Suite struct WordVisibleTextTests {
    @Test func offValuesAndOldValuesDontHide() async throws {
        for value in ["0", "false", "off"] {
            #expect(try await wordText(Docx.p(Docx.r("shown", "<w:vanish w:val=\"\(value)\"/>"))) == "shown")
        }
        #expect(try await wordText(Docx.p(Docx.r("shown", "<w:rPrChange w:id=\"1\"><w:rPr><w:vanish/></w:rPr></w:rPrChange>"))) == "shown")
        for value in ["1", "true", "on", "made-up"] {
            #expect(try await wordText(Docx.p(Docx.r("SECRET", "<w:vanish w:val=\"\(value)\"/>") + Docx.r("shown"))) == "shown")
        }
    }

    @Test func aTextBoxComesOnce() async throws {
        let box = Docx.p(Docx.r("boxed"))
        let run = "<w:r><mc:AlternateContent><mc:Choice Requires=\"wps\">\(Docx.textBox(box))</mc:Choice><mc:Fallback><w:pict><v:shape>"
            + "<v:textbox><w:txbxContent>\(box)</w:txbxContent></v:textbox></v:shape></w:pict></mc:Fallback></mc:AlternateContent></w:r>"
        #expect(try await wordText(Docx.p(Docx.r("a ") + run + Docx.r("b"))) == "boxed\na b")
        // Nothing we know: the fallback, and a word about it.
        let text = try await wordText(Docx.p(run.replacingOccurrences(of: "\"wps\"", with: "\"x\"")))
        #expect(text.hasPrefix("boxed\n[Left out:"))
    }

    @Test func onlyTextElementsAreText() async throws {
        let body = """
        <w:p>
            <w:r><w:fldChar w:fldCharType="begin"><w:fldData>QUJDREVG</w:fldData></w:fldChar></w:r>\(Docx.mark("end"))
            \(Docx.r("one"))
            <w:r><w:drawing><wp:anchor><wp:positionH><wp:posOffset>914400</wp:posOffset></wp:positionH></wp:anchor></w:drawing></w:r>
            <m:oMath><m:r><m:t>+x</m:t></m:r></m:oMath>
        </w:p>
        """
        #expect(try await wordText(body) == "one+x")
    }

    @Test func aHeaderKeepsTheWordsAroundATextBox() async throws {
        let header = Docx.p(Docx.r("before ") + "<w:r>\(Docx.textBox(Docx.p(Docx.r("boxed"))))</w:r>" + Docx.r("after"))
        let text = try await wordText(
            "<w:sectPr><w:headerReference w:type=\"default\" r:id=\"header1\"/></w:sectPr>", [("header1.xml", Docx.part("hdr", header))])
        #expect(text == "boxed\nbefore after")
    }

    @Test func manyHeadersAreNormalAndInOrder() async throws {
        let numbers = Array(1...30)
        let parts = numbers.map { ("header\($0).xml", Docx.part("hdr", Docx.p(Docx.r("Part \($0)")))) }
        let body = numbers.map {
            "<w:p><w:pPr><w:sectPr><w:headerReference w:type=\"default\" r:id=\"header\($0)\"/></w:sectPr></w:pPr></w:p>"
        }.joined()
        let passages = try await openWord(Docx.file(body, parts)).passagesForPerson
        #expect(passages.map(\.text) == numbers.map { "Part \($0)" })
        #expect(passages.map(\.place) == numbers.map { "Header \($0)" })
    }

    @Test func specialCharactersComeThrough() async throws {
        func sym(_ font: String, _ code: String) -> String { "<w:sym w:font=\"\(font)\" w:char=\"\(code)\"/>" }
        let run = "<w:r><w:t>co</w:t><w:noBreakHyphen/><w:t>op</w:t><w:ptab/><w:t>re</w:t><w:softHyphen/><w:t>turn</w:t>"
            + sym("Wingdings", "F0FC") + sym("Symbol", "F061") + sym("Arial", "00E9") + sym("Webdings", "F021") + "</w:r>"
        #expect(try await wordText(Docx.p(run)) == "co-op\treturn✓αé[symbol]")
    }

    @Test func listZeroIsNoListAndEndnotesAreEndnotes() async throws {
        let body = "<w:p><w:pPr><w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"0\"/></w:numPr></w:pPr>\(Docx.r("plain"))"
            + "<w:r><w:endnoteReference w:id=\"7\"/></w:r></w:p>"
        let text = try await wordText(
            body, [("endnotes.xml", Docx.part("endnotes", "<w:endnote w:id=\"7\">\(Docx.p(Docx.r("source")))</w:endnote>"))])
        #expect(text == "plain [endnote 1]\n[endnote 1] source")
    }

    @Test func somethingUnreadIsMentioned() async throws {
        let chart = "<w:r><w:drawing><wp:inline><a:graphic><a:graphicData uri=\"u\"><c:chart xmlns:c=\"http://schemas.openxmlformats.org/drawingml/2006/chart\"/></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>"
        for body in ["<w:altChunk r:id=\"chunk\"/>", Docx.p(chart)] {
            #expect(try await wordText(Docx.p(Docx.r("shown")) + body).hasPrefix("shown\n[Not read:"))
        }
    }
}

@Suite struct WordIntegrityTests {
    private func utf16(_ text: String) -> Data { Data([0xFF, 0xFE]) + (text.data(using: .utf16LittleEndian) ?? Data()) }

    @Test func aDocumentTypeIsRefusedInAnyEncoding() async throws {
        let plain = Docx.document(Docx.p(Docx.r("hello"))).replacingOccurrences(of: "UTF-8", with: "UTF-16")
        #expect(try await openWord(ZipBuilder.build(Docx.entries(utf16(plain), []))).textForAI(leaving: .nothing) == "hello")
        let hostile = plain.replacingOccurrences(of: "?><w:", with: "?><!DOCTYPE d [<!ENTITY e \"expanded\">]><w:")
            .replacingOccurrences(of: "hello", with: "&e;")
        let big = Data([0xFE, 0xFF]) + (hostile.data(using: .utf16BigEndian) ?? Data())
        for data in [Data(hostile.replacingOccurrences(of: "UTF-16", with: "UTF-8").utf8), utf16(hostile), big, big.dropFirst(2)] {
            await expectWordError(.unreadable, ZipBuilder.build(Docx.entries(Data(data), [])))
        }
        // Without an entity in use, too.
        await expectWordError(.unreadable, ZipBuilder.build(Docx.entries(utf16(hostile.replacingOccurrences(of: "&e;", with: "x")), [])))
    }

    @Test func aChangedByteIsNoticed() async throws {
        for method in [0, 8] {
            var entries = Docx.entries(Data(Docx.document(Docx.p(Docx.r("pay 900"))).utf8), [])
            entries[3].method = method
            entries[3].declaredChecksum = ZipBuilder.checksum(Data(Docx.document(Docx.p(Docx.r("pay 100"))).utf8))
            await expectWordError(.unreadable, ZipBuilder.build(entries))
        }
    }

    @Test func contextReadsWord() async throws {
        let folder = try WordFolder()
        let opened = try await DocumentRegistry.context.open(folder.add("a.docx", Docx.file(Docx.p(Docx.r("hello")))))
        #expect(!opened.isNameOnly)
    }
}
