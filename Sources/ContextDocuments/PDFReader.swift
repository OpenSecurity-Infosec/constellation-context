import ContextDomain
import CoreGraphics
import Foundation
import PDFKit

/// PDF text page by page, as the person sees it: PDFKit's words, what is
/// filled in or stamped on top, and Vision's words where a page shows images.
/// The helper does the work.
public struct PDFReader: DocumentReader {
    /// CoreGraphics counts from the first page to find any page, so the time
    /// grows with the square of the page count.
    public static let maxPages = 5_000
    /// Longest side of a page as drawn for Vision and for finding words that
    /// can't be seen.
    static let longSide = 2_000

    private let helper: ReaderHelper
    private let includesHiddenText: Bool

    /// - Parameter includesHiddenText: words nobody can see on the page are
    ///   normally left out, and a passage says so. True puts them back, once
    ///   the person has asked for it.
    public init(helper: ReaderHelper = ReaderHelper(), includesHiddenText: Bool = false) {
        self.helper = helper
        self.includesHiddenText = includesHiddenText
    }

    public var formats: Set<DocumentFormat> { [.pdf] }

    public func passages(of file: DocumentFile) async throws -> [Passage] {
        guard file.size > 0 else { throw VisualDocumentError.empty }
        return try await helper.passages(of: file, options: includesHiddenText ? ["hidden"] : [])
    }

    // MARK: - In the helper

    /// Gives each page's passages as soon as they are known.
    static func read(
        _ data: Data, includesHidden: Bool, recognizer: any TextRecognizing = VisionTextRecognizer(),
        page give: ([Passage]) throws -> Void
    ) throws {
        let document = try open(data)
        for number in 1...document.pageCount {
            // Each page and its drawing go before the next one comes.
            try autoreleasepool {
                try give(PDFPageText(page(number, of: document), number: number)
                    .passages(includesHidden: includesHidden, recognizer: recognizer))
            }
        }
    }

    static func sizes(_ data: Data) throws -> [CGSize] {
        let document = try open(data)
        return try (1...document.pageCount).map { number in try autoreleasepool { try shownSize(page(number, of: document)) } }
    }

    static func picture(_ data: Data, page number: Int, longSide: Int) throws -> Data {
        let document = try open(data)
        // A page doesn't keep its document, and draws badly without it.
        defer { withExtendedLifetime(document) {} }
        let page = try page(number, of: document)
        let links = page.annotations.prefix(5_000).compactMap { note -> PagePicture.Link? in
            guard note.type == "Link", let url = note.url, PagePicture.Link.isAllowed(url),
                  let area = displayArea(note.bounds, on: page, number: number) else { return nil }
            return PagePicture.Link(area: area, url: url)
        }
        return try PagePicture.answer(draw(page, longSide: longSide), links: links)
    }

    /// Locked is never an empty document, and a file that can't be opened is
    /// damaged, not "no text".
    static func open(_ data: Data) throws -> PDFDocument {
        guard let document = PDFDocument(data: data) else { throw VisualDocumentError.damaged }
        if document.isLocked { throw VisualDocumentError.lockedPDF }
        guard document.pageCount > 0 else { throw VisualDocumentError.empty }
        guard document.pageCount <= maxPages else { throw VisualDocumentError.tooManyPages }
        return document
    }

    private static func page(_ number: Int, of document: PDFDocument) throws -> PDFPage {
        guard (1...document.pageCount).contains(number) else { throw VisualDocumentError.noSuchPage }
        guard let page = document.page(at: number - 1) else { throw VisualDocumentError.damaged }
        return page
    }

    // MARK: - The page as it is shown

    static func shownSize(_ page: PDFPage) throws -> CGSize {
        let crop = page.bounds(for: .cropBox)
        guard crop.width > 0, crop.height > 0, crop.width.isFinite, crop.height.isFinite else { throw VisualDocumentError.damaged }
        return page.rotation % 180 == 0 ? crop.size : CGSize(width: crop.height, height: crop.width)
    }

    static func render(page: PDFPage, maxLongSide: Int) throws -> CGImage {
        guard let image = try draw(page, longSide: maxLongSide).makeImage() else { throw VisualDocumentError.damaged }
        return image
    }

    /// The crop box upright. `draw(with:to:)` applies the rotation and the
    /// crop itself; `transform(for:)` on top would do it twice.
    static func draw(_ page: PDFPage, longSide: Int) throws -> CGContext {
        let size = try shownSize(page)
        let scale = Double(longSide) / max(size.width, size.height)
        let sheet = try PagePicture.sheet(
            width: max(1, Int((size.width * scale).rounded())), height: max(1, Int((size.height * scale).rounded())))
        sheet.saveGState()
        sheet.scaleBy(x: Double(sheet.width) / size.width, y: Double(sheet.height) / size.height)
        page.draw(with: .cropBox, to: sheet)
        sheet.restoreGState()
        return sheet
    }

    /// From the page's own space (not rotated, from the bottom left) to
    /// fractions from the top left of the page as shown. Nil when none of it
    /// is on the page.
    static func displayArea(_ rect: CGRect, on page: PDFPage, number: Int) -> PassageArea? {
        let crop = page.bounds(for: .cropBox)
        let rect = rect.intersection(crop)
        guard rect.width > 0, rect.height > 0 else { return nil }
        let left = (rect.minX - crop.minX) / crop.width, right = (rect.maxX - crop.minX) / crop.width
        let bottom = (rect.minY - crop.minY) / crop.height, top = (rect.maxY - crop.minY) / crop.height
        return switch ((page.rotation % 360) + 360) % 360 {
        case 90: PassageArea(page: number, x: bottom, y: left, width: top - bottom, height: right - left)
        case 180: PassageArea(page: number, x: 1 - right, y: bottom, width: right - left, height: top - bottom)
        case 270: PassageArea(page: number, x: 1 - top, y: 1 - right, width: top - bottom, height: right - left)
        default: PassageArea(page: number, x: left, y: 1 - top, width: right - left, height: top - bottom)
        }
    }
}
