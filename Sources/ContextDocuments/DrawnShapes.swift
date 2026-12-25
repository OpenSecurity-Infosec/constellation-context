import ContextDomain
import CoreGraphics
import Darwin

/// Looks for shapes that could be letters where nothing says there are words:
/// text turned into outlines, a logo with a name, handwriting. It looks at
/// the finished drawing, so it doesn't matter how the shapes were made.
///
/// Rules, boxes, bars, dots and long lines don't count, or every table and
/// chart would go through Vision.
struct DrawnShapes {
    /// Fewer could be a few arrows or signs.
    static let enoughForWords = 4
    static let enoughKinds = 3

    /// Pieces about as large as a letter, and how many different ones.
    private(set) var pieces = 0
    private(set) var kinds = 0
    /// Anything at all.
    private(set) var isEmpty = true

    var mayBeWords: Bool { pieces >= Self.enoughForWords && kinds >= Self.enoughKinds }

    /// - Parameter known: words and pictures that are accounted for.
    init(on sheet: CGContext, outside known: [PassageArea]) {
        let width = sheet.width, height = sheet.height
        guard width > 2, height > 2, let data = sheet.data else { return }
        let row = sheet.bytesPerRow
        let pixels = data.assumingMemoryBound(to: UInt8.self)

        // 1 where something is accounted for, 2 where an edge is.
        var marks = [UInt8](repeating: 0, count: width * height)
        var edges: [Int] = []
        marks.withUnsafeMutableBufferPointer { marks in
            guard let base = marks.baseAddress else { return }
            for area in known {
                // Accents, tails and slanted letters reach a little outside.
                let air = 0.2 * area.height
                let left = max(0, Int((area.x - air) * Double(width))), right = min(width, Int((area.x + area.width + air) * Double(width)) + 2)
                let top = max(0, Int((area.y - air) * Double(height))), bottom = min(height, Int((area.y + area.height + air) * Double(height)) + 2)
                guard left < right, top < bottom else { continue }
                for y in top..<bottom { memset(base + y * width + left, 1, right - left) }
            }
            // Edges, not dark pixels: they are the same on any background.
            // Most of a page is empty or known, so whole stretches are
            // skipped at once.
            let known = [UInt8](repeating: 1, count: Self.stretch)
            for y in 1..<height {
                let line = pixels + y * row, above = line - row
                for start in stride(from: 1, to: width, by: Self.stretch) {
                    let end = min(start + Self.stretch, width), bytes = 4 * (end - start)
                    if memcmp(line + 4 * start, line + 4 * start - 4, bytes) == 0, memcmp(line + 4 * start, above + 4 * start, bytes) == 0 { continue }
                    if memcmp(base + y * width + start, known, end - start) == 0 { continue }
                    for x in start..<end where base[y * width + x] == 0 {
                        let here = line + 4 * x, up = above + 4 * x, limit = 2 * PDFPageText.visibleContrast
                        if abs(Int(here[0]) - Int(here[-4])) >= limit || abs(Int(here[1]) - Int(here[-3])) >= limit || abs(Int(here[2]) - Int(here[-2])) >= limit
                            || abs(Int(here[0]) - Int(up[0])) >= limit || abs(Int(here[1]) - Int(up[1])) >= limit || abs(Int(here[2]) - Int(up[2])) >= limit {
                            base[y * width + x] = 2
                            edges.append(y * width + x)
                        }
                    }
                }
            }
            count(edges, base, width, height)
        }
    }

    private static let stretch = 64

    private struct Kind: Hashable { let width, height, size: Int }

    private mutating func count(_ edges: [Int], _ marks: UnsafeMutablePointer<UInt8>, _ width: Int, _ height: Int) {
        isEmpty = edges.isEmpty
        var seen: Set<Kind> = []
        var piece: [Int] = []
        for start in edges where marks[start] == 2 {
            piece.removeAll(keepingCapacity: true)
            piece.append(start)
            marks[start] = 0
            var next = 0
            var (left, right, top, bottom) = (width, 0, height, 0)
            while next < piece.count {
                let (y, x) = piece[next].quotientAndRemainder(dividingBy: width)
                next += 1
                (left, right, top, bottom) = (min(left, x), max(right, x), min(top, y), max(bottom, y))
                for down in max(0, y - 1)...min(height - 1, y + 1) {
                    for across in max(0, x - 1)...min(width - 1, x + 1) where marks[down * width + across] == 2 {
                        marks[down * width + across] = 0
                        piece.append(down * width + across)
                    }
                }
            }
            let (wide, high) = (right - left + 1, bottom - top + 1)
            guard (7...height / 5).contains(high), (4...width / 3).contains(wide), wide < 15 * high else { continue }
            // A box or a bar has nothing between its sides.
            let inside = piece.reduce(0) { sum, at in
                let (y, x) = at.quotientAndRemainder(dividingBy: width)
                return sum + (min(x - left, right - x, y - top, bottom - y) >= 3 ? 1 : 0)
            }
            guard inside * 8 >= piece.count, inside >= 3 else { continue }
            pieces += 1
            seen.insert(Kind(width: wide / 4, height: high / 4, size: piece.count / 16))
        }
        kinds = seen.count
    }
}
