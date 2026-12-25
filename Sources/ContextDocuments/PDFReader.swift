import AppKit
import ContextDomain
import CoreGraphics
import Foundation
import PDFKit

/// PDF text page by page through PDFKit. A page with almost no embedded
/// text is rendered and read with Vision; a normal page never reaches it.
public struct PDFReader: DocumentReader {
    /// Below this many non-whitespace characters a page counts as scanned.
    static let almostNoText = 20
    /// Longest side of a page rendered for OCR.
    static let ocrLongSide = 2_000

    private let recognizer: any TextRecognizing

    public init(recognizer: any TextRecognizing = VisionTextRecognizer()) {
        self.recognizer = recognizer
    }

    public var formats: Set<DocumentFormat> { [.pdf] }

    public func passages(of file: DocumentFile) async throws -> [Passage] {
        guard file.size > 0 else { throw VisualDocumentError.empty }
        let document = try Self.loadPDF(at: file.url)
        var passages: [Passage] = []
        // One page at a time: each page, its text and any render are
        // released before the next page is touched, so memory does not
        // grow with the page count.
        for pageIndex in 0..<document.pageCount {
            try Task.checkCancellation()
            let pageNumber = pageIndex + 1
            let embeddedCount = try autoreleasepool { () throws -> Int in
                guard let page = document.page(at: pageIndex) else {
                    throw VisualDocumentError.damaged
                }
                return (page.string ?? "").filter { !$0.isWhitespace }.count
            }
            if embeddedCount >= Self.almostNoText {
                let pagePassages = try autoreleasepool { () throws -> [Passage] in
                    guard let page = document.page(at: pageIndex) else {
                        throw VisualDocumentError.damaged
                    }
                    return Self.paragraphPassages(of: page, pageNumber: pageNumber)
                }
                passages.append(contentsOf: pagePassages)
            } else {
                // Almost no embedded text: only now may Vision run.
                let image = try autoreleasepool { () throws -> CGImage in
                    guard let page = document.page(at: pageIndex) else {
                        throw VisualDocumentError.damaged
                    }
                    return try Self.render(page: page, maxLongSide: Self.ocrLongSide)
                }
                let blocks = try await recognizer.recognizeText(inPNG: VisualImageIO.pngData(of: image))
                passages.append(contentsOf: blocks.enumerated().map { index, block in
                    Passage(
                        id: Passage.id("p", pageNumber, index + 1),
                        text: block.text,
                        place: "Page \(pageNumber)",
                        areas: [PassageArea(page: pageNumber, x: block.x, y: block.y, width: block.width, height: block.height)]
                    )
                })
            }
        }
        try Task.checkCancellation()
        try file.checkUnchanged()
        return passages
    }

    /// Opens a PDF or throws the typed outcome: locked is never an empty
    /// document, and an unopenable file is damaged, not "no text".
    static func loadPDF(at url: URL) throws -> PDFDocument {
        guard let document = PDFDocument(url: url) else { throw VisualDocumentError.damaged }
        if document.isLocked { throw VisualDocumentError.lockedPDF }
        guard document.pageCount > 0 else { throw VisualDocumentError.empty }
        return document
    }

    /// Renders the crop box as displayed (rotation honoured) into a bitmap
    /// whose longest side is `maxLongSide`. Plain `draw(with:to:)` already
    /// applies rotation and crop clipping; adding `transform(for:)`
    /// double-transforms the page off-canvas (verified by experiment).
    static func render(page: PDFPage, maxLongSide: Int) throws -> CGImage {
        let crop = page.bounds(for: .cropBox)
        guard crop.width > 0, crop.height > 0, maxLongSide > 0 else {
            throw VisualDocumentError.damaged
        }
        let rotated = [90, 270].contains(normalizedRotation(page))
        let displayWidth = rotated ? crop.height : crop.width
        let displayHeight = rotated ? crop.width : crop.height
        let scale = CGFloat(maxLongSide) / max(displayWidth, displayHeight)
        let width = max(1, Int((displayWidth * scale).rounded()))
        let height = max(1, Int((displayHeight * scale).rounded()))
        return try render(page: page, pixelWidth: width, pixelHeight: height)
    }

    static func render(page: PDFPage, pixelWidth: Int, pixelHeight: Int) throws -> CGImage {
        guard pixelWidth > 0, pixelHeight > 0 else { throw VisualDocumentError.damaged }
        let crop = page.bounds(for: .cropBox)
        let rotated = [90, 270].contains(normalizedRotation(page))
        let displayWidth = rotated ? crop.height : crop.width
        let displayHeight = rotated ? crop.width : crop.height
        let scaleX = CGFloat(pixelWidth) / displayWidth
        let scaleY = CGFloat(pixelHeight) / displayHeight
        guard let context = CGContext(
            data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw VisualDocumentError.damaged }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        context.scaleBy(x: scaleX, y: scaleY)
        page.draw(with: .cropBox, to: context)
        guard let image = context.makeImage() else { throw VisualDocumentError.damaged }
        return image
    }

    static func normalizedRotation(_ page: PDFPage) -> Int {
        let rotation = page.rotation % 360
        return rotation < 0 ? rotation + 360 : rotation
    }

    /// Paragraphs from PDFKit's text: lines are the string's newline runs,
    /// a larger vertical gap starts a new paragraph. Each line contributes
    /// one area covering the whole line, slightly outset, converted
    /// crop-and-rotation aware into top-left fractions.
    static func paragraphPassages(of page: PDFPage, pageNumber: Int) -> [Passage] {
        let fullText = page.string ?? ""
        let crop = page.bounds(for: .cropBox)
        guard crop.width > 0, crop.height > 0 else { return [] }

        struct Line { var text: String; var rect: CGRect }
        var lines: [Line] = []
        var rangeStart = fullText.startIndex

        func finishLine(upTo end: String.Index) {
            let raw = fullText[rangeStart..<end]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return }
            let nsRange = NSRange(raw.startIndex..<raw.endIndex, in: fullText)
            var rect: CGRect?
            if let selection = page.selection(for: nsRange), !selection.bounds(for: page).isEmpty {
                rect = selection.bounds(for: page)
            } else {
                var union: CGRect = .null
                for index in nsRange.location..<nsRange.location + nsRange.length {
                    union = union.union(page.characterBounds(at: index))
                }
                if !union.isNull, !union.isEmpty { rect = union }
            }
            guard let rect else { return }
            let outset = rect.insetBy(
                dx: -max(1.5, crop.width * 0.004),
                dy: -max(1.5, rect.height * 0.12)
            )
            // Lines wholly outside the crop box are not on the shown page.
            guard outset.intersects(crop) else { return }
            lines.append(Line(text: String(trimmed), rect: outset.intersection(crop)))
        }

        var index = fullText.startIndex
        while index < fullText.endIndex {
            if fullText[index] == "\n" {
                finishLine(upTo: index)
                rangeStart = fullText.index(after: index)
            }
            index = fullText.index(after: index)
        }
        finishLine(upTo: fullText.endIndex)

        var paragraphs: [[Line]] = []
        for line in lines {
            if let previous = paragraphs.last?.last {
                let gap = previous.rect.minY - line.rect.maxY
                let threshold = 0.9 * max(previous.rect.height, line.rect.height)
                if gap > threshold {
                    paragraphs.append([line])
                    continue
                }
            }
            if paragraphs.isEmpty {
                paragraphs.append([line])
            } else {
                paragraphs[paragraphs.count - 1].append(line)
            }
        }

        let rotation = normalizedRotation(page)
        return paragraphs.enumerated().compactMap { number, paragraph in
            let areas = paragraph.compactMap { line in
                displayArea(line.rect, crop: crop, rotation: rotation, page: pageNumber)
            }
            guard !areas.isEmpty else { return nil }
            return Passage(
                id: Passage.id("p", pageNumber, number + 1),
                text: paragraph.map(\.text).joined(separator: " "),
                place: "Page \(pageNumber)",
                areas: areas
            )
        }
    }

    /// Page-space rect (unrotated, bottom-left origin, crop-relative) to a
    /// top-left fraction of the page as displayed.
    static func displayArea(_ rect: CGRect, crop: CGRect, rotation: Int, page: Int) -> PassageArea? {
        let u0 = (rect.minX - crop.minX) / crop.width
        let u1 = (rect.maxX - crop.minX) / crop.width
        let v0 = (rect.minY - crop.minY) / crop.height
        let v1 = (rect.maxY - crop.minY) / crop.height
        let corners = [(u0, v0), (u1, v0), (u0, v1), (u1, v1)].map { u, v -> (Double, Double) in
            switch rotation {
            case 90: return (v, u)
            case 180: return (1 - u, v)
            case 270: return (1 - v, 1 - u)
            default: return (u, 1 - v)
            }
        }
        var minX = corners[0].0, maxX = corners[0].0, minY = corners[0].1, maxY = corners[0].1
        for corner in corners.dropFirst() {
            minX = min(minX, corner.0); maxX = max(maxX, corner.0)
            minY = min(minY, corner.1); maxY = max(maxY, corner.1)
        }
        let x = max(0, minX), y = max(0, minY)
        let width = min(1, maxX) - x, height = min(1, maxY) - y
        guard width > 0, height > 0 else { return nil }
        return PassageArea(page: page, x: x, y: y, width: width, height: height)
    }
}
