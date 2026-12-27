import AppKit
import ContextDomain
import IOSurface
import simd

/// The colors of the map, taken from the theme on the main thread and used on
/// another. `CGColor` never changes once it is made.
struct MapPalette: @unchecked Sendable, Equatable {
    var sky, web, dot, ring, text, label, raised, pulse: CGColor
    var readers: [CGColor]

    static let readerTokens: [ThemeToken] = [.accent, .warn, .good, .strategy, .live]
    static var readerCount: Int { readerTokens.count }

    @MainActor
    static func current(_ appearance: NSAppearance) -> MapPalette {
        var palette: MapPalette?
        let isDark = ContextTheme.current == .navy || appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        appearance.performAsCurrentDrawingAppearance {
            func color(_ token: ThemeToken) -> CGColor {
                (ContextTheme.color(token).usingColorSpace(.sRGB) ?? .black).cgColor
            }
            palette = MapPalette(
                sky: color(.deep), web: color(.secondary), dot: color(.textSoft), ring: color(.secondary),
                text: color(.text), label: color(.secondary), raised: color(.panel),
                // Light on a dark sky, and ink on a light one.
                pulse: isDark ? .white : color(.text), readers: readerTokens.map(color))
        }
        return palette ?? MapPalette(sky: .black, web: .white, dot: .white, ring: .white, text: .white, label: .white, raised: .black, pulse: .white, readers: readerTokens.map { _ in .white })
    }
}

/// From where the map is seen. Dragging turns it.
struct MapCamera: Equatable, Sendable {
    var turn = 0.12
    var tilt = 0.2

    static let mostTilt = 1.1

    mutating func drag(x: Double, y: Double) {
        turn += x / 240
        tilt = min(max(tilt + y / 280, -Self.mostTilt), Self.mostTilt)
    }
}

/// Everything one picture needs. Made on the main thread, drawn on another.
struct MapPicture: Sendable {
    var scene: MapScene
    var trails: [MapTrail] = []
    var camera = MapCamera()
    var size: CGSize
    var scale: CGFloat = 2
    var palette: MapPalette
    var now: Date
    /// Light runs along the ways, so what is lit is drawn over it, in a
    /// picture of its own.
    var hasPulses = false
    /// While it is dragged.
    var isRough = false
}

/// A drawn map. The pictures never change once made.
struct MapFrame: @unchecked Sendable {
    struct Pulse { var path: CGPath, delay: Double }
    struct Label: Equatable { var node: Int, box: CGRect }

    /// Memory the window server reads itself, so showing one copies nothing.
    var base: IOSurface?
    var lit: IOSurface?
    var pulses: [Pulse] = []
    /// Where each node is, from the top left.
    var points: [CGPoint] = []
    var labels: [Label] = []
    /// Notes on a way now, in the order they were read.
    var litNotes: [Int] = []

    /// The note or ring under the pointer.
    func node(at point: CGPoint) -> Int? {
        var best: (node: Int, far: CGFloat)?
        for (index, place) in points.enumerated() {
            let far = hypot(place.x - point.x, place.y - point.y)
            if far < (best?.far ?? 9) { best = (index, far) }
        }
        return best?.node ?? labels.first { $0.box.contains(point) }?.node
    }
}

/// Draws the map with Core Graphics, on any thread. The main thread only shows
/// what comes out, so a vault of any size never holds it.
enum MapPainter {
    /// Room for the network inside the window: names to the right, and what
    /// was read in words below.
    static let insets = NSEdgeInsets(top: 77, left: 67, bottom: 148, right: 128)

    private struct Seen {
        var x = 0.0, y = 0.0
        /// How large things are there, and how clear.
        var size = 1.0, clear = 1.0, z = 0.0
    }

    /// From space to the window: around the camera, away from it, and then so
    /// that every note is in the window at any angle.
    private struct Lens {
        let ca, sa, cb, sb: Double
        var middle = SIMD2<Double>.zero, target = SIMD2<Double>.zero, zoom = 1.0

        init(_ camera: MapCamera) { (ca, sa, cb, sb) = (cos(camera.turn), sin(camera.turn), cos(camera.tilt), sin(camera.tilt)) }

        func raw(_ p: SIMD3<Double>) -> Seen {
            let z = p.z - 100
            let x1 = p.x * ca + z * sa, z1 = -p.x * sa + z * ca
            let y1 = p.y * cb - z1 * sb, z2 = p.y * sb + z1 * cb
            let s = 1000 / max(1000 + z2, 300)
            return Seen(x: x1 * s * 1.08, y: y1 * s * 1.16, size: s, clear: max(0.18, min(1, 0.64 - z2 / 620)), z: z2)
        }

        func place(_ p: SIMD3<Double>) -> Seen {
            var seen = raw(p)
            seen.x = target.x + (seen.x - middle.x) * zoom
            seen.y = target.y + (seen.y - middle.y) * zoom
            seen.size *= min(1, zoom)
            return seen
        }
    }

    static func draw(_ picture: MapPicture) -> MapFrame {
        var frame = MapFrame()
        let graph = picture.scene.graph, places = picture.scene.layout.places
        let size = picture.size
        guard size.width >= 1, size.height >= 1, let (base, baseImage) = canvas(picture) else { return frame }
        defer { baseImage.unlock(options: [], seed: nil) }
        base.setFillColor(picture.palette.sky)
        base.fill(CGRect(origin: .zero, size: size))

        var lens = Lens(picture.camera)
        var low = SIMD2(Double.infinity, .infinity), high = -low
        for place in places {
            let seen = lens.raw(place)
            (low, high) = (simd_min(low, SIMD2(seen.x, seen.y)), simd_max(high, SIMD2(seen.x, seen.y)))
        }
        frame.base = baseImage
        guard !places.isEmpty else { return frame }
        let room = CGSize(width: max(size.width - insets.left - insets.right, 60), height: max(size.height - insets.top - insets.bottom, 60))
        lens.zoom = min(room.width / max(high.x - low.x, 1), room.height / max(high.y - low.y, 1), 1.4)
        lens.middle = (low + high) / 2
        lens.target = SIMD2(insets.left + room.width / 2, insets.top + room.height / 2)
        let seen = places.map(lens.place)
        frame.points = seen.map { CGPoint(x: $0.x, y: $0.y) }

        let lights = lit(picture)
        base.flush()
        web(baseImage, graph, seen, picture)
        dots(base, graph, seen, lights, picture.palette)
        let ways = picture.trails.map { trail in (trail, trail.hops.map { hop in (hop, way(hop, places, lens, 0)) }) }
        threads(base, ways, places, lens, picture)

        // What is lit goes over the light that runs along the ways.
        let over = picture.hasPulses ? canvas(picture) : nil, top = over?.context ?? base
        glow(top, graph, seen, lights, picture.palette)
        frame.labels = labels(top, graph, seen, lights, picture)
        over?.image.unlock(options: [], seed: nil)
        frame.lit = over?.image
        frame.pulses = picture.hasPulses
            ? ways.filter { $0.0.isLive(at: picture.now) }.flatMap { $0.1.map { MapFrame.Pulse(path: $0.1, delay: Double($0.0.step) * 0.7) } } : []
        var known = Set<Int>()
        frame.litNotes = picture.trails.flatMap(\.lights).map(\.node).filter { graph.nodes[$0].kind == .note && known.insert($0).inserted }
        return frame
    }

    /// Points from the top left, as the window counts them. Unlock the image
    /// when it is drawn.
    private static func canvas(_ picture: MapPicture) -> (context: CGContext, image: IOSurface)? {
        let width = Int((picture.size.width * picture.scale).rounded(.up)), height = Int((picture.size.height * picture.scale).rounded(.up))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let image = IOSurface(properties: [
            .width: width, .height: height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ]) else { return nil }
        if let kind = space.copyPropertyList() { IOSurfaceSetValue(unsafeBitCast(image, to: IOSurfaceRef.self), kIOSurfaceColorSpace, kind) }
        image.lock(options: [], seed: nil)
        guard let context = CGContext(
            data: image.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: image.bytesPerRow, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
            image.unlock(options: [], seed: nil)
            return nil
        }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: picture.scale, y: -picture.scale)
        context.setLineCap(.round)
        return (context, image)
    }

    // MARK: - The network

    /// The lines, onto the empty sky. Core Graphics needs seconds for the
    /// lines of 10,000 notes, so these are added up by hand: how much of each
    /// pixel is covered, and then one pass that mixes sky and line.
    private static func web(_ image: IOSurface, _ graph: MapGraph, _ seen: [Seen], _ picture: MapPicture) {
        let count = graph.tagLines.count + graph.links.count
        guard count > 0 else { return }
        // Very many lines would be one gray cloud.
        let thin = min(max((700 / Double(count)).squareRoot(), 0.22), 1)
        let every = picture.isRough ? max(count / roughLines, 1) : 1
        let width = image.width, height = image.height, scale = picture.scale, thick = max(Int(scale.rounded()), 1)
        var cover = [Float](repeating: 0, count: width * height)
        cover.withUnsafeMutableBufferPointer { cover in
            guard let cover = cover.baseAddress else { return }
            var number = 0
            for line in [graph.tagLines, graph.links].joined() {
                number += 1
                guard number % every == 0 else { continue }
                let a = seen[line.from], b = seen[line.to]
                let dx = (b.x - a.x) * scale, dy = (b.y - a.y) * scale, steps = max(abs(dx), abs(dy))
                guard steps >= 1 else { continue }
                let isFlat = abs(dx) > abs(dy)
                // Along the longer side one pixel at a time, `thick` across.
                let along = isFlat ? 1 : width, across = isFlat ? width : 1
                let most = isFlat ? width : height, wide = (isFlat ? height : width) - thick - 1
                let alpha = Float(0.24 * min(a.clear, b.clear) * thin * hypot(dx, dy) / steps)
                let step = Float((isFlat ? dy : dx) / steps), way = (isFlat ? dx : dy) > 0 ? 1 : -1
                var at = Int(((isFlat ? a.x : a.y) * scale).rounded()), side = Float((isFlat ? a.y : a.x) * scale) - Float(thick) / 2
                for _ in 0...Int(steps) {
                    let whole = Int(side)
                    if at >= 0, at < most, whole >= 0, whole < wide {
                        let part = side - Float(whole)
                        var pixel = cover + at * along + whole * across
                        pixel.pointee += alpha * (1 - part)
                        for _ in 1..<max(thick, 1) {
                            pixel += across
                            pixel.pointee += alpha
                        }
                        pixel += across
                        pixel.pointee += alpha * part
                    }
                    at += way
                    side += step
                }
            }
            func parts(_ color: CGColor) -> (Float, Float, Float) {
                let parts = (color.components ?? []).map { Float($0) * 255 }
                return parts.count >= 3 ? (parts[0], parts[1], parts[2]) : (0, 0, 0)
            }
            let sky = parts(picture.palette.sky), web = parts(picture.palette.web), row = image.bytesPerRow
            for y in 0..<height {
                let pixels = (image.baseAddress + y * row).assumingMemoryBound(to: UInt32.self), covers = cover + y * width
                for x in 0..<width where covers[x] > 0 {
                    let much = min(covers[x], 0.7)
                    let red = UInt32(sky.0 + (web.0 - sky.0) * much), green = UInt32(sky.1 + (web.1 - sky.1) * much), blue = UInt32(sky.2 + (web.2 - sky.2) * much)
                    pixels[x] = (0xFF00_0000 | red << 16 | green << 8 | blue).littleEndian
                }
            }
        }
    }

    /// While a large map is dragged: this many lines, and a coarser picture.
    static let roughLines = 5_000

    /// Everything that is not lit, the farthest first.
    private static func dots(_ context: CGContext, _ graph: MapGraph, _ seen: [Seen], _ lights: [Int: Light], _ palette: MapPalette) {
        let small = min(max((260 / Double(max(graph.noteCount, 1))).squareRoot(), 0.36), 1)
        for (index, node) in graph.nodes.enumerated() where node.kind == .note && lights[index] == nil {
            let at = seen[index]
            // One by one: a path of thousands takes many times as long.
            context.setFillColor(palette.dot.copy(alpha: 0.85 * at.clear) ?? palette.dot)
            context.fillEllipse(in: circle(at, max(2.9 * at.size * small, 0.7)))
        }
        context.setLineWidth(2)
        context.setFillColor(palette.sky)
        for (index, node) in graph.nodes.enumerated() where node.kind == .tag && lights[index] == nil {
            let at = seen[index]
            context.setStrokeColor(palette.ring.copy(alpha: 0.4 + 0.6 * at.clear) ?? palette.ring)
            let ring = circle(at, max(6 * at.size * max(small, 0.6), 2.5))
            context.fillEllipse(in: ring)
            context.strokeEllipse(in: ring)
        }
    }

    private static func circle(_ at: Seen, _ radius: Double) -> CGRect {
        CGRect(x: at.x - radius, y: at.y - radius, width: 2 * radius, height: 2 * radius)
    }

    // MARK: - What is read

    private struct Light { var color: CGColor, strength: Double, isGroup: Bool }

    /// The newest way over a note gives it its color.
    private static func lit(_ picture: MapPicture) -> [Int: Light] {
        var lights: [Int: Light] = [:]
        for trail in picture.trails.reversed() {
            let color = picture.palette.readers[trail.reader.color % picture.palette.readers.count]
            for light in trail.lights where picture.scene.graph.nodes.indices.contains(light.node) {
                lights[light.node] = Light(color: color, strength: MapTrail.strength(light.at, now: picture.now), isGroup: light.isGroup)
            }
        }
        return lights
    }

    /// A line that hangs in space, `lift` above the straight one.
    private static func way(_ hop: MapHop, _ places: [SIMD3<Double>], _ lens: Lens, _ extra: Double) -> CGPath {
        let lift = extra > 0 ? extra : (hop.isGroup ? 6 : 26)
        let a = places[hop.from], b = places[hop.to]
        var middle = (a + b) / 2
        middle.y -= lift
        middle.z -= lift
        let start = lens.place(a), over = lens.place(middle), end = lens.place(b)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: start.x, y: start.y))
        path.addQuadCurve(to: CGPoint(x: end.x, y: end.y), control: CGPoint(x: over.x, y: over.y))
        return path
    }

    private static func threads(_ context: CGContext, _ ways: [(MapTrail, [(MapHop, CGPath)])], _ places: [SIMD3<Double>], _ lens: Lens, _ picture: MapPicture) {
        for (trail, hops) in ways.reversed() {
            let color = picture.palette.readers[trail.reader.color % picture.palette.readers.count]
            for (hop, path) in hops {
                let strength = MapTrail.strength(hop.at, now: picture.now)
                func stroke(_ path: CGPath, _ width: Double, _ alpha: Double) {
                    context.setStrokeColor(color.copy(alpha: alpha * strength) ?? color)
                    context.setLineWidth(width)
                    context.addPath(path)
                    context.strokePath()
                }
                for (width, alpha) in hop.isGroup ? [(5, 0.14), (1.5, 0.9)] : [(11, 0.1), (5, 0.22), (2.2, 0.95)] { stroke(path, width, alpha) }
                if !hop.isGroup { for lift in [8.0, 44] { stroke(way(hop, places, lens, lift), 1, 0.35) } }
            }
        }
    }

    private static func glow(_ context: CGContext, _ graph: MapGraph, _ seen: [Seen], _ lights: [Int: Light], _ palette: MapPalette) {
        for (index, light) in lights.sorted(by: { (seen[$1.key].z, $0.key) < (seen[$0.key].z, $1.key) }) {
            // Not made smaller in a large vault: this is what one looks for.
            let at = seen[index], size = max(at.size, 0.8)
            func fill(_ radius: Double, _ alpha: Double) {
                context.setFillColor(light.color.copy(alpha: alpha * light.strength) ?? light.color)
                context.fillEllipse(in: circle(at, radius * size))
            }
            if graph.nodes[index].kind == .tag {
                fill(20, 0.13)
                context.setFillColor(palette.sky)
                context.fillEllipse(in: circle(at, 9 * size))
                context.setStrokeColor(light.color.copy(alpha: light.strength) ?? light.color)
                context.setLineWidth(2)
                context.strokeEllipse(in: circle(at, 9 * size))
            } else {
                let big = light.isGroup ? 0.62 : 1.0
                // The dot itself hides the line that ends in it.
                context.setFillColor(palette.sky)
                context.fillEllipse(in: circle(at, 6 * size * big))
                for (radius, alpha) in [(21.0, 0.11), (12.0, 0.24), (6.0, 1.0)] { fill(radius * big, alpha) }
            }
        }
    }

    // MARK: - Names

    static let mostNames = 40

    /// The names of what is lit, then those of the largest tags, wherever there
    /// is room for them.
    private static func labels(_ context: CGContext, _ graph: MapGraph, _ seen: [Seen], _ lights: [Int: Light], _ picture: MapPicture) -> [MapFrame.Label] {
        var placed: [MapFrame.Label] = []
        var kept: [CGRect] = [], names: [CGRect] = []
        func put(_ index: Int, _ light: Light?) {
            let node = graph.nodes[index], at = seen[index]
            let isRing = node.kind == .tag
            let color = light.map { isRing ? $0.color : picture.palette.text } ?? picture.palette.label
            let alpha = light.map { 0.5 + 0.5 * $0.strength } ?? max(0.8, at.clear)
            let name = node.name.count > 42 ? String(node.name.prefix(41)) + "…" : node.name
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: name, attributes: [
                .font: NSFont.systemFont(ofSize: light == nil ? 13 : 15),
                .foregroundColor: NSColor(cgColor: color.copy(alpha: alpha) ?? color) ?? .white,
            ]))
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            // Beside its dot; a lit ring's stands over it. On the other side
            // where the window ends.
            let gap = light == nil ? 11.0 : 15
            let beside = CGPoint(x: at.x + gap, y: at.y - 11), left = CGPoint(x: at.x - gap - width, y: at.y - 11)
            let above = CGPoint(x: at.x + 2, y: at.y - 34), below = CGPoint(x: at.x + 2, y: at.y + 12)
            let places = (isRing && light != nil ? [above, beside, left, below] : [beside, left, above, below])
                .map { CGRect(origin: $0, size: CGSize(width: width, height: 22)) }
                .filter { $0.minX > 8 && $0.maxX < picture.size.width - 8 }
            func isFree(_ box: CGRect, of taken: [CGRect]) -> Bool { !taken.contains { $0.intersects(box.insetBy(dx: -4, dy: 3)) } }
            // What is lit has its name, over a dot if there is no better place.
            guard let box = places.first(where: { isFree($0, of: kept + names) }) ?? (light == nil ? nil : places.first { isFree($0, of: names) }) else { return }
            names.append(box.insetBy(dx: 0, dy: 3))
            placed.append(MapFrame.Label(node: index, box: box))
            context.saveGState()
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = CGPoint(x: box.minX, y: box.midY + (ascent - descent) / 2)
            for blur in [6.0, 3] {
                context.setShadow(offset: .zero, blur: blur * picture.scale, color: picture.palette.sky)
                context.textPosition = CGPoint(x: box.minX, y: box.midY + (ascent - descent) / 2)
                CTLineDraw(line, context)
            }
            context.restoreGState()
        }
        // A name does not cover something lit.
        for index in lights.keys { kept.append(circle(seen[index], graph.nodes[index].kind == .tag ? 7.0 : 5.0)) }
        for trail in picture.trails {
            for light in trail.lights.reversed() where !light.isGroup && !placed.contains(where: { $0.node == light.node }) { put(light.node, lights[light.node]) }
        }
        for (index, node) in graph.nodes.enumerated() where node.kind == .tag && lights[index] == nil {
            guard placed.count < mostNames else { break }
            put(index, nil)
        }
        return placed
    }
}
