import AppKit
import ContextDomain
import InkCore

/// The last picture of the board, kept while it is being panned. Each frame
/// moves it and draws only the edges that came into view. It moves by whole
/// pixels, so it is the same picture as one drawn from the start.
@MainActor
final class WhiteboardPanning {
    /// Everything the picture depends on but the place of the camera.
    struct Look: Equatable {
        let board: ObjectIdentifier
        let revision: Int
        let zoom: Double
        let size: CGSize
        let scale: Double
        let isDark: Bool
        let theme: ColorTheme
    }

    private var look: Look?
    private var offset = Point2D.zero
    private var bitmap: CGContext?

    /// Draws a pan into `ctx`. False when this is not one: the board, the zoom
    /// or the window changed since the last frame.
    func draw(_ look: Look, offset: Point2D, in ctx: CGContext, paint: (CGContext, CGRect) -> Void) -> Bool {
        let isPan = self.look == look && self.offset != offset
        if self.look != look { bitmap = nil }
        defer { (self.look, self.offset) = (look, offset) }
        guard isPan || (bitmap != nil && self.offset == offset) else { return false }

        let (width, height) = (Int((look.size.width * look.scale).rounded(.up)), Int((look.size.height * look.scale).rounded(.up)))
        let across = Int(((offset.x - self.offset.x) * look.scale).rounded())
        let down = Int(((offset.y - self.offset.y) * look.scale).rounded())
        var edges: [CGRect] = []
        if let bitmap, abs(across) < width, abs(down) < height {
            move(bitmap, across, down)
            if across != 0 { edges.append(CGRect(x: across > 0 ? 0 : width + across, y: 0, width: abs(across), height: height)) }
            if down != 0 { edges.append(CGRect(x: 0, y: down > 0 ? 0 : height + down, width: width, height: abs(down))) }
        } else {
            bitmap = bitmap ?? makeBitmap(width, height, look.scale, like: ctx)
            edges = [CGRect(x: 0, y: 0, width: width, height: height)]
        }
        guard let bitmap else { return false }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
        for edge in edges {
            let part = edge.applying(CGAffineTransform(scaleX: 1 / look.scale, y: 1 / look.scale))
            bitmap.saveGState()
            bitmap.clip(to: part)
            paint(bitmap, part)
            bitmap.restoreGState()
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let image = bitmap.makeImage() else { return false }
        ctx.saveGState()
        ctx.interpolationQuality = .none
        ctx.setBlendMode(.copy)
        ctx.translateBy(x: 0, y: Double(height) / look.scale)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: Double(width) / look.scale, height: Double(height) / look.scale))
        ctx.restoreGState()
        return true
    }

    /// Top left is 0, 0 and one unit is a point, as in the view.
    private func makeBitmap(_ width: Int, _ height: Int, _ scale: Double, like ctx: CGContext) -> CGContext? {
        // The colours of the screen, or every frame would be converted.
        let space = ctx.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)
        guard width > 0, height > 0, let space, let bitmap = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        bitmap.translateBy(x: 0, y: Double(height))
        bitmap.scaleBy(x: scale, y: -scale)
        return bitmap
    }

    private func move(_ bitmap: CGContext, _ across: Int, _ down: Int) {
        guard across != 0 || down != 0, let data = bitmap.data else { return }
        let row = bitmap.bytesPerRow
        let kept = (bitmap.width - abs(across)) * 4
        let rows = 0..<(bitmap.height - abs(down))
        let (from, to) = (max(-across, 0) * 4, max(across, 0) * 4)
        let (first, second) = (max(-down, 0), max(down, 0))
        func copy(_ index: Int) {
            memmove(data + (index + second) * row + to, data + (index + first) * row + from, kept)
        }
        if down > 0 { rows.reversed().forEach(copy) } else { rows.forEach(copy) }
    }
}
