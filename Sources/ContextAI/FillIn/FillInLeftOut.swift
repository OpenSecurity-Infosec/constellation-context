import Foundation

/// The part of a call or a note around a password isn't sent at all.
///
/// Nobody can tell for sure which word is the password: "sunflower, all lower
/// case" is one. That somebody speaks of one can be told. So what speaks of it
/// stays here, with a little before it and more of what follows. What is found
/// in there is still blacked out everywhere else.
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

    /// What is hidden already was there to be read: "you type 4417" says more
    /// than "you type [blacked out]".
    static func open(_ words: String) -> String { words.replacingOccurrences(of: mark, with: "44171") }

    private static let mark = "[blacked out]"

    /// A line of a note, or a paragraph.
    struct Line {
        var words: String
        /// Lines with the same number have no empty one between them.
        var block: Int
        /// All below it is about what it says, up to the next one.
        var isHeading = false
        var speaks = false
        /// The password itself was here, and nothing else.
        var isHidden = false

        /// `words` are without Markdown, and what is hidden in them is marked.
        init(_ words: String, block: Int, isHeading: Bool = false, _ speaks: (String) -> Bool) {
            (self.words, self.block, self.isHeading) = (FillInLeftOut.open(words), block, isHeading)
            self.speaks = speaks(self.words)
            isHidden = FillInLeftOut.plain(words).trimmingCharacters(in: .whitespaces) == FillInLeftOut.mark
        }
    }

    /// The lines of a note that aren't sent. Not all that is near is left out
    /// here, for each line is something of its own: what may be the password or
    /// its name is, so whatever is short, has a digit or is said like a sentence.
    /// Once it was found right below its label, the rest is something else.
    static func lines(_ lines: [Line]) -> Set<Int> {
        var out: Set<Int> = []
        for i in lines.indices where lines[i].speaks {
            out.insert(i)
            if lines[i].isHeading {
                out.formUnion(lines[(i + 1)...].indices.prefix { !lines[$0].isHeading })
                continue
            }
            // "password:" is about what comes below it only.
            let block = lines[i].block, isLabel = plain(lines[i].words).last { !$0.isWhitespace } == ":"
            if !isLabel {
                for above in max(0, i - before)..<i where lines[above].block == block && !lines[above].isHeading && mayTell(lines[above].words) { out.insert(above) }
            }
            out.formUnion(below(i, lines))
        }
        return out
    }

    private static func below(_ i: Int, _ lines: [Line]) -> Set<Int> {
        var out: Set<Int> = [], isFound = false
        let own = lines[(i + 1)...].indices.prefix { !lines[$0].isHeading && lines[$0].block == lines[i].block }
        for (n, line) in own.enumerated() {
            // The one right below is it, however it is written. The words of a
            // recovery phrase may go on for longer than anything else.
            if n == 0 || n < after && mayTell(lines[line].words) && (!isFound || count(lines[line].words) < 2) || n == out.count && count(lines[line].words) < 3 && !isFound { out.insert(line) }
            // The one password was right there: more than a word is something else.
            if lines[line].isHidden, !isMore(lines[i].words) { isFound = true }
        }
        return own.isEmpty ? beyond(i + 1, lines) : out
    }

    /// Nothing stands right below it: then it is what comes next, for as long as
    /// each line of a block may be, and further only between single lines.
    static func beyond(_ start: Int, _ lines: [Line]) -> Set<Int> {
        var out: Set<Int> = [], at = start, left = after
        while left > 0, at < lines.count, !lines[at].isHeading {
            let block = lines[at...].indices.prefix { !lines[$0].isHeading && lines[$0].block == lines[at].block }
            guard block.allSatisfy({ mayTell(lines[$0].words) }) else { break }
            for line in block where left > 0 || count(lines[line].words) < 3 {
                out.insert(line)
                left -= max(1, FillInAnswer.sentences(lines[line].words).count)
            }
            at += block.count
            guard block.count == 1 else { break }
        }
        return out
    }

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

extension FillInPage {
    /// The lines of `text`, which this page was read from, and the passages of
    /// its call that aren't sent.
    func leftOut(of text: String, _ speaks: (String) -> Bool) -> (lines: Set<Int>, spoken: Set<Int>) {
        let written = Self.lines(text).map(\.text), kinds = Self.kinds(written)
        var numbers: [Int] = [], lines: [FillInLeftOut.Line] = [], block = 0
        for (i, kind) in kinds.enumerated() {
            guard !callLines.contains(i), written[i].contains(where: { $0.isLetter || $0.isNumber }) else { block += 1; continue }
            let isHeading = kind == .title || kind == .heading, words = kind == .words ? written[i] : LensText.plain(written[i])
            numbers.append(i)
            lines.append(.init(words, block: block, isHeading: isHeading, speaks))
        }
        let said = spoken.map { speaks(FillInLeftOut.open($0.words)) || speaks($0.speaker ?? "") }
        var turns = FillInLeftOut.turns(said), out = FillInLeftOut.lines(lines)
        for (n, line) in lines.enumerated() where line.isHeading && line.speaks {
            // A call below it is about it from the start. A title says it of all.
            let end = kinds[numbers[n]] == .title ? written.count : lines[(n + 1)...].firstIndex(where: \.isHeading).map { numbers[$0] } ?? written.count
            turns.formUnion(spoken.indices.filter { (numbers[n]..<end).contains(spokenLines[$0]) }.prefix(FillInLeftOut.after))
        }
        for i in said.indices where said[i] {
            // Written right below the call, before anybody goes on.
            let end = said.indices.contains(i + FillInLeftOut.after) ? spokenLines[i + FillInLeftOut.after] : written.count
            if let below = numbers.firstIndex(where: { $0 > spokenLines[i] }), numbers[below] < end { out.formUnion(FillInLeftOut.beyond(below, lines)) }
        }
        return (Set(out.map { numbers[$0] }), turns)
    }
}

extension FillInPassage {
    /// Those of other notes that aren't sent. Each note is only about itself.
    static func leftOut(_ passages: [FillInPassage], _ speaks: (String) -> Bool) -> Set<Int> {
        var out: Set<Int> = []
        for note in Dictionary(grouping: passages.indices, by: { passages[$0].note }).values {
            let calls = note.filter { passages[$0].isSpoken }, turns = FillInLeftOut.turns(calls.map { speaks(FillInLeftOut.open(passages[$0].words)) || speaks(passages[$0].speaker ?? "") })
            out.formUnion(turns.map { calls[$0] })
            // The heading stands in every passage below it.
            var numbers: [Int?] = [], lines: [FillInLeftOut.Line] = [], heading: String?
            for i in note where !passages[i].isSpoken {
                if passages[i].heading != heading {
                    heading = passages[i].heading
                    numbers.append(nil)
                    lines.append(.init(heading ?? "", block: -1, isHeading: true, speaks))
                }
                numbers.append(i)
                lines.append(.init(passages[i].words, block: passages[i].block, speaks))
            }
            out.formUnion(FillInLeftOut.lines(lines).compactMap { numbers[$0] })
            if let first = note.first, speaks(passages[first].title) { out.formUnion(note) }
        }
        return out
    }
}
