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
    /// The note it read last, if it came there by itself: no line leads to it.
    var entry: Int?
    /// "searched “jump box”, followed #vpn and picked up 6 notes in #finding"
    var words: [MapWords]

    var sentence: String { words.map(\.text).joined() }

    /// While a reader reads, light runs along its way. It counts as reading
    /// for this long after its last look-up.
    static let liveFor: TimeInterval = 30
    /// The last run of a reader stays this long. Older ones are only shown when
    /// there is nothing newer.
    static let shownFor: TimeInterval = 24 * 3600
    /// Its earlier runs, and those beside it, until they have faded.
    static let fadesFor: TimeInterval = 3600
    static let mostShown = 6
    static let mostSteps = 12
    static let mostSaid = 4
    /// More notes than this, picked up one after another, have no names.
    static let mostNamed = 6

    func isLive(at now: Date) -> Bool { now.timeIntervalSince(last) < Self.liveFor }

    /// How bright something is that was read then: full for two minutes, then
    /// less and less for an hour. In steps of a twentieth, so that a map
    /// nobody reads is not drawn again all the time.
    static func strength(_ at: Date, now: Date) -> Double {
        let age = now.timeIntervalSince(at)
        guard age > 120 else { return 1 }
        let raw = 1 - 0.6 * min((age - 120) / (fadesFor - 120), 1)
        return (raw * 20).rounded() / 20
    }

    // MARK: - From the log

    /// The last run of each reader, and what else was read within the hour:
    /// two sessions of one AI are two ways. Those that read now come first,
    /// the last to begin at the top, so that they do not change places with
    /// every look-up.
    static func all(_ records: [LookupRecord], in graph: MapGraph, now: Date) -> [MapTrail] {
        struct Run { var key: String, first: Int, last = 0, records: [LookupRecord] = [], at = Date.distantPast }
        var runs: [Run] = [], number: [String: Int] = [:]
        for (index, record) in records.enumerated() {
            let key = MapReader.key(record.reader), id = key + "\n" + record.run
            let run = number[id] ?? runs.count
            if run == runs.count {
                number[id] = run
                runs.append(Run(key: key, first: index))
            }
            runs[run].records.append(record)
            // The log counts in seconds, so of two in one second the later line wins.
            (runs[run].last, runs[run].at) = (index, record.at)
        }
        runs.sort { ($1.at, $1.last) < ($0.at, $0.last) }
        var known = Set<String>()
        let recent = runs.filter { run in
            let age = now.timeIntervalSince(run.at), isLatest = known.insert(run.key).inserted
            return age < (isLatest ? shownFor : fadesFor)
        }
        let readers = MapReader.all(runs.compactMap { $0.records.last?.reader })
        let shown = (recent.isEmpty ? Array(runs.prefix(1)) : recent).prefix(mostShown).compactMap { run in
            readers[run.key].flatMap { MapTrail(run.records, by: $0, in: graph) }.map { (run: run, trail: $0) }
        }
        let live = shown.filter { $0.trail.isLive(at: now) }.sorted { $1.run.first < $0.run.first }
        return (live + shown.filter { !$0.trail.isLive(at: now) }).map(\.trail)
    }

    /// One part of the way: a search with what was read of it, a tag with the
    /// notes picked up there, and so on.
    private struct Part {
        enum Kind: Equatable { case search(String), again(String), tag(String), link, folder(String), meaning, pack, opened }
        var kind: Kind
        var from: String?
        /// As they were read, so a note may be there more than once.
        var visits: [(path: String, at: Date)] = []
        var found = 0
        var at: Date

        /// Each once. Going back to where a tag was followed from is nothing new.
        var notes: [String] {
            var seen = Set<String>()
            if case .tag = kind, let from { seen.insert(from) }
            return visits.map(\.path).filter { seen.insert($0).inserted }
        }

        /// The reader went from each of its notes to the next: along links, or
        /// down the list of what a search found. The notes of a tag all hang
        /// on its ring, and those just opened on nothing.
        var isChain: Bool {
            switch kind {
            case .search, .again, .link, .folder, .meaning: true
            case .tag, .pack, .opened: false
            }
        }

        var isGroup: Bool {
            switch kind {
            case .tag: notes.count >= 3
            case .link: false
            default: notes.count > MapTrail.mostNamed
            }
        }
    }

    private init?(_ run: [LookupRecord], by reader: MapReader, in graph: MapGraph) {
        guard let last = run.last else { return nil }
        var parts = Self.parts(run.enumerated().sorted { ($0.element.step, $0.offset) < ($1.element.step, $1.offset) }.map(\.element))
        // "opened A, followed a link from A to B" says A twice.
        for index in parts.indices.dropLast().reversed()
        where parts[index].kind == .opened && parts[index].notes.count == 1 && parts[index + 1].kind == .link && parts[index + 1].from == parts[index].notes.first {
            parts.remove(at: index)
        }
        let before = max(parts.count - Self.mostSteps, 0)
        parts.removeFirst(before)

        (self.reader, self.last, hops, lights, words) = (reader, last.at, [], [], [])
        var lights: [MapLight] = [], hops: [MapHop] = [], lit: [Int: Int] = [:], gone: [MapLine: Int] = [:]
        func light(_ node: Int, _ isGroup: Bool, _ at: Date) {
            if let index = lit[node] {
                lights[index].at = max(lights[index].at, at)
                lights[index].isGroup = lights[index].isGroup && isGroup
            } else {
                lit[node] = lights.count
                lights.append(MapLight(node: node, isGroup: isGroup, at: at))
            }
        }
        // Going back over a line makes it as bright as new, and is no second line.
        func go(_ from: Int, _ to: Int, _ step: Int, _ isGroup: Bool, _ at: Date) {
            guard from != to else { return }
            let line = MapLine(min(from, to), max(from, to))
            if let index = gone[line] {
                hops[index].at = max(hops[index].at, at)
                hops[index].isGroup = hops[index].isGroup && isGroup
            } else {
                gone[line] = hops.count
                hops.append(MapHop(from: from, to: to, step: step, isGroup: isGroup, at: at))
            }
        }
        var step = 0
        for (number, part) in parts.enumerated() {
            let isGroup = part.isGroup, start = part.from.flatMap(graph.note)
            if let start { light(start, false, part.at) }
            var from = start, walked = 0
            if case .tag(let tag) = part.kind, let ring = graph.ring(tag), !part.visits.isEmpty {
                light(ring, false, part.at)
                if let start { go(start, ring, step, false, part.at) }
                (from, walked) = (ring, 1)
            }
            for note in part.visits {
                let node = graph.note(note.path)
                if let node { light(node, isGroup, note.at) }
                if let node, let from { go(from, node, step + walked, isGroup, note.at) }
                if part.isChain {
                    // Not on the map, and then no line goes past it.
                    from = node
                    walked += 1
                }
            }
            step += part.isChain ? max(walked, 1) : 1
            // Nothing was read of a search yet: what it found glows a little.
            if case .search = part.kind, part.visits.isEmpty, number == parts.count - 1 {
                for path in run.last?.to ?? [] { graph.note(path).map { light($0, true, part.at) } }
            }
        }
        func name(_ path: String) -> String {
            graph.note(path).map { graph.nodes[$0].name } ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        }
        func ring(_ tag: String) -> String { graph.ring(tag).map { graph.nodes[$0].name } ?? "#" + tag }
        entry = parts.last?.visits.last.flatMap { graph.note($0.path) }.flatMap { note in hops.contains { $0.from == note || $0.to == note } ? nil : note }
        (self.hops, self.lights, words) = (hops, lights, Self.words(parts, before: before, name, ring))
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
            for path in record.to {
                if let last = parts.indices.last, let visit = parts[last].visits.indices.last, parts[last].visits[visit].path == path {
                    parts[last].visits[visit].at = record.at
                } else if let last = parts.last, joins(kind, last, record) {
                    parts[parts.count - 1].visits.append((path, record.at))
                } else {
                    parts.append(Part(kind: kind, from: record.from.last, visits: [(path, record.at)], at: record.at))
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

    private static func words(_ parts: [Part], before: Int, _ name: (String) -> String, _ ring: (String) -> String) -> [MapWords] {
        var said: [[MapWords]] = parts.flatMap { part -> [[MapWords]] in
            let count = part.notes.count
            let one = part.visits.last.map { name($0.path) } ?? ""
            func plain(_ text: String) -> [MapWords] { [MapWords(text: text)] }
            switch part.kind {
            case .search(let query):
                let searched = plain("searched “\(query)”")
                return count == 0 ? [searched, plain("found \(notes(part.found))")] : count == 1 ? [searched] : [searched, plain("read \(notes(count)) it found")]
            case .again(let query):
                return [plain(count == 1 ? "went back to “\(query)” for \(one)" : "went back to “\(query)” for \(notes(count))")]
            case .tag(let tag):
                let name = MapWords(text: ring(tag), isTag: true)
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
