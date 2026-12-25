import ContextDocuments
import ContextDomain
import Foundation
import Testing

/// The review's findings about what a page says, through the public door
/// only, so the same file also runs against older versions.
@Suite struct PDFContentTests {
    private func open(_ data: Data, _ ext: String = "pdf") async throws -> [Passage] {
        let url = try Fixtures.temp(data, ext)
        defer { try? FileManager.default.removeItem(at: url) }
        return try await DocumentRegistry.standard.adding(PDFReader(), ImageReader()).open(url).passagesForPerson
    }

    private let line = Fixtures.line

    @Test func sixtyFourPicturesAtOnceAllFinish() async throws {
        try await Fixtures.waitForVision()
        let (image, _) = try Fixtures.textImage(size: CGSize(width: 500, height: 200), lines: [
            (text: "Harbour lantern", at: CGPoint(x: 30, y: 80), fontSize: 50),
        ])
        let url = Fixtures.tempURL("many").appendingPathExtension("png")
        try Fixtures.write(image, to: url, utType: .png)
        defer { try? FileManager.default.removeItem(at: url) }
        let read = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<64 {
                group.addTask {
                    try await DocumentRegistry.standard.adding(ImageReader()).open(url).passagesForPerson
                        .contains { $0.text.contains("Harbour") }
                }
            }
            return try await group.reduce(into: 0) { $0 += $1 ? 1 : 0 }
        }
        #expect(read == 64)
    }

    /// Twenty real characters don't make a page readable.
    @Test func aScanWithARealFooterIsStillRead() async throws {
        try await Fixtures.waitForVision()
        let scan = try Fixtures.scan([(text: "Harbour lantern book", at: CGPoint(x: 150, y: 1200), fontSize: 70)])
        let found = try await open(Fixtures.rawPDF(
            [Fixtures.RawPage(Fixtures.showScan + line("Page 1 of the ledger kept by the office", 72, 40, 10, "0 g"),
                              resources: Fixtures.scanResources)], objects: [scan]))
        #expect(found.filter { $0.text.contains("Harbour lantern book") }.count == 1)
        #expect(found.filter { $0.text.contains("Page 1 of the ledger") }.count == 1, "Vision sees the footer too, but it is said once")
        #expect(found.first?.text.contains("Harbour") == true, "in the order of the page")
    }

    @Test func whatIsFilledInOrStampedOnIsAPassageWithAPlace() async throws {
        let notes = [
            "/Subtype /FreeText /Rect [72 600 300 630] /Contents (Written on top) /DA (/Helv 12 Tf 0 g)",
            "/Subtype /Widget /FT /Tx /T (name) /V (Filled in name) /Rect [72 550 300 570] /DA (/Helv 12 Tf 0 g) /F 4",
            "/Subtype /Stamp /Rect [72 480 200 520] /AP << /N 4 0 R >> /F 4",
            "/Subtype /Stamp /Name /Approved /Rect [220 480 340 520] /F 4",
            "/Subtype /Ink /Rect [300 400 400 460] /InkList [[300 400 350 460 400 400]] /C [1 0 0]",
            "/Subtype /Link /Rect [72 300 200 320] /A << /S /URI /URI (https://example.com) >>",
        ].map { "<< /Type /Annot \($0) >>" }.joined(separator: " ")
        let look = Fixtures.stream("/Type /XObject /Subtype /Form /BBox [0 0 128 40]", Data("1 0 0 rg 4 4 60 20 re f".utf8))
        let found = try await open(Fixtures.rawPDF(
            [Fixtures.RawPage(line("Harbour lanterns guide the ferry", 72, 700, 14, "0 g"), more: "/Annots [\(notes)]")], objects: [look]))
        #expect(found.map(\.text) == ["Harbour lanterns guide the ferry", "Written on top", "Filled in name", "Stamp", "Approved", "Drawing"])
        #expect(found.allSatisfy { !$0.areas.isEmpty })
        let stamp = try #require(found.first { $0.text == "Stamp" }?.areas.first)
        #expect(abs(stamp.y - (792.0 - 520) / 792) < 0.01 && abs(stamp.height - 40.0 / 792) < 0.01)
    }

    @Test func paragraphsAndColumnsAreSeparatePassages() async throws {
        let paragraphs = (0..<3).map { line("Paragraph number \($0) of this page", 72, 700 - 30 * Double($0), 14, "0 g") }.joined()
        #expect(try await open(Fixtures.rawPDF([.init(paragraphs)])).count == 3)

        let columns = (0..<6).map {
            line("The left column has row \($0)", 72, 700 - 16 * Double($0), 14, "0 g")
                + line("the right column has row \($0)", 330, 700 - 16 * Double($0), 14, "0 g")
        }.joined()
        let found = try await open(Fixtures.rawPDF([.init(columns)]))
        #expect(found.count == 2)
        #expect(!found.contains { $0.text.contains("left") && $0.text.contains("right") })
        #expect(found.first?.areas.count == 6, "one area for each line")
    }

    @Test(arguments: [
        ("invisible", "3 Tr", ""),
        ("white on white", "1 1 1 rg", ""),
        ("under a shape", "0 g", "0.8 0.9 1 rg 60 280 300 40 re f\n"),
        ("on a hidden layer", "/OC /L BDC 0 g", "EMC\n"),
    ])
    func whatNobodyCanSeeIsLeftOutAndSaidSo(_ how: String, _ before: String, _ after: String) async throws {
        let data = Fixtures.rawPDF(
            [Fixtures.RawPage(line("Harbour lanterns guide the ferry", 72, 700, 14, "0 g") + "q " + line("secret order words", 72, 295, 14, before) + after + "Q",
                              resources: "/Properties << /L 4 0 R >>")],
            objects: [Data("<< /Type /OCG /Name (L) >>".utf8)],
            catalog: "/OCProperties << /OCGs [4 0 R] /D << /OFF [4 0 R] >> >>")
        let found = try await open(data)
        #expect(!found.contains { $0.text.contains("secret") })
        let note = try #require(found.first { $0.place == "Page 1, hidden" })
        #expect(abs((note.areas.first?.y ?? 0) - (792.0 - 307) / 792) < 0.03, "the person can see where")
    }

    @Test func textUnderOnePointAndTheWhiteEndOfALineAreHidden() async throws {
        let found = try await open(Fixtures.rawPDF([.init(
            line("Harbour lanterns guide the ferry", 72, 700, 14, "0 g") + line("secret small words", 72, 600, 0.6, "0 g")
                + line("Visible start", 72, 500, 14, "0 g") + line("secret white end", 160, 500, 14, "1 1 1 rg"))]))
        #expect(!found.contains { $0.text.contains("secret") })
        #expect(found.contains { $0.text == "Visible start" })
    }

    /// The picture shows the words, so the layer is honest. Where it says
    /// something else, only the picture counts.
    @Test func theInvisibleLayerOfAScanCountsOnlyWhereItIsTrue() async throws {
        try await Fixtures.waitForVision()
        let scan = try Fixtures.scan([
            (text: "Harbour lantern book", at: CGPoint(x: 144, y: 1200), fontSize: 60),
            (text: "Ferry leaves at nine", at: CGPoint(x: 144, y: 900), fontSize: 60),
        ])
        let found = try await open(Fixtures.rawPDF([.init(
            Fixtures.showScan + line("Harbour lantern book", 72, 600, 30, "3 Tr") + line("Secret order words", 72, 450, 30, "3 Tr"),
            resources: Fixtures.scanResources)], objects: [scan]))
        #expect(found.filter { $0.text.contains("Harbour") }.count == 1)
        #expect(found.contains { $0.text.contains("Ferry leaves at nine") })
        #expect(!found.contains { $0.text.contains("Secret") })
    }

    @Test func aVeryLongPDFIsRefusedWithAReason() async throws {
        let data = Fixtures.manualPDF(pages: Array(repeating: .init(textOps: [(text: "Harbour", x: 72, y: 700, size: 14)]), count: 5_001))
        do {
            _ = try await open(data)
            Issue.record("it was read")
        } catch { #expect((error as? VisualDocumentError)?.message.contains("too long") == true) }
    }
}
