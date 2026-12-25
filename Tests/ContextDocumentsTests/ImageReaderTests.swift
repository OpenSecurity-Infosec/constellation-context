@testable import ContextDocuments
import ContextDomain
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite struct ImageReaderTests {
    private func pngURL(_ image: CGImage, _ name: String) throws -> URL {
        let url = Fixtures.tempURL(name).appendingPathExtension("png")
        try Fixtures.write(image, to: url, utType: .png)
        return url
    }

    @Test func imageTextIsReadInBlocksWithAreas() async throws {
        try await Fixtures.waitForVision()
        let (image, _) = try Fixtures.textImage(size: CGSize(width: 1600, height: 1100), lines: [
            (text: "Harbour lantern", at: CGPoint(x: 120, y: 850), fontSize: 110),
            (text: "signal fires", at: CGPoint(x: 120, y: 620), fontSize: 110),
        ])
        let url = try pngURL(image, "photo")
        defer { try? FileManager.default.removeItem(at: url) }
        let before = try Fixtures.snapshot(url)

        let opened = try await DocumentRegistry.standard.adding(ImageReader()).open(url)
        let text = opened.passagesForPerson.map(\.text).joined(separator: " ").lowercased()
        #expect(text.contains("harbour lantern"))
        #expect(opened.passagesForPerson.first?.id == "i1#1")
        #expect(opened.passagesForPerson.first?.place == "Image")
        #expect(opened.passagesForPerson.allSatisfy { !$0.areas.isEmpty })

        let after = try Fixtures.snapshot(url)
        #expect(after.bytes == before.bytes)
        #expect(after.modified == before.modified)

        // Same ids on a second read of the unchanged file.
        let again = try await DocumentRegistry.standard.adding(ImageReader()).open(url)
        #expect(again.passagesForPerson.map { $0.id } == opened.passagesForPerson.map { $0.id })
    }

    @Test func countingRecognizerSeesPresentedSizeForRotatedImage() async throws {
        // Stored landscape with EXIF orientation 6 (rotate 90 CW to show):
        // the recogniser must receive the presented, portrait picture.
        let (image, _) = try Fixtures.textImage(size: CGSize(width: 1600, height: 1000), lines: [
            (text: "Sideways", at: CGPoint(x: 200, y: 500), fontSize: 110),
        ])
        let url = Fixtures.tempURL("rotated").appendingPathExtension("jpg")
        try Fixtures.write(
            image, to: url, utType: .jpeg,
            properties: [kCGImagePropertyOrientation: 6]
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let counter = CountingRecognizer(blocks: [
            RecognizedBlock(text: "Sideways", x: 0.4, y: 0.4, width: 0.2, height: 0.1),
        ])
        _ = try ImageReader.read(Data(contentsOf: url), recognizer: counter)
        #expect(counter.calls == 1)
        #expect(counter.sizes.first?.width == 1000)
        #expect(counter.sizes.first?.height == 1600)
    }

    @Test func rotatedImageAreasLandOnTheWord() async throws {
        try await Fixtures.waitForVision()
        let (image, _) = try Fixtures.textImage(size: CGSize(width: 1600, height: 1000), lines: [
            (text: "Sideways", at: CGPoint(x: 200, y: 500), fontSize: 110),
        ])
        let url = Fixtures.tempURL("rotated2").appendingPathExtension("jpg")
        try Fixtures.write(
            image, to: url, utType: .jpeg,
            properties: [kCGImagePropertyOrientation: 6]
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let opened = try await DocumentRegistry.standard.adding(ImageReader()).open(url)
        let passage = opened.passagesForPerson.first { $0.text.lowercased().contains("sideways") }
        let area = try #require(passage?.areas.first)
        #expect(area.page == 1)

        // Decode presented (EXIF applied) the way the reader does, then
        // check the word's ink is inside the passage's area.
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let presented = CGImageSourceCreateThumbnailAtIndex(
                  source, 0,
                  [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: 1600,
                  ] as CFDictionary
              )
        else {
            Issue.record("could not decode presented image")
            return
        }
        let probe = try Fixtures.darkPixels(presented)
        let rect = CGRect(
            x: area.x * Double(probe.width), y: area.y * Double(probe.height),
            width: area.width * Double(probe.width), height: area.height * Double(probe.height)
        )
        #expect(Fixtures.darkCount(in: rect, of: probe) > 200)
    }

    @Test func imageBombIsRefusedBeforeDecoding() async throws {
        // A valid tiny PNG whose IHDR is patched to claim 100000x100000
        // (with a corrected CRC) -- a few hundred bytes on disk.
        let (image, _) = try Fixtures.textImage(size: CGSize(width: 64, height: 64), lines: [])
        var data = try {
            let url = try pngURL(image, "tiny")
            defer { try? FileManager.default.removeItem(at: url) }
            return try Data(contentsOf: url)
        }()
        // PNG: 8-byte signature, then IHDR length(4)+type(4)+data(13)+CRC(4).
        let width: UInt32 = 100_000
        let height: UInt32 = 100_000
        data[16] = UInt8((width >> 24) & 0xff); data[17] = UInt8((width >> 16) & 0xff)
        data[18] = UInt8((width >> 8) & 0xff); data[19] = UInt8(width & 0xff)
        data[20] = UInt8((height >> 24) & 0xff); data[21] = UInt8((height >> 16) & 0xff)
        data[22] = UInt8((height >> 8) & 0xff); data[23] = UInt8(height & 0xff)
        let crc = Self.pngCRC32(data[12..<29])
        data[29] = UInt8((crc >> 24) & 0xff); data[30] = UInt8((crc >> 16) & 0xff)
        data[31] = UInt8((crc >> 8) & 0xff); data[32] = UInt8(crc & 0xff)

        let url = Fixtures.tempURL("bomb").appendingPathExtension("png")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        await #expect(throws: VisualDocumentError.imageTooLarge) {
            _ = try await DocumentRegistry.standard.adding(ImageReader()).open(url)
        }
    }

    @Test func damagedAndEmptyImagesGiveTypedErrors() async throws {
        let damaged = Fixtures.tempURL("damaged").appendingPathExtension("png")
        var damagedData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        damagedData.append(Data("junk".utf8))
        try damagedData.write(to: damaged)
        defer { try? FileManager.default.removeItem(at: damaged) }
        await #expect(throws: VisualDocumentError.damaged) {
            _ = try await DocumentRegistry.standard.adding(ImageReader()).open(damaged)
        }

        let empty = Fixtures.tempURL("empty").appendingPathExtension("png")
        try Data().write(to: empty)
        defer { try? FileManager.default.removeItem(at: empty) }
        let file = try DocumentFile(reading: empty)
        await #expect(throws: VisualDocumentError.empty) {
            _ = try await ImageReader().passages(of: file)
        }
    }

    /// Every writing Vision knows, with the real helper in its jail. One that
    /// fails there takes the whole picture with it, also in a mixed one.
    @Test(arguments: [
        ("Latin", ["The ferry leaves at nine"], ["ferry leaves"]),
        ("Chinese", ["渡轮早上九点出发", "请在码头等候"], ["渡轮", "码头"]),
        ("Japanese", ["フェリーは九時に出ます", "港で待ってください"], ["フェリー", "ください"]),
        ("Korean", ["배는 아홉 시에 떠난다", "항구에서 기다리세요"], ["아홉", "항구"]),
        ("Cyrillic", ["Паром уходит утром"], ["Паром"]),
        ("Arabic", ["تغادر العبارة في التاسعة"], ["العبارة"]),
        ("Thai", ["เรือออกเก้าโมงเช้า"], ["เรือ"]),
        ("Hindi", ["नाव सुबह नौ बजे जाती है"], ["सुबह"]),
        ("mixed", ["The ferry leaves at nine", "フェリーは九時に出ます", "Wait at the harbour"], ["ferry leaves", "フェリー", "harbour"]),
    ])
    func everyWritingIsRead(_ name: String, _ lines: [String], _ words: [String]) async throws {
        try await Fixtures.waitForVision()
        let url = Fixtures.tempURL("writing").appendingPathExtension("png")
        defer { try? FileManager.default.removeItem(at: url) }
        try Fixtures.write(Fixtures.textImage(size: CGSize(width: 1_000, height: 500), lines: lines.enumerated().map {
            (text: $1, at: CGPoint(x: 60, y: 380 - 130 * $0), fontSize: 56)
        }).image, to: url, utType: .png)
        let found = try await DocumentRegistry.standard.adding(ImageReader()).open(url).passagesForPerson.map(\.text).joined(separator: "\n")
        for word in words { #expect(found.contains(word), "\(name): \(found)") }
    }

    @Test func tiffAndHeicInputsAreRead() async throws {
        try await Fixtures.waitForVision()
        let (image, _) = try Fixtures.textImage(size: CGSize(width: 1200, height: 800), lines: [
            (text: "Harbour lantern", at: CGPoint(x: 100, y: 500), fontSize: 90),
        ])
        for (ext, type) in [("tiff", UTType.tiff), ("heic", UTType.heic)] {
            let url = Fixtures.tempURL(ext).appendingPathExtension(ext)
            try Fixtures.write(image, to: url, utType: type)
            defer { try? FileManager.default.removeItem(at: url) }
            let opened = try await DocumentRegistry.standard.adding(ImageReader()).open(url)
            let text = opened.passagesForPerson.map(\.text).joined(separator: " ").lowercased()
            #expect(text.contains("harbour"))
        }
    }

    static func pngCRC32(_ bytes: some Collection<UInt8>) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1)))
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
