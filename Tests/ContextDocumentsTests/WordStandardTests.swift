import ContextDomain
import ContextDocuments
import Foundation
import Testing

/// What the second review raised, checked against ECMA-376 where it speaks.
@Suite struct WordStandardTests {
    /// ECMA-376 Part 1, 17.13.5.24 (moveFromRangeStart): the range is a
    /// container, and only "content within it which [is] marked as a move
    /// source" is moved. The marking is `w:moveFrom` around the run
    /// (17.13.5.22). Outside a valid container that content counts as
    /// deleted, so it stays out either way. 17.13.5.4 onwards
    /// (customXmlDelRangeStart and its kin) "only affects custom XML": the
    /// tags in the range, not the text.
    @Test func aRangeMarkDoesNotMoveTextByItself() async throws {
        let ranges = [("moveFromRange", "w:name=\"move1\""), ("customXmlDelRange", ""), ("customXmlMoveFromRange", "")]
        for (name, more) in ranges {
            let text = try await wordText(Docx.p(
                "<w:\(name)Start w:id=\"1\" \(more)/>" + Docx.r("stays") + "<w:moveFrom w:id=\"2\">\(Docx.r("SECRET"))</w:moveFrom>"
                    + "<w:\(name)End w:id=\"1\"/>" + Docx.r(" here")))
            #expect(text == "stays here", "\(name)")
        }
        #expect(try await wordText(Docx.p("<w:moveFrom w:id=\"2\">\(Docx.r("SECRET"))</w:moveFrom>" + Docx.r("shown"))) == "shown")
    }

    private func either(_ space: String) -> String {
        Docx.p("<w:r><mc:AlternateContent><mc:Choice xmlns:q=\"\(space)\" Requires=\"q\"><w:t>choice</w:t></mc:Choice>"
            + "<mc:Fallback><w:t>fallback</w:t></mc:Fallback></mc:AlternateContent></w:r>")
    }

    @Test func onlyKnownNamespacesTakeTheChoice() async throws {
        let microsoft = "http://schemas.microsoft.com/office/"
        for space in ["word/2010/wordprocessingShape", "word/2010/wordml", "drawing/2014/main"] {
            #expect(try await wordText(either(microsoft + space)) == "choice")
        }
        for space in ["http://schemas.openxmlformats.org/drawingml/2099/made-up", "http://schemas.openxmlformats.org/drawingml/made-up",
                      "http://purl.oclc.org/ooxml/drawingml/made-up", microsoft + "word/2099/made-up", microsoft + "drawing/2014/chartex",
                      "urn:chartex"] {
            #expect(try await wordText(either(space)).hasPrefix("fallback\n["), "\(space)")
        }
    }

    @Test func webHiddenTextIsShown() async throws {
        #expect(try await wordText(Docx.p(Docx.r("Contents ") + Docx.r("12", "<w:webHidden/>"))) == "Contents 12")
        let sheet = Docx.part("styles", "<w:style w:type=\"character\" w:styleId=\"S\"><w:rPr><w:webHidden/></w:rPr></w:style>")
        #expect(try await wordText(Docx.p(Docx.r("12", "<w:rStyle w:val=\"S\"/>")), [("styles.xml", sheet)]) == "12")
    }

    private func drawing(_ content: String) -> String {
        Docx.p(Docx.r("before ") + "<w:r><w:drawing><wp:inline><a:graphic><a:graphicData uri=\"u\">\(content)"
            + "</a:graphicData></a:graphic></wp:inline></w:drawing></w:r>" + Docx.r("after"))
    }
    private func shape(_ text: String, _ attributes: String = "") -> String {
        "<a:sp><a:nvSpPr><a:cNvPr id=\"1\" name=\"n\" \(attributes)/></a:nvSpPr><a:txSp><a:txBody><a:p><a:r><a:t>\(text)</a:t></a:r><a:br/><a:r><a:t>two</a:t></a:r></a:p></a:txBody></a:txSp></a:sp>"
    }

    @Test func wordsInDrawingsComeOutOrAreMentioned() async throws {
        let canvas = "<lc:lockedCanvas xmlns:lc=\"http://schemas.openxmlformats.org/drawingml/2006/lockedCanvas\">"
            + shape("one") + shape("SECRET", "hidden=\"1\"") + "</lc:lockedCanvas>"
        #expect(try await wordText(drawing(canvas)) == "one\ntwo\nbefore after")
        #expect(try await wordText(drawing(shape("loose"))).hasPrefix("before after\n[Left out:"))
        for name in ["chart", "diagram"] {
            let part = "<c:chart xmlns:c=\"http://schemas.openxmlformats.org/drawingml/2006/\(name)\"><a:t>words</a:t></c:chart>"
            #expect(try await wordText(drawing(part)).hasPrefix("before after\n[Not read:"))
        }
    }

    @Test func utf16NeedsItsMark() async throws {
        let xml = Docx.document(Docx.p(Docx.r("hello"))).replacingOccurrences(of: "UTF-8", with: "UTF-16")
        for (encoding, mark) in [(String.Encoding.utf16LittleEndian, [0xFF, 0xFE]), (.utf16BigEndian, [0xFE, 0xFF])] as [(String.Encoding, [UInt8])] {
            let bytes = try #require(xml.data(using: encoding))
            #expect(try await openWord(ZipBuilder.build(Docx.entries(Data(mark) + bytes, []))).textForAI(leaving: .nothing) == "hello")
            await expectWordError(.unreadable, ZipBuilder.build(Docx.entries(bytes, [])))
        }
    }

    @Test func attributesAreComparedByNamespace() async throws {
        func tag(_ attributes: String) -> Data { Docx.file(Docx.p("<w:bookmarkStart \(attributes)/>" + Docx.r("hello"))) }
        let many = (0..<20).map { " b\($0)=\"\"" }.joined()
        for more in ["", many] {
            for repeated in ["xmlns:p=\"urn:one\" xmlns:q=\"urn:one\" p:a=\"1\" q:a=\"2\"", "a=\"1\" a=\"2\"",
                             "xmlns:q=\"http://purl.oclc.org/ooxml/wordprocessingml/main\" w:val=\"1\" q:val=\"0\""] {
                await expectWordError(.unreadable, tag(repeated + more))
            }
            // One name in two namespaces is two attributes.
            for fine in ["xmlns:p=\"urn:one\" xmlns:q=\"urn:two\" p:a=\"1\" q:a=\"2\" a=\"3\"", "a:id=\"1\" wp:id=\"2\""] {
                #expect(try await openWord(tag(fine + more)).textForAI(leaving: .nothing) == "hello")
            }
        }
    }

    @Test func strangeSettingsDontLoseTheDocument() async throws {
        let body = Docx.p(Docx.r("hello")) + "<w:sectPr><w:headerReference w:type=\"even\" r:id=\"header1\"/></w:sectPr>"
        let header = ("header1.xml", Docx.part("hdr", Docx.p(Docx.r("SECRET even"))))
        for settings in [Docx.part("settings", "<w:evenAndOddHeaders w:val=\"\(String(repeating: "y", count: 600))\"/>"),
                         Docx.part("settings", "<w:evenAndOddHeaders w:val=\"maybe\"/>"), "<w:settings"] {
            let text = try await wordText(body, [header, ("settings.xml", settings)])
            #expect(text.hasPrefix("hello\n[Left out:") && !text.contains("SECRET"))
        }
        #expect(try await wordText(body, [header, ("settings.xml", Docx.part("settings", "<w:evenAndOddHeaders w:val=\"0\"/>"))]) == "hello")
    }

    @Test func aToggleThatContradictsItselfHidesAndIsMentioned() async throws {
        let twice = "<w:vanish/><w:vanish w:val=\"0\"/>"
        let sheet = Docx.part("styles", "<w:style w:type=\"character\" w:styleId=\"S\"><w:rPr>\(twice)</w:rPr></w:style>")
        for run in [Docx.r("SECRET", twice), Docx.r("SECRET", "<w:vanish w:val=\"0\"/><w:vanish/>"), Docx.r("SECRET", "<w:rStyle w:val=\"S\"/>")] {
            let text = try await wordText(Docx.p(Docx.r("shown") + run), [("styles.xml", sheet)])
            #expect(text.hasPrefix("shown\n[Left out:") && !text.contains("SECRET"))
        }
        #expect(try await wordText(Docx.p(Docx.r("shown") + Docx.r("SECRET", "<w:vanish/><w:specVanish/>"))) == "shown")
    }
}
