import ContextIndex
import Foundation

/// A dot or a ring of the map.
struct MapNode: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case note, tag }

    var kind: Kind
    /// A note's vault-relative path, or a tag in lower case without `#`.
    var key: String
    /// As it is shown: "Larkspur kickoff", "VPN portal.png", "#vpn".
    var name: String
    /// How many notes carry the tag. Nothing for a note.
    var notes = 0
}

/// The network of notes: dots are notes, rings are tags, lines are the tags
/// they carry and the links between them. Made only from what
/// `IndexReader.mapItems` gives, so nothing private is in it.
struct MapGraph: Equatable, Sendable {
    /// Rings first, then notes, each in a fixed order.
    private(set) var nodes: [MapNode] = []
    /// Tag first, then note.
    private(set) var tagLines: [MapLine] = []
    /// From the note that links to the one it links to. Each pair once.
    private(set) var links: [MapLine] = []
    /// The rings a note hangs on, by note. Empty for a ring.
    private(set) var rings: [[Int]] = []
    private var byPath: [String: Int] = [:]
    private var byTag: [String: Int] = [:]

    /// With more tags than this, one that a single note carries gets no ring.
    static let everyTag = 40
    static let mostRings = 150

    init(_ items: [MapItem] = []) {
        var carriers: [String: (name: String, notes: Int)] = [:]
        let tags = items.map { item in
            var seen = Set<String>()
            return item.tags.filter { seen.insert($0.lowercased()).inserted }
        }
        for tag in tags.joined() { carriers[tag.lowercased(), default: (tag, 0)].notes += 1 }
        let least = carriers.count > Self.everyTag ? 2 : 1
        let shown = carriers.filter { $0.value.notes >= least }
            .sorted { ($1.value.notes, $0.key) < ($0.value.notes, $1.key) }
            .prefix(Self.mostRings)
        for (key, tag) in shown {
            byTag[key] = nodes.count
            nodes.append(MapNode(kind: .tag, key: key, name: "#" + tag.name, notes: tag.notes))
        }
        for item in items {
            byPath[item.path] = nodes.count
            nodes.append(MapNode(kind: .note, key: item.path, name: Self.name(of: item)))
        }
        rings = Array(repeating: [], count: nodes.count)
        for (item, tags) in zip(items, tags) {
            guard let note = byPath[item.path] else { continue }
            for ring in tags.compactMap({ byTag[$0.lowercased()] }) {
                tagLines.append(MapLine(ring, note))
                rings[note].append(ring)
            }
        }
        let targets = Targets(items.map(\.path))
        var seen = Set<MapLine>()
        for item in items {
            guard let from = byPath[item.path] else { continue }
            for link in item.links {
                guard let path = targets.find(link), let to = byPath[path], to != from,
                      !seen.contains(MapLine(to, from)), seen.insert(MapLine(from, to)).inserted else { continue }
                links.append(MapLine(from, to))
            }
        }
    }

    var noteCount: Int { byPath.count }
    /// No note has a tag or a link that leads to another.
    var isLoose: Bool { tagLines.isEmpty && links.isEmpty }

    func note(_ path: String) -> Int? { byPath[path] }
    func ring(_ tag: String) -> Int? { byTag[(tag.hasPrefix("#") ? String(tag.dropFirst()) : tag).lowercased()] }

    /// A note goes by its title, any other file by its whole name.
    private static func name(of item: MapItem) -> String {
        let file = (item.path as NSString).lastPathComponent
        let isNote = ["md", "markdown"].contains((file as NSString).pathExtension.lowercased())
        return isNote && !item.title.isEmpty ? item.title : file
    }

    /// Finds the file a `[[link]]` means: by its whole path, or by the end of
    /// it, with or without the extension. The shortest path wins.
    private struct Targets {
        private var byName: [String: [String]] = [:]

        init(_ paths: [String]) {
            for path in paths.sorted(by: { ($0.count, $0) < ($1.count, $1) }) {
                let file = (path as NSString).lastPathComponent.lowercased()
                byName[file, default: []].append(path)
                let bare = (file as NSString).deletingPathExtension
                if bare != file { byName[bare, default: []].append(path) }
            }
        }

        func find(_ link: String) -> String? {
            let link = link.lowercased()
            let found = byName[(link as NSString).lastPathComponent] ?? []
            guard link.contains("/") else { return found.first }
            return found.first { path in
                let path = path.lowercased(), bare = (path as NSString).deletingPathExtension
                return [path, bare].contains { $0 == link || $0.hasSuffix("/" + link) }
            }
        }
    }
}

struct MapLine: Hashable, Sendable {
    var from: Int, to: Int
    init(_ from: Int, _ to: Int) { (self.from, self.to) = (from, to) }
}
