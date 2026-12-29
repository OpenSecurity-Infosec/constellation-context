/// Passwords in plain words, where a sentence says which word it is: "the wifi
/// password is sunflower", "the gate code is 4417", and "What's the password?"
/// with "sunflower" below it.
///
/// `SecretTalk` tells whether anybody speaks of one, and is right when in doubt
/// to say yes. This is for texts that have to come back whole, a note to tidy
/// say, so when in doubt it finds nothing: "the password is mandatory" stays.
struct SecretSaid {
    /// Where they are said.
    private(set) var places: [Range<Int>] = []
    /// To be hidden wherever else they stand: all of them but "admin" and the
    /// like, for that word is in many places and means something else in most.
    private(set) var values: [String] = []

    private let bytes: [UInt8]
    /// What `SecretScanner` hides already. Here it reads like the mark, as in a
    /// text that comes back and is looked at again.
    private let shapes: [Range<Int>]

    init(in bytes: [UInt8], shapes: [Range<Int>] = []) {
        (self.bytes, self.shapes) = (bytes, shapes)
        let (hits, tables) = Self.hits(in: bytes)
        for table in tables { places += SaidTable.cells(bytes, from: table, row) }
        values = places.map { String(decoding: bytes[$0], as: UTF8.self) }
        read(hits)
    }

    /// What `SecretScanner` found beside a password's name, or in a column of
    /// that name, and may stand in other places too.
    static func labelled(_ shapes: [Range<Int>], _ bytes: [UInt8]) -> [String] {
        var out: [String] = [], tableEnd = 0, isInTable = false, judge = SaidWords.Judge()
        for range in shapes where (4...64).contains(range.count) && !bytes[range].contains(10) {
            let value = String(decoding: bytes[range], as: UTF8.self)
            guard judge.isOne(value) else { continue }
            let line = (bytes[max(0, range.lowerBound - 200)..<range.lowerBound].lastIndex(of: 10) ?? max(0, range.lowerBound - 200) - 1) + 1
            if bytes[line] == 124 {
                if line >= tableEnd {
                    // Up to the first row, once for each table.
                    var start = line
                    while start > 0, let before = bytes[..<(start - 1)].lastIndex(of: 10).map({ $0 + 1 }) ?? (start > 1 ? 0 : nil), bytes[before] == 124 { start = before }
                    isInTable = namesOne(bytes[start..<(bytes[start...].firstIndex(of: 10) ?? bytes.count)])
                    tableEnd = range.upperBound
                    while let end = bytes[tableEnd...].firstIndex(of: 10) { tableEnd = end + 1; if end + 1 == bytes.count || bytes[end + 1] != 124 { break } }
                }
                if isInTable { out.append(value) }
            } else if namesOne(bytes[line..<range.lowerBound]) { out.append(value) }
        }
        return out
    }

    private static func namesOne(_ text: ArraySlice<UInt8>) -> Bool { SecretWords.hasTerm(Array(text)) { [.password, .phrase, .pin].contains($0) } }

    // MARK: - Where to look

    struct Hit {
        /// Where the word is that may name one, and the line it is in.
        var at: Int, line: Range<Int>
        /// "Code" and "token": only a number may follow.
        var isLoose: Bool
    }

    /// The places that may name a secret, at most one for each stretch of a
    /// line, and the first rows of tables that name one. Most texts have none, and then this is all that is looked at.
    static func hits(in bytes: [UInt8]) -> (hits: [Hit], tables: [Range<Int>]) {
        var out: [Hit] = [], tables: [Range<Int>] = [], isInTable = false
        // Between two fences is code, if it says so or looks it: that is for
        // `SecretScanner` alone. A fence that nothing closes is none.
        var fence: (at: Int, start: Int, isCode: Bool)?
        bytes.withUnsafeBufferPointer { b in
            var start = 0, last = -stretch
            var found: [(at: Int, isLoose: Bool)] = []
            for i in 0...b.count {
                guard i < b.count, b[i] != 10 else {
                    if let info = Self.fence(b, start..<i) {
                        if let open = fence, info.isEmpty {
                            if open.isCode { out.removeSubrange(open.at...) } else { out.removeAll { $0.at > open.start && isCode(b, $0.line) } }
                            fence = nil
                        } else if fence == nil { fence = (out.count, start, !info.isEmpty) }
                    } else if isRow(b, start..<i) {
                        if !isInTable, !found.isEmpty, fence == nil { tables.append(start..<i) }
                        isInTable = true
                    } else {
                        isInTable = false
                        for one in found { out.append(Hit(at: one.at, line: start..<i, isLoose: one.isLoose)) }
                    }
                    found.removeAll(keepingCapacity: true)
                    (start, last) = (i + 1, i + 1 - stretch)
                    continue
                }
                guard isFirst[Int(b[i])] else { continue }
                guard let isLoose = stem(at: i, b) else { continue }
                if i - last < stretch {
                    if !isLoose, let index = found.indices.last { found[index].isLoose = false }
                    continue
                }
                found.append((i, isLoose))
                last = i
            }
        }
        return (out, tables)
    }

    /// The row right below, of the same table.
    private func row(below end: Int) -> Range<Int>? {
        guard end + 1 < bytes.count else { return nil }
        let line = (end + 1)..<(bytes[(end + 1)...].firstIndex(of: 10) ?? bytes.count)
        return bytes.withUnsafeBufferPointer { Self.isRow($0, line) } ? line : nil
    }

    /// What stands behind the marks of "```swift" or "~~~", nil for other lines.
    private static func fence(_ b: UnsafeBufferPointer<UInt8>, _ line: Range<Int>) -> Range<Int>? {
        var at = line.lowerBound, end = line.upperBound
        while at < end, [32, 9, 62].contains(b[at]) { at += 1 }
        guard at + 2 < end, b[at] == 96 || b[at] == 126, b[at + 1] == b[at], b[at + 2] == b[at] else { return nil }
        while at < end, b[at] == 96 || b[at] == 126 { at += 1 }
        while end > at, b[end - 1] <= 32 { end -= 1 }
        return b[at..<end].contains(96) ? nil : at..<end
    }

    /// A row of a table: `SecretScanner` goes by its columns.
    private static func isRow(_ b: UnsafeBufferPointer<UInt8>, _ line: Range<Int>) -> Bool {
        b[line].first { $0 > 32 } == 124
    }

    /// Signs that nobody has in a sentence: { } ; = < > $ _ \
    private static func isCode(_ b: UnsafeBufferPointer<UInt8>, _ line: Range<Int>) -> Bool {
        b[line].contains { [123, 125, 59, 61, 60, 62, 36, 95, 92].contains($0) }
    }

    /// So much of a line is read around a hit, and there is no second in it.
    private static let stretch = 240

    /// How the words for a secret begin, or the last part of them. `isLoose` as
    /// in `Hit`, `isWhole` for those that are also the middle of others.
    private static let stems: [(word: [UInt8], isLoose: Bool, isWhole: Bool)] = [
        ("passw", false, false), ("passp", false, false), ("passc", false, false), ("pass-", false, true), ("pass ", false, true), ("passe", false, false), ("pass:", false, true), ("pass|", false, true), ("pw", false, true), ("pwd", false, true),
        ("pin", true, true), ("pins", true, true), ("puk", true, true), ("kennw", false, false), ("mdp", false, true), ("contrase", false, false), ("clave", false, true),
        ("codewo", false, false), ("code", true, false), ("kode", true, false), ("digo", true, false), ("combin", true, false), ("kombin", true, false), ("geheimwo", false, false), ("geheimzahl", true, false),
        ("credential", false, true), ("creds", false, true), ("zugangsdaten", false, false), ("login", false, true), ("token", true, false), ("tan", true, true), ("keypad", true, true), ("phrase", false, false),
    ].map { (Array($0.0.utf8), $0.1, $0.2) }
    private static let isFirst: [Bool] = {
        var out = [Bool](repeating: false, count: 256)
        for stem in stems { out[Int(stem.word[0])] = true; out[Int(stem.word[0]) & 0xDF] = true }
        return out
    }()
    private static let byFirst: [[Int]] = {
        var out = [[Int]](repeating: [], count: 256)
        for i in stems.indices { out[Int(stems[i].word[0])].append(i) }
        return out
    }()

    private static func stem(at i: Int, _ b: UnsafeBufferPointer<UInt8>) -> Bool? {
        for index in byFirst[Int(b[i] | 0x20)] {
            let count = stems[index].word.count
            guard i + count <= b.count else { continue }
            var n = 1
            while n < count, (65...90).contains(b[i + n]) ? b[i + n] | 0x20 == stems[index].word[n] : b[i + n] == stems[index].word[n] { n += 1 }
            guard n == count else { continue }
            if stems[index].isWhole {
                func isLetter(_ byte: UInt8) -> Bool { byte >= 128 || (65...90).contains(byte & 0xDF) }
                if i > 0, isLetter(b[i - 1]) || isLetter(stems[index].word[count - 1]) && i + count < b.count && isLetter(b[i + count]) && b[i + count] | 0x20 != 115 { continue }
            }
            return stems[index].isLoose
        }
        return nil
    }

    // MARK: - Lines

    /// What one line says, without what stands before it: marks of a list or a
    /// quote, a time, and who says it.
    struct Turn {
        var words: [Word]
        /// What was read of the line.
        var range: Range<Int>
        var speaker: String?
        var isHeading = false, isItem = false
        /// In a call: with a time or a name before it.
        var isSpoken = false
        /// It goes on where nobody looked.
        var isCut = false
    }

    struct Word {
        enum Break: Int { case none, comma, colon, end }
        /// In small letters, without signs around it.
        var text: String
        var range: Range<Int>
        /// What parts it from the next one.
        var next = Break.none
        /// And that is a dash: "password - sunflower".
        var isBeforeDash = false
        var asks = false
        var isCapital = false
        /// "PIN", "TLS"
        var isShortName = false
        /// Not a word of Context's own mark.
        var isMark = false
        /// The word behind a mark, where the text has it still: with it "four four
        /// one seven" is known too, and one that was misheard.
        var hidden: String?
        var number: String? { hidden.flatMap { (4...8).contains($0.count) && $0.allSatisfy(\.isNumber) ? $0 : nil } }
        /// `password`, db_password, password() and /reset-password/: talk of
        /// software.
        var isCode = false
        /// `hash(`
        var isCall = false
        /// "#4417", "pull/4417", "[4417](…)": the number of something.
        var isNumberOfOne = false
    }

    private func line(after end: Int) -> Range<Int>? {
        var start = end + 1
        while start < bytes.count {
            let stop = bytes[start...].firstIndex(of: 10) ?? bytes.count
            // Code follows, or the next table.
            if bytes[start] == 124 || bytes.withUnsafeBufferPointer({ Self.fence($0, start..<stop)?.isEmpty == false }) { return nil }
            if bytes[start..<stop].contains(where: { $0 >= 128 || (48...57).contains($0) || (65...90).contains($0 & 0xDF) }) { return start..<stop }
            start = stop + 1
        }
        return nil
    }

    func turn(_ line: Range<Int>, around hit: Int? = nil) -> Turn {
        var from = line.lowerBound, to = line.upperBound, isCut = false
        if let hit, line.count > 3 * Self.stretch {
            if hit - from > Self.stretch { from = hit - Self.stretch; while from < hit, bytes[from] != 32 { from += 1 } }
            if to - hit > 2 * Self.stretch { to = hit + 2 * Self.stretch; while to > hit, bytes[to - 1] != 32 { to -= 1 }; isCut = true }
        } else if line.count > 3 * Self.stretch {
            to = from + Self.stretch
            while to > from, bytes[to - 1] != 32 { to -= 1 }
            isCut = true
        }
        var out = Turn(words: marked(Self.words(bytes, from..<to)), range: from..<to, isCut: isCut)
        guard from == line.lowerBound else { return out }
        var lead = from
        while lead < to, [32, 9, 62].contains(bytes[lead]) { lead += 1 }
        out.isHeading = lead < to && bytes[lead] == 35
        out.isItem = lead + 1 < to && [42, 45, 43].contains(bytes[lead]) && bytes[lead + 1] == 32
        // "1.", "[00:14:05]" or "14:05", with or without a name before it.
        var words = out.words, isTimed = false
        func isTime(_ word: Word) -> Bool { word.text.contains(":") && word.text.utf8.allSatisfy { (48...57).contains($0) || $0 == 58 || $0 == 46 } }
        if let first = words.firstIndex(where: isTime), first < 4, first == 0 || words[..<first].allSatisfy({ $0.next == .none || $0.next == .comma }) && bytes[words[0].range.lowerBound] < 97 {
            isTimed = true
            if first > 0 { out.speaker = words[..<first].map(\.text).joined(separator: " ") }
            words.removeFirst(first + 1)
        }
        if out.speaker == nil, let colon = words.prefix(4).firstIndex(where: { $0.next != .none }), words[colon].next == .colon, words.count > colon + 1,
           words[...colon].allSatisfy({ !$0.text.contains(where: \.isNumber) && !$0.isCode }), isTimed || words[...colon].allSatisfy({ (65...90).contains(bytes[$0.range.lowerBound]) || bytes[$0.range.lowerBound] >= 128 }),
           !SecretTalk.namesOne(words[...colon].map(\.text)), !["pass", "clave"].contains(words[0].text) {
            out.speaker = words[...colon].map(\.text).joined(separator: " ")
            words.removeFirst(colon + 1)
        }
        out.words = words
        out.isSpoken = isTimed || out.speaker != nil
        return out
    }

    private func marked(_ words: [Word]) -> [Word] {
        guard !shapes.isEmpty, let first = words.first, let last = words.last else { return words }
        // The first one that ends behind the first word.
        var low = 0, high = shapes.count
        while low < high { let middle = (low + high) / 2; if shapes[middle].upperBound <= first.range.lowerBound { low = middle + 1 } else { high = middle } }
        var out: [Word] = [], hidden = shapes[low...].prefix { $0.lowerBound < last.range.upperBound }
        for var word in words {
            while let shape = hidden.first, shape.upperBound <= word.range.lowerBound { hidden.removeFirst() }
            if let shape = hidden.first, shape.lowerBound < word.range.upperBound {
                // One mark for each, however many words it has.
                if let index = out.indices.last, out[index].isMark, out[index].range.upperBound > shape.lowerBound { (out[index].range, out[index].hidden) = (out[index].range.lowerBound..<word.range.upperBound, nil); continue }
                if let index = out.indices.last, out[index].next == .none { out[index].next = .comma }
                word = Word(text: BlackOut.mark, range: word.range, next: word.next == .none ? .comma : word.next, isMark: true, hidden: word.text)
            }
            out.append(word)
        }
        return out
    }

    /// Words as `SecretTalk` has them, but with their signs inside: "it's" is two.
    static func words(_ b: [UInt8], _ range: Range<Int>) -> [Word] {
        var out: [Word] = [], at = range.lowerBound
        func parts(_ kind: Word.Break) { if let last = out.indices.last, out[last].next.rawValue < kind.rawValue { out[last].next = kind } }
        while at < range.upperBound {
            if let kind = gap(b, at, range.upperBound) {
                if kind.kind != .none { parts(kind.kind) }
                if kind.count == 3, b[at] == 0xE2, b[at + 1] == 0x80, (0x90...0x95).contains(b[at + 2]), at > 0, b[at - 1] == 32, at + 3 < range.upperBound, b[at + 3] == 32, let last = out.indices.last { out[last].isBeforeDash = true }
                at += kind.count
                continue
            }
            if b[at] == 91, b[at...].starts(with: BlackOut.mark.utf8) {
                parts(.comma)
                out.append(Word(text: BlackOut.mark, range: at..<at + BlackOut.mark.utf8.count, next: .comma, isMark: true))
                at += BlackOut.mark.utf8.count
                continue
            }
            let start = at
            while at < range.upperBound, gap(b, at, range.upperBound) == nil { at += 1 }
            var from = start, to = at, kind = Word.Break.none, asks = false
            while from < to, signsAround.contains(b[from]) { from += 1 }
            // "Mandatory\." is how some programs write "mandatory."
            while to > from, signsAround.contains(b[to - 1]) || b[to - 1] == 92 {
                switch b[to - 1] {
                case 46, 33: kind = .end
                case 63: (kind, asks) = (.end, true)
                case 58, 61: if kind != .end { kind = .colon }
                default: break
                }
                to -= 1
            }
            guard from < to else {
                // "password = x", "password - x"
                if b[start..<at].contains(where: { $0 == 61 || $0 == 58 }) { parts(.colon) } else { parts(kind == .end ? .end : .comma) }
                if b[start..<at].allSatisfy({ $0 == 45 }), let last = out.indices.last { out[last].isBeforeDash = true }
                if asks, let last = out.indices.last { out[last].asks = true }
                continue
            }
            // "What's", "c'est" and "l'alarme".
            if let cut = apostrophe(b, from..<to), b[from..<to].allSatisfy({ $0 == 39 || $0 >= 128 || (65...90).contains($0 & 0xDF) }) {
                out.append(word(b, from..<cut.lowerBound))
                from = cut.upperBound
                out.append(word(b, from..<to))
            } else { out.append(word(b, from..<to)) }
            (out[out.count - 1].next, out[out.count - 1].asks) = (kind, asks)
        }
        return out
    }

    /// Straight or curly, with letters on both sides.
    private static func apostrophe(_ b: [UInt8], _ range: Range<Int>) -> Range<Int>? {
        for i in range.dropFirst().dropLast() {
            if b[i] == 39 { return i..<(i + 1) }
            if b[i] == 0xE2, i + 3 < range.upperBound, b[i + 1] == 0x80, b[i + 2] == 0x99 { return i..<(i + 3) }
        }
        return nil
    }

    private static func word(_ b: [UInt8], _ range: Range<Int>) -> Word {
        var out = Word(text: String(decoding: b[range], as: UTF8.self).lowercased(), range: range, isCapital: b[range.lowerBound] < 97)
        out.isShortName = range.count < 5 && b[range].allSatisfy { (65...90).contains($0) }
        let before = range.lowerBound > 0 ? b[range.lowerBound - 1] : 32, behind = range.upperBound < b.count ? b[range.upperBound] : 32
        out.isCode = before == 91 && behind == 93 || [96, 35, 36, 47, 46, 95, 64, 92].contains(before) || [96, 40, 95, 92].contains(behind) || b[range].contains { [95, 47, 92, 61, 46, 123, 37].contains($0) }
        // "2026-03-14"
        if out.text.count > 7, out.text.hasPrefix("20") || out.text.hasPrefix("19"), out.text.count(where: { $0 == "-" }) == 2 { out.isNumberOfOne = true }
        out.isCall = behind == 40 || out.text.contains("**")
        if b[range].contains(where: { (48...57).contains($0) }) {
            out.isNumberOfOne = out.isNumberOfOne || (b[range].allSatisfy { (48...57).contains($0) } ? [35, 47, 46, 95, 64, 92, 45, 38, 43].contains(before) || behind == 93 : out.isCode && before != 96)
        }
        return out
    }

    private static let signsAround: Set<UInt8> = [33, 35, 39, 42, 45, 46, 58, 61, 63, 95, 126]

    /// What stands between two words at `at`, and how long it is.
    private static func gap(_ b: [UInt8], _ at: Int, _ end: Int) -> (kind: Word.Break, count: Int)? {
        switch b[at] {
        case 0...32: return (.none, 1)
        case 34, 96: return (.none, 1) // " `
        case 44, 59, 40, 41, 60, 62, 91, 93, 123, 124, 125: return b[at] == 91 && b[at...].starts(with: BlackOut.mark.utf8) ? nil : (.comma, 1) // , ; ( ) < > [ ] { | }
        case 0xC2 where at + 1 < end && b[at + 1] == 0xA0: return (.none, 2)
        case 0xE2 where at + 2 < end && b[at + 1] == 0x80:
            switch b[at + 2] {
            case 0x99, 0x98: return nil
            case 0x9C, 0x9D, 0x9E, 0x9F: return (.none, 3)
            default: return (.comma, 3) // a dash, "…"
            }
        case 0xE2 where at + 2 < end && b[at + 1] == 0x86: return (.colon, 3) // →
        default: return nil
        }
    }

    // MARK: - Reading

    /// Where a hit's lines begin, and what they say. The same lines say the same
    /// again: a list of a thousand is read once.
    private struct Window: Hashable { var at: Int, bytes: ArraySlice<UInt8> }

    private mutating func read(_ hits: [Hit]) {
        var known: [Window: (words: [Range<Int>], numbers: [String])] = [:], seen = Set(values)
        for hit in hits {
            let first = turn(hit.line, around: hit.at)
            guard !first.words.isEmpty else { continue }
            var lines = [hit.line]
            if !first.isCut { while lines.count < 6, let line = line(after: lines[lines.count - 1].upperBound) { lines.append(line) } }
            let start = first.range.lowerBound, key = Window(at: hit.at - start, bytes: bytes[start..<max(first.range.upperBound, lines.count > 1 ? lines[lines.count - 1].upperBound : 0)])
            if known[key] == nil {
                let turns = [first] + lines.dropFirst().map { turn($0) }, found = SaidReader.read(turns)
                known[key] = (found.words.map { line, value in turns[line].words[value.lowerBound].range.lowerBound - start..<turns[line].words[value.upperBound - 1].range.upperBound - start }, found.numbers)
            }
            guard let found = known[key] else { continue }
            for value in found.words { take(start + value.lowerBound..<start + value.upperBound, &seen) }
            for number in found.numbers where seen.insert(number).inserted { values.append(number) }
        }
    }

    private mutating func take(_ range: Range<Int>, _ seen: inout Set<String>) {
        places.append(range)
        let word = String(decoding: bytes[range], as: UTF8.self)
        if !SaidWords.everywhere.contains(word.lowercased()), seen.insert(word).inserted { values.append(word) }
    }
}
