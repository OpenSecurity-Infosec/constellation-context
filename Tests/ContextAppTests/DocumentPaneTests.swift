import AppKit
@testable import ContextApp
import ContextDomain
import Foundation
import PDFKit
import SwiftUI
import Testing

@Suite struct DocumentPaneLayoutTests {
    @Test func fittedRectLetterboxesAPage() {
        let fitted = DocumentPaneLayout.fittedRect(in: CGSize(width: 1000, height: 600), pageSize: CGSize(width: 612, height: 792))
        #expect(fitted.height == 600)
        #expect(abs(fitted.width - 600 * 612 / 792) < 0.001)
        #expect(fitted.minX > 0)
        #expect(fitted.minY == 0)
    }

    @Test func fittedRectFillsWhenAspectMatches() {
        let fitted = DocumentPaneLayout.fittedRect(in: CGSize(width: 612, height: 792), pageSize: CGSize(width: 612, height: 792))
        #expect(fitted == CGRect(x: 0, y: 0, width: 612, height: 792))
    }

    @Test func areaRectMapsTopLeftFractions() {
        let fitted = CGRect(x: 100, y: 50, width: 400, height: 200)
        let rect = DocumentPaneLayout.rect(
            for: PassageArea(page: 3, x: 0.25, y: 0.5, width: 0.5, height: 0.25),
            in: fitted
        )
        #expect(rect == CGRect(x: 200, y: 150, width: 200, height: 50))
    }
}

/// Renders the real `PDFPane` light and dark to PNGs for comparison with
/// `canvas/Pdf.dc.html`, without Screen Recording permission. Opt-in:
/// set CONTEXT_SNAPSHOT_DIR to a temp folder outside the repo.
@MainActor
@Suite(.serialized) struct DocumentPaneSnapshotTests {
    nonisolated static let dir = ProcessInfo.processInfo.environment["CONTEXT_SNAPSHOT_DIR"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    private func pump(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func snap(_ window: NSWindow, _ name: String) throws {
        guard let dir = Self.dir else { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // PDFKit renders its page tiles asynchronously; give the run loop
        // a few turns and force a display pass before capturing, the same
        // way SnapshotTests captures the overlay and Library.
        for _ in 0..<4 {
            pump(0.5)
            window.contentView?.layoutSubtreeIfNeeded()
            window.contentView?.displayIfNeeded()
        }
        let view = try #require(window.contentView?.superview ?? window.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        // PDFKit's page tiles are layer-backed and do not flush into the
        // hosting view's bitmap offscreen, so draw the PDFView itself into
        // a bitmap and composite it over the capture, then multiply the
        // capture back inside its frame so the leave-out overlay (drawn
        // above the page on screen) survives.
        func findPV(_ v: NSView) -> PDFView? {
            if let pv = v as? PDFView { return pv }
            for s in v.subviews { if let f = findPV(s) { return f } }
            return nil
        }
        if let pv = window.contentView.flatMap(findPV), let base = rep.cgImage,
           let pdfPage = pv.document?.page(at: 0) {
            // PDFKit's layer-backed tiles do not flush into an offscreen
            // bitmap in some appearances (verified: light never arrives,
            // dark does), so render the page itself into the PDFView's
            // frame size — the same draw PDFKit performs — and composite
            // that. The pane's own chrome and overlay come from the real
            // hosting-view capture above.
            // Render into the page's own rect inside the PDFView (where
            // PDFKit puts it, convert(_:from:)), not the whole bounds:
            // the leave-out overlay is positioned from that same rect, so
            // text and overlay fractions share one origin.
            let crop = pdfPage.bounds(for: .cropBox)
            let pageViewRect = pv.convert(crop, from: pdfPage)
            let backing = window.backingScaleFactor
            let width = max(1, Int(pageViewRect.width * backing)), height = max(1, Int(pageViewRect.height * backing))
            if let pvContext = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                pvContext.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                pvContext.fill(CGRect(x: 0, y: 0, width: width, height: height))
                let rotated = [90, 270].contains(((pdfPage.rotation % 360) + 360) % 360)
                let displayW = rotated ? crop.height : crop.width
                let displayH = rotated ? crop.width : crop.height
                pvContext.scaleBy(x: CGFloat(width) / displayW, y: CGFloat(height) / displayH)
                pdfPage.draw(with: .cropBox, to: pvContext)
                if let pvImage = pvContext.makeImage() {
                    let scale = CGFloat(rep.pixelsWide) / max(1, view.bounds.width)
                    let frame = pv.convert(pageViewRect, to: view)
                    // The capture spans the titlebar strip above the
                    // content view; the page rect is in content coordinates,
                    // so shift it down by that strip (verified against the
                    // overlay, which the hosting capture places correctly).
                    let titlebarHeight = max(0, view.bounds.height - window.contentLayoutRect.height)
                    let cgRect = CGRect(
                        x: frame.minX * scale,
                        y: CGFloat(rep.pixelsHigh) - (frame.minY + frame.height) * scale - titlebarHeight * scale,
                        width: frame.width * scale,
                        height: frame.height * scale
                    )
                    if let context = CGContext(
                        data: nil, width: rep.pixelsWide, height: rep.pixelsHigh,
                        bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    ) {
                        context.draw(base, in: CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
                        context.saveGState()
                        context.clip(to: cgRect)
                        context.draw(pvImage, in: cgRect)
                        context.setBlendMode(.multiply)
                        context.draw(base, in: CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
                        context.restoreGState()
                        if let composited = context.makeImage() {
                            let outRep = NSBitmapImageRep(cgImage: composited)
                            if let png = outRep.representation(using: .png, properties: [:]) {
                                try png.write(to: dir.appendingPathComponent("\(name).png"))
                                return
                            }
                        }
                    }
                }
            }
        }
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    private func samplePDF() throws -> URL {
        func textOp(_ text: String, _ y: Double) -> String {
            "BT /F1 20 Tf 72 \(y) Td (\(text)) Tj ET\n"
        }
        let stream = textOp("Statement of work", 700)
            + textOp("Harbour lanterns guide the ferry", 650)
            + textOp("Fees are due within thirty days", 560)
            + textOp("One retest is included", 470)
        let content = "<< /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [4 0 R] /Count 1 >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 5 0 R /Resources << /Font << /F1 3 0 R >> >> >>",
            content,
        ]
        var out = "%PDF-1.4\n"
        var offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(out.utf8.count)
            out += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() {
            out += String(format: "%010d 00000 n \n", offset)
        }
        out += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ctx-pane-\(UUID().uuidString).pdf")
        try Data(out.utf8).write(to: url)
        return url
    }

    @Test(.enabled(if: dir != nil)) func pdfPaneLightAndDark() throws {
        let url = try samplePDF()
        defer { try? FileManager.default.removeItem(at: url) }
        // Fractions match the sample PDF's lines: Harbour baseline 650pt,
        // Fees baseline 560pt, both 20pt on a 612x792 page, x from 72pt.
        let passages = [
            Passage(id: "p1#1", text: "Harbour lanterns guide the ferry", place: "Page 1",
                    areas: [PassageArea(page: 1, x: 0.118, y: 0.156, width: 0.55, height: 0.032)]),
            Passage(id: "p1#2", text: "Fees are due within thirty days", place: "Page 1",
                    areas: [PassageArea(page: 1, x: 0.118, y: 0.270, width: 0.55, height: 0.032)]),
        ]
        let pane = PDFPane(
            title: "Statement of work.pdf",
            documentURL: url,
            pageSizes: [CGSize(width: 612, height: 792)],
            passages: passages,
            leftOutIDs: ["p1#2"],
            onToggleLeaveOut: { _ in }
        )
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 900, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        defer { window.orderOut(nil) }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentView = NSHostingView(rootView: pane)
        window.makeKeyAndOrderFront(nil)

        window.appearance = NSAppearance(named: .aqua)
        try snap(window, "c18-pdf-pane-light")
        window.appearance = NSAppearance(named: .darkAqua)
        try snap(window, "c18-pdf-pane-dark")
    }
}
