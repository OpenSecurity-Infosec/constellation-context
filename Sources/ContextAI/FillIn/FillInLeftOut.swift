import Foundation

/// The part of a call or a note around a password isn't sent at all.
///
/// Nobody can tell for sure which word is the password: "sunflower, all lower
/// case" is one. That somebody speaks of one can be told. So what speaks of it
/// stays here, with a little before it and more of what follows. What is found
/// in there is still blacked out everywhere else. Where a call only talks about
/// passwords, and nobody asks for one or says one, that one turn stays here.
enum FillInLeftOut {
    /// Turns of a call. In a note it is lines, or the sentences of a paragraph.
    static let before = 2, after = 8

    /// Of the turns of one call, those that aren't sent. Each new mention
    /// begins the run again.
    static func turns(_ speaks: [Bool]) -> Set<Int> {
        var out: Set<Int> = []
        for i in speaks.indices where speaks[i] { out.formUnion(max(0, i - before)...min(speaks.count - 1, i + after)) }
        return out
    }

    static func turns(_ numbers: [Int], _ passages: [FillInPassage], _ rules: TextGuard) -> [(number: Int, speaks: Bool, isAlone: Bool)] {
        let said = rules.listen(to: passages)
        return numbers.indices.map { (numbers[$0], said.speak[$0], said.alone[$0]) }
    }

    /// What is hidden already was there to be read: "you type 4417" says more
    /// than "you type [blacked out]".
    static func open(_ words: String) -> String { words.replacingOccurrences(of: mark, with: stand) }

    /// Digits that may be a code, and are nobody's.
    static let stand = "44171"
    private static let mark = "[blacked out]"

    /// A line of a note, or a paragraph.
    struct Line {
        /// Without Markdown.
        var words: String
        /// Counts the lines of the note.
        var number: Int
        /// Lines with the same number have no empty one between them.
        var block: Int
        var indent = 0
        /// All below a heading is about what it says, up to the next one that
        /// is as high. The title has 0, and ends at any. Nil for no heading.
        var level: Int?
        var speaks = false
        /// The password itself was here, and nothing else.
        var isHidden = false

        /// What is hidden in `words` is marked.
        init(_ words: String, number: Int, block: Int, indent: Int = 0, level: Int? = nil, _ rules: TextGuard) {
            (self.words, self.number, self.block, self.indent, self.level) = (FillInLeftOut.open(words), number, block, indent, level)
            // As a heading it is the name of what stands below it, whatever else
            // it says: "Old passwords".
            speaks = rules.speaks(of: self.words) || level != nil && rules.speaks(of: self.words + ":")
            isHidden = FillInLeftOut.plain(words).trimmingCharacters(in: .whitespaces) == FillInLeftOut.mark
        }
    }

    // MARK: - One note

    /// The lines of a note and the turns of the calls in it that aren't sent.
    /// `turns` are the numbers of their lines, whether each speaks of one, and
    /// whether it only does so by itself.
    /// It is the same for the person's own note and for every other.
    static func leftOut(_ lines: [Line], turns: [(number: Int, speaks: Bool, isAlone: Bool)], _ rules: TextGuard) -> (lines: Set<Int>, turns: Set<Int>) {
        var lines = lines
        // So is a short line with a shorter one right below it.
        for i in lines.indices.dropLast() where !lines[i].speaks && lines[i].level == nil && lines[i + 1].level == nil && lines[i + 1].block == lines[i].block && count(lines[i].words) < 4 && count(lines[i + 1].words) < 3 && !lines[i + 1].speaks {
            lines[i].speaks = rules.speaks(of: lines[i].words + "\n" + lines[i + 1].words)
        }
        var gone = Self.turns(turns.map(\.speaks)).union(turns.indices.filter { turns[$0].isAlone }), out = Self.lines(lines, rules)
        for (i, line) in lines.enumerated() where line.speaks && line.level != nil {
            // A call below a heading is about it from the start. A title says
            // it of all.
            let end = line.level == 0 ? Int.max : below(heading: i, lines).last.flatMap { lines.indices.contains($0 + 1) ? lines[$0 + 1].number : nil } ?? lines[(i + 1)...].first?.number ?? .max
            gone.formUnion(turns.indices.filter { (line.number..<end).contains(turns[$0].number) }.prefix(after))
        }
        for i in turns.indices {
            // So it is for the last words right above a call: "Wifi password?"
            let from = max(i > 0 ? turns[i - 1].number : -1, turns[i].number - 6)
            if let above = lines.last(where: { $0.number > from && $0.number < turns[i].number && !($0.level != nil && Transcript.isHeading($0.words)) }), above.speaks, above.level != nil || isLabel(above.words) || count(above.words) < 4 {
                gone.formUnion(i..<min(turns.count, i + after))
            }
            guard turns[i].speaks else { continue }
            // Written right below the call, before anybody goes on.
            let end = turns.indices.contains(i + after) ? turns[i + after].number : .max
            if let below = lines.firstIndex(where: { $0.number > turns[i].number }), lines[below].number < end { out.formUnion(beyond(below, lines, nil, rules)) }
        }
        return (out, gone)
    }

    /// The lines of a note that aren't sent. Not all that is near is left out
    /// here, for each line is something of its own: what may be the password or
    /// its name is, so whatever is short, has a digit or is said like a sentence.
    /// Once it was found right below its label, the rest is something else.
    private static func lines(_ lines: [Line], _ rules: TextGuard) -> Set<Int> {
        var out: Set<Int> = []
        for i in lines.indices where lines[i].speaks {
            out.insert(i)
            if lines[i].level != nil {
                out.formUnion(below(heading: i, lines))
                continue
            }
            // "password:" is about what comes below it only.
            if !isLabel(lines[i].words, ":") {
                for above in max(0, i - before)..<i where lines[above].block == lines[i].block && lines[above].level == nil && mayTell(lines[above].words) { out.insert(above) }
            }
            out.formUnion(below(i, lines, rules))
        }
        return out
    }

    private static func below(heading i: Int, _ lines: [Line]) -> Range<Int> {
        let level = lines[i].level ?? 0
        return (i + 1)..<(lines[(i + 1)...].firstIndex { line in line.level.map { level == 0 || $0 <= level } == true } ?? lines.count)
    }

    private static func below(_ i: Int, _ lines: [Line], _ rules: TextGuard) -> Set<Int> {
        var out: Set<Int> = [], isFound = false
        let label = lines[i].words, own = lines[(i + 1)...].indices.prefix { lines[$0].level == nil && lines[$0].block == lines[i].block }
        // "Passwords" and "Password:" are about all of the lines below them, and
        // so is an item of a list about those that are further in. Not when the
        // one password was right there.
        let isAlone = !isMore(label) && own.first.map { lines[$0].isHidden } == true
        if isLabel(label, ":") && !isAlone || isMore(label) && count(label) < 3 { return own.isEmpty ? beyond(i + 1, lines, label, rules) : Set(own) }
        out.formUnion(own.prefix { lines[$0].indent > lines[i].indent })
        for (n, line) in own.enumerated() {
            // The one right below is it, however it is written. The words of a
            // recovery phrase may go on for longer than anything else.
            let words = lines[line].words
            if n == 0 || n < after && (mayTell(words) && (!isFound || count(words) < 2) || rules.says(words, below: label)) || n == out.count && count(words) < 3 && !isFound { out.insert(line) }
            // The one password was right there: more than a word is something else.
            if lines[line].isHidden, !isMore(label) { isFound = true }
        }
        return own.isEmpty ? beyond(i + 1, lines, label, rules) : out
    }

    /// Nothing stands right below it: then it is what comes next, for as long as
    /// each line of a block may be, and further only between single lines.
    private static func beyond(_ start: Int, _ lines: [Line], _ label: String?, _ rules: TextGuard) -> Set<Int> {
        var out: Set<Int> = [], at = start, left = after
        while left > 0, at < lines.count, lines[at].level == nil {
            let block = lines[at...].indices.prefix { lines[$0].level == nil && lines[$0].block == lines[at].block }
            guard block.allSatisfy({ line in mayTell(lines[line].words) || label.map { rules.says(lines[line].words, below: $0) } == true }) else { break }
            for line in block where left > 0 || count(lines[line].words) < 3 {
                out.insert(line)
                left -= max(1, FillInAnswer.sentences(lines[line].words).count)
            }
            at += block.count
            guard block.count == 1 else { break }
        }
        return out
    }

    // MARK: - One line

    private static func isLabel(_ words: String, _ ends: String = ":?") -> Bool { plain(words).last { !$0.isWhitespace }.map(ends.contains) == true }

    /// "Passwords" are more than one.
    private static func isMore(_ words: String) -> Bool { words.contains(/(?i)(?:words|phrases|codes|keys|tokens|pins|wörter|mots|señas|claves|códigos|clés)(?!\p{L})/) }

    /// Without the mark of a list.
    private static func plain(_ words: String) -> String {
        words.trimmingCharacters(in: .whitespaces).replacing(/^(?:[-*+]|[0-9]{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?/, with: "")
    }

    private static func count(_ words: String) -> Int { plain(words).split(whereSeparator: \.isWhitespace).count }

    /// Whether a line may be the password, its name or a sentence that says it.
    static func mayTell(_ line: String) -> Bool {
        let line = plain(line), words = line.split(whereSeparator: \.isWhitespace)
        if words.count < 4 || line.contains(where: \.isNumber) || ".!。！".contains(line.last ?? " ") { return true }
        // "lantern orbit velvet gravel": words that make no sentence.
        return words.allSatisfy { $0.allSatisfy { $0.isLetter || ",-".contains($0) } } && !words.contains { FillInAnswer.isSmall($0.lowercased().filter(\.isLetter)) }
    }
}

extension TextGuard {
    func speaks(of words: String) -> Bool { speaksOfSecret([words]).speak.contains(true) }

    /// "Ada says that it is hollyhock now", some lines below "wifi password".
    func says(_ line: String, below label: String) -> Bool { !values(in: line, below: label).isEmpty }

    func values(in line: String, below label: String) -> [String] {
        // "Password: sunflower" says its own, and that isn't in the line.
        let own = speaksOfSecret([label]).values, (speak, values) = speaksOfSecret([(own.isEmpty ? label : "Password") + ". " + line])
        return speak.contains(true) ? values : []
    }

    /// Which of these are a call and speak of one, each call by itself, and what
    /// is said there.
    /// Those that are `alone` speak of one by themselves, and in the call nobody
    /// says it.
    func listen(to passages: [FillInPassage]) -> (speak: [Bool], alone: [Bool], values: [String]) {
        var speak: [Bool] = [], alone: [Bool] = [], values: [String] = [], names: [String: Bool] = [:], start = 0
        while start < passages.count {
            let run = passages[start...].prefix { $0.note == passages[start].note && $0.isSpoken == passages[start].isSpoken }, words = run.map { FillInLeftOut.open($0.words) }
            if passages[start].isSpoken {
                let said = speaksOfSecret(words)
                (speak, values) = (speak + said.speak, values + said.values)
                alone += zip(words, said.speak).map { !$1 && speaks(of: $0) }
            } else {
                for one in words.map({ speaksOfSecret([$0]) }) {
                    let isOne = one.speak.contains(true)
                    (speak, alone, values) = (speak + [isOne], alone + [false], values + (isOne ? one.values : []))
                }
            }
            start = run.endIndex
        }
        for (i, passage) in passages.enumerated() {
            guard let name = passage.speaker else { continue }
            let isOne = names[name] ?? speaks(of: name)
            names[name] = isOne
            if isOne { speak[i] = true }
        }
        // Nobody's name is hidden, though "Priya." is an answer too.
        return (speak, alone, values.filter { value in value != FillInLeftOut.stand && !names.keys.contains { $0.lowercased().split(separator: " ").contains(value[...]) || $0.lowercased() == value } })
    }
}

extension FillInPage {
    /// The lines of `text`, which this page was read from, and the passages of
    /// its call that aren't sent.
    func leftOut(of text: String, _ rules: TextGuard) -> (lines: Set<Int>, spoken: Set<Int>) {
        let written = Self.lines(text).map(\.text), kinds = Self.kinds(written)
        var lines: [FillInLeftOut.Line] = [], block = 0
        for (i, kind) in kinds.enumerated() {
            guard !callLines.contains(i), written[i].contains(where: { $0.isLetter || $0.isNumber }) else { block += 1; continue }
            let level = kind == .title ? 0 : kind == .heading ? Self.level(i, written) : nil, words = kind == .words ? written[i] : LensText.plain(written[i])
            lines.append(.init(words, number: i, block: block, indent: Self.depth(written[i]), level: level, rules))
        }
        let out = FillInLeftOut.leftOut(lines, turns: FillInLeftOut.turns(spokenLines, spoken, rules), rules)
        return (Set(out.lines.map { lines[$0].number }), out.turns)
    }
}

extension FillInPassage {
    /// Those of other notes that aren't sent. Each note is only about itself.
    static func leftOut(_ passages: [FillInPassage], _ rules: TextGuard) -> Set<Int> {
        var out: Set<Int> = []
        for note in Dictionary(grouping: passages.indices, by: { passages[$0].note }).values {
            if let first = note.first, rules.speaks(of: passages[first].title + ":") { out.formUnion(note); continue }
            let calls = note.filter { passages[$0].isSpoken }, others = note.filter { !passages[$0].isSpoken }
            // Each heading once, though it stands above more than one passage.
            var headings: [Int: Heading] = [:]
            for i in note { for heading in passages[i].headings { headings[heading.line] = heading } }
            let lines = headings.values.map { FillInLeftOut.Line($0.words, number: $0.line, block: -1, level: $0.level, rules) }
                + others.map { FillInLeftOut.Line(passages[$0].words, number: passages[$0].line, block: passages[$0].block, indent: passages[$0].indent, rules) }
            let owners: [Int?] = headings.values.map { _ in nil } + others, order = lines.indices.sorted { (lines[$0].number, $0) < (lines[$1].number, $1) }
            let gone = FillInLeftOut.leftOut(order.map { lines[$0] }, turns: FillInLeftOut.turns(calls.map { passages[$0].line }, calls.map { passages[$0] }, rules), rules)
            out.formUnion(gone.lines.compactMap { owners[order[$0]] })
            out.formUnion(gone.turns.map { calls[$0] })
        }
        return out
    }
}
