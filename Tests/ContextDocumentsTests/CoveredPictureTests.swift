import ContextDocuments
import ContextDomain
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite struct CoveredPictureTests {
    /// Fractions (top-left) covering a line drawn at `bounds` (bottom-left
    /// pixels) in an image of `size`, outset generously.
    private func areaCovering(_ bounds: CGRect, in size: CGSize, outset: CGFloat = 18) -> PassageArea {
        let rect = bounds.insetBy(dx: -outset, dy: -outset)
        return PassageArea(
            page: 1,
            x: max(0, Double(rect.minX / size.width)),
            y: max(0, Double(1 - rect.maxY / size.height)),
            width: Double(rect.width / size.width),
            height: Double(rect.height / size.height)
        )
    }

    private func ocrText(of picture: CoveredPicture, _ name: String) async throws -> String {
        let url = Fixtures.tempURL(name).appendingPathExtension(picture.mimeType == "image/png" ? "png" : "jpg")
        try picture.data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let opened = try await DocumentRegistry.standard.adding(ImageReader()).open(url)
        return opened.passagesForPerson.map(\.text).joined(separator: " ").lowercased()
    }

    @Test func coveredImageHidesTheWordFromVisionAndFromTheBytes() async throws {
        let size = CGSize(width: 1800, height: 1200)
        let (image, bounds) = try Fixtures.textImage(size: size, lines: [
            (text: "Open hallway", at: CGPoint(x: 140, y: 900), fontSize: 110),
            (text: "purple cactus", at: CGPoint(x: 140, y: 380), fontSize: 110),
        ])
        let url = Fixtures.tempURL("cover-src").appendingPathExtension("jpg")
        try Fixtures.write(
            image, to: url, utType: .jpeg,
            properties: [
                kCGImagePropertyTIFFDictionary: [
                    kCGImagePropertyTIFFImageDescription: "purple cactus in the metadata",
                ],
            ]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        let sourceBytes = try Data(contentsOf: url)
        #expect(sourceBytes.range(of: Data("purple cactus".utf8)) != nil)

        let secret = areaCovering(bounds[1], in: size)
        let covered = try CoveredPicture.image(at: url, covering: [secret], format: .png, maxLongSide: 2576)
        #expect(covered.mimeType == "image/png")
        #expect(max(covered.pixelWidth, covered.pixelHeight) <= 2576)
        #expect(covered.data.range(of: Data("purple cactus".utf8)) == nil)

        let text = try await ocrText(of: covered, "covered")
        #expect(!text.contains("purple"))
        #expect(!text.contains("cactus"))
        #expect(text.contains("open"))
    }

    @Test func coveredPDFPageHidesTheWordFromVisionAndFromTheBytes() async throws {
        let page = Fixtures.ManualPage(textOps: [
            (text: "Open hallway for guests", x: 72, y: 700, size: 22),
            (text: "purple cactus payment", x: 72, y: 600, size: 22),
        ])
        let url = Fixtures.tempURL("cover-pdf").appendingPathExtension("pdf")
        try Fixtures.manualPDF(pages: [page]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let opened = try await DocumentRegistry.standard.adding(PDFReader()).open(url)
        let secretPassage = try #require(opened.passagesForPerson.first { $0.text.contains("purple cactus") })
        let marks = LeaveOut(ids: [secretPassage.id], sourceHash: opened.file.hash)
        let areas = try opened.areasToCover(leaving: marks)
        #expect(!areas.isEmpty)
        #expect(try opened.textForAI(leaving: marks).contains("purple") == false)

        let covered = try CoveredPicture.pdfPage(at: url, page: 1, covering: areas, format: .png, maxLongSide: 1568)
        #expect(covered.mimeType == "image/png")
        #expect(max(covered.pixelWidth, covered.pixelHeight) == 1568)
        #expect(covered.data.range(of: Data("purple cactus".utf8)) == nil)

        let text = try await ocrText(of: covered, "covered-pdf")
        #expect(!text.contains("purple"))
        #expect(!text.contains("cactus"))
        #expect(text.contains("open"))
    }

    @Test func heicAndTIFFBecomePNGOrJPEG() async throws {
        let (image, _) = try Fixtures.textImage(size: CGSize(width: 900, height: 600), lines: [
            (text: "Harbour", at: CGPoint(x: 100, y: 350), fontSize: 90),
        ])
        for (ext, type) in [("heic", UTType.heic), ("tiff", UTType.tiff)] {
            let url = Fixtures.tempURL("src-\(ext)").appendingPathExtension(ext)
            try Fixtures.write(image, to: url, utType: type)
            defer { try? FileManager.default.removeItem(at: url) }
            let covered = try CoveredPicture.image(at: url, covering: [], format: .jpeg, maxLongSide: 1568)
            #expect(covered.mimeType == "image/jpeg")
            #expect(covered.data.starts(with: [0xFF, 0xD8, 0xFF]))
            #expect(max(covered.pixelWidth, covered.pixelHeight) <= 1568)
        }
    }

    @Test func longestSideIsCappedAndNeverUpscaledForImages() async throws {
        let (image, _) = try Fixtures.textImage(size: CGSize(width: 3000, height: 1000), lines: [
            (text: "Harbour", at: CGPoint(x: 100, y: 500), fontSize: 90),
        ])
        let url = Fixtures.tempURL("big").appendingPathExtension("png")
        try Fixtures.write(image, to: url, utType: .png)
        defer { try? FileManager.default.removeItem(at: url) }

        let capped = try CoveredPicture.image(at: url, covering: [], format: .png, maxLongSide: 1568)
        #expect(max(capped.pixelWidth, capped.pixelHeight) == 1568)
        let natural = try CoveredPicture.image(at: url, covering: [], format: .png, maxLongSide: 2576)
        // 3000 > 2576 is capped; a second call at the natural size keeps it.
        #expect(max(natural.pixelWidth, natural.pixelHeight) == 2576)
        let small = try CoveredPicture.image(at: url, covering: [], format: .png, maxLongSide: 4000)
        #expect(max(small.pixelWidth, small.pixelHeight) == 3000)
    }

    @Test func unknownOrUnplaceableAreasThrow() async throws {
        let (image, _) = try Fixtures.textImage(size: CGSize(width: 600, height: 400), lines: [])
        let url = Fixtures.tempURL("plain").appendingPathExtension("png")
        try Fixtures.write(image, to: url, utType: .png)
        defer { try? FileManager.default.removeItem(at: url) }

        // Wrong page for an image.
        #expect(throws: DocumentError.cannotCoverPicture) {
            _ = try CoveredPicture.image(
                at: url,
                covering: [PassageArea(page: 2, x: 0.1, y: 0.1, width: 0.2, height: 0.1)],
                format: .png, maxLongSide: 1568
            )
        }
        // Off the page.
        #expect(throws: DocumentError.cannotCoverPicture) {
            _ = try CoveredPicture.image(
                at: url,
                covering: [PassageArea(page: 1, x: 0.9, y: 0.1, width: 0.2, height: 0.1)],
                format: .png, maxLongSide: 1568
            )
        }
        // Empty area.
        #expect(throws: DocumentError.cannotCoverPicture) {
            _ = try CoveredPicture.image(
                at: url,
                covering: [PassageArea(page: 1, x: 0.1, y: 0.1, width: 0, height: 0.1)],
                format: .png, maxLongSide: 1568
            )
        }

        // A PDF area naming another page cannot be painted on this one.
        let pdfURL = Fixtures.tempURL("plain").appendingPathExtension("pdf")
        try Fixtures.manualPDF(pages: [Fixtures.ManualPage(textOps: [
            (text: "Harbour lanterns guide the ferry home", x: 72, y: 700, size: 18),
        ])]).write(to: pdfURL)
        defer { try? FileManager.default.removeItem(at: pdfURL) }
        #expect(throws: DocumentError.cannotCoverPicture) {
            _ = try CoveredPicture.pdfPage(
                at: pdfURL, page: 1,
                covering: [PassageArea(page: 9, x: 0.1, y: 0.1, width: 0.2, height: 0.1)],
                format: .png, maxLongSide: 1568
            )
        }
    }
}
