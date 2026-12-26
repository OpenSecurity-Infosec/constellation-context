import AppKit

/// Context's mark as a menu bar glyph: one color, drawn in code from the same
/// shapes as `Brand/context-glyph.svg` (1024 grid), so it is sharp at any scale
/// and the system tints it for light and dark bars.
///
/// To switch the mark, change `current` here and run `Scripts/build-icon.sh`
/// with the matching SVG from `Brand/alternatives` for the app icon.
enum ContextMark {
    enum Shape: CaseIterable, Sendable {
        /// A pilcrow whose second stem is a caret. The chosen mark.
        case pilcrow
        /// Two pages with a shared middle (`Brand/alternatives/b-glyph.svg`).
        case sharedPages
        /// Brackets holding a page (`Brand/alternatives/c-glyph.svg`).
        case brackets
    }

    /// The mark in use. One line to change.
    static let current: Shape = .pilcrow

    static let accessibilityLabel = "Context"
    static let menuBarPoints: CGFloat = 18

    /// A template image: only its shape matters, the menu bar colors it.
    static func image(size: CGFloat = menuBarPoints, shape: Shape = current) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            draw(shape, in: rect)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityLabel
        return image
    }

    /// Puts the mark on a status item's button, with its accessibility label.
    @MainActor
    static func apply(to button: NSStatusBarButton?) {
        guard let button else { return }
        button.image = image()
        button.imageScaling = .scaleNone
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(accessibilityLabel)
        button.toolTip = accessibilityLabel
    }

    // MARK: Drawing (1024 grid, y down)

    private static func draw(_ shape: Shape, in rect: NSRect) {
        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }
        let move = NSAffineTransform()
        move.translateX(by: rect.minX, yBy: rect.minY)
        move.scaleX(by: rect.width / 1024, yBy: rect.height / 1024)
        move.concat()
        NSColor.black.set()
        switch shape {
        case .pilcrow: drawPilcrow()
        case .sharedPages: drawSharedPages()
        case .brackets: drawBrackets()
        }
    }

    private static func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, radius: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: radius, yRadius: radius)
    }

    private static func drawPilcrow() {
        // The bowl: a half circle of radius 230 on the left of x 540, as two quarter curves.
        let k: CGFloat = 0.5523 * 230
        let bowl = NSBezierPath()
        bowl.move(to: NSPoint(x: 540, y: 90))
        bowl.line(to: NSPoint(x: 400, y: 90))
        bowl.curve(to: NSPoint(x: 170, y: 320), controlPoint1: NSPoint(x: 400 - k, y: 90), controlPoint2: NSPoint(x: 170, y: 320 - k))
        bowl.curve(to: NSPoint(x: 400, y: 550), controlPoint1: NSPoint(x: 170, y: 320 + k), controlPoint2: NSPoint(x: 400 - k, y: 550))
        bowl.line(to: NSPoint(x: 540, y: 550))
        bowl.close()
        bowl.fill()
        box(480, 90, 124, 844, radius: 62).fill()
        box(730, 90, 124, 844, radius: 62).fill()
    }

    private static func drawSharedPages() {
        let first = box(135, 115, 520, 560, radius: 70)
        let second = box(369, 349, 520, 560, radius: 70)
        for page in [first, second] {
            page.lineWidth = 90
            page.stroke()
        }
        // Where the two pages meet is filled.
        NSGraphicsContext.saveGraphicsState()
        first.addClip()
        second.fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func drawBrackets() {
        for points in [
            [NSPoint(x: 350, y: 90), NSPoint(x: 130, y: 90), NSPoint(x: 130, y: 934), NSPoint(x: 350, y: 934)],
            [NSPoint(x: 674, y: 90), NSPoint(x: 894, y: 90), NSPoint(x: 894, y: 934), NSPoint(x: 674, y: 934)],
        ] {
            let bracket = NSBezierPath()
            bracket.move(to: points[0])
            points.dropFirst().forEach { bracket.line(to: $0) }
            bracket.lineWidth = 120
            bracket.lineCapStyle = .round
            bracket.lineJoinStyle = .round
            bracket.stroke()
        }
        box(378, 250, 268, 524, radius: 44).fill()
    }
}
