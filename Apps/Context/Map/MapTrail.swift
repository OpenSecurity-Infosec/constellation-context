import ContextStore
import Foundation

/// Which AI went along a trail.
struct MapReader: Equatable, Sendable {
    /// As shown: "Servitor", "Claude Code".
    var name: String
    /// Which of `MapPalette.readers`.
    var color: Int

    /// Never the same color for two readers on one map, and the same reader
    /// has the same color each time, unless another has taken it.
    static func all(_ raw: [String]) -> [String: MapReader] {
        let fixed = ["servitor": 0, "claude code": 1]
        var taken = Set<Int>(), readers: [String: MapReader] = [:]
        let keys = Set(raw.map(key)).sorted { (fixed[$0] ?? 9, $0) < (fixed[$1] ?? 9, $1) }
        for key in keys {
            var color = fixed[key] ?? 2 + Int(key.utf8.reduce(UInt32(7)) { $0 &* 31 &+ UInt32($1) } % 3)
            for _ in 0..<MapPalette.readerCount where taken.contains(color) { color = (color + 1) % MapPalette.readerCount }
            taken.insert(color)
            let written = raw.first { Self.key($0) == key } ?? key
            readers[key] = MapReader(name: shown(written), color: color)
        }
        return readers
    }

    static func key(_ raw: String) -> String { raw.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "-", with: " ") }

    /// The log has some names in small letters: "claude code".
    private static func shown(_ raw: String) -> String {
        let name = raw.trimmingCharacters(in: .whitespaces)
        if name.isEmpty || name.lowercased() == "unknown" { return "An AI without a name" }
        guard name == name.lowercased() else { return name }
        return name.split(whereSeparator: { $0 == " " || $0 == "-" }).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}

/// One line of light, from a dot or ring to the next.
struct MapHop: Equatable, Sendable {
    var from: Int
    var to: Int
    /// Which part of the trail it belongs to. Parts light up one after another.
    var step: Int
    /// One of several notes picked up together.
    var isGroup: Bool
    var at: Date
}

struct MapLight: Equatable, Sendable {
    var node: Int
    var isGroup: Bool
    var at: Date
}

/// A few words of the sentence. A tag is in the reader's color.
struct MapWords: Equatable, Sendable {
    var text: String
    var isTag = false
}

/// The way of one reader, worked out from the lookup log and nothing else.
struct MapTrail: Equatable, Sendable {
    var reader: MapReader
    var last: Date
    var hops: [MapHop]
    /// What it read, each once, in order.
    var lights: [MapLight]
    /// "searched “jump box”, followed #vpn and picked up 6 notes in #finding"
    var words: [MapWords]

    var sentence: String { words.map(\.text).joined() }

    /// While a reader reads, light runs along its way. It counts as reading
    /// for this long after its last look-up.
    static let liveFor: TimeInterval = 30
    /// Older ways are only shown when there is nothing newer.
    static let shownFor: TimeInterval = 24 * 3600
    static let mostReaders = 3
    static let mostSteps = 12
    static let mostSaid = 4

    func isLive(at now: Date) -> Bool { now.timeIntervalSince(last) < Self.liveFor }

    /// How bright something is that was read then: full for two minutes, then
    /// less and less for an hour. In steps of a twentieth, so that a map
    /// nobody reads is not drawn again all the time.
    static func strength(_ at: Date, now: Date) -> Double {
        let age = now.timeIntervalSince(at)
        guard age > 120 else { return 1 }
        let raw = 1 - 0.6 * min((age - 120) / 3_480, 1)
        return (raw * 20).rounded() / 20
    }

    // MARK: - From the log

    /// The last run of each reader, the most recent first.
    static func all(_ records: [LookupRecord], in graph: MapGraph, now: Date) -> [MapTrail] {
        var runs: [String: [LookupRecord]] = [:], order: [String] = []
        for record in records {
            let id = MapReader.key(record.reader) + "\n" + record.run
            if runs[id] == nil { order.append(id) }
            runs[id, default: []].append(record)
        }
        var latest: [String: [LookupRecord]] = [:], place: [String: Int] = [:]
        // The log counts in seconds, so of two in one second the later line wins.
        for (index, record) in records.enumerated() { place[MapReader.key(record.reader)] = index }
        for id in order {
            guard let run = runs[id], let last = run.last else { continue }
            let key = MapReader.key(last.reader)
            if let other = latest[key]?.last, other.at > last.at { continue }
            latest[key] = run
        }
        let readers = MapReader.all(latest.values.compactMap { $0.last?.reader })
        var trails = latest.keys.sorted { (latest[$1]?.last?.at ?? .distantPast, place[$1] ?? 0) < (latest[$0]?.last?.at ?? .distantPast, place[$0] ?? 0) }
            .compactMap { key in readers[key].flatMap { MapTrail(latest[key] ?? [], by: $0, in: graph) } }
        let recent = trails.filter { now.timeIntervalSince($0.last) < shownFor }
        trails = recent.isEmpty ? Array(trails.prefix(1)) : recent
        return Array(trails.prefix(mostReaders))
    }

    /// One part of the way: a search with what was read of it, a tag with the
    /// notes picked up there, and so on.
    private struct Part {
        enum Kind: Equatable { case search(String), again(String), tag(String), link, folder(String), meaning, pack, opened }
        var kind: Kind
        var from: String?
        var notes: [(path: String, at: Date)] = []
        var found = 0
        var at: Date
    }

    private init?(_ run: [LookupRecord], by reader: MapReader, in graph: MapGraph) {
        guard let last = run.last else { return nil }
        var parts = Self.parts(run.enumerated().sorted { ($0.element.step, $0.offset) < ($1.element.step, $1.offset) }.map(\.element))
        // "opened A, followed a link from A to B" says A twice.
        for index in parts.indices.dropLast().reversed()
        where parts[index].kind == .opened && parts[index].notes.count == 1 && parts[index + 1].kind == .link && parts[index + 1].from == parts[index].notes[0].path {
            parts.remove(at: index)
        }
        let before = max(parts.count - Self.mostSteps, 0)
        parts.removeFirst(before)

        (self.reader, self.last, hops, lights, words) = (reader, last.at, [], [], [])
        var lights: [MapLight] = [], hops: [MapHop] = [], lit: [Int: Int] = [:]
        func light(_ node: Int, _ isGroup: Bool, _ at: Date) {
            if let index = lit[node] {
                lights[index].at = max(lights[index].at, at)
                lights[index].isGroup = lights[index].isGroup && isGroup
            } else {
                lit[node] = lights.count
                lights.append(MapLight(node: node, isGroup: isGroup, at: at))
            }
        }
        for (step, part) in parts.enumerated() {
            let isGroup = part.notes.count >= 3 && part.kind != .link
            let start = part.from.flatMap(graph.note)
            var from = start
            if let start { light(start, false, part.at) }
            if case .tag(let tag) = part.kind, let ring = graph.ring(tag), !part.notes.isEmpty {
                light(ring, false, part.at)
                if let start { hops.append(MapHop(from: start, to: ring, step: step, isGroup: false, at: part.at)) }
                from = ring
            }
            for note in part.notes {
                guard let node = graph.note(note.path) else { continue }
                light(node, isGroup, note.at)
                guard let source = from, source != node else { continue }
                hops.append(MapHop(from: source, to: node, step: step + (graph.nodes[source].kind == .tag ? 1 : 0), isGroup: isGroup, at: note.at))
                if part.kind == .link { from = node }
            }
            // Nothing was read of a search yet: what it found glows a little.
            if case .search = part.kind, part.notes.isEmpty, step == parts.count - 1 {
                for path in run.last?.to ?? [] { graph.note(path).map { light($0, true, part.at) } }
            }
        }
        func name(_ path: String) -> String {
            graph.note(path).map { graph.nodes[$0].name } ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        }
        (self.hops, self.lights, words) = (hops, lights, Self.words(parts, before: before, name))
        guard !words.isEmpty else { return nil }
    }

    private static func parts(_ run: [LookupRecord]) -> [Part] {
        var parts: [Part] = []
        for record in run {
            if record.action == "search" {
                parts.append(Part(kind: .search(record.via?.value ?? ""), found: record.to.count, at: record.at))
                continue
            }
            let kind: Part.Kind = switch record.via?.kind {
            case .search: .again(record.via?.value ?? "")
            case .tag: .tag(record.via?.value ?? "")
            case .link: .link
            case .folder: .folder(record.via?.value ?? "")
            case .meaning: .meaning
            case .pack: .pack
            case nil: .opened
            }
            for path in record.to where parts.last?.notes.last?.path != path {
                if let last = parts.last, joins(kind, last, record) {
                    parts[parts.count - 1].notes.append((path, record.at))
                } else {
                    parts.append(Part(kind: kind, from: record.from.last, notes: [(path, record.at)], at: record.at))
                }
            }
        }
        return parts
    }

    /// Whether the next note belongs to the part before it.
    private static func joins(_ kind: Part.Kind, _ last: Part, _ record: LookupRecord) -> Bool {
        if case .again(let query) = kind { return last.kind == .search(query) || last.kind == kind }
        return last.kind == kind
    }

    // MARK: - In words

    private static func words(_ parts: [Part], before: Int, _ name: (String) -> String) -> [MapWords] {
        var said: [[MapWords]] = parts.flatMap { part -> [[MapWords]] in
            let count = part.notes.count
            let one = part.notes.last.map { name($0.path) } ?? ""
            func plain(_ text: String) -> [MapWords] { [MapWords(text: text)] }
            switch part.kind {
            case .search(let query):
                let searched = plain("searched “\(query)”")
                return count == 0 ? [searched, plain("found \(notes(part.found))")] : count == 1 ? [searched] : [searched, plain("read \(notes(count)) it found")]
            case .again(let query):
                return [plain(count == 1 ? "went back to “\(query)” for \(one)" : "went back to “\(query)” for \(notes(count))")]
            case .tag(let tag):
                let name = MapWords(text: "#" + tag, isTag: true)
                return [count >= 3 ? [MapWords(text: "picked up \(notes(count)) in "), name] : [MapWords(text: "followed "), name]]
            case .link:
                let from = part.from.map(name) ?? ""
                return [plain(count > 1 ? "followed \(count) links to \(one)" : from.isEmpty ? "followed a link to \(one)" : "followed a link from \(from) to \(one)")]
            case .folder(let folder):
                return [plain(count == 1 ? "read \(one) in the same folder" : "read \(notes(count)) in \(folder)")]
            case .meaning: return [plain(count == 1 ? "found \(one) by its meaning" : "found \(notes(count)) by their meaning")]
            case .pack: return [plain("opened the pack \(one)")]
            case .opened: return [plain(count == 1 ? "opened \(one)" : "opened \(notes(count))")]
            }
        }
        let unsaid = before + max(said.count - mostSaid, 0)
        said = said.suffix(mostSaid)
        var words = unsaid > 0 ? [MapWords(text: "after \(unsaid) earlier \(unsaid == 1 ? "step" : "steps") ")] : []
        for (index, part) in said.enumerated() {
            if index > 0 { words.append(MapWords(text: index == said.count - 1 ? " and " : ", ")) }
            words += part
        }
        return words
    }

    private static func notes(_ count: Int) -> String { count == 1 ? "1 note" : "\(count) notes" }
}
