import ContextDomain
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Runs in the helper. Draws a picture or a PDF page onto a new bitmap, paints over what was left
/// out, and encodes it. What leaves here is pixels and nothing else.
enum PictureDrawing {
    /// How the caller wants it.
    struct Order: Codable, Sendable {
        /// Nil for the whole page.
        var region: PassageArea?
        /// Only the areas on this page.
        var cover: [PassageArea]
        var size: PictureSize
        /// The most tokens it may cost.
        var budget: Int
        var maxBase64: Int
        /// A smaller picture is better than none. False for a second page:
        /// then it waits for the next request.
        var mayShrink: Bool
        /// Checked from a picture's header, before anything is decoded.
        var maxSide: Int
        var maxPixels: Int
    }

    enum Outcome: Sendable {
        /// `frames` is how many pictures the file holds. Only the first is sent.
        case picture(data: Data, mimeType: String, width: Int, height: Int, frames: Int)
        /// It doesn't fit in the tokens that are left.
        case overBudget

        /// A line of JSON, then the picture.
        private struct Header: Codable {
            var mimeType: String?
            var width = 0, height = 0, frames = 0
        }

        func answer() throws -> Data {
            guard case .picture(let data, let mimeType, let width, let height, let frames) = self else {
                return try JSONEncoder().encode(Header()) + [UInt8(ascii: "\n")]
            }
            return try JSONEncoder().encode(Header(mimeType: mimeType, width: width, height: height, frames: frames)) + [UInt8(ascii: "\n")] + data
        }

        init?(answer: Data) {
            guard let end = answer.firstIndex(of: UInt8(ascii: "\n")),
                  let header = try? JSONDecoder().decode(Header.self, from: answer[..<end]) else { return nil }
            let data = Data(answer[(end + 1)...])
            guard let type = header.mimeType else {
                guard data.isEmpty else { return nil }
                self = .overBudget
                return
            }
            guard ["image/png", "image/jpeg"].contains(type), header.width > 0, header.height > 0, !data.isEmpty else { return nil }
            self = .picture(data: data, mimeType: type, width: header.width, height: header.height, frames: header.frames)
        }
    }

    // MARK: - Pictures

    static func image(_ data: Data, format: DocumentFormat, order: Order) throws -> Outcome {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw VisualDocumentError.damaged
        }
        let declared = format == .png ? pngSize(data) : nil
        if let declared { try check(declared, order) }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else { throw VisualDocumentError.damaged }
        try check((width, height), order)

        let plain: PlainPicture = switch format {
        case .png: .png(data)
        case .jpeg: .jpeg(data)
        default: .redraw
        }
        if plain == .damaged { throw VisualDocumentError.damaged }

        let frames = CGImageSourceGetCount(source)
        let turn = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let shown = (5...8).contains(turn) ? (width: height, height: width) : (width: width, height: height)
        let region = order.region ?? PassageArea(page: 1, x: 0, y: 0, width: 1, height: 1)
        let part = (width: Double(shown.width) * region.width, height: Double(shown.height) * region.height)
        guard let target = target(for: part, maxScale: 1, order) else { return .overBudget }

        if case .clean(let bytes) = plain, turn == 1, order.region == nil, order.cover.isEmpty,
           target == (width, height), HandoverPicture.base64Count(of: bytes.count) <= order.maxBase64,
           // Its own reader must accept it, not only ours.
           let copy = CGImageSourceCreateWithData(bytes as CFData, nil), thumbnail(copy, longSide: 64) != nil {
            return .picture(data: bytes, mimeType: format == .jpeg ? "image/jpeg" : "image/png", width: width, height: height, frames: frames)
        }

        // Decode no larger than needed, with the photo's rotation applied. A
        // crop needs the rest of the picture at the same scale.
        let scale = Double(target.width) / part.width
        let longSide = max(1, Int((Double(max(shown.width, shown.height)) * min(1, scale)).rounded(.up)))
        guard let image = thumbnail(source, longSide: longSide) else { throw VisualDocumentError.damaged }
        let hasAlpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let drawn = try draw(target, region: region, cover: order.cover, background: !hasAlpha) { context, page in
            context.draw(image, in: page)
        }
        let isDrawing = hasAlpha || format == .png || format == .gif
        return try encode(drawn, asPNG: isDrawing, maxBase64: order.maxBase64, frames: frames)
    }

    private static func check(_ size: (width: Int, height: Int), _ order: Order) throws {
        guard size.width <= order.maxSide, size.height <= order.maxSide, size.width * size.height <= order.maxPixels else {
            throw VisualDocumentError.imageTooLarge
        }
    }

    /// ImageIO may refuse a header with absurd numbers as damaged. Read them
    /// first, so the answer says what is wrong.
    private static func pngSize(_ data: Data) -> (width: Int, height: Int)? {
        let head = [UInt8](data.prefix(24))
        guard head.count == 24 else { return nil }
        func number(_ at: Int) -> Int { head[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
        return (number(16), number(20))
    }

    private static func thumbnail(_ source: CGImageSource, longSide: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            // The small copy inside a photo can show what was cropped away.
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longSide,
            kCGImageSourceShouldCache: false,
        ] as CFDictionary)
    }

    // MARK: - PDF pages

    /// 6 pixels a point is 432 dpi. More shows nothing new.
    static let maxPageScale = 6.0

    static func page(_ page: PDFPage, order: Order) throws -> Outcome {
        let box = page.bounds(for: .cropBox)
        guard box.width > 0, box.height > 0, box.width.isFinite, box.height.isFinite else { throw VisualDocumentError.damaged }
        let isTurned = page.rotation % 180 != 0
        let shown = isTurned ? CGSize(width: box.height, height: box.width) : box.size
        let region = order.region ?? PassageArea(page: 1, x: 0, y: 0, width: 1, height: 1)
        let part = (width: shown.width * region.width, height: shown.height * region.height)
        guard let target = target(for: part, maxScale: maxPageScale, order) else { return .overBudget }
        let drawn = try draw(target, region: region, cover: order.cover, background: true) { context, frame in
            context.translateBy(x: frame.minX, y: frame.minY)
            context.scaleBy(x: frame.width / shown.width, y: frame.height / shown.height)
            // Applies the page's rotation and moves the crop box to 0, 0.
            page.draw(with: .cropBox, to: context)
        }
        return try encode(drawn, asPNG: true, maxBase64: order.maxBase64)
    }

    // MARK: - Shared

    private static func target(for part: (width: Double, height: Double), maxScale: Double, _ order: Order) -> (width: Int, height: Int)? {
        if !order.mayShrink {
            guard let full = order.size.fit(width: part.width, height: part.height, maxScale: maxScale),
                  PictureSize.tokens(width: full.width, height: full.height) <= order.budget else { return nil }
            return full
        }
        return order.size.fit(width: part.width, height: part.height, maxScale: maxScale, budget: order.budget)
    }

    /// A bitmap of `region`. `content` draws the whole page into the frame it
    /// is given, and the bitmap's edge cuts off the rest. The paint goes on
    /// last, straight onto the pixels.
    private static func draw(
        _ size: (width: Int, height: Int), region: PassageArea, cover: [PassageArea], background: Bool,
        content: (CGContext, CGRect) -> Void
    ) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: (background ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)
        else { throw VisualDocumentError.helperFailed }
        if background {
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
        }
        let pageWidth = Double(size.width) / region.width, pageHeight = Double(size.height) / region.height
        /// Fractions from the top left to pixels from the bottom left.
        func frame(_ area: PassageArea) -> CGRect {
            CGRect(x: (area.x - region.x) * pageWidth,
                   y: Double(size.height) - (area.y + area.height - region.y) * pageHeight,
                   width: area.width * pageWidth, height: area.height * pageHeight)
        }
        context.interpolationQuality = .high
        context.saveGState()
        content(context, frame(PassageArea(page: 1, x: 0, y: 0, width: 1, height: 1)))
        context.restoreGState()

        // A little wider than the words, so no edge of a letter shows. Whole
        // pixels, so nothing is blended with what is underneath.
        let margin = max(4, max(pageWidth, pageHeight) * 0.003)
        context.setShouldAntialias(false)
        context.setBlendMode(.copy)
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for area in cover { context.fill(frame(area).insetBy(dx: -margin, dy: -margin).integral) }
        guard let image = context.makeImage() else { throw VisualDocumentError.helperFailed }
        return image
    }

    /// PNG keeps letters sharp. A photo, or a PNG that is too heavy, becomes
    /// a JPEG, and after that a smaller one.
    private static func encode(_ image: CGImage, asPNG: Bool, maxBase64: Int, frames: Int = 1) throws -> Outcome {
        var image = image
        func result(_ data: Data, _ type: String) -> Outcome? {
            HandoverPicture.base64Count(of: data.count) <= maxBase64
                ? .picture(data: data, mimeType: type, width: image.width, height: image.height, frames: frames) : nil
        }
        if asPNG, let found = result(try data(image, .png), "image/png") { return found }
        while true {
            // JPEG has no transparency, and ImageIO would turn it black.
            let opaque = try redraw(image, width: image.width, height: image.height)
            if let found = result(try data(opaque, .jpeg), "image/jpeg") { return found }
            guard max(image.width, image.height) > 64 else { return .overBudget }
            image = try redraw(image, width: max(1, image.width * 7 / 10), height: max(1, image.height * 7 / 10))
        }
    }

    private static func redraw(_ image: CGImage, width: Int, height: Int) throws -> CGImage {
        let whole = PassageArea(page: 1, x: 0, y: 0, width: 1, height: 1)
        return try draw((width, height), region: whole, cover: [], background: true) { $0.draw(image, in: $1) }
    }

    private static func data(_ image: CGImage, _ type: UTType) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw VisualDocumentError.helperFailed
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw VisualDocumentError.helperFailed }
        // ImageIO adds an EXIF block of its own, holding only the size. Take
        // it out, so that "no metadata" is simple to check. sRGB is what a
        // picture without a profile is taken to be.
        guard case .clean(let clean) = type == .png ? PlainPicture.png(data as Data) : .jpeg(data as Data) else {
            return data as Data
        }
        return clean
    }
}
