import AppKit
import ImageIO
import InkCore
import UniformTypeIdentifiers

/// How the board gets at picture files. The view itself never opens a panel or
/// reads the disk; tests put their own in here.
@MainActor
public struct WhiteboardPictureSource {
    /// Asks for a picture file. Nothing when the user changes their mind.
    public var choose: @MainActor (NSWindow?) async -> URL?
    /// Reads a chosen or dropped file. Nothing when it cannot be read.
    public var read: @MainActor (URL) -> Data?

    public init(choose: @escaping @MainActor (NSWindow?) async -> URL?, read: @escaping @MainActor (URL) -> Data?) {
        self.choose = choose
        self.read = read
    }

    public static let system = WhiteboardPictureSource(
        choose: { window in
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.image]
            panel.canChooseDirectories = false
            guard let window else { return panel.runModal() == .OK ? panel.url : nil }
            let answer = await panel.beginSheetModal(for: window)
            return answer == .OK ? panel.url : nil
        },
        read: { url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            // Past the limit only the size matters, and that is said without
            // reading the rest.
            guard size <= WhiteboardPicture.maximumSource, let file = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? file.close() }
            return try? file.readToEnd()
        })
}

/// A picture ready to go into a board: in a format Excalidraw shows, and with
/// its size known without having decoded it.
struct WhiteboardPicture {
    let data: Data
    let mimeType: String
    let width: Double
    let height: Double

    struct Refusal: Error, Equatable { let sentence: String }

    static let maximumPixels = 50_000_000
    /// A bitmap from the clipboard is many times its size as a PNG.
    static let maximumSource = 400_000_000
    static let notAPicture = Refusal(sentence: "That is not a picture this board can show, so it was not added.")
    static let tooManyPixels = Refusal(sentence: "That picture has more than 50 million pixels, so it was not added.")
    static let tooLarge = Refusal(sentence: BoardEditor.imageSizeRefusal)

    private static let kept: [UTType: String] = [.png: "image/png", .jpeg: "image/jpeg", .gif: "image/gif", .webP: "image/webp"]

    init(_ data: Data) throws {
        guard data.count <= Self.maximumSource else { throw Self.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = (CGImageSourceGetType(source) as String?).flatMap({ UTType($0) }), type.conforms(to: .image),
              let size = Self.pixelSize(source)
        else { throw data.count > BoardEditor.maximumImageBytes ? Self.tooLarge : Self.notAPicture }
        guard size.width * size.height <= Double(Self.maximumPixels) else { throw Self.tooManyPixels }
        (width, height) = (size.width, size.height)
        if let mimeType = Self.kept[type] {
            guard data.count <= BoardEditor.maximumImageBytes else { throw Self.tooLarge }
            (self.data, self.mimeType) = (data, mimeType)
            return
        }
        let output = NSMutableData()
        guard let image = Self.decoded(source, side: max(size.width, size.height)),
              let target = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { throw Self.notAPicture }
        CGImageDestinationAddImage(target, image, nil)
        guard CGImageDestinationFinalize(target) else { throw Self.notAPicture }
        guard output.length <= BoardEditor.maximumImageBytes else { throw Self.tooLarge }
        (self.data, mimeType) = (output as Data, "image/png")
    }

    /// The size as the picture is seen, from its header alone.
    static func pixelSize(_ source: CGImageSource) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Double, height > 0 else { return nil }
        let isOnItsSide = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        return isOnItsSide ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// The picture upright, at most `side` pixels long.
    static func decoded(_ source: CGImageSource, side: Double) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
    }
}

/// Decoded pictures, no larger than they are shown, and let go when they take
/// too much memory. Kept by file, so an edit to the board changes nothing here.
@MainActor
final class WhiteboardPictureCache {
    private final class Entry {
        let image: CGImage?
        init(_ image: CGImage?) { self.image = image }
    }

    private let cache = NSCache<NSString, Entry>()
    private(set) var decodeCount = 0

    init() { cache.totalCostLimit = 200_000_000 }

    /// Nothing for a picture that is missing, damaged, or too large to decode.
    func image(_ file: ExcalidrawEmbeddedFile, longestSide: Double) -> CGImage? {
        // In steps, so that zooming does not decode it again every frame.
        var side = 256.0
        while side < longestSide, side < 8192 { side *= 2 }
        let key = "\(file.id) \(Int(side))" as NSString
        if let entry = cache.object(forKey: key) { return entry.image }
        decodeCount += 1
        let image = decode(file, side: side)
        cache.setObject(Entry(image), forKey: key, cost: image.map { $0.bytesPerRow * $0.height } ?? 1)
        return image
    }

    private func decode(_ file: ExcalidrawEmbeddedFile, side: Double) -> CGImage? {
        let parts = file.dataURL.split(separator: ",", maxSplits: 1)
        guard parts.count == 2, let data = parts[0].hasSuffix(";base64")
            ? Data(base64Encoded: String(parts[1])) : parts[1].removingPercentEncoding.map({ Data($0.utf8) })
        else { return nil }
        if file.mimeType == "image/svg+xml" {
            // ImageIO does not read SVG.
            guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
            let scale = side / max(image.size.width, image.size.height)
            var rect = NSRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
            return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let size = WhiteboardPicture.pixelSize(source),
              size.width * size.height <= Double(WhiteboardPicture.maximumPixels) else { return nil }
        return WhiteboardPicture.decoded(source, side: min(side, max(size.width, size.height)))
    }
}
