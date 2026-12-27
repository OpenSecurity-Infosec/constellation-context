import ContextIndex
import Foundation
import simd

/// Where every dot and ring is, in space. The same notes always give the same
/// places, so the map of a vault looks the same each time it is opened.
///
/// Notes gather around a tag they carry. A note with several tags hangs on the
/// rarest and leans towards the others, so it stands between its groups. Notes
/// without a ring gather by folder, around nothing.
struct MapLayout: Equatable, Sendable {
    private(set) var places: [SIMD3<Double>] = []

    /// Half the width of the whole, about as wide as the camera wants it.
    static let reach = 560.0

    private struct Group {
        /// The ring in the middle, or nil for a folder.
        var ring: Int?
        var notes: [Int] = []
        var radius = 0.0
        var center = SIMD3<Double>.zero
    }

    init(_ graph: MapGraph) {
        let nodes = graph.nodes
        guard !nodes.isEmpty else { return }
        var groups: [Group] = []
        var groupOfRing: [Int: Int] = [:], groupOfFolder: [String: Int] = [:]
        var home = Array(repeating: 0, count: nodes.count)
        for (index, node) in nodes.enumerated() where node.kind == .tag {
            groupOfRing[index] = groups.count
            home[index] = groups.count
            groups.append(Group(ring: index))
        }
        for (index, node) in nodes.enumerated() where node.kind == .note {
            // Rings are sorted by how many notes they have, so the last is the rarest.
            if let ring = graph.rings[index].max(), let group = groupOfRing[ring] {
                home[index] = group
            } else {
                let folder = (node.key as NSString).deletingLastPathComponent
                if groupOfFolder[folder] == nil {
                    groupOfFolder[folder] = groups.count
                    groups.append(Group())
                }
                home[index] = groupOfFolder[folder] ?? 0
            }
            groups[home[index]].notes.append(index)
        }
        for index in groups.indices {
            let count = groups[index].notes.count
            groups[index].radius = count == 0 ? 30 : 30 + 90 * pow(Double(count) / 20, 0.45)
        }
        Self.spread(&groups, pulls: Self.pulls(graph, home), names: groups.indices.map { index in
            groups[index].ring.map { nodes[$0].key } ?? "/" + ((groups[index].notes.first.map { nodes[$0].key } ?? "") as NSString).deletingLastPathComponent
        })

        places = Array(repeating: .zero, count: nodes.count)
        for (number, group) in groups.enumerated() {
            if let ring = group.ring { places[ring] = group.center }
            for (i, note) in group.notes.enumerated() {
                var place = group.center + Self.around(i, of: group.notes.count, turn: Double(number), radius: group.radius)
                let others = graph.rings[note].compactMap { groupOfRing[$0] }.filter { $0 != number }
                if !others.isEmpty {
                    let middle = others.map { groups[$0].center }.reduce(.zero, +) / Double(others.count)
                    place += (middle - group.center) * 0.4
                }
                places[note] = place
            }
        }
        // Around the middle, and always about as large.
        var low = places[0], high = places[0]
        for place in places { (low, high) = (simd_min(low, place), simd_max(high, place)) }
        let middle = (low + high) / 2, size = high - low
        let largest = max(size.x / 2, size.y, size.z / 2, 1)
        let scale = min(Self.reach / largest, 2)
        for index in places.indices { places[index] = (places[index] - middle) * scale }
    }

    /// The `i`th of `count` notes: evenly turned around the middle, a few in a
    /// shell and very many filling the ball.
    private static func around(_ index: Int, of count: Int, turn: Double, radius: Double) -> SIMD3<Double> {
        // Those that come after one another often belong together, and a way
        // between them should be seen, so they do not lie side by side.
        var skip = max(Int(Double(count) * 0.382), 1)
        while divisor(skip, count) != 1 { skip += 1 }
        let i = index * skip % count
        let u = Double(i) * 2.399 + turn, v = acos(1 - 2 * ((Double(i) + 0.5) / Double(count)))
        let step = Double(i * 7 % 10) / 10
        let far = count <= 60 ? 0.6 + 0.4 * step : 0.25 + 0.75 * cbrt(fraction(Double(i) * 0.618_033_988_75))
        let d = radius * far
        return SIMD3(d * sin(v) * cos(u), d * 0.85 * cos(v), d * sin(v) * sin(u))
    }

    private static func divisor(_ a: Int, _ b: Int) -> Int { b == 0 ? a : divisor(b, a % b) }

    private static func fraction(_ x: Double) -> Double { x - x.rounded(.down) }

    /// How strongly two groups belong together: a note with both tags, or a
    /// link from one to the other.
    private static func pulls(_ graph: MapGraph, _ home: [Int]) -> [MapLine: Double] {
        var pulls: [MapLine: Double] = [:]
        for line in graph.tagLines + graph.links {
            let a = home[line.from], b = home[line.to]
            if a != b { pulls[MapLine(min(a, b), max(a, b)), default: 0] += 1 }
        }
        return pulls
    }

    /// Moves the groups apart until none is in another, wider than high, with
    /// those that belong together side by side.
    private static func spread(_ groups: inout [Group], pulls: [MapLine: Double], names: [String]) {
        let count = groups.count
        guard count > 1 else { return }
        let whole = groups.reduce(0) { $0 + $1.radius * $1.radius }.squareRoot() * 1.3
        for index in 0..<count {
            // From the name, so that one more tag doesn't move the others.
            var seed = names[index].utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
            func random() -> Double {
                seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
                return Double(seed % 100_003) / 100_003 * 2 - 1
            }
            groups[index].center = SIMD3(random() * whole * 1.6, random() * whole * 0.8, random() * whole * 0.6)
        }
        let lines = pulls.sorted { ($0.key.from, $0.key.to) < ($1.key.from, $1.key.to) }
        let rounds = count > 60 ? 160 : 400
        for round in 0..<rounds {
            let heat = 1 - Double(round) / Double(rounds)
            for (line, notes) in lines {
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
        // As wide as the window is, for its height.
        func reach(_ side: (SIMD3<Double>) -> Double) -> Double {
            let ends = groups.map { (side($0.center) - $0.radius, side($0.center) + $0.radius) }
            return (ends.map(\.1).max() ?? 0) - (ends.map(\.0).min() ?? 0)
        }
        let wider = min(max(reach(\.y) * 2 / max(reach(\.x), 1), 1), 2.5)
        for index in 0..<count { groups[index].center.x *= wider }
    }
}

/// The map as it is drawn, whatever is being read.
struct MapScene: Sendable {
    var graph: MapGraph
    var layout: MapLayout
    var isTruncated = false
    /// Tells one from another without comparing every note.
    private(set) var id = UUID()

    init(items: MapItems) {
        graph = MapGraph(items.items)
        layout = MapLayout(graph)
        isTruncated = items.isTruncated
    }

    static let empty = MapScene(items: MapItems(items: []))

    /// Whether it would be drawn the same.
    func looks(like other: MapScene) -> Bool {
        id == other.id || (graph == other.graph && layout == other.layout && isTruncated == other.isTruncated)
    }
}
