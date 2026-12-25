import ContextDocuments
import ContextDomain
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import Vision

/// Made-up files, drawn in code.
enum Made {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Removed when the tests end.
    private static let root: URL = {
        atexit { try? FileManager.default.removeItem(at: Made.root) }
        return FileManager.default.temporaryDirectory.appendingPathComponent("handover-\(getpid())")
    }()

    static func file(_ data: Data, _ name: String) throws -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    static func image(_ width: Int, _ height: Int, alpha: Bool = false, _ draw: (CGContext) -> Void) -> CGImage {
        let info: CGImageAlphaInfo = alpha ? .premultipliedLast : .noneSkipLast
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: sRGB, bitmapInfo: info.rawValue)!
        if !alpha { fill(context, .white, CGRect(x: 0, y: 0, width: width, height: height)) }
        draw(context)
        return context.makeImage()!
    }

    static func encode(_ image: CGImage, _ type: String, _ properties: [CFString: Any] = [:]) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }

    static func fill(_ context: CGContext, _ color: CGColor, _ rect: CGRect) {
        context.setFillColor(color)
        context.fill(rect)
    }

    static func write(_ text: String, _ context: CGContext, x: Double, y: Double, size: Double) {
        let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ]))
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, context)
    }

    static let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    static let green = CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
    static let blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
    static let yellow = CGColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)

    /// Red top left, green top right, blue bottom left, yellow bottom right.
    static func quarters(_ context: CGContext, _ box: CGRect) {
        let w = box.width / 2, h = box.height / 2
        fill(context, red, CGRect(x: box.minX, y: box.minY + h, width: w, height: h))
        fill(context, green, CGRect(x: box.minX + w, y: box.minY + h, width: w, height: h))
        fill(context, blue, CGRect(x: box.minX, y: box.minY, width: w, height: h))
        fill(context, yellow, CGRect(x: box.minX + w, y: box.minY, width: w, height: h))
    }

    static func pdf(pages: Int = 1, _ box: CGRect = CGRect(x: 0, y: 0, width: 612, height: 792),
                    _ draw: (CGContext, Int) -> Void = { _, _ in }) -> Data {
        let data = NSMutableData()
        var box = box
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for page in 1...pages {
            context.beginPDFPage(nil)
            draw(context, page)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    static func open(_ data: Data) -> CGImage {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        return CGImageSourceCreateImageAtIndex(source, 0, nil)!
    }

    static func properties(_ data: Data) -> [CFString: Any] {
        CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil) as! [CFString: Any]
    }

    /// Red, green and blue at a fraction from the top left.
    static func pixel(_ image: CGImage, _ x: Double, _ y: Double) -> [Int] {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.interpolationQuality = .none
        let px = (x * Double(image.width)).rounded(.down), py = (y * Double(image.height)).rounded(.down)
        context.draw(image, in: CGRect(x: -px, y: py - Double(image.height) + 1, width: Double(image.width), height: Double(image.height)))
        return bytes.prefix(3).map(Int.init)
    }

    static func color(_ image: CGImage, _ x: Double, _ y: Double) -> String {
        let p = pixel(image, x, y).map { $0 > 128 }
        return switch (p[0], p[1], p[2]) {
        case (true, false, false): "red"
        case (false, true, false): "green"
        case (false, false, true): "blue"
        case (true, true, false): "yellow"
        case (false, false, false): "black"
        default: "white"
        }
    }

    /// What Apple's Vision reads in the bytes that were sent. Vision blocks
    /// its thread and needs others to finish, so several tests that call it
    /// from Swift's own threads can stop each other for good.
    static func recognized(_ data: Data) async throws -> String {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global().async { done.resume(with: Result { try read(data) }) }
        }
    }

    private static func read(_ data: Data) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(data: data, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

/// Stands in for a real reader: says what the test tells it to.
struct FixedReader: DocumentReader {
    var formats: Set<DocumentFormat> = [.pdf, .png, .jpeg]
    var found: [Passage]
    var wait: @Sendable () async throws -> Void = {}
    func passages(of file: DocumentFile) async throws -> [Passage] {
        try await wait()
        return found
    }
}

extension [Handover] {
    var pictures: [HandoverPicture] { compactMap { if case .picture(let picture) = $0 { picture } else { nil } } }
    var words: String { compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n") }
}

extension ReaderHelper {
    /// A busy Mac can keep the helper from getting on for minutes.
    static var patient: ReaderHelper {
        var limits = Limits()
        (limits.pageSeconds, limits.totalSeconds) = (3_600, 7_200)
        return ReaderHelper(limits: limits)
    }
}

func handOver(
    _ url: URL, _ request: HandoverRequest = HandoverRequest(), passages: [Passage]? = nil,
    leaving ids: [String] = [], limits: HandoverLimits = HandoverLimits()
) async throws -> [Handover] {
    let file = try DocumentFile(reading: url)
    let registry = passages.map { DocumentRegistry.standard.adding(FixedReader(found: $0)) } ?? .standard
    // Time limits have their own tests. Here a busy Mac must not trip them.
    var limits = limits
    (limits.seconds, limits.readerSeconds) = (7_200, 7_200)
    return try await HandoverMaker(registry: registry, limits: limits, abandoned: AbandonedWork(), helper: .patient).make(
        request, file: file, name: url.lastPathComponent, marks: LeaveOut(ids: ids, sourceHash: file.hash))
}

func refusal(_ url: URL, limits: HandoverLimits) async -> HandoverError? {
    do { _ = try await handOver(url, limits: limits) } catch { return error as? HandoverError }
    return nil
}
