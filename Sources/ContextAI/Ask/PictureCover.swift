import Foundation

/// Where to paint on a picture of part of a board, from where things are on
/// the board. Pure arithmetic, so it can be tested without a picture.
public enum PictureCover {
    /// A box of whole pixels, from the picture's top left.
    public struct Pixels: Equatable, Sendable {
        public var x: Int
        public var y: Int
        public var width: Int
        public var height: Int
    }

    /// Room left round a box that is covered, in board units: a hand-drawn
    /// line and a letter's tail go a little beyond the box they belong to.
    public static let margin = 8.0

    /// `part` is what the picture shows; `pixelWidth` and `pixelHeight` are
    /// the picture's own size. A box that is not in the picture gives nil;
    /// one that is half in it is cut to the picture. Anything that is not a
    /// number covers the whole picture: never less than asked.
    public static func pixels(of box: LassoBox, in part: LassoBox, pixelWidth: Int, pixelHeight: Int) -> Pixels? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        let everything = Pixels(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
        guard part.width > 0, part.height > 0, part.width.isFinite, part.height.isFinite else { return everything }
        guard [box.minX, box.minY, box.maxX, box.maxY].allSatisfy(\.isFinite) else { return everything }
        let sx = Double(pixelWidth) / part.width, sy = Double(pixelHeight) / part.height
        guard sx.isFinite, sy.isFinite else { return everything }
        let left = ((box.minX - margin - part.minX) * sx).rounded(.down)
        let top = ((box.minY - margin - part.minY) * sy).rounded(.down)
        let right = ((box.maxX + margin - part.minX) * sx).rounded(.up)
        let bottom = ((box.maxY + margin - part.minY) * sy).rounded(.up)
        func clamp(_ value: Double, _ limit: Int) -> Int { Int(min(max(value, -1), Double(limit) + 1)) }
        let x0 = max(0, clamp(left, pixelWidth)), y0 = max(0, clamp(top, pixelHeight))
        let x1 = min(pixelWidth, clamp(right, pixelWidth)), y1 = min(pixelHeight, clamp(bottom, pixelHeight))
        guard x1 > x0, y1 > y0 else { return nil }
        return Pixels(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}
