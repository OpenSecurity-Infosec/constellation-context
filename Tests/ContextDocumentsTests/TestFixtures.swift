import AppKit
import ContextDocuments
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Builders and pixel probes shared by the reader tests. Everything is
/// made in temp folders from made-up words; nothing real is touched.
enum Fixtures {
    static func tempURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ctx-c18-\(name)-\(UUID().uuidString)", isDirectory: false)
    }

    static func snapshot(_ url: URL) throws -> (bytes: Data, modified: Date) {
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
        guard let modified = values.contentModificationDate else { throw FixtureError.noDate }
        return (try Data(contentsOf: url), modified)
    }

    enum FixtureError: Error { case noDate, failed }

    /// White bitmap with black text lines. Returns the image and, per
    /// line, the drawn text's bounds in image pixels (bottom-left origin).
    static func textImage(
        size: CGSize,
        lines: [(text: String, at: CGPoint, fontSize: CGFloat)]
    ) throws -> (image: CGImage, lineBounds: [CGRect]) {
        guard let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw FixtureError.failed }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        var bounds: [CGRect] = []
        for line in lines {
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, line.fontSize, nil)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.black,
            ]
            let attributed = NSAttributedString(string: line.text, attributes: attributes)
            let ctLine = CTLineCreateWithAttributedString(attributed)
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading))
            context.textPosition = line.at
            CTLineDraw(ctLine, context)
            bounds.append(CGRect(x: line.at.x, y: line.at.y - descent, width: width, height: ascent + descent))
        }
        guard let image = context.makeImage() else { throw FixtureError.failed }
        return (image, bounds)
    }

    static func write(
        _ image: CGImage, to url: URL, utType: UTType,
        properties: [CFString: Any] = [:]
    ) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, utType.identifier as CFString, 1, nil) else {
            throw FixtureError.failed
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw FixtureError.failed }
    }

    /// Dark pixels of an image, top-left origin.
    static func darkPixels(_ image: CGImage) throws -> (width: Int, height: Int, dark: [Bool]) {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw FixtureError.failed }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var dark = [Bool](repeating: false, count: width * height)
        for row in 0..<height {
            // A bitmap context's buffer rows run top to bottom.
            let sourceRow = row
            for column in 0..<width {
                let offset = (sourceRow * width + column) * 4
                if pixels[offset] < 120, pixels[offset + 1] < 120 {
                    dark[row * width + column] = true
                }
            }
        }
        return (width, height, dark)
    }

    static func darkCount(in rect: CGRect, of probe: (width: Int, height: Int, dark: [Bool])) -> Int {
        var count = 0
        let x0 = max(0, Int(rect.minX)), x1 = min(probe.width, Int(rect.maxX))
        let y0 = max(0, Int(rect.minY)), y1 = min(probe.height, Int(rect.maxY))
        guard x1 > x0, y1 > y0 else { return 0 }
        for y in y0..<y1 {
            for x in x0..<x1 where probe.dark[y * probe.width + x] {
                count += 1
            }
        }
        return count
    }

    static func darkCentroid(in rect: CGRect, of probe: (width: Int, height: Int, dark: [Bool])) -> (x: Double, y: Double)? {
        var sumX = 0.0, sumY = 0.0, count = 0
        let x0 = max(0, Int(rect.minX)), x1 = min(probe.width, Int(rect.maxX))
        let y0 = max(0, Int(rect.minY)), y1 = min(probe.height, Int(rect.maxY))
        for y in y0..<y1 {
            for x in x0..<x1 where probe.dark[y * probe.width + x] {
                sumX += Double(x); sumY += Double(y); count += 1
            }
        }
        guard count > 0 else { return nil }
        return (sumX / Double(count), sumY / Double(count))
    }

    struct ManualPage {
        var textOps: [(text: String, x: Double, y: Double, size: Double)] = []
        var mediaBox = "[0 0 612 792]"
        var cropBox: String? = nil
        var rotate = 0

        var stream: String {
            textOps.map { op in
                let escaped = op.text
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "(", with: "\\(")
                    .replacingOccurrences(of: ")", with: "\\)")
                return "BT /F1 \(op.size) Tf \(op.x) \(op.y) Td (\(escaped)) Tj ET\n"
            }.joined()
        }
    }

    /// A small hand-written PDF, so crop boxes, rotation and encryption
    /// are exactly what the test says they are.
    static func manualPDF(pages: [ManualPage], encrypt: Bool = false) -> Data {
        var pageObjects: [Int] = []
        var contentObjects: [Int] = []
        var next = 4
        for _ in pages {
            pageObjects.append(next); contentObjects.append(next + 1); next += 2
        }
        var encryptObject = 0
        if encrypt { encryptObject = next; next += 1 }
        var objects: [String] = [""]
        objects.append("<< /Type /Catalog /Pages 2 0 R >>")
        objects.append("<< /Type /Pages /Kids [\(pageObjects.map { "\($0) 0 R" }.joined(separator: " "))] /Count \(pages.count) >>")
        objects.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
        for (index, page) in pages.enumerated() {
            var dictionary = "<< /Type /Page /Parent 2 0 R /MediaBox \(page.mediaBox)"
            if let cropBox = page.cropBox { dictionary += " /CropBox \(cropBox)" }
            if page.rotate != 0 { dictionary += " /Rotate \(page.rotate)" }
            dictionary += " /Contents \(contentObjects[index]) 0 R /Resources << /Font << /F1 3 0 R >> >> >>"
            objects.append(dictionary)
            let stream = page.stream
            objects.append("<< /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream")
        }
        if encrypt {
            objects.append("<< /Filter /Standard /V 1 /R 2 /O (\(String(repeating: "x", count: 32))) /U (\(String(repeating: "y", count: 32))) /P -44 >>")
        }
        var out = "%PDF-1.4\n"
        var offsets = [0]
        for number in 1..<objects.count {
            offsets.append(out.utf8.count)
            out += "\(number) 0 obj\n\(objects[number])\nendobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n0 \(objects.count)\n0000000000 65535 f \n"
        for number in 1..<objects.count {
            out += String(format: "%010d 00000 n \n", offsets[number])
        }
        var trailer = "<< /Size \(objects.count) /Root 1 0 R"
        if encrypt {
            let identifier = String(repeating: "ab", count: 16)
            trailer += " /Encrypt \(encryptObject) 0 R /ID [<\(identifier)><\(identifier)>]"
        }
        trailer += " >>"
        out += "trailer\n\(trailer)\nstartxref\n\(xref)\n%%EOF\n"
        return Data(out.utf8)
    }

    /// A PDF page that is only a picture of text (a scan): an image-only
    /// PDFKit page, so the page has no embedded text at all.
    static func scannedPDF(image: CGImage, pageSize: CGSize) throws -> Data {
        let nsImage = NSImage(cgImage: image, size: pageSize)
        guard let page = PDFPage(image: nsImage, options: [.mediaBox: NSValue(rect: CGRect(origin: .zero, size: pageSize))]) else {
            throw FixtureError.failed
        }
        let document = PDFDocument()
        document.insert(page, at: 0)
        guard let data = document.dataRepresentation() as Data? else { throw FixtureError.failed }
        return data
    }

    /// Renders a PDF page the way it is shown: crop box, rotation applied.
    static func renderedPage(at url: URL, page: Int, pixelWidth: Int, pixelHeight: Int) throws -> CGImage {
        guard let document = PDFDocument(url: url), let pdfPage = document.page(at: page - 1) else {
            throw FixtureError.failed
        }
        guard let context = CGContext(
            data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw FixtureError.failed }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        let crop = pdfPage.bounds(for: .cropBox)
        let rotated = [90, 270].contains(((pdfPage.rotation % 360) + 360) % 360)
        let displayWidth = rotated ? crop.height : crop.width
        let displayHeight = rotated ? crop.width : crop.height
        context.scaleBy(x: CGFloat(pixelWidth) / displayWidth, y: CGFloat(pixelHeight) / displayHeight)
        pdfPage.draw(with: .cropBox, to: context)
        guard let image = context.makeImage() else { throw FixtureError.failed }
        return image
    }

    /// Resident size bytes via mach `task_info`.
    static func footprint() -> UInt64 {
        var info = task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<task_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_BASIC_INFO), rebound, &count)
            }
        }
        return result == KERN_SUCCESS ? UInt64(info.resident_size) : 0
    }
}

/// Counts recogniser calls and reports canned blocks (or the PNG's size).
final class CountingRecognizer: TextRecognizing, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    private var _sizes: [CGSize] = []
    let blocks: [RecognizedBlock]

    init(blocks: [RecognizedBlock] = []) { self.blocks = blocks }

    var calls: Int { lock.withLock { _calls } }
    var sizes: [CGSize] { lock.withLock { _sizes } }

    func recognizeText(inPNG data: Data) async throws -> [RecognizedBlock] {
        var size = CGSize.zero
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int {
            size = CGSize(width: width, height: height)
        }
        lock.withLock {
            _calls += 1
            _sizes.append(size)
        }
        return blocks
    }
}
