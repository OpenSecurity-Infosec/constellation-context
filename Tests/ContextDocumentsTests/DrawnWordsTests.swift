import AppKit
@testable import ContextDocuments
import ContextDomain
import CoreText
import Foundation
import PDFKit
import Testing

/// Words drawn as shapes must not get lost, and pages without any must not
/// wait for Vision.
@Suite struct DrawnWordsTests {
    private static let size = CGSize(width: 612, height: 792)

    private static func pdf(_ pages: Int = 1, _ draw: (CGContext) -> Void) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        for _ in 0..<pages {
            context.beginPDFPage(nil)
            draw(context)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private static func line(_ text: String, _ font: String, _ size: CGFloat) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(
            string: text, attributes: [.font: NSFont(name: font, size: size) ?? .systemFont(ofSize: size)]))
    }

    private static func write(_ text: String, _ c: CGContext, _ x: Double, _ y: Double, _ size: CGFloat = 12, _ font: String = "Helvetica") {
        c.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line(text, font, size), c)
    }

    /// The letters as shapes, as design programs export them.
    private static func outline(_ text: String, _ c: CGContext, _ x: Double, _ y: Double, _ size: CGFloat, _ font: String = "Helvetica") {
        for run in CTLineGetGlyphRuns(line(text, font, size)) as? [CTRun] ?? [] {
            for at in 0..<CTRunGetGlyphCount(run) {
                var glyph = CGGlyph(), place = CGPoint.zero
                CTRunGetGlyphs(run, CFRange(location: at, length: 1), &glyph)
                CTRunGetPositions(run, CFRange(location: at, length: 1), &place)
                var move = CGAffineTransform(translationX: x + place.x, y: y + place.y)
                guard let path = CTFontCreatePathForGlyph(CTFontCreateWithName(font as CFString, size, nil), glyph, &move) else { continue }
                c.addPath(path)
                c.fillPath()
            }
        }
    }

    @Sendable private static func paragraph(_ c: CGContext) {
        for row in 0..<12 { write("The window opens on Monday and closes when the ferry returns, page row \(row).", c, 72, 700 - 16 * Double(row), 11, row % 3 == 0 ? "Times-Italic" : "Helvetica") }
    }

    private static func calls(_ data: Data) throws -> Int {
        let counter = CountingRecognizer()
        _ = try Fixtures.read(data, recognizer: counter)
        return counter.calls
    }

    // MARK: - Words

    @Test func wordsDrawnAsShapesReachVisionAndAreAdded() async throws {
        try await Fixtures.waitForVision()
        let url = try Fixtures.temp(Self.pdf { c in
            Self.write("Harbour lanterns guide the ferry home tonight", c, 72, 700, 14)
            Self.outline("Secret lantern price 4711", c, 72, 500, 24)
        }, "pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let found = try await DocumentRegistry.standard.adding(PDFReader()).open(url).passagesForPerson
        #expect(found.map(\.text) == ["Harbour lanterns guide the ferry home tonight", "Secret lantern price 4711"])
        #expect(found.last?.id == "r1#1" && found.last?.areas.isEmpty == false)
    }

    @Test(arguments: ["small", "large", "one word", "white on blue", "a pattern", "a handmade letter shape"])
    func drawnWordsAreNoticed(_ how: String) throws {
        let data = try Self.pdf { c in
            Self.paragraph(c)
            switch how {
            case "small": Self.outline("Fees are due in thirty days", c, 72, 300, 8)
            case "large": Self.outline("Lantern", c, 72, 300, 90)
            case "one word": Self.outline("Secret", c, 72, 300, 16, "Times-Roman")
            case "white on blue":
                c.setFillColor(CGColor(red: 0.1, green: 0.2, blue: 0.6, alpha: 1))
                c.fill(CGRect(x: 60, y: 280, width: 300, height: 60))
                c.setFillColor(.white)
                Self.outline("Secret lantern", c, 72, 300, 20)
            case "a pattern":
                c.setFillColor(CGColor(gray: 0.45, alpha: 1))
                Self.outline("Draft lantern", c, 72, 300, 30, "Courier")
            default:
                c.setLineWidth(1.5)
                for at in 0..<8 {
                    let x = 72 + 22 * Double(at)
                    c.move(to: CGPoint(x: x, y: 300))
                    c.addCurve(to: CGPoint(x: x + 14, y: 300 + 3 * Double(at % 4)), control1: CGPoint(x: x + 2, y: 330), control2: CGPoint(x: x + 9 + Double(at), y: 270))
                    c.addLine(to: CGPoint(x: x + 4, y: 312))
                }
                c.strokePath()
            }
        }
        #expect(try Self.calls(data) == 1)
    }

    // MARK: - Pages that stay quick

    private static let ordinary: [(name: String, draw: @Sendable (CGContext) -> Void)] = [
        ("nothing", { _ in }),
        ("text", paragraph),
        ("text and rules", { c in
            paragraph(c)
            for y in [480.0, 474, 60] { c.stroke(CGRect(x: 72, y: y, width: 468, height: 0.5)) }
        }),
        ("a table", { c in
            for row in 0...12 {
                c.stroke(CGRect(x: 72, y: 400 + 20 * Double(row), width: 460, height: 0.01), width: 0.6)
                if row < 12 { for column in 0..<4 { write("Cell \(row).\(column)", c, 78 + 115 * Double(column), 406 + 20 * Double(row), 10) } }
            }
            for column in 0...4 { c.stroke(CGRect(x: 72 + 115 * Double(column), y: 400, width: 0.01, height: 240), width: 0.6) }
        }),
        ("a table with colours and boxes", { c in
            for row in 0..<10 {
                c.setFillColor(CGColor(gray: row % 2 == 0 ? 0.8 : 1, alpha: 1))
                c.fill(CGRect(x: 72, y: 400 + 20 * Double(row), width: 460, height: 20))
                c.stroke(CGRect(x: 80, y: 405 + 20 * Double(row), width: 10, height: 10), width: 0.8)
                c.setFillColor(.black)
                write("Checklist item number \(row)", c, 100, 406 + 20 * Double(row), 10)
            }
        }),
        ("a bar chart", { c in
            paragraph(c)
            c.stroke(CGRect(x: 100, y: 200, width: 400, height: 0.01), width: 1)
            for bar in 0..<12 {
                c.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 1))
                c.fill(CGRect(x: 110 + 32 * Double(bar), y: 200, width: 20, height: 20 + 13 * Double(bar * 7 % 11)))
                c.setFillColor(.black)
                write("Q\(bar)", c, 112 + 32 * Double(bar), 186, 9)
            }
        }),
        ("a line chart with a grid", { c in
            paragraph(c)
            for y in 0..<6 { c.stroke(CGRect(x: 100, y: 200 + 40 * Double(y), width: 400, height: 0.01), width: 0.4) }
            for line in 0..<3 {
                c.setStrokeColor(CGColor(red: 0.3 * Double(line), green: 0.4, blue: 0.8, alpha: 1))
                c.setLineWidth(1.5)
                c.addLines(between: (0..<20).map { CGPoint(x: 100 + 20 * Double($0), y: 260 + 40 * Double(line) + 25 * sin(Double($0 + 3 * line))) })
                c.strokePath()
            }
        }),
        ("a pie chart", { c in
            paragraph(c)
            var from = 0.0
            for (index, part) in [0.3, 0.25, 0.2, 0.15, 0.1].enumerated() {
                c.setFillColor(CGColor(red: 0.2 * Double(index), green: 0.6, blue: 0.9 - 0.15 * Double(index), alpha: 1))
                c.move(to: CGPoint(x: 300, y: 300))
                c.addArc(center: CGPoint(x: 300, y: 300), radius: 100, startAngle: from, endAngle: from + part * 2 * .pi, clockwise: false)
                c.fillPath()
                from += part * 2 * .pi
            }
        }),
        ("a scatter chart", { c in
            paragraph(c)
            for dot in 0..<60 { c.fillEllipse(in: CGRect(x: 100 + Double(dot * 37 % 400), y: 200 + Double(dot * 53 % 250), width: 6, height: 6)) }
        }),
        ("bullets, ticks and arrows", { c in
            for row in 0..<8 {
                write("An item in the list with number \(row)", c, 100, 600 - 20 * Double(row))
                c.fillEllipse(in: CGRect(x: 84, y: 602 - 20 * Double(row), width: 5, height: 5))
            }
            for at in 0..<3 { c.addLines(between: [CGPoint(x: 100 + 60 * at, y: 300), CGPoint(x: 140 + 60 * at, y: 300), CGPoint(x: 132 + 60 * at, y: 306)]); c.strokePath() }
        }),
        ("a sign as a logo", { c in
            paragraph(c)
            c.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.2, alpha: 1))
            c.fillEllipse(in: CGRect(x: 72, y: 740, width: 30, height: 30))
            c.setFillColor(.white)
            c.fill(CGRect(x: 80, y: 752, width: 14, height: 6))
        }),
    ]

    @Test func tablesAndChartsDoNotWaitForVision() throws {
        let sent = try Self.ordinary.filter { try Self.calls(Self.pdf(1, $0.draw)) > 0 }.map(\.name)
        #expect(sent == [], "\(sent.count) of \(Self.ordinary.count) kinds of page went")
    }

    /// A name drawn as shapes can hold words, so it is looked at.
    @Test func aLogoWithANameIsLookedAt() throws {
        #expect(try Self.calls(Self.pdf { c in
            Self.paragraph(c)
            Self.outline("Larkspur & Sons", c, 72, 750, 18, "Georgia-Bold")
        }) == 1)
    }

    // MARK: - Without Vision

    /// A page may be a strip a few pixels high or wide.
    @Test(arguments: ["0 0 2000 10", "0 0 10 2000", "0 0 3000 1"])
    func aVeryThinPageIsRead(_ box: String) throws {
        let page = Fixtures.RawPage("0 g 1 0.2 2 0.6 re 5 0.2 1 0.3 re f 3 0 m 9 1 l S", more: "/MediaBox [\(box)]")
        let data = Fixtures.rawPDF([page])
        let size = try #require(PDFDocument(data: data)?.page(at: 0)).bounds(for: .cropBox).size
        try #require(min(size.width, size.height) <= 10, "the page isn't thin")
        _ = try Fixtures.read(data)
    }

    @Test func aPageThatNobodyCouldCheckSaysSo() throws {
        let data = try Self.pdf { c in
            Self.write("Harbour lanterns guide the ferry home tonight", c, 72, 700, 14)
            Self.outline("Secret lantern price 4711", c, 72, 500, 24)
        }
        var found: [Passage] = []
        try PDFReader.read(data, includesHidden: false, recognizer: nil) { found += $0 }
        #expect(found.map(\.id) == ["p1#1", "u1#2"])
        #expect(found.last?.text.contains("couldn't check them for words") == true)
        #expect(found.last?.areas == [PassageArea(page: 1, x: 0, y: 0, width: 1, height: 1)])

        found = []
        try PDFReader.read(Self.pdf(1, Self.paragraph), includesHidden: false, recognizer: nil) { found += $0 }
        #expect(!found.contains { $0.id.hasPrefix("u") }, "nothing to check")
    }
}
