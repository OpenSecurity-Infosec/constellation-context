import CoreGraphics
import Foundation
import ImageIO

/// ImageIO with limits: declared size first, without decoding, then one
/// upright image no larger than asked for. Runs in the helper.
enum VisualImageIO {
    /// A tiny file can claim enormous dimensions in its header alone.
    static let maxPixels = 80_000_000
    static let maxDimension = 50_000

    /// Pixels as presented: a photo's rotation may swap width and height.
    static func shownSize(_ data: Data) throws -> CGSize { try open(data).size }

    /// The first frame, upright, longest side at most `longSide`. Never
    /// scaled up.
    static func image(_ data: Data, longSide: Int) throws -> CGImage {
        let (source, size) = try open(data)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, min(longSide, Int(max(size.width, size.height)))),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw VisualDocumentError.damaged
        }
        return image
    }

    static func picture(_ data: Data, longSide: Int) throws -> Data {
        let image = try image(data, longSide: longSide)
        let sheet = try PagePicture.sheet(width: image.width, height: image.height)
        sheet.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return try PagePicture.answer(sheet, links: [])
    }

    private static func open(_ data: Data) throws -> (source: CGImageSource, size: CGSize) {
        // ImageIO may call a PNG with an absurd header damaged. Look first,
        // so the answer says what is wrong.
        if let size = pngSize(data) { try check(size.width, size.height) }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else { throw VisualDocumentError.damaged }
        try check(width, height)
        let isTurned = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
        return (source, isTurned ? CGSize(width: height, height: width) : CGSize(width: width, height: height))
    }

    private static func check(_ width: Int, _ height: Int) throws {
        guard width <= maxDimension, height <= maxDimension, width * height <= maxPixels else {
            throw VisualDocumentError.imageTooLarge
        }
    }

    private static func pngSize(_ data: Data) -> (width: Int, height: Int)? {
        let head = [UInt8](data.prefix(24))
        guard head.count == 24, head.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return nil }
        func number(_ at: Int) -> Int { head[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
        return (number(16), number(20))
    }
}
