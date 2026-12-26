import AppKit
import ContextDomain
import InkCore

/// A board drawn small, for its row. A very full one keeps its sign instead:
/// drawing happens on the main thread.
@MainActor
enum PackBoardThumb {
    static let mostShapes = 1_500

    static func make(_ url: URL) async -> CGImage? {
        let file = await Task.detached { () -> BoardFile? in
            guard let found = try? BoardDisk.read(url) else { return nil }
            return try? BoardFile(found.data)
        }.value
        guard let file, !Task.isCancelled else { return nil }
        let shapes = file.board.elements.filter { !$0.isDeleted }
        guard !shapes.isEmpty, shapes.count <= mostShapes else { return nil }
        let editor = BoardEditor(file: file)
        var all: Rect2D?
        for shape in shapes {
            guard let box = editor.bounds(of: shape.id) else { continue }
            guard let old = all else { all = box; continue }
            let (x, y) = (min(old.minX, box.minX), min(old.minY, box.minY))
            all = Rect2D(x: x, y: y, width: max(old.maxX, box.maxX) - x, height: max(old.maxY, box.maxY) - y)
        }
        guard var rect = all else { return nil }
        // The shape of the little picture, with some air around it.
        let height = max(rect.height * 1.14, rect.width * 1.14 * 44 / 64), width = height * 64 / 44
        rect = Rect2D(x: rect.minX - (width - rect.width) / 2, y: rect.minY - (height - rect.height) / 2, width: width, height: height)
        let painter = WhiteboardPainter()
        painter.follow(NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing())
        guard let png = painter.picture(of: editor, in: rect, longestSide: 192), let drawn = PackReader.small(png),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: drawn.width, height: drawn.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let frame = CGRect(x: 0, y: 0, width: drawn.width, height: drawn.height)
        ctx.setFillColor(painter.token(.deep).cgColor)
        ctx.fill(frame)
        ctx.draw(drawn, in: frame)
        return ctx.makeImage()
    }
}
