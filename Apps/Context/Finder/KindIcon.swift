import AppKit
import ContextDomain

/// The finder's signs, one for each kind of thing. Drawn like `CtxIcon`: lines
/// on a 16 by 16 grid with round ends, 1.4 wide, scaled to 18.
enum KindIcon: Hashable, CaseIterable {
    case note, document, page, code, picture, database, grid, board
    case skill, voice, prompt, rules, pack
    case search

    static let size: CGFloat = 18
    private static let line: CGFloat = 1.4

    static func of(_ item: FinderItem) -> KindIcon {
        if let kind = item.aiKind {
            return switch kind {
            case .skill: .skill
            case .voice: .voice
            case .prompt: .prompt
            case .rules: .rules
            case .pack: .pack
            }
        }
        return switch item.kind {
        case .note, .text, .word: .note
        case .code: .code
        case .image: .picture
        case .pdf: .document
        case .table: ["csv", "tsv"].contains((item.path as NSString).pathExtension.lowercased()) ? .grid : .database
        case .board: .board
        case .other: .page
        }
    }

    /// On the 16 grid, with y going down.
    var path: NSBezierPath {
        let path = NSBezierPath()
        func lines(_ points: [(CGFloat, CGFloat)], closed: Bool = false) {
            for (index, point) in points.enumerated() {
                let at = NSPoint(x: point.0, y: point.1)
                if index == 0 { path.move(to: at) } else { path.line(to: at) }
            }
            if closed { path.close() }
        }
        func curve(_ x: CGFloat, _ y: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
            path.curve(to: NSPoint(x: x, y: y), controlPoint1: NSPoint(x: x1, y: y1), controlPoint2: NSPoint(x: x2, y: y2))
        }
        switch self {
        case .note, .document, .page:
            lines([(4, 2), (10, 2), (13, 5), (13, 14), (4, 14)], closed: true)
            if self == .document { lines([(10, 2), (10, 5), (13, 5)]) }
            if self == .note {
                lines([(6.5, 8), (10.5, 8)])
                lines([(6.5, 11), (10.5, 11)])
            }
        case .code:
            lines([(6, 4), (2.5, 8), (6, 12)])
            lines([(10, 4), (13.5, 8), (10, 12)])
        case .picture:
            lines([(2.5, 3), (13.5, 3), (13.5, 13), (2.5, 13)], closed: true)
            lines([(3, 11), (6, 8), (8.5, 10.5), (10.5, 8), (13, 11)])
        case .grid:
            lines([(2.5, 3), (13.5, 3), (13.5, 13), (2.5, 13)], closed: true)
            lines([(2.5, 6.5), (13.5, 6.5)])
            lines([(6.5, 3), (6.5, 13)])
        case .database:
            path.move(to: NSPoint(x: 3, y: 4))
            curve(13, 4, 3, 2, 13, 2)
            path.line(to: NSPoint(x: 13, y: 12))
            curve(3, 12, 13, 14, 3, 14)
            path.close()
            for y: CGFloat in [4, 8] {
                path.move(to: NSPoint(x: 3, y: y))
                curve(13, y, 3, y + 2, 13, y + 2)
            }
        case .board:
            path.move(to: NSPoint(x: 3, y: 11))
            curve(7, 8, 5, 4, 6, 4)
            curve(13, 3, 8, 12, 10, 11)
            lines([(3, 14), (13, 14)])
        case .skill:
            lines([(8, 1.8), (9.7, 5.7), (13.9, 6.1), (10.7, 8.9), (11.65, 13), (8, 10.85), (4.35, 13), (5.3, 8.9), (2.1, 6.1), (6.3, 5.7)], closed: true)
        case .voice:
            lines([(3, 13), (3.8, 10), (11, 2.8), (13.2, 5), (6, 12.2)], closed: true)
        case .prompt:
            lines([(2.5, 3), (13.5, 3), (13.5, 11), (7.5, 11), (4.5, 13.5), (4.5, 11), (2.5, 11)], closed: true)
        case .rules:
            for (y, end) in [(4, 13.5), (8, 13.5), (12, 11)] as [(CGFloat, CGFloat)] {
                // Round ends make a dot of it.
                lines([(3, y), (3.01, y)])
                lines([(6, y), (end, y)])
            }
        case .pack:
            lines([(2.5, 5), (8, 2), (13.5, 5), (13.5, 11), (8, 14), (2.5, 11)], closed: true)
            lines([(2.5, 5), (8, 8), (13.5, 5)])
            lines([(8, 8), (8, 14)])
        case .search:
            path.appendOval(in: NSRect(x: 2, y: 2, width: 10, height: 10))
            lines([(10.7, 10.7), (14, 14)])
        }
        path.lineWidth = Self.line
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        return path
    }

    /// In a flipped view.
    @MainActor
    func draw(in frame: NSRect, _ color: NSColor) {
        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }
        context.cgContext.translateBy(x: frame.minX, y: frame.minY)
        context.cgContext.scaleBy(x: frame.width / 16, y: frame.height / 16)
        color.setStroke()
        path.stroke()
    }

    /// For an image view, which gives it its color.
    @MainActor
    func image(_ size: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { frame in
            MainActor.assumeIsolated { draw(in: frame, .black) }
            return true
        }
        image.isTemplate = true
        return image
    }
}
