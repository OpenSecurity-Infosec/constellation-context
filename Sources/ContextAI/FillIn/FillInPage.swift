import Foundation

/// A line the person typed that something may go below.
public struct FillInLine: Equatable, Sendable {
    /// Counts the lines of the note, from 0.
    public var number: Int
    /// Its words, without what it is indented by.
    public var text: String
    /// Where `text` is, in the bytes of the note. It ends where the line does.
    public var range: Range<Int>
    /// What stands in front of a line that goes below this one and belongs to
    /// it: the same indent, and as far in as a list item's words.
    public var indent: String
    /// The line break the note has behind it, or would have.
    public var lineBreak: String
}

/// Words that something can be taken from, and what to call them.
public struct FillInPassage: Equatable, Sendable {
    /// `Tom, 14 minutes in`, or the name of a note.
    public var title: String
    public var words: String
    /// Path of the note it is in. Nil for the note that is filled in.
    public var note: String?
    /// Who said it.
    public var speaker: String?
    /// The heading it stands under.
    public var heading: String?
    /// Counts the blocks of its note: paragraphs and lists without an empty
    /// line in them.
    var block = 0
    /// On a call.
    var isSpoken = false
    /// The line of its note it begins on, and how far in that is.
    var line = 0, indent = 0
    /// Every heading it stands under, down from the highest.
    var headings: [Heading] = []
    /// The row of a table, cell by cell, and the names of the columns.
    var cells: [String] = [], columns: [String] = []

    struct Heading: Equatable, Sendable {
        var words: String, line: Int
        /// 1 for "#". The first of a note is its title and has 0.
        var level: Int
    }

    public init(title: String, words: String, note: String? = nil, speaker: String? = nil, heading: String? = nil) {
        (self.title, self.words, self.note, self.speaker, self.heading) = (title, words, note, speaker, heading)
    }
}

/// A note as it is read before anything is added: the person's rough lines,
/// what was said on a call when that stands in the note, and the rest.
///
/// Only what says so itself is taken for a transcript: lines with a time and
/// who said it, lines as the apps for calls write them, or what stands below a
/// heading that calls it one. Every other line counts as the person's own words.
public struct FillInPage: Equatable, Sendable {
    public private(set) var rough: [FillInLine] = []
    public private(set) var spoken: [FillInPassage] = []
    /// The title, headings and longer text, which say what the lines are about.
    /// By the number of their line.
    public private(set) var rest: [Int: String] = [:]
    /// The line each of `spoken` begins on, and every line of a call.
    private(set) var spokenLines: [Int] = [], callLines: Set<Int> = []

    /// A line longer than this is no rough note any more.
    static let longest = 240

    /// Takes one pass over the note, with a few looks at each line.
    public init(_ text: String) {
        let lines = Self.lines(text), written = lines.map(\.text), plain = written.map { LensText.plain(Transcript.voiced($0)) }
        let kinds = Self.kinds(written)
        let calls = Transcript.find(plain, kinds: kinds, written: written)
        (spoken, spokenLines, callLines) = (calls.passages, calls.starts, calls.lines)
        for (i, line) in lines.enumerated() where !calls.lines.contains(i) {
            switch kinds[i] {
            case .title, .heading, .long: rest[i] = plain[i]
            case .words:
                // The times of a caption are nobody's words, whatever is below.
                guard !Transcript.isCaptionTime(line.text) else { continue }
                let body = line.text.drop { $0 == " " || $0 == "\t" }, lead = line.text.utf8.count - body.utf8.count
                rough.append(FillInLine(
                    number: i, text: String(body), range: (line.start + lead)..<(line.start + line.text.utf8.count),
                    indent: Self.indent(line.text), lineBreak: line.ending))
            case .nothing, .other, .cue: break
            }
        }
    }

    /// Without these lines of the person's and these passages of the call.
    func without(lines: Set<Int>, spoken gone: Set<Int>) -> FillInPage {
        var out = self
        out.rough.removeAll { lines.contains($0.number) }
        out.rest = rest.filter { !lines.contains($0.key) }
        out.spoken = spoken.indices.filter { !gone.contains($0) }.map { spoken[$0] }
        out.spokenLines = spokenLines.indices.filter { !gone.contains($0) }.map { spokenLines[$0] }
        return out
    }

    // MARK: - Lines

    struct Line {
        var text: String
        var start: Int
        var ending: String
    }

    static func lines(_ text: String) -> [Line] {
        let bytes = Array(text.utf8)
        var out: [Line] = [], start = 0
        // A last line without a break gets the one the others have.
        let usual = bytes.firstIndex(of: 0x0A).map { $0 > 0 && bytes[$0 - 1] == 0x0D } == true ? "\r\n" : "\n"
        while start <= bytes.count {
            let end = bytes[start...].firstIndex(of: 0x0A) ?? bytes.count
            let hasReturn = end > start && end < bytes.count && bytes[end - 1] == 0x0D
            out.append(Line(text: String(decoding: bytes[start..<(hasReturn ? end - 1 : end)], as: UTF8.self), start: start, ending: end == bytes.count ? usual : hasReturn ? "\r\n" : "\n"))
            start = end + 1
        }
        return out
    }

    /// How far in a line stands, by its spaces. A tab is four.
    static func depth(_ line: String) -> Int { line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } }

    /// 1 for "#", and for a line with "===" below it.
    static func level(_ i: Int, _ lines: [String]) -> Int {
        let marks = lines[i].trimmingCharacters(in: .whitespaces).prefix { $0 == "#" }.count
        return marks > 0 ? marks : lines.indices.contains(i + 1) && lines[i + 1].contains("=") ? 1 : 2
    }

    private static func indent(_ line: String) -> String {
        let lead = line.prefix { $0 == " " || $0 == "\t" }
        guard let mark = line.dropFirst(lead.count).prefixMatch(of: /(?:[-*+]|[0-9]{1,9}[.)])[ \t]+/) else { return String(lead) }
        return lead + String(repeating: " ", count: mark.output.count)
    }

    // MARK: - What a line is

    enum Kind { case title, heading, words, long, nothing, other, cue }

    /// `other` is what nothing may go below and nothing is taken from: code,
    /// tables, quotes, comments, embeds, commands.
    static func kinds(_ lines: [String]) -> [Kind] {
        var out: [Kind] = [], fence: String?, comment: String?, isInHeader = false, hasTitle = false
        for (i, line) in lines.enumerated() {
            let words = line.trimmingCharacters(in: .whitespaces)
            func next() -> Kind {
                if i == 0, words == "---", lines.dropFirst().contains(where: { ["---", "..."].contains($0.trimmingCharacters(in: .whitespaces)) }) { isInHeader = true; return .other }
                if isInHeader {
                    if words == "---" || words == "..." { isInHeader = false }
                    return .other
                }
                if let open = fence {
                    if words.hasPrefix(open), words.allSatisfy({ $0 == open.first }) { fence = nil }
                    return .other
                }
                if let end = comment {
                    if words.contains(end) { comment = nil }
                    return .other
                }
                if words.isEmpty { return .nothing }
                for mark in ["```", "~~~"] where words.hasPrefix(mark) {
                    fence = String(words.prefix { $0 == mark.first })
                    return .other
                }
                if words.contains("<!--") {
                    if words.components(separatedBy: "<!--").last?.contains("-->") == false { comment = "-->" }
                    return .other
                }
                if words.contains("%%") {
                    if words.components(separatedBy: "%%").count % 2 == 0 { comment = "%%" }
                    return .other
                }
                // Each pattern only where its first letter fits: a pattern takes
                // longer than all the rest.
                let first = words.first ?? " "
                if first == "#", words.wholeMatch(of: /#{1,6}(?:[ \t].*)?/) != nil {
                    defer { hasTitle = true }
                    return hasTitle ? .heading : .title
                }
                // Underlined, it is a heading, and nothing fits in between.
                if lines.indices.contains(i + 1), isUnderline(lines[i + 1]) {
                    defer { hasTitle = true }
                    return hasTitle ? .heading : .title
                }
                if "=-*_".contains(first), !words.contains(where: { !"=-*_ \t".contains($0) }), words.wholeMatch(of: /(?:=+|(?:[-*_][ \t]*){3,})/) != nil { return .other }
                if first == "W" || first == "N" || first.isNumber, words.wholeMatch(of: /(?:(?:WEBVTT|NOTE)(?:[ \t].*)?|[0-9]{1,6})/) != nil { return .cue }
                // Who speaks in a caption, below its times.
                if first == "<", Transcript.voiced(words) != words, lines[..<i].last(where: { !$0.allSatisfy(\.isWhitespace) }).map({ Transcript.isCaptionTime($0) || Transcript.voiced($0) != $0 }) == true { return .words }
                if "|>$<".contains(first) || words.hasPrefix("::") || words.hasPrefix("[^") { return .other }
                if line.hasPrefix("    ") || line.hasPrefix("\t"), lines[..<i].last(where: { !$0.allSatisfy(\.isWhitespace) }).map({ !isListLine($0) && !$0.hasPrefix(" ") && !$0.hasPrefix("\t") }) == true,
                   i > 0, lines[i - 1].allSatisfy(\.isWhitespace) { return .other }
                // A picture, a pack, a line of tags.
                if first == "!" || first == "#", words.wholeMatch(of: /!\[\[[^\]]*\]\]|!\[[^\]]*\]\([^)]*\)|(?:#[\p{L}\p{N}_\/-]+[ \t]*)+/) != nil { return .other }
                // The first line of a note is its title, however it is typed.
                guard hasTitle else { hasTitle = true; return .title }
                guard words.contains(where: { $0.isLetter || $0.isNumber }) else { return .other }
                return words.count > longest ? .long : .words
            }
            out.append(next())
        }
        return out
    }

    private static func isUnderline(_ line: String) -> Bool {
        let marks = line.trimmingCharacters(in: .whitespaces)
        return !marks.isEmpty && marks.allSatisfy { $0 == "=" } || marks.count > 1 && marks.allSatisfy { $0 == "-" }
    }

    private static func isListLine(_ line: String) -> Bool { line.prefixMatch(of: /[ \t]*(?:[-*+]|[0-9]{1,9}[.)])[ \t]/) != nil }
}

/// What was said on a call, as the apps that write it down hand it over:
/// `[00:14:05] Tom: …`, `14:32 Tom: …`, `Tom (14:32): …`, `Tom  14:05` with the
/// words below, and the two files that captions come in. Below a heading that
/// says "Transcript", `Tom: …` will do.
enum Transcript {
    struct Found: Equatable {
        var passages: [FillInPassage] = []
        /// The first line of each.
        var starts: [Int] = []
        /// Every line that belongs to one.
        var lines: Set<Int> = []
    }

    struct Stamp: Equatable {
        var speaker: String?
        /// As it is written, without a fraction. Empty when it has none.
        var time: String
        var seconds: Int
        /// It has hours, minutes and seconds.
        var isLong: Bool
        var words: String
        /// In brackets, with seconds, or as captions have it. Nobody types a
        /// time like that by hand.
        var isMarked = false
        /// 9:00, 10:30, 8:45.
        var isRound = false
    }

    private struct Turn {
        var stamp: Stamp
        var lines: [Int]
        var words: String
    }

    /// `lines` are the note's, without their marks, and `written` as they are.
    static func find(_ lines: [String], kinds: [FillInPage.Kind], written: [String], in note: String? = nil, path: String? = nil) -> Found {
        var found = Found(), run: [Turn] = [], isNamed = false, isTitle = false, takesMore = false, cues: [Int] = []
        let stamps = zip(lines, kinds).map { line, kind in kind == .words || kind == .long ? stamp(line) : nil }
        // Whether someone speaks again further down, before anything else begins.
        var goesOn = [Bool](repeating: false, count: lines.count)
        for i in lines.indices.dropLast().reversed() {
            let isEnd = [.title, .heading, .other].contains(kinds[i + 1])
            goesOn[i] = !isEnd && (stamps[i + 1] != nil || goesOn[i + 1])
        }
        /// An empty line stands above, and one stood between the first two turns.
        var isApart = false, isSpaced = false
        /// Below this heading: who spoke, whether with times, and whether the
        /// person's own words have followed.
        var heard: Set<String> = [], isTimed = false, isOver = false
        /// A line that is no heading and says "Transcript". It is one when a call
        /// follows, and else the person's.
        var above: Int?

        func close() {
            defer { run = []; takesMore = false; isSpaced = false }
            guard isCall(run, isNamed: isNamed) else { return }
            // Below a title a list of "Scope: …" may be meant. In a call
            // someone speaks again.
            if isTitle, run.allSatisfy(\.stamp.time.isEmpty), Set(run.compactMap(\.stamp.speaker)).count == run.count { return }
            let isCounted = isCounted(run)
            if let above { found.lines.insert(above) }
            for turn in run {
                found.lines.formUnion(turn.lines)
                guard turn.words.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
                found.starts.append(turn.lines.min() ?? 0)
                var passage = FillInPassage(title: title(turn.stamp, isCounted: isCounted) + (note.map { ", in \($0)" } ?? ""), words: turn.words, note: path, speaker: turn.stamp.speaker)
                passage.isSpoken = true
                found.passages.append(passage)
            }
        }
        /// "Tom: …" without a time. Behind an empty line where there was none
        /// before, the call may be over: then only somebody who has spoken in it
        /// goes on, and "Scope: …" is the person's.
        func says(_ line: String) -> (name: String, words: String)? {
            guard isNamed, !isTimed, !isOver, let (name, words) = named(line.replacing(/^[-*+][ \t]+/, with: "")) else { return nil }
            return isApart && !isSpaced && run.count > 1 && !heard.contains(name) ? nil : (name, words)
        }
        /// Below a time and a name that stand alone every line is theirs, and
        /// more paragraphs are when someone speaks after them. Behind a turn
        /// that has its words beside the name an empty line ends it. What then
        /// follows is the person's.
        func belongs(_ i: Int, to turn: Turn) -> Bool {
            guard takesMore else { return false }
            return !isApart || turn.words.isEmpty || isNamed && turn.stamp.words.isEmpty && goesOn[i]
        }

        for (i, line) in lines.enumerated() {
            switch kinds[i] {
            case .title, .heading:
                close()
                isNamed = isHeading(line)
                isTitle = kinds[i] == .title
                (heard, isTimed, isOver, isApart, cues, above) = ([], false, false, false, [], nil)
                continue
            case .words where saysTranscript(line, written[i]):
                close()
                (isNamed, isTitle, above) = (true, true, i)
                (heard, isTimed, isOver, isApart, cues) = ([], false, false, false, [])
                continue
            case .nothing:
                isApart = true
                continue
            case .other:
                close()
                cues = []
                continue
            case .cue:
                cues.append(i)
                continue
            case .words, .long: break
            }
            if let stamp = stamps[i] {
                // Back to an earlier time is another call.
                if let last = run.last, stamp.seconds < last.stamp.seconds { close() }
                run.append(Turn(stamp: stamp, lines: cues + [i], words: stamp.words))
                takesMore = stamp.words.isEmpty || isNamed
                isTimed = true
            } else if let (name, words) = says(line) {
                if run.count == 1 { isSpaced = isApart }
                run.append(Turn(stamp: Stamp(speaker: name, time: "", seconds: run.last?.stamp.seconds ?? 0, isLong: false, words: words), lines: cues + [i], words: words))
                heard.insert(name)
                takesMore = true
            } else if var turn = run.last, belongs(i, to: turn) {
                // Captions have the name with the words.
                if turn.words.isEmpty, turn.stamp.speaker == nil, let (name, words) = named(line) {
                    turn.stamp.speaker = name
                    turn.words = words
                } else {
                    turn.words += (turn.words.isEmpty ? "" : " ") + line
                }
                turn.lines.append(i)
                run[run.count - 1] = turn
            } else {
                isOver = isOver || !run.isEmpty
                close()
            }
            (isApart, cues) = (false, [])
        }
        close()
        return found
    }

    /// An agenda has times too, and so have a plan of who does what when and
    /// what someone wrote down while the call went on. Those are the person's.
    private static func isCall(_ run: [Turn], isNamed: Bool) -> Bool {
        let withWords = run.count { $0.words.contains(where: \.isLetter) }
        // "Tom 8:00", "Ada 16:00": nobody says anything.
        guard withWords > 0, withWords * 2 >= run.count else { return false }
        guard !isNamed else { return true }
        // How many minutes lie between two of them, if the times are those of
        // a clock. A plan has full hours and quarters, far from each other.
        let ends = run.last?.stamp.seconds ?? 0, begins = run.first?.stamp.seconds ?? 0, isClock = run.contains { $0.stamp.time.hasSuffix("m") }
        let gap = Double(ends - begins) / Double(max(1, run.count - 1)) / (isClock ? 60 : 1), isCounted = isCounted(run)
        if !isCounted, gap >= 15, run.allSatisfy({ !$0.stamp.isLong && $0.stamp.isRound }) { return false }
        let named = run.count { $0.stamp.speaker != nil }
        // A time in brackets alone may be typed by hand, a few times.
        let marked = run.count { $0.stamp.isMarked && ($0.stamp.isLong || isCounted || run.count > 3 || gap <= 2) }
        return named >= 2 && named * 3 >= run.count * 2 || marked >= 3 && marked * 3 >= run.count * 2
    }

    /// The times count from the beginning of the call.
    private static func isCounted(_ run: [Turn]) -> Bool {
        run.first { !$0.stamp.time.isEmpty }.map(\.stamp).map { $0.isLong ? $0.seconds < 3600 && $0.time.hasPrefix("0") : $0.seconds < 60 } ?? false
    }

    /// "Transcript" or "Call transcript" on a line of its own, or any of the
    /// headings below in bold. A whole line, and nothing else in it.
    private static func saysTranscript(_ line: String, _ written: String) -> Bool {
        guard line.count < 80, isHeading(line) else { return false }
        let raw = written.trimmingCharacters(in: .whitespaces)
        if raw.wholeMatch(of: /(?:\*\*[^*]+\*\*|__[^_]+__):?/) != nil { return true }
        let words = line.split { !$0.isLetter && !$0.isNumber }.map { $0.lowercased() }
        return words.allSatisfy { ofCalls.contains($0) || transcripts.contains($0) }
    }

    /// `<v Tom>We only test the portal.</v>`, as captions say who speaks, in the
    /// way everybody else does: `Tom: We only test the portal.`
    static func voiced(_ line: String) -> String {
        guard line.contains("<v"), let match = line.trimmingCharacters(in: .whitespaces).wholeMatch(of: /(?:-[ \t]*)?<v(?:\.[^ \t>]*)?[ \t]+([^>]+)>(.*)/) else { return line }
        return match.1.trimmingCharacters(in: .whitespaces) + ": " + String(match.2).replacing(/<\/?[a-z][^>]*>/, with: "").trimmingCharacters(in: .whitespaces)
    }

    /// `00:14:05.000 --> 00:14:08.000`
    static func isCaptionTime(_ line: String) -> Bool {
        line.contains("-->") && line.trimmingCharacters(in: .whitespaces).prefixMatch(of: /(?:[0-9]{1,2}:)?[0-9]{1,2}:[0-9]{2}(?:[.,][0-9]{1,3})?[ \t]*-->/) != nil
    }

    /// "Transcript", "Call transcript", "Transcript of the Larkspur call", and
    /// no heading that only speaks of one: "To do with the transcript".
    static func isHeading(_ line: String) -> Bool {
        let words = line.split { !$0.isLetter && !$0.isNumber }
        guard let at = words.firstIndex(where: { word in transcripts.contains { word.lowercased().hasSuffix($0) } }) else { return false }
        func isPlain(_ word: Substring) -> Bool {
            let small = word.lowercased()
            return ofCalls.contains(small) || word.first?.isNumber == true || word.first?.isUppercase == true && !doings.contains(small)
        }
        guard words[..<at].allSatisfy(isPlain) else { return false }
        guard words.indices.contains(at + 1) else { return true }
        // "Transcript (Zoom)", "Transcript: the kickoff".
        let next = words[at + 1], between = line[words[at].endIndex..<next.startIndex]
        return isPlain(next) || ["of", "from", "vom", "von", "des", "der"].contains(next.lowercased()) || between.contains { !$0.isWhitespace }
    }

    private static let transcripts = ["transcript", "transcripts", "transcription", "transkript", "transkription", "mitschrift"]
    private static let ofCalls: Set<String> = [
        "the", "a", "our", "full", "whole", "raw", "rough", "automatic", "live", "call", "calls", "phone", "meeting", "kickoff", "interview", "session", "audio", "video", "voice", "recording", "zoom", "teams", "meet", "das", "die", "volles", "ganzes",
    ]
    /// What a heading asks for or adds, with a capital letter at its start.
    private static let doings: Set<String> = [
        "to", "do", "todo", "todos", "tasks", "action", "actions", "items", "check", "review", "read", "send", "get", "fix", "clean", "ask", "find", "share", "notes", "note", "questions", "question", "open", "next", "summary", "comments", "about", "on", "with", "without", "after", "before",
        "for", "from", "in", "and", "or", "no", "my", "why", "how", "what", "who", "when", "where", "fragen", "notizen", "offen", "offene", "nach", "vor", "zu", "zum", "zur", "aus", "ohne", "mit",
    ]

    private static func title(_ stamp: Stamp, isCounted: Bool) -> String {
        guard !stamp.time.isEmpty else { return stamp.speaker ?? "The transcript" }
        guard isCounted else { return stamp.speaker.map { "\($0) at \(stamp.time)" } ?? "At \(stamp.time)" }
        let minutes = stamp.seconds / 60, hours = minutes / 60
        func count(_ number: Int, _ word: String) -> String { "\(number) \(word)\(number == 1 ? "" : "s")" }
        let place = minutes == 0 ? "in the first minute" : [hours > 0 ? count(hours, "hour") : nil, minutes % 60 > 0 ? count(minutes % 60, "minute") : nil].compactMap(\.self).joined(separator: " ") + " in"
        return stamp.speaker.map { "\($0), \(place)" } ?? place.prefix(1).uppercased() + place.dropFirst()
    }

    // MARK: - One line

    static func stamp(_ line: String) -> Stamp? {
        let line = line.trimmingCharacters(in: .whitespaces)
        guard line.contains(":"), line.contains(where: \.isNumber) else { return nil }
        let item = line.prefixMatch(of: /[-*+][ \t]+/).map { String(line[$0.range.upperBound...]) } ?? line
        if let match = item.wholeMatch(of: /([0-9]{1,2}(?::[0-9]{2}){1,2})(?:[.,][0-9]{1,3})?[ \t]*-->[ \t]*[0-9:.,]+.*/) { return stamp(String(match.1), nil, "", isMarked: true) }
        if let match = item.wholeMatch(of: /[\[(]?([0-9]{1,2}(?::[0-9]{2}){1,2})(?:\.[0-9]{1,3})?(?:[ \t]?([AaPp][Mm])(?![\p{L}]))?[\])]?[ \t]*(?:[-–—][ \t]+)?(.*)/) {
            let rest = String(match.3)
            // "10:00-12:00" is a span, and "8:30ish" is no stamp.
            guard rest.isEmpty || rest.first?.isLetter == true && !item.hasPrefix(String(match.1) + String(rest.prefix(1))) || "\"“‘'(…".contains(rest.first ?? " ") else { return nil }
            let half = match.2.map(String.init), isMarked = item.hasPrefix("[") || item.hasPrefix("(") || match.1.count { $0 == ":" } == 2
            if let (name, words) = named(rest) { return stamp(String(match.1), half, words, name, isMarked: isMarked) }
            return stamp(String(match.1), half, rest, isMarked: isMarked)
        }
        if let match = item.wholeMatch(of: /(\p{L}[\p{L}\p{N}.'’ \-]{0,40}?)[ \t]*[\[(]([0-9]{1,2}(?::[0-9]{2}){1,2})(?:[ \t]?([AaPp][Mm]))?[\])][ \t]*:?[ \t]*(.*)/), isName(String(match.1)) {
            return stamp(String(match.2), match.3.map(String.init), String(match.4), String(match.1))
        }
        if let match = item.wholeMatch(of: /(\p{L}[\p{L}\p{N}.'’ \-]{0,40}?):?[ \t]+([0-9]{1,2}(?::[0-9]{2}){1,2})(?:[ \t]?([AaPp][Mm]))?[ \t]*:?/), isName(String(match.1)) {
            return stamp(String(match.2), match.3.map(String.init), "", String(match.1))
        }
        return nil
    }

    private static func stamp(_ time: String, _ half: String?, _ words: String, _ speaker: String? = nil, isMarked: Bool = false) -> Stamp? {
        var parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2, parts.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
        let isLong = parts.count == 3
        if let half = half?.lowercased() { parts[0] = parts[0] % 12 + (half == "pm" ? 12 : 0) }
        // With am or pm the first number is an hour, however short it is.
        let seconds = isLong ? parts[0] * 3600 + parts[1] * 60 + parts[2] : (parts[0] * 60 + parts[1]) * (half == nil ? 1 : 60)
        return Stamp(speaker: speaker?.trimmingCharacters(in: .whitespaces), time: time + (half.map { " " + $0.lowercased() } ?? ""), seconds: seconds, isLong: isLong, words: words.trimmingCharacters(in: .whitespaces), isMarked: isMarked, isRound: parts[1] % 5 == 0)
    }

    /// `Tom: Nothing before eight.`
    private static func named(_ line: String) -> (name: String, words: String)? {
        guard let match = line.wholeMatch(of: /(\p{L}[\p{L}\p{N}.'’ \-]{0,40}?)[ \t]*:[ \t]+(.+)/), isName(String(match.1)) else { return nil }
        return (String(match.1), String(match.2))
    }

    /// At most four words, each with a capital letter, or "Speaker 2".
    private static func isName(_ words: String) -> Bool {
        let parts = words.split(separator: " ")
        return (1...4).contains(parts.count) && parts.allSatisfy { $0.first?.isUppercase == true || $0.allSatisfy(\.isNumber) || ["de", "van", "von", "der", "la", "di"].contains($0) } && parts.first?.first?.isUppercase == true
    }
}

extension FillInPassage {
    /// The passages of another note: what was said in it, and else each of its
    /// paragraphs, list items and rows. `text` has no front matter.
    public static func read(_ text: String, title: String, path: String) -> [FillInPassage] {
        let lines = FillInPage.lines(text).map(\.text), plain = lines.map { LensText.plain(Transcript.voiced($0)) }, kinds = FillInPage.kinds(lines)
        let calls = Transcript.find(plain, kinds: kinds, written: lines, in: title, path: path)
        var out = calls.passages, heading: String?, headings: [Heading] = [], open: [String] = [], begin = 0, block = 0, cells: [String] = [], columns: [String] = []
        let starts = Dictionary(calls.starts.enumerated().map { ($1, $0) }) { first, _ in first }
        func close() {
            let words = open.joined(separator: " ")
            defer { (open, cells) = ([], []) }
            guard words.count(where: \.isLetter) > 2 else { return }
            for part in pieces(words) {
                var passage = FillInPassage(title: title, words: part, note: path, heading: heading)
                (passage.block, passage.line, passage.indent, passage.headings, passage.cells, passage.columns) = (block, begin, FillInPage.depth(lines[begin]), headings, cells, cells.isEmpty ? [] : columns)
                out.append(passage)
            }
        }
        for (i, line) in lines.enumerated() {
            if let turn = starts[i] { (out[turn].line, out[turn].headings) = (i, headings) }
            guard !calls.lines.contains(i) else { continue }
            if open.isEmpty { begin = i }
            let isRow = kinds[i] == .other && line.trimmingCharacters(in: .whitespaces).hasPrefix("|")
            if !isRow { columns = [] }
            switch kinds[i] {
            case .heading, .title:
                close()
                begin = i
                let level = kinds[i] == .title ? 0 : FillInPage.level(i, lines)
                headings = headings.filter { $0.level < level } + [Heading(words: plain[i], line: i, level: level)]
                let words = plain[i].drop { $0 == "#" || $0 == " " }
                // A note that starts with a plain line may have nothing else.
                if kinds[i] == .title, !line.hasPrefix("#"), words.count > title.count + 20 { open = [String(words)]; close() } else if String(words) != title { heading = String(words) }
            case .words where Transcript.isCaptionTime(line): close()
            case .words, .long:
                if line.prefixMatch(of: /[ \t]*(?:[-*+]|[0-9]{1,9}[.)])[ \t]/) != nil { close(); begin = i }
                open.append(plain[i].replacing(/^(?:[-*+]|[0-9]{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?/, with: ""))
            case .other:
                close()
                begin = i
                let row = line.trimmingCharacters(in: .whitespaces)
                if isRow, row.contains(where: { $0.isLetter || $0.isNumber }) {
                    cells = FillInTable.cells(row)
                    if columns.isEmpty { columns = cells }
                    open = [cells.filter { !$0.isEmpty }.joined(separator: " | ")]
                    close()
                } else if row.hasPrefix(">") {
                    open = [LensText.plain(String(row.drop { $0 == ">" || $0 == " " }))]
                    close()
                }
            case .cue: close()
            case .nothing:
                close()
                block += 1
            }
        }
        close()
        return out
    }

    /// No longer than someone reads on a card, cut between sentences.
    private static func pieces(_ words: String, most: Int = 500) -> [String] {
        guard words.count > most else { return [words] }
        var out: [String] = [], open = ""
        for sentence in FillInAnswer.sentences(words) {
            if !open.isEmpty, open.count + sentence.count > most { out.append(open); open = "" }
            open += (open.isEmpty ? "" : " ") + sentence
        }
        return out + (open.isEmpty ? [] : [open])
    }
}

extension FillInPage {
    /// Where lines of an older text of the note are in the newer one, by their
    /// number in the older one. A line that stands there more than once is told
    /// apart by the lines around it. One that was changed, or that nobody can
    /// tell from another, is not in the answer: nothing is put below a guess.
    public static func place(_ numbers: some Sequence<Int>, from old: String, to new: String) -> [Int: FillInLine] {
        let fillable = Dictionary(FillInPage(new).rough.map { ($0.number, $0) }) { first, _ in first }
        guard old != new else { return Dictionary(numbers.compactMap { number in fillable[number].map { (number, $0) } }) { first, _ in first } }
        // Numbers for words, and one that no line has for the two ends.
        var ids: [String: Int] = [:]
        func id(_ line: Line) -> Int { ids[line.text, default: ids.count + 1] }
        func read(_ text: String) -> [Int] {
            lines(text).map { line in
                let id = id(line)
                ids[line.text] = id
                return id
            }
        }
        let was = read(old), now = read(new)
        func isSame(_ a: [Int], _ i: Int, _ b: [Int], _ j: Int, _ around: Int) -> Bool {
            (-around...around).allSatisfy { step in
                (a.indices.contains(i + step) ? a[i + step] : 0) == (b.indices.contains(j + step) ? b[j + step] : 0)
            }
        }
        var out: [Int: FillInLine] = [:]
        for number in numbers where was.indices.contains(number) {
            for around in 0...8 {
                let there = now.indices.filter { isSame(was, number, now, $0, around) }
                guard let only = there.first else { break }
                guard there.count == 1, was.indices.count(where: { isSame(was, number, was, $0, around) }) == 1 else { continue }
                out[number] = fillable[only]
                break
            }
        }
        return out
    }
}
