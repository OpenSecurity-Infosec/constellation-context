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
    static func current(_ appearance: NSAppearance, theme: ColorTheme = ContextTheme.current) -> MapPalette {
        var palette: MapPalette?
        let isDark = theme == .navy || appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        appearance.performAsCurrentDrawingAppearance {
            func color(_ token: ThemeToken) -> CGColor {
                (ContextTheme.color(token, in: theme).usingColorSpace(.sRGB) ?? .black).cgColor
            }
            palette = MapPalette(
                sky: color(.sky), web: color(.secondary), dot: color(.textSoft), ring: color(.secondary),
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
}

/// A drawn map. The pictures never change once made.
struct MapFrame: @unchecked Sendable {
    struct Pulse {
        var path: CGPath, delay: Double
        /// Around the dot in the middle of `path`, which no line leads to.
        var isRing = false
    }
    struct Label: Equatable { var node: Int, box: CGRect }

    /// What was drawn. The numbers below are numbers in this, which may be
    /// older than what the model has by now.
    var graph = MapGraph()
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

/// Draws the map, on any thread but the main one. The main thread only shows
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
        for place in picture.scene.layout.frame {
            let seen = lens.raw(place)
            (low, high) = (simd_min(low, SIMD2(seen.x, seen.y)), simd_max(high, SIMD2(seen.x, seen.y)))
        }
        (frame.base, frame.graph) = (baseImage, graph)
        guard !places.isEmpty else { return frame }
        let room = CGSize(width: max(size.width - insets.left - insets.right, 60), height: max(size.height - insets.top - insets.bottom, 60))
        lens.zoom = min(room.width / max(high.x - low.x, 1), room.height / max(high.y - low.y, 1), 1.4)
        lens.middle = (low + high) / 2
        lens.target = SIMD2(insets.left + room.width / 2, insets.top + room.height / 2)
        let seen = places.map(lens.place)
        frame.points = seen.map { CGPoint(x: $0.x, y: $0.y) }

        let lights = lit(picture)
        network(base, baseImage, graph, seen, lights, picture)
        rings(base, graph, seen, lights, picture.palette)
        let ways = picture.trails.map { trail in (trail, trail.hops.map { hop in (hop, way(hop, places, lens, 0)) }) }
        threads(base, ways, places, lens, picture)

        // What is lit goes over the light that runs along the ways.
        let over = picture.hasPulses ? canvas(picture) : nil, top = over?.context ?? base
        glow(top, graph, seen, lights, picture.palette)
        frame.labels = labels(top, graph, seen, lights, ways.flatMap { $0.1.map(\.1) }, picture)
        over?.image.unlock(options: [], seed: nil)
        frame.lit = over?.image
        for (trail, hops) in ways where picture.hasPulses && trail.isLive(at: picture.now) {
            // One after another. On a long way the first sets out again meanwhile.
            frame.pulses += hops.map { MapFrame.Pulse(path: $0.1.path, delay: Double($0.0.step % 6) * 0.7) }
            if let entry = trail.entry { frame.pulses.append(MapFrame.Pulse(path: CGPath(ellipseIn: circle(seen[entry], 8), transform: nil), delay: 0, isRing: true)) }
        }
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

    /// Every line, and every dot that is not lit, onto the empty sky.
    private static func network(_ context: CGContext, _ image: IOSurface, _ graph: MapGraph, _ seen: [Seen], _ lights: [Int: Light], _ picture: MapPicture) {
        let lines = graph.tagLines.count + graph.links.count
        // Very many lines would be one gray cloud, and very many dots another.
        let thin = min(max(pow(700 / Double(max(lines, 1)), 0.7), 0.07), 1)
        let small = smallness(graph)
        var strokes: [MapMetal.Stroke] = []
        strokes.reserveCapacity(lines + graph.noteCount)
        for part in [graph.tagLines, graph.links] {
            for line in part {
                let a = seen[line.from], b = seen[line.to]
                strokes.append(MapMetal.Stroke(
                    from: SIMD2(Float(a.x), Float(a.y)), to: SIMD2(Float(b.x), Float(b.y)), half: 0.5, alpha: Float(0.24 * min(a.clear, b.clear) * thin), isDot: 0))
            }
        }
        for (index, node) in graph.nodes.enumerated() where node.kind == .note && lights[index] == nil {
            let at = seen[index], place = SIMD2(Float(at.x), Float(at.y))
            strokes.append(MapMetal.Stroke(from: place, to: place, half: Float(max(2.9 * at.size * small, 0.7)), alpha: Float(0.85 * at.clear * (0.4 + 0.6 * small)), isDot: 1))
        }
        context.flush()
        if MapMetal.shared?.draw(strokes, into: image, scale: picture.scale, palette: picture.palette) != true { draw(strokes, context, picture.palette) }
    }

    /// The same without a graphics chip, which is slow in a large vault.
    static func draw(_ strokes: [MapMetal.Stroke], _ context: CGContext, _ palette: MapPalette) {
        for stroke in strokes {
            let color = stroke.isDot > 0 ? palette.dot : palette.web
            context.setStrokeColor(color.copy(alpha: CGFloat(stroke.alpha)) ?? color)
            context.setLineWidth(CGFloat(stroke.half * 2))
            let to = CGPoint(x: CGFloat(stroke.to.x) + (stroke.isDot > 0 ? 0.001 : 0), y: CGFloat(stroke.to.y))
            context.strokeLineSegments(between: [CGPoint(x: CGFloat(stroke.from.x), y: CGFloat(stroke.from.y)), to])
        }
    }

    private static func smallness(_ graph: MapGraph) -> Double { min(max((260 / Double(max(graph.noteCount, 1))).squareRoot(), 0.36), 1) }

    /// The rings that are not lit.
    private static func rings(_ context: CGContext, _ graph: MapGraph, _ seen: [Seen], _ lights: [Int: Light], _ palette: MapPalette) {
        let small = smallness(graph)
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
        var newest: [Int: Date] = [:]
        for trail in picture.trails {
            let color = picture.palette.readers[trail.reader.color % picture.palette.readers.count]
            for light in trail.lights where picture.scene.graph.nodes.indices.contains(light.node) {
                if let other = newest[light.node], other >= light.at { continue }
                newest[light.node] = light.at
                lights[light.node] = Light(color: color, strength: MapTrail.strength(light.at, now: picture.now), isGroup: light.isGroup)
            }
        }
        return lights
    }

    private struct Way {
        var path: CGPath
        /// Points along it, close enough that a name can't slip between two.
        var points: [CGPoint]
    }

    /// A line that hangs in space, `lift` above the straight one.
    private static func way(_ hop: MapHop, _ places: [SIMD3<Double>], _ lens: Lens, _ extra: Double) -> Way {
        let lift = extra > 0 ? extra : (hop.isGroup ? 6 : 26)
        let a = places[hop.from], b = places[hop.to]
        var middle = (a + b) / 2
        middle.y -= lift
        middle.z -= lift
        let start = lens.place(a), over = lens.place(middle), end = lens.place(b)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: start.x, y: start.y))
        path.addQuadCurve(to: CGPoint(x: end.x, y: end.y), control: CGPoint(x: over.x, y: over.y))
        let count = min(Int(hypot(end.x - start.x, end.y - start.y) / 12) + 2, 120)
        let points = (0...count).map { step -> CGPoint in
            let t = Double(step) / Double(count), a = (1 - t) * (1 - t), b = 2 * t * (1 - t), c = t * t
            return CGPoint(x: a * start.x + b * over.x + c * end.x, y: a * start.y + b * over.y + c * end.y)
        }
        return Way(path: path, points: points)
    }

    private static func threads(_ context: CGContext, _ ways: [(MapTrail, [(MapHop, Way)])], _ places: [SIMD3<Double>], _ lens: Lens, _ picture: MapPicture) {
        for (trail, hops) in ways.reversed() {
            let color = picture.palette.readers[trail.reader.color % picture.palette.readers.count]
            for (hop, line) in hops {
                let strength = MapTrail.strength(hop.at, now: picture.now)
                func stroke(_ path: CGPath, _ width: Double, _ alpha: Double) {
                    context.setStrokeColor(color.copy(alpha: alpha * strength) ?? color)
                    context.setLineWidth(width)
                    context.addPath(path)
                    context.strokePath()
                }
                for (width, alpha) in hop.isGroup ? [(5, 0.14), (1.5, 0.9)] : [(11, 0.1), (5, 0.22), (2.2, 0.95)] { stroke(line.path, width, alpha) }
                if !hop.isGroup { for lift in [8.0, 44] { stroke(way(hop, places, lens, lift).path, 1, 0.35) } }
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
    private static func labels(_ context: CGContext, _ graph: MapGraph, _ seen: [Seen], _ lights: [Int: Light], _ ways: [Way], _ picture: MapPicture) -> [MapFrame.Label] {
        var placed: [MapFrame.Label] = []
        var kept: [CGRect] = [], names: [CGRect] = []
        let dots = Crowd(graph.nodes.indices.filter { lights[$0] == nil }.map { CGPoint(x: seen[$0].x, y: seen[$0].y) }), lines = Crowd(ways.flatMap(\.points))
        /// How much a name would hide there. The dot it names is beside it.
        func hides(_ box: CGRect) -> Int { dots.count(in: box.insetBy(dx: 0, dy: 4)) + 4 * lines.count(in: box.insetBy(dx: 0, dy: 3)) }
        func put(_ index: Int, _ light: Light?, apart: CGSize = CGSize(width: 6, height: 0)) {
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
            func isFree(_ box: CGRect, of taken: [CGRect]) -> Bool { !taken.contains { $0.intersects(box.insetBy(dx: -apart.width, dy: 3 - apart.height)) } }
            // What is lit has its name, over a dot if there is no better place.
            let free = places.filter { isFree($0, of: kept + names) }.enumerated().min { (hides($0.element), $0.offset) < (hides($1.element), $1.offset) }?.element
            guard let box = free ?? (light == nil ? nil : places.first { isFree($0, of: names) }) else { return }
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
        // First far apart, so that every part of a large map has a name, and
        // then the largest that still have room.
        for apart in [CGSize(width: 60, height: 40), CGSize(width: 12, height: 6)] {
            for (index, node) in graph.nodes.enumerated() where node.kind == .tag && lights[index] == nil {
                guard placed.count < mostNames else { break }
                if !placed.contains(where: { $0.node == index }) { put(index, nil, apart: apart) }
            }
        }
        return placed
    }

    /// Counts points in a box without looking at all of them.
    private struct Crowd {
        private static let side = 32.0
        private var cells: [SIMD2<Int32>: [CGPoint]] = [:]

        init(_ points: [CGPoint]) { for point in points { cells[Self.cell(point.x, point.y), default: []].append(point) } }

        private static func cell(_ x: Double, _ y: Double) -> SIMD2<Int32> { SIMD2(Int32((x / side).rounded(.down)), Int32((y / side).rounded(.down))) }

        func count(in box: CGRect) -> Int {
            let low = Self.cell(box.minX, box.minY), high = Self.cell(box.maxX, box.maxY)
            var count = 0
            for x in low.x...high.x {
                for y in low.y...high.y { count += (cells[SIMD2(x, y)] ?? []).reduce(0) { $0 + (box.contains($1) ? 1 : 0) } }
            }
            return count
        }
    }
}
