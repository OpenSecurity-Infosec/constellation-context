import Foundation

/// Chooses what the writer writes from (card Z4): how the person writes, the
/// skills of the page, pages like it and facts, in this order and each within
/// its share of the room. Pure: it is given everything and reads nothing, so
/// the same input always gives the same request.
///
/// Three things never go along, however they came here: what is about another
/// client, a page an AI mostly wrote, and what has a tag of "Never from".
public enum PartsPlanner {
    /// How many pages show the person's voice, and how many skills go with
    /// their text; the others go by name.
    static let mostPages = 3, mostSkills = 3
    /// The shares of the room. The page gets the rest, and at least a quarter
    /// when it has that much.
    static let shares = (voice: 0.1, skills: 0.15, pages: 0.5, facts: 0.2)

    public static func plan(
        page: PartsPage, sources: [PartsSource], clients names: [String], rules: PartsRules, aiMarks: Set<UInt64> = [],
        takenOut: Set<String> = [], now: Date = Date(), calendar: Calendar = .current
    ) -> PartsPlan {
        plan(PartsReading(page: page, sources: sources, clients: names, aiMarks: aiMarks), rules: rules, takenOut: takenOut, now: now, calendar: calendar)
    }

    /// The same from what was read before: quick enough for the main thread.
    public static func plan(
        _ reading: PartsReading, rules: PartsRules, takenOut: Set<String> = [], now: Date = Date(), calendar: Calendar = .current
    ) -> PartsPlan {
        let (page, sources, aiMarks) = (reading.page, reading.sources, reading.aiMarks)
        var plan = PartsPlan()
        plan.parts.told = rules.told.trimmingCharacters(in: .whitespacesAndNewlines)
        plan.parts.roomTokens = max(500, rules.roomTokens)
        let gate = Gate(reading, rules: rules)

        // What the page needs, with some room to grow before parts are chosen again.
        let room = Double(max(500, rules.roomTokens))
        let forPage = min(Double(Passage.tokens(page.text)) + 150, room / 4)
        var left = Int(room - forPage) - Passage.tokens(plan.parts.systemText)
        // A long page and a long text of the person's own make every share smaller.
        let scale = min(1, Double(max(0, left)) / (room * (shares.voice + shares.skills + shares.pages + shares.facts)))
        func share(_ part: Double) -> Int { min(left, Int(room * part * scale)) }

        func keep(_ source: PartsSource, title: String, why: String, text: String, block: String, files: [String]? = nil) {
            let tokens = Passage.tokens(block + "\n\n")
            left -= tokens
            plan.picks.append(PartsPick(id: source.id, kind: source.kind, title: title, why: why, text: text, tokens: tokens, files: files ?? [source.id]))
        }
        func leave(_ source: PartsSource, _ why: String, byHand: Bool = false) {
            // Once, also when it is both linked and a row.
            guard !plan.leftOut.contains(where: { $0.id == source.id }) else { return }
            plan.leftOut.append(PartsLeftOut(id: source.id, kind: source.kind, title: source.title, why: why, isByHand: byHand))
        }
        /// Those of a kind that may go, in the order given.
        func allowed(_ kind: PartsSource.Kind) -> [PartsSource] {
            var seen = Set<String>()
            return sources.filter { $0.kind == kind && $0.id != page.id && seen.insert($0.id).inserted }.filter { source in
                guard kind != .page || source.isAdded || gate.isLearnedFrom(source) else { return false }
                if takenOut.contains(source.id) { leave(source, "you took it out", byHand: true); return false }
                if let why = gate.refusal(of: source) { leave(source, why); return false }
                return true
            }
        }

        // How the person writes.
        if let voice = allowed(.voice).first {
            let text = Passage.lines(of: Passage.body(of: voice.text, under: ["How I write", voice.title]), mostTokens: share(shares.voice) - 5)
            if !text.isEmpty {
                plan.parts.voice = text
                keep(voice, title: voice.title, why: voice.why, text: text, block: "How I write\n" + text)
            }
        }

        // The skills of the page.
        var skills: [String] = [], nameOnly: [PartsSource] = [], budget = share(shares.skills)
        for skill in allowed(.skill) {
            let head = skill.title + "\n"
            let text = skills.count < mostSkills ? Passage.lines(of: skill.text, mostTokens: budget - Passage.tokens(head) - 3) : ""
            guard !text.isEmpty else { nameOnly.append(skill); continue }
            skills.append(head + text)
            budget -= Passage.tokens(head + text) + 1
            keep(skill, title: skill.title, why: skill.why, text: text, block: head + text)
        }
        for skill in nameOnly {
            let line = "\(skill.title) (by name only)"
            guard Passage.tokens(line) < min(left, max(budget, 40)) else { continue }
            skills.append(line)
            keep(skill, title: skill.title, why: skill.why.isEmpty ? "by name only" : skill.why + ", by name only", text: line, block: line)
        }
        plan.parts.skills = skills.joined(separator: "\n\n")

        // Facts: what the page links to and the tables on it.
        var facts: [String] = []
        budget = share(shares.facts)
        let added = Set(sources.filter { $0.kind == .page && $0.isAdded }.map(\.id))
        for fact in allowed(.fact) where !added.contains(fact.id) {
            var (text, why, files) = (Passage.body(of: fact.text, under: [fact.title]), fact.why, [fact.id])
            if let rows = fact.rows?.filter({ $0.id != page.id }) {
                var open: [PartsSource] = [], refused: [(why: String, rows: [PartsSource])] = []
                for row in rows {
                    if takenOut.contains(row.id) { leave(row, "you took it out", byHand: true); continue }
                    guard let why = gate.refusal(of: row) else { open.append(row); continue }
                    if let at = refused.firstIndex(where: { $0.why == why }) { refused[at].rows.append(row) } else { refused.append((why, [row])) }
                }
                for (why, rows) in refused {
                    if rows.count < 3 { rows.forEach { leave($0, why) }; continue }
                    var several = fact
                    (several.id, several.title) = (fact.id + "#" + why, "\(rows.count) rows of \(fact.title)")
                    leave(several, why)
                }
                guard !open.isEmpty else { continue }
                var kept: [String] = []
                func cost() -> Int { Passage.tokens(kept.joined(separator: "\n") + fact.title) + 5 }
                for row in open {
                    kept.append(row.text)
                    if cost() > budget { kept.removeLast(); break }
                }
                // What is left is for more of each, the first ones first.
                for at in kept.indices {
                    guard let whole = open[at].whole else { continue }
                    let more = Passage.lines(of: whole, mostTokens: Passage.tokens(kept[at]) + (budget - cost()) / (kept.count - at))
                    if more.count > kept[at].count { kept[at] = more }
                }
                text = kept.joined(separator: "\n")
                files = open.prefix(kept.count).map(\.id)
                why = kept.count == rows.count
                    ? (kept.count == 1 ? "the row in the table" : "\(spelled(kept.count)) rows in the table")
                    : "\(spelled(kept.count)) of \(spelled(rows.count)) rows in the table"
            }
            let head = fact.title + "\n"
            text = Passage.lines(of: text.trimmingCharacters(in: .whitespacesAndNewlines), mostTokens: budget - Passage.tokens(head) - 3)
            guard !text.isEmpty else { continue }
            facts.append(head + text)
            budget -= Passage.tokens(head + text) + 1
            keep(fact, title: fact.title, why: why, text: text, block: head + text, files: files)
        }
        plan.parts.facts = facts.joined(separator: "\n\n")

        // Pages like it. Their titles stay at home: the model is to hear how
        // they are written, not what they are about.
        budget = min(left, Int(room * shares.pages))
        var passages: [(source: PartsSource, text: String)] = []
        func head(_ place: Int) -> String { "Passage \(place + 1)\n" }
        let used = Set(plan.picks.map(\.id))
        let pages = allowed(.page).filter { !used.contains($0.id) }
        for (source, _) in pages.map({ ($0, gate.score($0, now: now)) }).sorted(by: { Self.isBefore($0, $1) }) where passages.count < mostPages || source.isAdded {
            let head = head(passages.count), most = budget - Passage.tokens(head) - 3
            guard most > (source.isAdded ? 20 : 80) else {
                if source.isAdded { leave(source, "there is no room left for it") }
                continue
            }
            guard let text = Passage.pick(from: source.text, least: source.isAdded ? 1 : leastWords, mostTokens: most, aiMarks: aiMarks) else {
                if source.isAdded { leave(source, "it has no running text to learn from") }
                continue
            }
            passages.append((source, text))
            budget -= Passage.tokens(head + text) + 1
        }
        // The person set this room aside for their own writing: what is left
        // of it makes the passages longer, the nearest page's first.
        for at in passages.indices where budget > 0 {
            let (source, text) = passages[at], had = Passage.tokens(text)
            guard let more = Passage.pick(from: source.text, least: 1, mostWords: Passage.mostWords, mostTokens: had + budget - 1, aiMarks: aiMarks),
                  more.count > text.count else { continue }
            passages[at].text = more
            budget -= Passage.tokens(more) - had
        }
        for (at, one) in passages.enumerated() {
            keep(one.source, title: one.source.title, why: gate.reason(one.source, now: now, calendar: calendar), text: one.text, block: head(at) + one.text)
        }
        plan.parts.samples = passages.enumerated().map { head($0.offset) + $0.element.text }.joined(separator: "\n\n")

        // What the person did stands first, then what was nearest to going.
        let score = Dictionary(sources.map { ($0.id, gate.score($0, now: now)) }, uniquingKeysWith: max)
        plan.leftOut = plan.leftOut.enumerated().sorted {
            let (a, b) = ($0.element, $1.element)
            if a.isByHand != b.isByHand { return a.isByHand }
            let (x, y) = (score[a.id] ?? 0, score[b.id] ?? 0)
            return x == y ? $0.offset < $1.offset : x > y
        }.map(\.element)
        return plan
    }

    /// The pages that show how the person writes and may go, by the same rules
    /// and with the same reasons, in the order they came in. For what is about
    /// nobody: give it a page without a text, and no page about a client passes.
    public static func learnable(_ reading: PartsReading, rules: PartsRules) -> [PartsSource] {
        let gate = Gate(reading, rules: rules)
        return reading.sources.filter { $0.kind == .page && gate.isLearnedFrom($0) && gate.refusal(of: $0) == nil }
    }

    /// What may be read for this page to take a fact from: nothing hidden,
    /// nothing with a tag in "Never from", nothing of another client. Who wrote
    /// it doesn't matter for that, because the fact is shown with its source.
    public static func readable(_ reading: PartsReading, rules: PartsRules) -> [PartsSource] {
        let gate = Gate(reading, rules: rules)
        return reading.sources.filter { gate.closed($0) == nil }
    }

    /// Whether a text names one of the clients.
    public static func namesClient(_ text: String, clients: [String]) -> Bool { !ClientNames(clients).found(in: text).isEmpty }

    /// Less than this shows no voice.
    static let leastWords = 60

    private static func isBefore(_ a: (PartsSource, Double), _ b: (PartsSource, Double)) -> Bool {
        if a.1 != b.1 { return a.1 > b.1 }
        let (x, y) = (a.0.modified ?? .distantPast, b.0.modified ?? .distantPast)
        return x == y ? a.0.id < b.0.id : x > y
    }

    private static func spelled(_ count: Int) -> String {
        let words = ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
        return words.indices.contains(count) ? words[count] : String(count)
    }

    /// A tag as it is compared: "#Report" is "report".
    public static func tag(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\"'")).lowercased()
    }

    /// Whether something with `tags` has `wanted`, or a tag nested in it.
    static func has(_ wanted: String, in tags: Set<String>) -> Bool {
        tags.contains(wanted) || tags.contains { $0.hasPrefix(wanted + "/") }
    }

    /// The clients a page is for: what it says itself, else the one its title
    /// names, else the one its text names. With more than one, or none, it is
    /// for nobody, and then no page that names a client goes along.
    static func clients(of page: PartsPage, names: ClientNames) -> Set<String> {
        func ids(_ clients: some Sequence<String>) -> Set<String> { Set(clients.map(names.id).filter { !$0.isEmpty }) }
        let said = ids(page.clients)
        if !said.isEmpty { return said }
        let titled = ids(names.found(in: page.title))
        if titled.count == 1 { return titled }
        let named = ids(names.found(in: page.text))
        return named.count == 1 ? named : []
    }

    static func names(_ page: PartsPage, _ sources: [PartsSource], _ names: [String]) -> ClientNames {
        ClientNames(names + page.clients + sources.flatMap { $0.clients + ($0.rows ?? []).flatMap(\.clients) })
    }

    /// Whether a page is still for the clients it was for when its parts were
    /// chosen: what is for one client must not go along with a page that has
    /// become another's.
    public static func isForSameClients(_ now: PartsPage, as then: PartsPage, sources: [PartsSource], clients: [String]) -> Bool {
        let names = names(then, sources, clients + now.clients)
        return Self.clients(of: now, names: names) == Self.clients(of: then, names: names)
    }

    // MARK: - May it go, and how well does it fit

    private struct Gate {
        var page: PartsPage
        var rules: PartsRules
        var names: ClientNames
        var own: Set<String>
        var pageTags: Set<String>
        var learn: Set<String>
        var never: [String]

        init(_ reading: PartsReading, rules: PartsRules) {
            (page, self.rules, names, own) = (reading.page, rules, reading.names, reading.own)
            pageTags = Self.tags(page.tags, page.type)
            learn = Set(rules.learnFrom.map(PartsPlanner.tag).filter { !$0.isEmpty })
            never = rules.neverFrom.map(PartsPlanner.tag).filter { !$0.isEmpty }
        }

        static func tags(_ tags: [String], _ type: String?) -> Set<String> {
            Set((tags + [type].compactMap(\.self)).map(PartsPlanner.tag).filter { !$0.isEmpty })
        }

        /// Why it never goes, whoever asked for it. Nil when it may.
        func refusal(of source: PartsSource) -> String? {
            if let closed = closed(source) { return closed }
            // The note on how the person writes is kept by an AI, for them.
            guard source.kind != .skill, source.kind != .voice else { return nil }
            if source.madeBy != nil { return "an AI made it" }
            let share = source.read.aiShare
            guard share > PartsRules.mostAIShare else { return nil }
            return share > 0.5 ? "an AI wrote most of it" : "an AI wrote \(Int((share * 100).rounded()))% of it"
        }

        /// Why no AI may read it for this page, not even for a fact.
        func closed(_ source: PartsSource) -> String? {
            if let blocked = source.blocked { return blocked }
            let tags = Self.tags(source.tags, source.type)
            if let tag = never.first(where: { PartsPlanner.has($0, in: tags) }) { return "it’s tagged #\(tag)" }
            var clients = source.read.named
            clients.formUnion(source.clients.map(ClientNames.plain))
            if let other = clients.filter({ !own.contains(names.id($0)) && !names.id($0).isEmpty }).sorted().first {
                return "it’s about \(other)"
            }
            return nil
        }

        /// Pages are learned from only when they have one of the tags in "Learn
        /// how I write from".
        func isLearnedFrom(_ source: PartsSource) -> Bool {
            let tags = Self.tags(source.tags, source.type)
            return learn.contains { PartsPlanner.has($0, in: tags) }
        }

        private func isSameType(_ source: PartsSource) -> Bool {
            guard let type = page.type.map(PartsPlanner.tag), !type.isEmpty else { return false }
            return source.type.map(PartsPlanner.tag) == type
        }

        /// A tag both have, one that says what kind of page it is first.
        private func sharedTag(_ source: PartsSource) -> String? {
            let shared = Self.tags(source.tags, source.type).intersection(pageTags)
            return shared.intersection(learn).min() ?? shared.min()
        }

        func score(_ source: PartsSource, now: Date) -> Double {
            var score = source.isAdded ? 100.0 : 0
            if isSameType(source) { score += 3 }
            let shared = Self.tags(source.tags, source.type).intersection(pageTags)
            score += Double(shared.intersection(learn).count) * 3 + Double(min(2, shared.subtracting(learn).count))
            if let modified = source.modified { score += min(1, max(0, 1 - now.timeIntervalSince(modified) / (365 * 86_400))) }
            score += 1 - source.read.aiShare
            // Of what no AI may see nobody knows here how long it is.
            if source.blocked == nil, source.read.words < Passage.goodLength.lowerBound { score -= 2 }
            return score
        }

        func reason(_ source: PartsSource, now: Date, calendar: Calendar) -> String {
            var words = "you added it"
            if !source.isAdded {
                if isSameType(source) || sharedTag(source).map(learn.contains) == true { words = "same kind of page" }
                else if let tag = sharedTag(source) { words = "also tagged #\(tag)" }
                else { words = Self.tags(source.tags, source.type).intersection(learn).min().map { "tagged #\($0)" } ?? "you wrote it" }
            }
            guard let modified = source.modified else { return words }
            let names = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
            let (month, year) = (calendar.component(.month, from: modified), calendar.component(.year, from: modified))
            guard names.indices.contains(month - 1) else { return words }
            // The month alone says it for the last eleven of them.
            let isLately = now.timeIntervalSince(modified) < 330 * 86_400
            return "\(words), \(names[month - 1])" + (isLately ? "" : " \(year)")
        }
    }
}
