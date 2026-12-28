import ContextStore
import Foundation

/// Everything the window shows, read and worked out off the main thread. It
/// holds ready-made text only: the words, names and claims of a private or
/// missing note never get this far.
struct AIHistorySnapshot: Sendable {
    /// Nil when only an entry was asked for.
    var sections: [AIHistorySection]?
    var detail: AIHistoryDetail?
    var panels: [AIHistoryPanel] = []
}

struct AIHistoryRow: Identifiable, Equatable, Sendable {
    var id: String
    var isDamaged = false
    var agent = ""
    var started: Date?
    var title = "Can't be read"
    var subline = "This record is damaged."
    /// For "Go back to": what this entry saved that can still be taken back.
    /// Which notes (by a number that only means something inside this run, so
    /// no name or path sits in the list) and how many waiting changes in
    /// those notes an undo would drop.
    var keptNotes: Set<Int> = []
    var waitingInKept = 0
    var keptChanges = 0
    /// The states on screen when the list was read, for the engine to check.
    var seen: [Int: AgentChange.State] = [:]

    var initial: String { isDamaged ? "!" : agent.first.map { String($0).uppercased() } ?? "?" }
    var time: String { started?.formatted(date: .omitted, time: .shortened) ?? "" }
    var spoken: String { isDamaged ? "\(title). \(subline)" : "\(time). \(agent). \(title). \(subline)" }
}

struct AIHistorySection: Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var rows: [AIHistoryRow]
}

/// The chosen entry.
struct AIHistoryDetail: Equatable, Sendable {
    var id: String
    var isDamaged = false
    var title = ""
    /// "You asked Claude Code to …" and "Claude Code says: …". Both are the
    /// AI's own claims. Nil when a note in the entry may not be shown.
    var asked: String?
    var says: String?
    var changes: [AIHistoryChange] = []

    /// What was on screen at a press, for the engine to check against.
    /// A record that uses an id twice is damaged and never gets here.
    var seen: [Int: AgentChange.State] { Dictionary(changes.map { ($0.id, $0.state) }) { first, _ in first } }
    var waiting: Set<Int> { Set(changes.filter { $0.state == .waiting }.map(\.id)) }
    var keptPaths: Set<String> { Set(changes.filter { $0.state == .kept }.map(\.path)) }

    /// An undo also drops what waits in the same note, so its button says so.
    func undoTitle(_ paths: Set<String>, start: String) -> String {
        let waiting = changes.count { paths.contains($0.path) && $0.state == .waiting }
        return waiting == 0 ? start : "\(start) and drop \(waiting) waiting"
    }

    /// Offered when there is more than one note to undo.
    var undoAllTitle: String { undoTitle(keptPaths, start: "Undo all \(keptPaths.count) together") }

    func undoNoteTitle(_ path: String) -> String {
        let kept = changes.count { $0.path == path && $0.state == .kept }
        return undoTitle([path], start: kept > 1 ? "Undo all \(kept)" : "Undo")
    }
}

struct AIHistoryChange: Identifiable, Equatable, Sendable {
    var id: Int
    /// For commands. Never shown.
    var path: String
    var state: AgentChange.State
    var sight: NoteSight
    /// Safe to show whatever `sight` is.
    var note: String
    /// The first change of its note, and the first kept one: where the note's
    /// name and its Undo go.
    var isFirst: Bool
    var isFirstKept: Bool
    var words = AIHistoryWords()
    var reason = ""
}

struct AIHistoryWords: Equatable, Sendable {
    var old = "", new = ""
    var oldStart = "", newStart = ""
    /// Said when the two would look the same.
    var hint: String?
    var isCut: Bool { shown < total }
    var shown = 0, total = 0
}

/// A conflict that waits for an answer.
struct AIHistoryPanel: Identifiable, Equatable, Sendable {
    struct Passage: Equatable, Sendable {
        var current: String, other: String
        var hint: String?
    }

    var conflict: TurnConflict
    var sight: NoteSight
    var note: String
    var explanation = ""
    var passages: [Passage] = []
    var id: String { "\(conflict.turn)|\(conflict.path)" }
}

struct AIHistoryReader: Sendable {
    enum Read: Equatable, Sendable { case list, turn(String), note(String), names }

    /// Called before each read from disk, on the thread that does it.
    var willRead: @Sendable (Read) -> Void = { _ in }

    /// `chosen` nil with `picksFirst` shows the newest entry.
    func read(
        _ workspace: Workspace, list: Bool, chosen: String?, picksFirst: Bool, conflicts: [TurnConflict]
    ) -> AIHistorySnapshot {
        var sights: [String: NoteSight] = [:]
        func sight(_ path: String) -> NoteSight {
            if let known = sights[path] { return known }
            willRead(.note(path))
            let sight = workspace.noteSight(path)
            sights[path] = sight
            return sight
        }
        // Only asked for when an entry may have added a link.
        var names: Set<String>?
        func isNote(_ name: String) -> Bool {
            if names == nil { willRead(.names) }
            let known = names ?? Self.linkNames(in: workspace.vault.root)
            names = known
            return known.contains(Self.linkKey(name))
        }
        func turn(_ id: String) -> AgentTurn? {
            willRead(.turn(id))
            return try? workspace.agentTurn(id)
        }

        var out = AIHistorySnapshot()
        var chosen = chosen
        if list {
            willRead(.list)
            let all = workspace.agentTurns()
            out.sections = Self.sections(all, sight: sight, isNote: isNote)
            if chosen == nil, picksFirst { chosen = all.turns.first?.id ?? all.damaged.first }
            // Gone since: then nothing is chosen.
            if let id = chosen, !all.turns.contains(where: { $0.id == id }), !all.damaged.contains(id) { chosen = nil }
        }
        var turns: [String: AgentTurn] = [:]
        if let chosen {
            if let found = turn(chosen) {
                turns[chosen] = found
                out.detail = Self.detail(found, sight: sight, isNote: isNote)
            } else {
                out.detail = AIHistoryDetail(id: chosen, isDamaged: true)
            }
        }
        for conflict in conflicts {
            if turns[conflict.turn] == nil { turns[conflict.turn] = turn(conflict.turn) }
            guard let turn = turns[conflict.turn], Self.isOpen(conflict, in: turn) else { continue }
            out.panels.append(Self.panel(conflict, in: turn, sight: sight(conflict.path)))
        }
        return out
    }

    // MARK: - The list

    static func sections(_ list: AgentTurnList, sight: (String) -> NoteSight, isNote: (String) -> Bool) -> [AIHistorySection] {
        var out: [AIHistorySection] = []
        for turn in list.turns {
            let day = Calendar.current.startOfDay(for: turn.started)
            let id = "day-\(day.timeIntervalSince1970)"
            if out.last?.id != id { out.append(AIHistorySection(id: id, title: dayTitle(day), rows: [])) }
            out[out.count - 1].rows.append(AIHistoryRow(
                id: turn.id, agent: agentName(turn), started: turn.started,
                title: rowTitle(turn, sight: sight, isNote: isNote), subline: subline(turn, sight: sight, isNote: isNote),
                keptNotes: Set(keptPaths(turn).map(\.hashValue)), waitingInKept: waitingInKept(turn), keptChanges: turn.changes.count { $0.state == .kept },
                seen: Dictionary(turn.changes.map { ($0.id, $0.state) }) { first, _ in first }
            ))
        }
        if !list.damaged.isEmpty {
            out.append(AIHistorySection(id: "damaged", title: "Can't be read", rows: list.damaged.map { AIHistoryRow(id: $0, isDamaged: true) }))
        }
        return out
    }

    /// What the AI says it did, when it said and every note is one to show;
    /// else our own words. Either could name what is in a note that is not.
    static func rowTitle(_ turn: AgentTurn, sight: (String) -> NoteSight, isNote: (String) -> Bool) -> String {
        guard turn.paths.allSatisfy({ sight($0) == .open }) else { return title(turn, isNote: isNote) }
        let did = CleanText.line(turn.did ?? "", limit: 120)
        return did.isEmpty ? title(turn, isNote: isNote) : did
    }

    static func keptPaths(_ turn: AgentTurn) -> Set<String> {
        Set(turn.changes.filter { $0.state == .kept }.map(\.path))
    }

    /// An undo drops what waits in the notes it undoes.
    static func waitingInKept(_ turn: AgentTurn) -> Int {
        let paths = keptPaths(turn)
        return turn.changes.count { $0.state == .waiting && paths.contains($0.path) }
    }

    static func dayTitle(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        let isThisYear = Calendar.current.isDate(day, equalTo: Date(), toGranularity: .year)
        return day.formatted(isThisYear ? .dateTime.day().month(.wide) : .dateTime.day().month(.wide).year())
    }

    static func agentName(_ turn: AgentTurn) -> String {
        let name = CleanText.line(turn.agent, limit: 64)
        return name.isEmpty ? "An AI" : name
    }

    /// Our words, from the record alone. An AI that only asked has changed
    /// nothing yet.
    static func title(_ turn: AgentTurn, isNote: (String) -> Bool) -> String {
        func notes(_ states: Set<AgentChange.State>) -> Int {
            Set(turn.changes.filter { states.contains($0.state) }.map(\.path)).count
        }
        func count(_ n: Int) -> String { n == 1 ? "1 note" : "\(n) notes" }
        let changed = notes([.kept, .undone]), waiting = notes([.waiting])
        let tags = tags(turn, isNote: isNote) != nil
        if changed > 0 { return (tags ? "Tagged " : "Changed ") + count(changed) }
        if waiting > 0 { return (tags ? "Wants to tag " : "Wants to change ") + count(waiting) }
        return (tags ? "Wanted to tag " : "Wanted to change ") + count(turn.paths.count)
    }

    /// The new tags every note of a tagging entry got, or nil when the entry
    /// did something else. Tagging is: every note gets a tag, all that goes is
    /// tags, and all that comes is tags and links to notes that exist
    /// (`isNote`). One other word, and the entry is not called tagging: that
    /// would hide the word from a person who only reads the headings. Read
    /// from the changed words, never from what the AI says it did. Empty when
    /// the notes have no new tag in common.
    static func tags(_ turn: AgentTurn, isNote: (String) -> Bool) -> [String]? {
        var added: [String: Set<String>] = [:], order: [String] = []
        for change in turn.changes {
            // Nobody tags with a page of text, and the list reads every entry.
            guard change.find.utf8.count + change.replace.utf8.count <= 20_000 else { return nil }
            let words = changedWords(change.find, change.replace)
            guard let old = onlyTags(words.a), let new = tagsBesideLinks(words.b, isNote: isNote) else { return nil }
            let fresh = new.filter { !old.contains($0) }
            added[change.path, default: []].formUnion(fresh)
            order += fresh.filter { !order.contains($0) }
        }
        guard !added.isEmpty, added.values.allSatisfy({ !$0.isEmpty }) else { return nil }
        return order.filter { tag in added.values.allSatisfy { $0.contains(tag) } }
    }

    /// The tags in `text` when it holds nothing else; else nil.
    private static func onlyTags(_ text: String) -> [String]? {
        let words = text.split(whereSeparator: \.isWhitespace)
        let areTags = words.allSatisfy { word in
            word.first == "#" && word.dropFirst().contains(where: \.isLetter)
                && word.dropFirst().allSatisfy { $0.isLetter || $0.isNumber || "-_/".contains($0) }
        }
        return areTags ? words.map(String.init) : nil
    }

    /// `[[Name]]`, with or without an arrow before it, or an arrow and a name
    /// up to the end of the line or the next tag.
    private static let link = try? NSRegularExpression(pattern: #"(?:→\s*)?\[\[([^\]\n]+)\]\]|→([^\n#\[]*)"#)

    /// The tags in `text` when it holds only tags and links to notes that
    /// exist; else nil. Free words after an arrow or in the brackets, also
    /// `[[Name|other words]]`, are words and not a link.
    private static func tagsBesideLinks(_ text: String, isNote: (String) -> Bool) -> [String]? {
        guard let link else { return nil }
        let whole = NSRange(text.startIndex..., in: text)
        let names = link.matches(in: text, range: whole).map { match in
            (Range(match.range(at: 1), in: text) ?? Range(match.range(at: 2), in: text)).map { String(text[$0]) } ?? ""
        }
        guard let tags = onlyTags(link.stringByReplacingMatches(in: text, range: whole, withTemplate: " ")),
              names.allSatisfy(isNote) else { return nil }
        return tags
    }

    static func linkKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Every name a link can use for a file in the vault: its name or its
    /// path, a note's also without ".md". File names only, no contents. In a
    /// vault too large to list, a link counts as words: "Changed", not "Tagged".
    static func linkNames(in root: URL) -> Set<String> {
        guard let walker = FileManager.default.enumerator(atPath: root.path) else { return [] }
        var names = Set<String>(), seen = 0
        while let path = walker.nextObject() as? String {
            seen += 1
            guard seen <= 100_000 else { return [] }
            let name = (path as NSString).lastPathComponent
            if name.hasPrefix(".") { walker.skipDescendants(); continue }
            guard walker.fileAttributes?[.type] as? FileAttributeType != .typeDirectory else { continue }
            for name in [name, path].map(linkKey) {
                names.insert(name)
                if name.hasSuffix(".md") { names.insert(String(name.dropLast(3))) }
            }
        }
        return names
    }

    static func subline(_ turn: AgentTurn, sight: (String) -> NoteSight, isNote: (String) -> Bool) -> String {
        let paths = turn.paths, count = turn.changes.count
        // The round initial names the AI, and "Kept" is the usual case.
        let states = turn.changes.map(\.state)
        // "#vpn · 7 notes": a tag is words of the notes, so only when all may be shown.
        if paths.count > 1, let tags = tags(turn, isNote: isNote), !tags.isEmpty, paths.allSatisfy({ sight($0) == .open }) {
            return [
                CleanText.line(tags.prefix(3).joined(separator: " "), limit: 60), "\(paths.count) notes",
                states.allSatisfy { $0 == .kept } ? "" : stateText(states),
            ].filter { !$0.isEmpty }.joined(separator: " \u{00A0}·\u{00A0} ")
        }
        return [
            paths.count == 1 ? noteName(paths[0], sight(paths[0])) : "\(paths.count) notes",
            count == 1 ? "1 change" : "\(count) changes",
            states.allSatisfy { $0 == .kept } ? "" : stateText(states),
        ].filter { !$0.isEmpty }.joined(separator: " \u{00A0}·\u{00A0} ")
    }

    static func stateText(_ states: [AgentChange.State]) -> String {
        let words: [(AgentChange.State, String, String)] = [
            (.waiting, "Waiting for you", "waiting"), (.kept, "Kept", "kept"),
            (.undone, "Undone", "undone"), (.dropped, "Dropped", "dropped"),
        ]
        if let first = states.first, states.allSatisfy({ $0 == first }), let word = words.first(where: { $0.0 == first }) { return word.1 }
        return words.compactMap { state, _, word in
            let n = states.count { $0 == state }
            return n > 0 ? "\(n) \(word)" : nil
        }.joined(separator: ", ")
    }

    static func noteName(_ path: String, _ sight: NoteSight) -> String {
        switch sight {
        case .open:
            let file = path.split(separator: "/").last.map(String.init) ?? path
            return CleanText.line(file.lowercased().hasSuffix(".md") ? String(file.dropLast(3)) : file, limit: 120)
        case .hidden: return "A private note"
        case .gone: return "A note that's gone"
        }
    }

    // MARK: - One entry

    static func detail(_ turn: AgentTurn, sight: (String) -> NoteSight, isNote: (String) -> Bool) -> AIHistoryDetail {
        let agent = agentName(turn)
        var out = AIHistoryDetail(id: turn.id, title: title(turn, isNote: isNote))
        // Either line could name what is in a note that may not be shown.
        if turn.paths.allSatisfy({ sight($0) == .open }) {
            let asked = CleanText.line(turn.asked ?? "", limit: 240), did = CleanText.line(turn.did ?? "", limit: 120)
            if !asked.isEmpty { out.asked = "You asked \(agent) to “\(asked)”." }
            if !did.isEmpty { out.says = "\(agent) says: “\(did)”" }
        }
        var named = Set<String>(), undoable = Set<String>()
        let sightOf = sight
        for change in turn.changes {
            let sight = sight(change.path)
            var row = AIHistoryChange(
                id: change.id, path: change.path, state: change.state, sight: sight, note: noteName(change.path, sight),
                isFirst: named.insert(change.path).inserted,
                isFirstKept: change.state == .kept && undoable.insert(change.path).inserted
            )
            if sight == .open {
                row.words = words(old: change.find, new: change.replace)
                row.reason = CleanText.line(change.why.isEmpty ? sources(of: change, sightOf) : change.why, limit: 240)
            }
            out.changes.append(row)
        }
        // Each note's changes together, in the order the notes were touched.
        let order = Dictionary(turn.paths.enumerated().map { ($1, $0) }) { first, _ in first }
        out.changes.sort { (order[$0.path] ?? 0, $0.id) < (order[$1.path] ?? 0, $1.id) }
        return out
    }

    /// What a filled in line is from. Not a note that no AI may see by now.
    private static func sources(of change: AgentChange, _ sight: (String) -> NoteSight) -> String {
        let seen = (change.from ?? []).filter { $0.note.map { sight($0) == .open } ?? true }
        var titles: [String] = []
        for source in seen where !titles.contains(source.title) { titles.append(source.title) }
        return titles.isEmpty ? "" : "From " + titles.joined(separator: "; ")
    }

    static let shownStart = 140

    static func words(old: String, new: String) -> AIHistoryWords {
        let pair = CleanText.visiblePair(old, new)
        // Word by word: what both sides share is left out, so "kickoff" to
        // "kickoff #vpn" reads as the new "#vpn". "Show all" has the whole.
        let changed = pair.looksSame ? (a: pair.a, b: pair.b) : changedWords(pair.a, pair.b)
        let oldStart = CleanText.cut(changed.a, limit: shownStart), newStart = CleanText.cut(changed.b, limit: shownStart)
        return AIHistoryWords(
            old: pair.a, new: pair.b,
            oldStart: oldStart.isCut ? oldStart.text + "…" : changed.a, newStart: newStart.isCut ? newStart.text + "…" : changed.b,
            hint: hint(pair), shown: oldStart.text.count + newStart.text.count, total: changed.a.count + changed.b.count
        )
    }

    /// The words that differ, found by cutting the longest shared start and
    /// end at word borders. The whole of both when that leaves nothing.
    static func changedWords(_ a: String, _ b: String) -> (a: String, b: String) {
        func tokens(_ text: String) -> [Substring] {
            var out: [Substring] = [], start = text.startIndex
            var space = text.first?.isWhitespace
            for index in text.indices {
                let now = text[index].isWhitespace
                if now != space { out.append(text[start..<index]); start = index; space = now }
            }
            if start < text.endIndex { out.append(text[start...]) }
            return out
        }
        let x = tokens(a), y = tokens(b)
        var head = 0
        while head < x.count, head < y.count, x[head] == y[head] { head += 1 }
        var tail = 0
        while tail < x.count - head, tail < y.count - head, x[x.count - 1 - tail] == y[y.count - 1 - tail] { tail += 1 }
        guard head > 0 || tail > 0 else { return (a, b) }
        let trim = CharacterSet.whitespacesAndNewlines
        let left = x[head..<(x.count - tail)].joined().trimmingCharacters(in: trim)
        let right = y[head..<(y.count - tail)].joined().trimmingCharacters(in: trim)
        return left.isEmpty && right.isEmpty ? (a, b) : (left, right)
    }

    static func hint(_ pair: (a: String, b: String, looksSame: Bool)) -> String? {
        guard pair.looksSame else { return nil }
        return pair.a == pair.b
            ? "These look the same. The letters are stored in another way."
            : "These look almost the same, so spaces and hidden characters are marked."
    }

    // MARK: - Conflicts

    /// Whether there is still something to answer: what it is about can have
    /// been dropped or undone elsewhere.
    static func isOpen(_ conflict: TurnConflict, in turn: AgentTurn) -> Bool {
        switch conflict.action {
        case .keep(let ids): ids.isSubset(of: Set(turn.waiting.map(\.id)))
        case .undo: turn.changes.contains { $0.path == conflict.path && $0.state == .kept }
        }
    }

    static let shownPassages = 20

    static func panel(_ conflict: TurnConflict, in turn: AgentTurn, sight: NoteSight) -> AIHistoryPanel {
        var out = AIHistoryPanel(conflict: conflict, sight: sight, note: noteName(conflict.path, sight))
        if sight != .open { out.conflict.forgetWords() }
        guard sight != .gone else { return out }
        let waiting = turn.waiting.count { $0.path == conflict.path }
        func changes(_ n: Int) -> String { n == 1 ? "1 waiting change" : "\(n) waiting changes" }
        out.explanation = "Nothing was changed there. "
        switch conflict.action {
        case .keep(let ids):
            out.explanation += "“Keep mine” leaves the note as it is and drops \(changes(ids.count)). “Use the other” saves the other version."
        case .undo:
            out.explanation += "“Keep mine” leaves the note as it is"
                + (waiting > 0 ? ". “Use the other” takes the AI's words back. Both drop \(changes(waiting))." : ". “Use the other” takes the AI's words back.")
        }
        guard sight == .open, conflict.hasWords else {
            out.explanation += " Your answer decides every place that differs."
            return out
        }
        let places = places(conflict)
        if places.count > 1 { out.explanation += " Your answer decides all \(places.count) places." }
        out.passages = places.prefix(shownPassages).map { place in
            let pair = CleanText.visiblePair(passage(conflict.current, place.current), passage(conflict.other, place.other))
            return .init(current: pair.a, other: pair.b, hint: hint(pair))
        }
        if places.count > shownPassages { out.explanation += " The first \(shownPassages) are shown." }
        return out
    }

    /// Where the versions differ. Differences close together on one line are
    /// one place, or the same line would show twice.
    static func places(_ conflict: TurnConflict) -> [(current: NSRange, other: NSRange)] {
        let text = conflict.current as NSString
        var out: [(current: NSRange, other: NSRange)] = []
        for next in conflict.differences {
            if let last = out.last {
                let gap = NSRange(location: NSMaxRange(last.current), length: next.range.location - NSMaxRange(last.current))
                let current = NSUnionRange(last.current, next.range), other = NSUnionRange(last.other, next.otherRange)
                if gap.length <= 100, max(current.length, other.length) <= 300,
                   text.rangeOfCharacter(from: .newlines, range: gap).location == NSNotFound {
                    out[out.count - 1] = (current, other)
                    continue
                }
            }
            out.append((next.range, next.otherRange))
        }
        return out
    }

    /// The words that differ, with the rest of their lines around them.
    static func passage(_ text: String, _ range: NSRange) -> String {
        guard let range = Range(range, in: text) else { return "" }
        let around = 100
        let line = text.lineRange(for: range.lowerBound..<range.lowerBound).lowerBound
        var end = text.lineRange(for: range.upperBound..<range.upperBound).upperBound
        while end > range.upperBound, text[text.index(before: end)].isNewline { end = text.index(before: end) }
        let from = text.index(range.lowerBound, offsetBy: -around, limitedBy: line) ?? line
        let to = text.index(range.upperBound, offsetBy: around, limitedBy: end) ?? end
        let middle = CleanText.cut(String(text[range]), limit: 400)
        return (from > line ? "…" : "") + text[from..<range.lowerBound] + middle.text + (middle.isCut ? "…" : "")
            + text[range.upperBound..<to] + (to < end ? "…" : "")
    }
}
