import ContextDomain
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Why a visual reader refused a file. `DocumentError` has no locked,
/// damaged or image-bomb case and this card may not edit `ContextDomain`,
/// so the visual readers carry their own typed errors (see the report).
public enum VisualDocumentError: Error, Equatable, Sendable {
    /// A password-protected PDF. Never an empty document in disguise.
    case lockedPDF
    /// The bytes are not a readable PDF or image.
    case damaged
    /// A readable container with nothing in it (a zero-page PDF).
    case empty
    /// Declared pixel dimensions are beyond what may be decoded.
    case imageTooLarge
    /// A bad height or longest-side argument.
    case invalidRequest

    public var message: String {
        switch self {
        case .lockedPDF: "This PDF is locked. Unlock it first."
        case .damaged: "Context can't read this file. It may be damaged."
        case .empty: "This file has no pages."
        case .imageTooLarge: "This image is too large to read here."
        case .invalidRequest: "Context was asked for a picture of an unsupported size."
        }
    }
}

/// One block of text found by OCR, as fractions of the picture's width and
/// height measured from the top left (the `PassageArea` convention).
public struct RecognizedBlock: Sendable, Equatable {
    public var text: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(text: String, x: Double, y: Double, width: Double, height: Double) {
        self.text = text; self.x = x; self.y = y; self.width = width; self.height = height
    }

    var area: PassageArea { PassageArea(page: 1, x: x, y: y, width: width, height: height) }
}

/// On-device text recognition over a PNG's bytes. Injected into the readers
/// so a test can count calls and a normal PDF page provably never reaches it.
public protocol TextRecognizing: Sendable {
    func recognizeText(inPNG data: Data) async throws -> [RecognizedBlock]
}

/// Apple's Vision framework, accurate level, this Mac only.
public struct VisionTextRecognizer: TextRecognizing {
    public init() {}

    public func recognizeText(inPNG data: Data) async throws -> [RecognizedBlock] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(data: data, options: [:])
        try handler.perform([request])
        guard let observations = request.results else { return [] }
        var blocks: [RecognizedBlock] = []
        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let box = observation.boundingBox // normalized, bottom-left origin
            blocks.append(RecognizedBlock(
                text: text,
                x: Double(box.minX),
                y: 1 - Double(box.maxY),
                width: Double(box.width),
                height: Double(box.height)
            ))
        }
        // Reading order: by row (top first), then left to right within a row.
        return blocks.sorted { a, b in
            let tolerance = 0.5 * max(a.height, b.height)
            if abs(a.y - b.y) > tolerance { return a.y < b.y }
            return a.x < b.x
        }
    }
}

/// Shared ImageIO helpers: declared size first (no decode), then one
/// orientation-corrected image at a bounded pixel size.
enum VisualImageIO {
    /// Refuse dimension bombs before any pixel is decoded: a tiny file can
    /// claim enormous dimensions in its header alone.
    static let maxPixels = 80_000_000
    static let maxDimension = 50_000

    struct DeclaredSize { var width: Int; var height: Int; var orientation: Int }

    static func declaredSize(of url: URL) throws -> DeclaredSize {
        // A PNG's own IHDR is checked first: ImageIO may refuse properties
        // for a header claiming impossible dimensions, and the refusal
        // must be the bomb check, not a generic damaged file.
        if let declared = try pngDeclaredSize(of: url) {
            if declared.width > maxDimension || declared.height > maxDimension
                || declared.width.multipliedReportingOverflow(by: declared.height).overflow
                || declared.width * declared.height > maxPixels {
                throw VisualDocumentError.imageTooLarge
            }
            return declared
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw VisualDocumentError.damaged
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { throw VisualDocumentError.damaged }
        if width > maxDimension || height > maxDimension
            || width.multipliedReportingOverflow(by: height).overflow
            || width * height > maxPixels {
            throw VisualDocumentError.imageTooLarge
        }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return DeclaredSize(width: width, height: height, orientation: orientation)
    }

    /// Width and height from a PNG signature and IHDR, or nil if the
    /// file does not start with one. Reads 24 bytes, never the picture.
    private static func pngDeclaredSize(of url: URL) throws -> DeclaredSize? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 24), head.count >= 24 else { return nil }
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard Array(head.prefix(8)) == signature,
              String(decoding: head[12..<16], as: UTF8.self) == "IHDR"
        else { return nil }
        func bigEndian(at offset: Int) -> Int {
            head[offset..<(offset + 4)].reduce(0) { $0 << 8 | Int($1) }
        }
        return DeclaredSize(width: bigEndian(at: 16), height: bigEndian(at: 20), orientation: 1)
    }

    /// Dimensions as presented (EXIF rotation swaps width and height).
    static func presentedSize(_ declared: DeclaredSize) -> (width: Int, height: Int) {
        (5...8).contains(declared.orientation)
            ? (declared.height, declared.width) : (declared.width, declared.height)
    }

    /// The first frame, EXIF rotation baked in, longest side at most
    /// `maxLongSide` (never upscaled). Decoded only after the bomb check.
    static func orientedImage(of url: URL, maxLongSide: Int) throws -> CGImage {
        let declared = try declaredSize(of: url)
        let presented = presentedSize(declared)
        let limit = max(1, min(maxLongSide, max(presented.width, presented.height)))
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw VisualDocumentError.damaged
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw VisualDocumentError.damaged
        }
        return image
    }

    static func pngData(of image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            throw VisualDocumentError.damaged
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw VisualDocumentError.damaged }
        return data as Data
    }
}

/// PNG, JPEG, GIF, WebP, HEIC and TIFF: Vision text, one passage per block.
public struct ImageReader: DocumentReader {
    /// Longest side handed to Vision. Full-size decoding is never needed
    /// for text and bounding the pixels bounds the memory.
    static let ocrLongSide = 4_096

    private let recognizer: any TextRecognizing

    public init(recognizer: any TextRecognizing = VisionTextRecognizer()) {
        self.recognizer = recognizer
    }

    public var formats: Set<DocumentFormat> { [.png, .jpeg, .gif, .webp, .heic, .tiff] }

    public func passages(of file: DocumentFile) async throws -> [Passage] {
        guard file.size > 0 else { throw VisualDocumentError.empty }
        //Bomb check and size come from the header, before decoding.
        _ = try VisualImageIO.declaredSize(of: file.url)
        try Task.checkCancellation()
        let image = try VisualImageIO.orientedImage(of: file.url, maxLongSide: Self.ocrLongSide)
        try Task.checkCancellation()
        let blocks = try await recognizer.recognizeText(inPNG: VisualImageIO.pngData(of: image))
        try Task.checkCancellation()
        try file.checkUnchanged()
        return blocks.enumerated().map { index, block in
            Passage(
                id: Passage.id("i", 1, index + 1),
                text: block.text,
                place: "Image",
                areas: [block.area]
            )
        }
    }
}
