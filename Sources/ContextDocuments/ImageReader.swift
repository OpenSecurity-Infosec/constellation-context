import ContextDomain
import CoreGraphics
import Foundation
import Vision

/// PNG, JPEG, GIF, WebP, HEIC and TIFF: the words Vision finds, one passage
/// for each block. The helper does the work.
public struct ImageReader: DocumentReader {
    /// Longest side handed to Vision. Text needs no more, and it bounds the
    /// memory.
    static let ocrLongSide = 4_096

    private let helper: ReaderHelper

    public init(helper: ReaderHelper = ReaderHelper()) { self.helper = helper }

    public var formats: Set<DocumentFormat> { [.png, .jpeg, .gif, .webp, .heic, .tiff] }

    public func passages(of file: DocumentFile) async throws -> [Passage] {
        guard file.size > 0 else { throw VisualDocumentError.empty }
        return try await helper.passages(of: file)
    }

    /// Runs in the helper.
    static func read(_ data: Data, recognizer: any TextRecognizing = VisionTextRecognizer()) throws -> [Passage] {
        let image = try VisualImageIO.image(data, longSide: ocrLongSide)
        return try recognizer.recognizeText(in: image).enumerated().map { index, block in
            Passage(id: Passage.id("i", 1, index + 1), text: block.text, place: "Image", areas: [block.area(onPage: 1)])
        }
    }
}

/// One block of text found by OCR, as fractions of the picture's width and
/// height measured from the top left (the `PassageArea` convention).
struct RecognizedBlock: Sendable, Equatable {
    var text: String
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    func area(onPage page: Int) -> PassageArea { PassageArea(page: page, x: x, y: y, width: width, height: height) }
}

/// So a test can count calls and choose the words.
protocol TextRecognizing: Sendable {
    /// Blocks its thread for up to a second or more.
    func recognizeText(in image: CGImage) throws -> [RecognizedBlock]
}

/// Apple's Vision framework, accurate level, on this Mac only.
struct VisionTextRecognizer: TextRecognizing {
    func recognizeText(in image: CGImage) throws -> [RecognizedBlock] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([request]) } catch {
            throw VisualDocumentError.helperFailed
        }
        let blocks = (request.results ?? []).compactMap { observation -> RecognizedBlock? in
            guard let text = observation.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
            else { return nil }
            // Fractions already, but from the bottom left, and a tilted line
            // may reach over the edge.
            let box = observation.boundingBox.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !box.isEmpty else { return nil }
            return RecognizedBlock(text: text, x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        }
        // Reading order: by row (top first), then left to right within a row.
        return blocks.sorted { a, b in
            let tolerance = 0.5 * max(a.height, b.height)
            if abs(a.y - b.y) > tolerance { return a.y < b.y }
            return a.x < b.x
        }
    }
}
