@testable import ContextDocuments
import ContextDomain
import Foundation
import PDFKit
import Testing

@Suite struct PDFReaderTests {
    private func tempPDF(_ data: Data, _ name: String) throws -> URL {
        let url = Fixtures.tempURL(name).appendingPathExtension("pdf")
        try data.write(to: url)
        return url
    }

    private var normalPage: Fixtures.ManualPage {
        Fixtures.ManualPage(textOps: [
            (text: "Harbour lanterns guide the ferry home", x: 72, y: 700, size: 18),
            (text: "and the signal fires burn through fog", x: 72, y: 676, size: 18),
        ])
    }

    @Test func normalPageNeverReachesVisionAndIdsAreStable() async throws {
        let data = Fixtures.manualPDF(pages: [normalPage])
        let counter = CountingRecognizer()
        _ = try Fixtures.read(data, recognizer: counter)
        #expect(counter.calls == 0)

        let url = try tempPDF(data, "normal")
        defer { try? FileManager.default.removeItem(at: url) }
        let registry = DocumentRegistry.standard.adding(PDFReader())
        let first = try await registry.open(url)
        let second = try await registry.open(url)
        #expect(first.passagesForPerson.map { $0.id } == second.passagesForPerson.map { $0.id })
        #expect(first.passagesForPerson.first?.id == "p1#1")
        #expect(first.passagesForPerson.first?.place == "Page 1")
        #expect(first.passagesForPerson.first?.text.contains("Harbour lanterns") == true)
        #expect(first.passagesForPerson.first?.areas.isEmpty == false)
    }

    /// Text from right to left keeps its lines, and "ffi" as one character
    /// can be searched for.
    @Test func otherScriptsAndJoinedLettersReadAsALine() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        for (index, (text, font)) in [("The first office file", "Hoefler Text"), ("שלום עולם מהנמל", "Arial Hebrew"), ("مرحبا بالعالم من الميناء", "Geeza Pro")].enumerated() {
            let line = NSAttributedString(string: text, attributes: [.font: try #require(NSFont(name: font, size: 22)), .ligature: 2])
            context.textPosition = CGPoint(x: 72, y: 700 - 70 * index)
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
        }
        context.endPDFPage()
        context.closePDF()
        #expect(try Fixtures.read(data as Data).map(\.text) == ["The first office file", "שלום עולם מהנמל", "مرحبا بالعالم من الميناء"])
    }

    @Test func fileBytesAndDatesUnchanged() async throws {
        let url = try tempPDF(Fixtures.manualPDF(pages: [normalPage]), "unchanged")
        defer { try? FileManager.default.removeItem(at: url) }
        let before = try Fixtures.snapshot(url)

        _ = try await DocumentRegistry.standard.adding(PDFReader()).open(url)

        let after = try Fixtures.snapshot(url)
        #expect(after.bytes == before.bytes)
        #expect(after.modified == before.modified)
    }

    @Test func scannedPageGoesThroughVisionExactlyOnce() async throws {
        let counter = CountingRecognizer(blocks: [
            RecognizedBlock(text: "canned scan words", x: 0.1, y: 0.2, width: 0.5, height: 0.05),
        ])
        let scan = try Fixtures.scan([(text: "Harbour lantern", at: CGPoint(x: 120, y: 1250), fontSize: 90)])
        let page = Fixtures.RawPage(Fixtures.showScan, resources: Fixtures.scanResources)
        let passages = try Fixtures.read(Fixtures.rawPDF([page], objects: [scan]), recognizer: counter)
        #expect(counter.calls == 1)
        #expect(passages.first?.text == "canned scan words")
        #expect(passages.first?.id == "r1#1")
        #expect(passages.first?.areas.first?.page == 1)
    }

    @Test func scannedPageGivesReadableTextWithRealVision() async throws {
        try await Fixtures.waitForVision()
        let url = try tempPDF(Fixtures.rawPDF(
            [Fixtures.RawPage(Fixtures.showScan, resources: Fixtures.scanResources)],
            objects: [Fixtures.scan([
                (text: "Harbour lantern", at: CGPoint(x: 120, y: 1250), fontSize: 90),
                (text: "signal fires", at: CGPoint(x: 120, y: 1020), fontSize: 90),
            ])]), "scan")
        defer { try? FileManager.default.removeItem(at: url) }

        let opened = try await DocumentRegistry.standard.adding(PDFReader()).open(url)
        let text = opened.passagesForPerson.map(\.text).joined(separator: " ").lowercased()
        #expect(text.contains("harbour lantern"))
        #expect(text.contains("signal"))
        #expect(opened.passagesForPerson.allSatisfy { !$0.areas.isEmpty })
    }

    @Test func rotatedAndCroppedPageAreasLandOnTheRightWords() async throws {
        try await Fixtures.waitForVision()
        // Crop [40 40 572 752], rotation 90: displayed page is 712x532.
        // AlphaWord sits inside the crop; OutsideWord is above it.
        let page = Fixtures.ManualPage(
            textOps: [
                (text: "AlphaWord", x: 100, y: 700, size: 24),
                (text: "BetaWord", x: 100, y: 640, size: 24),
                (text: "OutsideWord", x: 100, y: 772, size: 24),
            ],
            mediaBox: "[0 0 612 792]",
            cropBox: "[40 40 572 752]",
            rotate: 90
        )
        let url = try tempPDF(Fixtures.manualPDF(pages: [page]), "rotated")
        defer { try? FileManager.default.removeItem(at: url) }

        let opened = try await DocumentRegistry.standard.adding(PDFReader()).open(url)
        let passages = opened.passagesForPerson
        let alpha = passages.first { $0.text.contains("AlphaWord") }
        let beta = passages.first { $0.text.contains("BetaWord") }
        #expect(alpha != nil)
        #expect(beta != nil)
        #expect(passages.contains { $0.text.contains("OutsideWord") } == false)

        let rendered = try Fixtures.renderedPage(at: url, page: 1, pixelWidth: 712, pixelHeight: 532)
        let probe = try Fixtures.darkPixels(rendered)
        for passage in [alpha, beta] {
            let area = try #require(passage?.areas.first)
            let rect = CGRect(
                x: area.x * 712, y: area.y * 532,
                width: area.width * 712, height: area.height * 532
            )
            let inside = Fixtures.darkCount(in: rect, of: probe)
            #expect(inside > 300)
            let centroid = try #require(Fixtures.darkCentroid(in: rect, of: probe))
            // Rotation 90 puts page-space "up" on the displayed right.
            #expect(centroid.x > 712 * 0.72)
        }
        // Alpha is the higher line on the page, so further right once turned.
        let alphaCentroid = Fixtures.darkCentroid(
            in: CGRect(
                x: (alpha?.areas.first?.x ?? 0) * 712, y: (alpha?.areas.first?.y ?? 0) * 532,
                width: (alpha?.areas.first?.width ?? 0) * 712, height: (alpha?.areas.first?.height ?? 0) * 532
            ),
            of: probe
        )
        let betaCentroid = Fixtures.darkCentroid(
            in: CGRect(
                x: (beta?.areas.first?.x ?? 0) * 712, y: (beta?.areas.first?.y ?? 0) * 532,
                width: (beta?.areas.first?.width ?? 0) * 712, height: (beta?.areas.first?.height ?? 0) * 532
            ),
            of: probe
        )
        if let alphaCentroid, let betaCentroid {
            #expect(alphaCentroid.x > betaCentroid.x)
        }
    }

    @Test func lockedPDFIsATypedOutcome() async throws {
        var page = normalPage
        page.textOps = [(text: "Harbour lanterns guide the ferry home", x: 72, y: 700, size: 18)]
        let url = try tempPDF(Fixtures.manualPDF(pages: [page], encrypt: true), "locked")
        defer { try? FileManager.default.removeItem(at: url) }

        await #expect(throws: VisualDocumentError.lockedPDF) {
            _ = try await DocumentRegistry.standard.adding(PDFReader()).open(url)
        }
    }

    @Test func damagedAndEmptyFilesGiveTypedErrors() async throws {
        let damaged = try tempPDF(Data("%PDF-1.4\nthis is not a pdf\n".utf8), "damaged")
        defer { try? FileManager.default.removeItem(at: damaged) }
        await #expect(throws: VisualDocumentError.damaged) {
            _ = try await DocumentRegistry.standard.adding(PDFReader()).open(damaged)
        }

        let empty = try tempPDF(Data(), "empty")
        defer { try? FileManager.default.removeItem(at: empty) }
        // An empty file recognises as `unknown`, so call the reader directly.
        let file = try DocumentFile(reading: empty)
        await #expect(throws: VisualDocumentError.empty) {
            _ = try await PDFReader().passages(of: file)
        }
    }

    @Test func fiveHundredPagesReadWithoutUnboundedMemory() async throws {
        let page = Fixtures.ManualPage(textOps: [
            (text: "Harbour lanterns guide the ferry home tonight", x: 72, y: 700, size: 18),
        ])
        let data = Fixtures.manualPDF(pages: Array(repeating: page, count: 500))
        let url = try tempPDF(data, "many")
        defer { try? FileManager.default.removeItem(at: url) }

        // Five hundred drawings are 6 GB. The limit is on the helper, so what
        // other tests do here at the same time doesn't count.
        var limits = ReaderHelper.Limits()
        limits.memory = 400 * 1_048_576
        let opened = try await DocumentRegistry.standard.adding(PDFReader(helper: ReaderHelper(limits: limits))).open(url)

        #expect(opened.passagesForPerson.count == 500)
        #expect(opened.passagesForPerson.last?.id == "p500#1")
    }
}
