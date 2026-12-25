import ContextDomain
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// One image or PDF page flattened to a PNG or JPEG for an AI, with the
/// left-out areas painted solid onto a new bitmap. Painting a flattened
/// copy (never a layer or annotation on the original) is what keeps the
/// covered words out of both the picture and the file bytes.
public struct CoveredPicture: Sendable {
    public enum Format: Sendable {
        case png, jpeg

        public var mimeType: String { self == .png ? "image/png" : "image/jpeg" }
        var utType: String { (self == .png ? UTType.png : UTType.jpeg).identifier }
    }

    public let data: Data
    public let mimeType: String
    public let pixelWidth: Int
    public let pixelHeight: Int

    init(data: Data, format: Format, pixelWidth: Int, pixelHeight: Int) {
        self.data = data
        mimeType = format.mimeType
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    /// A PDF page as a picture. `page` is 1-based and every area must name
    /// that page and sit on it; anything else throws `cannotCoverPicture`
    /// rather than guessing where the paint belongs.
    public static func pdfPage(
        at url: URL, page: Int, covering areas: [PassageArea],
        format: Format, maxLongSide: Int
    ) throws -> CoveredPicture {
        guard maxLongSide > 0 else { throw VisualDocumentError.invalidRequest }
        guard page >= 1 else { throw DocumentError.cannotCoverPicture }
        try validate(areas, page: page)
        let document = try PDFReader.loadPDF(at: url)
        guard page <= document.pageCount, let pdfPage = document.page(at: page - 1) else {
            throw DocumentError.cannotCoverPicture
        }
        let crop = pdfPage.bounds(for: .cropBox)
        guard crop.width > 0, crop.height > 0 else { throw VisualDocumentError.damaged }
        let rotated = [90, 270].contains(PDFReader.normalizedRotation(pdfPage))
        let displayWidth = rotated ? crop.height : crop.width
        let displayHeight = rotated ? crop.width : crop.height
        let scale = CGFloat(maxLongSide) / max(displayWidth, displayHeight)
        let width = max(1, Int((displayWidth * scale).rounded()))
        let height = max(1, Int((displayHeight * scale).rounded()))
        let image = try PDFReader.render(page: pdfPage, pixelWidth: width, pixelHeight: height)
        return try flatten(image, covering: areas, format: format)
    }

    /// A picture (any format ImageIO reads; HEIC and TIFF included) as a
    /// PNG or JPEG. Areas are page 1 fractions, EXIF rotation honoured,
    /// metadata dropped. Longest side is capped, never upscaled.
    public static func image(
        at url: URL, covering areas: [PassageArea],
        format: Format, maxLongSide: Int
    ) throws -> CoveredPicture {
        guard maxLongSide > 0 else { throw VisualDocumentError.invalidRequest }
        try validate(areas, page: 1)
        let source = try VisualImageIO.orientedImage(of: url, maxLongSide: maxLongSide)
        return try flatten(source, covering: areas, format: format)
    }

    private static func validate(_ areas: [PassageArea], page: Int) throws {
        for area in areas {
            guard area.page == page,
                  area.x >= 0, area.y >= 0, area.width > 0, area.height > 0,
                  area.x + area.width <= 1.000_001, area.y + area.height <= 1.000_001
            else { throw DocumentError.cannotCoverPicture }
        }
    }

    /// Draws onto a fresh bitmap, paints each area solid black, encodes
    /// with no metadata properties.
    private static func flatten(_ source: CGImage, covering areas: [PassageArea], format: Format) throws -> CoveredPicture {
        let width = source.width, height = source.height
        guard width > 0, height > 0,
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8,
                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { throw VisualDocumentError.damaged }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for area in areas {
            // Areas are top-left fractions; CoreGraphics is bottom-left.
            let rect = CGRect(
                x: area.x * Double(width),
                y: (1 - area.y - area.height) * Double(height),
                width: area.width * Double(width),
                height: area.height * Double(height)
            )
            context.fill(rect)
        }
        guard let flattened = context.makeImage() else { throw VisualDocumentError.damaged }
        return CoveredPicture(data: try encode(flattened, format: format), format: format, pixelWidth: width, pixelHeight: height)
    }

    private static func encode(_ image: CGImage, format: Format) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, format.utType as CFString, 1, nil) else {
            throw VisualDocumentError.damaged
        }
        // Empty properties: no EXIF, GPS or other source metadata survives.
        CGImageDestinationAddImage(destination, image, [:] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw VisualDocumentError.damaged }
        return data as Data
    }
}
