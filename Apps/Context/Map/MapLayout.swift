import ContextIndex
import Foundation
import simd

/// Where every dot and ring is, in space. The same notes always give the same
/// places, so the map of a vault looks the same each time it is opened.
///
/// Notes gather around a tag they carry. A note with several tags hangs on the
/// rarest and leans towards the others, so it stands between its groups. Notes
/// without a ring gather by folder, around nothing.
///
/// Laying everything out again moves everything, so a map that is there only
/// takes in what is new: see `init(_:after:)`.
struct MapLayout: Equatable, Sendable {
    private(set) var places: [SIMD3<Double>] = []
    /// What the camera keeps in the window. Everything that comes later is
    /// put inside of it, so that it does not move the camera either.
    private(set) var frame: [SIMD3<Double>] = []
    /// How large the groups are drawn.
    private var scale = 1.0
    /// How many dots and rings there were when all of it was laid out.
    private var laidOut = 0

    /// Half the width of the whole, about as wide as the camera wants it.
    static let reach = 560.0
    /// Every pair of groups is looked at, so there can't be very many.
    static let mostFolders = 100

    private struct Group {
        /// The ring in the middle, or nil for a folder.
        var ring: Int?
        var name: String
        var notes: [Int] = []
        var radius = 0.0
        var center = SIMD3<Double>.zero
    }

    // MARK: - All of it

    init(_ graph: MapGraph) {
        let nodes = graph.nodes
        guard !nodes.isEmpty else { return }
        var (groups, home) = Self.groups(graph)
        Self.spread(&groups, pulls: Self.pulls(graph, home))

        places = Array(repeating: .zero, count: nodes.count)
        for (number, group) in groups.enumerated() {
            if let ring = group.ring { places[ring] = group.center }
            let count = group.notes.count, skip = Self.skip(count, turn: Double(number))
            for (i, note) in group.notes.enumerated() {
                places[note] = Self.leaning(note, from: group.center, in: graph, number) { groups[$0].center }
                    + Self.around(i * skip % count, of: count, turn: Double(number), radius: group.radius)
            }
        }
        // Around the middle, and always about as large.
        var low = places[0], high = places[0]
        for place in places { (low, high) = (simd_min(low, place), simd_max(high, place)) }
        let middle = (low + high) / 2, size = high - low
        scale = min(Self.reach / max(size.x / 2, size.y, size.z / 2, 1), 2)
        for index in places.indices { places[index] = (places[index] - middle) * scale }
        laidOut = nodes.count
        // Room for more where there are only a few.
        frame = places + [SIMD3(280, 0, 0), SIMD3(0, 140, 0), SIMD3(0, 0, 140)].flatMap { [$0, -$0] }
    }

    /// The rings first, in their order, and then the folders of the notes
    /// without one. And the group of each dot and ring.
    private static func groups(_ graph: MapGraph) -> (groups: [Group], home: [Int]) {
        var groups: [Group] = [], home = Array(repeating: 0, count: graph.nodes.count)
        for (index, node) in graph.nodes.enumerated() where node.kind == .tag {
            home[index] = groups.count
            groups.append(Group(ring: index, name: node.key))
        }
        // Rings are sorted by how many notes they have, so the last is the rarest.
        var loose: [Int] = []
        for (index, node) in graph.nodes.enumerated() where node.kind == .note {
            guard let ring = graph.rings[index].max() else { loose.append(index); continue }
            home[index] = home[ring]
            groups[home[ring]].notes.append(index)
        }
        var ofFolder: [String: Int] = [:]
        for (note, folder) in zip(loose, folders(of: loose.map { graph.nodes[$0].key })) {
            let group = ofFolder[folder] ?? groups.count
            if group == groups.count {
                ofFolder[folder] = group
                groups.append(Group(name: "/" + folder))
            }
            home[note] = group
            groups[group].notes.append(note)
        }
        for index in groups.indices { groups[index].radius = radius(groups[index].notes.count) }
        return (groups, home)
    }

    /// The folder each file gathers in: its own, or one above where there are
    /// too many, and if even those are too many, the smallest share one.
    static func folders(of paths: [String]) -> [String] {
        let whole = paths.map { ($0 as NSString).deletingLastPathComponent }
        guard Set(whole).count > mostFolders else { return whole }
        let parts = whole.map { $0.split(separator: "/") }
        var depth = parts.map(\.count).max() ?? 1, folders = whole
        while depth > 1, Set(folders).count > mostFolders {
            depth -= 1
            folders = parts.map { $0.prefix(depth).joined(separator: "/") }
        }
        let counts = Dictionary(folders.map { ($0, 1) }, uniquingKeysWith: +)
        guard counts.count > mostFolders else { return folders }
        let kept = Set(counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(mostFolders - 1).map(\.key))
        return folders.map { kept.contains($0) ? $0 : "" }
    }

    private static func radius(_ count: Int) -> Double { count == 0 ? 30 : 30 + 90 * pow(Double(count) / 20, 0.45) }

    /// Halfway from its own ring to the others it has.
    private static func leaning(_ note: Int, from center: SIMD3<Double>, in graph: MapGraph, _ own: Int, _ place: (Int) -> SIMD3<Double>) -> SIMD3<Double> {
        let others = graph.rings[note].filter { $0 != own }
        guard !others.isEmpty else { return center }
        return (center + others.map(place).reduce(.zero, +) / Double(others.count)) / 2
    }

    /// The `i`th place of `count`: evenly turned around the middle, a few in a
    /// shell and very many filling the ball.
    private static func around(_ i: Int, of count: Int, turn: Double, radius: Double) -> SIMD3<Double> {
        let step = Double(i * 7 % 10) / 10
        let far = count <= 60 ? 0.6 + 0.4 * step : 0.25 + 0.75 * cbrt(fraction(Double(i) * 0.618_033_988_75))
        return toward(i, of: count, turn: turn) * radius * far
    }

    private static func toward(_ i: Int, of count: Int, turn: Double) -> SIMD3<Double> {
        let u = Double(i) * 2.399 + turn, v = acos(1 - 2 * ((Double(i) + 0.5) / Double(count)))
        return SIMD3(sin(v) * cos(u), 0.85 * cos(v), sin(v) * sin(u))
    }

    /// Notes that come after one another often belong together, and a way
    /// between them should be seen, so as many places are left out between them
    /// as put them farthest apart, seen from the front.
    private static func skip(_ count: Int, turn: Double) -> Int {
        var best = (skip: 1, far: -1.0)
        for skip in 1..<max(min(count, 64), 2) where divisor(skip, max(count, 1)) == 1 {
            let pairs = min(count - 1, 24)
            guard pairs > 0 else { break }
            let far = (0..<pairs).reduce(0.0) { sum, i in
                let way = toward(i * skip % count, of: count, turn: turn) - toward((i + 1) * skip % count, of: count, turn: turn)
                return sum + hypot(way.x, way.y)
            }
            if far > best.far + 1e-9 { best = (skip, far) }
        }
        return best.skip
    }

    private static func divisor(_ a: Int, _ b: Int) -> Int { b == 0 ? a : divisor(b, a % b) }

    private static func fraction(_ x: Double) -> Double { x - x.rounded(.down) }

    /// Numbers from -1 to 1 that a name always gives in the same order.
    private struct Chance {
        private var seed: UInt64

        init(_ name: String) { seed = name.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 } }

        mutating func next() -> Double {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Double(seed % 100_003) / 100_003 * 2 - 1
        }

        mutating func one<Item>(of items: [Item]) -> Item { items[min(Int((next() + 1) / 2 * Double(items.count)), items.count - 1)] }
    }

    /// How strongly two groups belong together: a note with both tags, or a
    /// link from one to the other.
    private static func pulls(_ graph: MapGraph, _ home: [Int]) -> [(line: MapLine, notes: Double)] {
        var pulls: [MapLine: Double] = [:]
        for line in graph.tagLines + graph.links {
            let a = home[line.from], b = home[line.to]
            if a != b { pulls[MapLine(min(a, b), max(a, b)), default: 0] += 1 }
        }
        return pulls.sorted { ($0.key.from, $0.key.to) < ($1.key.from, $1.key.to) }.map { ($0.key, $0.value) }
    }

    /// The few groups most joined, each to the next. They begin side by side
    /// from left to right, as one reads, so a way through them goes across the
    /// window. The larger end is on the right.
    private static func row(_ pulls: [(line: MapLine, notes: Double)], _ groups: [Group]) -> [Int] {
        let strong = pulls.filter { $0.notes >= 2 }.sorted { ($1.notes, $0.line.from, $0.line.to) < ($0.notes, $1.line.from, $1.line.to) }.map(\.line)
        guard let most = strong.first else { return [] }
        var row = [most.from, most.to]
        while row.count < 5 {
            let ends = [row[0], row[row.count - 1]]
            guard let next = strong.first(where: { ends.contains($0.from) && !row.contains($0.to) || ends.contains($0.to) && !row.contains($0.from) }) else { break }
            let isFrom = row.contains(next.from)
            let end = isFrom ? next.from : next.to, new = isFrom ? next.to : next.from
            if end == ends[1] { row.append(new) } else { row.insert(new, at: 0) }
        }
        return groups[row[0]].notes.count > groups[row[row.count - 1]].notes.count ? row.reversed() : row
    }

    /// Moves the groups apart until none is in another, wider than high, with
    /// those that belong together side by side.
    private static func spread(_ groups: inout [Group], pulls: [(line: MapLine, notes: Double)]) {
        let count = groups.count
        guard count > 1 else { return }
        let whole = groups.reduce(0) { $0 + $1.radius * $1.radius }.squareRoot() * 1.3
        for index in 0..<count {
            var chance = Chance(groups[index].name)
            groups[index].center = SIMD3(chance.next() * whole * 1.6, chance.next() * whole * 0.8, chance.next() * whole * 0.6)
        }
        let joined = row(pulls, groups)
        for (place, index) in joined.enumerated() {
            let center = groups[index].center
            groups[index].center = SIMD3((Double(place) / Double(joined.count - 1) * 2 - 1) * whole, center.y * 0.25, -abs(center.z) * 0.5)
        }
        let rounds = count > 60 ? 160 : 400
        for round in 0..<rounds {
            let heat = 1 - Double(round) / Double(rounds)
            for (line, notes) in pulls {
                let way = groups[line.to].center - groups[line.from].center
                let rest = (groups[line.from].radius + groups[line.to].radius) * 1.25
                let far = simd_length(way)
                guard far > rest else { continue }
                let step = way / far * (far - rest) * min(0.03 * notes, 0.12) * heat
                groups[line.from].center += step
                groups[line.to].center -= step
            }
            for index in 0..<count { groups[index].center *= SIMD3(0.995, 0.975, 0.98) }
            for a in 0..<count {
                for b in (a + 1)..<count {
                    // Seen from the front, so that groups do not hide each other.
                    var way = groups[b].center - groups[a].center
                    way.z *= 0.35
                    let far = max(simd_length(way), 0.001)
                    let least = (groups[a].radius + groups[b].radius) * 1.12 + 25
                    guard far < least else { continue }
                    let push = way / far * (least - far) * 0.5
                    groups[a].center -= push
                    groups[b].center += push
                }
            }
        }
        // As wide as the window is for its height, and as high for its width.
        func reach(_ side: (SIMD3<Double>) -> Double) -> Double {
            let ends = groups.map { (side($0.center) - $0.radius, side($0.center) + $0.radius) }
            return max((ends.map(\.1).max() ?? 0) - (ends.map(\.0).min() ?? 0), 1)
        }
        let width = reach(\.x), height = reach(\.y)
        let wider = min(max(height * 2 / width, 1), 2.5), higher = min(max(width * wider / (1.7 * height), 1), 1.5)
        for index in 0..<count { groups[index].center *= SIMD3(wider, higher, 1) }
    }

    // MARK: - Only what is new

    /// Every dot and ring that was on the map before stays exactly where it
    /// is, whatever tags came or went, and what is new gets a place that is
    /// free. Only a map that has doubled since is laid out anew.
    init(_ graph: MapGraph, after old: MapScene?) {
        guard let old, !old.graph.nodes.isEmpty, graph.nodes.count <= max(2 * old.layout.laidOut, old.layout.laidOut + 60) else {
            self = MapLayout(graph)
            return
        }
        (frame, scale, laidOut) = (old.layout.frame, old.layout.scale, old.layout.laidOut)
        var known: [SIMD3<Double>?] = graph.nodes.map { node in
            (node.kind == .tag ? old.graph.ring(node.key) : old.graph.note(node.key)).map { old.layout.places[$0] }
        }
        if known.contains(where: { $0 == nil }) {
            var (groups, _) = Self.groups(graph)
            var carriers: [Int: [SIMD3<Double>]] = [:]
            for line in graph.tagLines where known[line.from] == nil {
                if let place = known[line.to] { carriers[line.from, default: []].append(place) }
            }
            var taken: [(center: SIMD3<Double>, radius: Double)] = []
            var waiting: [Int] = []
            for index in groups.indices {
                groups[index].radius *= scale
                let there = groups[index].notes.compactMap { known[$0] }
                if let ring = groups[index].ring {
                    guard let place = known[ring] else { waiting.append(index); continue }
                    groups[index].center = place
                } else {
                    guard !there.isEmpty else { waiting.append(index); continue }
                    groups[index].center = there.reduce(.zero, +) / Double(there.count)
                }
                taken.append((groups[index].center, groups[index].radius))
            }
            for index in waiting {
                let near = groups[index].ring.flatMap { carriers[$0] }.map { $0.reduce(.zero, +) / Double($0.count) }
                groups[index].center = Self.free(groups[index], near: near, taken, in: frame)
                if let ring = groups[index].ring { known[ring] = groups[index].center }
                taken.append((groups[index].center, groups[index].radius))
            }
            for (number, group) in groups.enumerated() {
                var beside = group.notes.compactMap { known[$0] }
                for note in group.notes where known[note] == nil {
                    let from = Self.leaning(note, from: group.center, in: graph, group.ring ?? number) { known[$0] ?? group.center }
                    let place = Self.beside(beside.suffix(400), from: from, radius: group.radius, name: graph.nodes[note].key, in: frame)
                    known[note] = place
                    beside.append(place)
                }
            }
        }
        places = known.map { $0 ?? .zero }
    }

    /// A place for a new group: near the notes it is about if they are there,
    /// and clear of the other groups if it can be.
    private static func free(_ group: Group, near: SIMD3<Double>?, _ taken: [(center: SIMD3<Double>, radius: Double)], in frame: [SIMD3<Double>]) -> SIMD3<Double> {
        var chance = Chance(group.name), best = (place: near ?? .zero, cost: Double.infinity)
        for _ in 0..<200 {
            // Between places within the frame, so within it as well.
            let a = abs(chance.next()), b = abs(chance.next())
            let one = chance.one(of: frame), two = chance.one(of: frame), three = chance.one(of: frame)
            let between: SIMD3<Double> = two * b + three * (1 - b)
            var place: SIMD3<Double> = one * a + between * (1 - a)
            if let near { place = near + (place - near) * (0.1 + 0.9 * abs(chance.next())) }
            var cost = 0.0
            for other in taken {
                var way = place - other.center
                way.z *= 0.35
                cost += max(group.radius + other.radius + 20 - simd_length(way), 0)
            }
            if let near {
                let far = simd_length(place - near)
                cost += 0.4 * far + 4 * max(40 - far, 0)
            }
            if cost < best.cost { best = (place, cost) }
            if near == nil, cost == 0 { break }
        }
        return best.place
    }

    /// A place for a new note around the middle of its group, away from those
    /// that are there.
    private static func beside(_ others: ArraySlice<SIMD3<Double>>, from: SIMD3<Double>, radius: Double, name: String, in frame: [SIMD3<Double>]) -> SIMD3<Double> {
        var chance = Chance(name), best = (place: from, far: -1.0)
        for _ in 0..<16 {
            let way = chance.one(of: frame) - from, length = simd_length(way)
            guard length > 1 else { continue }
            let place = from + way * min(radius * (0.8 + 0.2 * chance.next()) / length, 0.95)
            func far(_ other: SIMD3<Double>) -> Double { hypot(other.x - place.x, other.y - place.y) }
            let least = others.reduce(far(from)) { min($0, far($1)) }
            if least > best.far { best = (place, least) }
        }
        return best.place
    }
}

/// The map as it is drawn, whatever is being read.
struct MapScene: Sendable {
    var graph: MapGraph
    var layout: MapLayout
    var isTruncated = false
    /// Tells one from another without comparing every note.
    private(set) var id = UUID()

    /// What was on the map `before` stays where it was.
    init(items: MapItems, after before: MapScene? = nil) {
        graph = MapGraph(items.items)
        layout = MapLayout(graph, after: before)
        isTruncated = items.isTruncated
    }

    static let empty = MapScene(items: MapItems(items: []))

    /// Whether it would be drawn the same.
    func looks(like other: MapScene) -> Bool {
        id == other.id || (graph == other.graph && layout == other.layout && isTruncated == other.isTruncated)
    }
}

/// Where everything was on the last map of a vault, so that the next look at it
/// finds it there. Only places are taken from it, for notes that may be shown
/// then; it is never shown, and never leaves memory.
@MainActor
final class MapMemory {
    private var last: (root: URL, scene: MapScene)?

    func scene(of root: URL) -> MapScene? { last?.root == root ? last?.scene : nil }
    func keep(_ scene: MapScene, of root: URL) { last = (root, scene) }
}
