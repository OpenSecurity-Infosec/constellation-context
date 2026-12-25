import AppKit
@testable import ContextApp
import Testing

/// The menu bar glyph: a template image of the right size that is not empty.
/// Nothing here opens a window.
@MainActor
@Suite struct ContextMarkTests {
    /// Share of pixels that carry ink when the glyph is drawn at 2x.
    private func coverage(_ image: NSImage, scale: Int = 2) -> Double {
        let pixels = Int(image.size.width) * scale
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return 0 }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        var inked = 0
        for y in 0..<pixels { for x in 0..<pixels where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { inked += 1 } }
        return Double(inked) / Double(pixels * pixels)
    }

    @Test func glyphIsATemplateImageOfMenuBarSize() {
        let image = ContextMark.image()
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 18, height: 18))
        #expect(image.accessibilityDescription == "Context")
    }

    @Test(arguments: ContextMark.Shape.allCases)
    func everyShapeDrawsInkWithoutFillingTheBox(shape: ContextMark.Shape) {
        let image = ContextMark.image(shape: shape)
        #expect(image.isTemplate)
        let share = coverage(image)
        #expect(share > 0.12, "the glyph is nearly empty")
        #expect(share < 0.7, "the glyph is a filled box")
    }
}
