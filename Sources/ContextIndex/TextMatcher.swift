import Foundation

/// Finds the words of a query in a text, by the same rules as the index
/// (FTS5 `unicode61 remove_diacritics 2`): words are runs of letters and
/// digits, case and accents on Latin letters don't count, and the last word of
/// each term matches the start of a word. It never finds what the index misses.
///
/// One or two letters match the start of words in titles and file names only.
/// In the text they must be a whole word: half of all notes have a word that
/// starts with them, so finding those is slow and says nothing.
struct TextMatcher: Sendable {
    /// Each term as its words, written as typed.
    private let phrases: [[String]]
    /// The same, folded, as UTF-8.
    private let needles: [[[UInt8]]]
    /// Terms that must be a whole word in the text.
    private let isShort: [Bool]

    /// What to look for letter by letter, when nothing typed has a letter or a
    /// digit: an emoji, say. Only with `forPerson`.
    private(set) var signs: [String] = []

    init(forPerson terms: [String]) {
        self.init(terms: terms)
        guard phrases.isEmpty else { return }
        // "❤" and "❤️" differ by an invisible character at the end.
        signs = terms.prefix(IndexQuery.mostTokens).map {
            $0.unicodeScalars.last == "\u{FE0F}" ? String($0.unicodeScalars.dropLast()) : $0
        }.filter { !$0.isEmpty }
    }

    init(terms: [String]) {
        var left = IndexQuery.mostTokens
        phrases = terms.compactMap { term in
            var words: [String] = []
            Self.eachWord(in: term) { bytes, range in
                words.append(Self.composed(String(decoding: bytes[range], as: UTF8.self)))
                return words.count < left
            }
            left -= words.count
            return words.isEmpty || left < 0 ? nil : words
        }
        var folder = Folder()
        needles = phrases.map { $0.map { word in Array(word.utf8).withUnsafeBufferPointer { folder.fold($0, 0..<$0.count) } } }
        // Two characters can be a whole word in Chinese or Japanese.
        isShort = phrases.map { $0.count == 1 && $0[0].unicodeScalars.count <= 2 && $0[0].unicodeScalars.allSatisfy { $0.value < 0x2E80 } }
    }

    /// Nothing typed has a letter or a digit in it.
    var isEmpty: Bool { phrases.isEmpty && signs.isEmpty }

    /// Only quoted runs of letters and digits, so what the person typed is
    /// never read as FTS5 syntax.
    var ftsExpression: String {
        zip(phrases, isShort).map { words, isShort in
            let phrase = "\"\(words.joined(separator: " "))\""
            return isShort ? "({title name} : \(phrase)* OR \(phrase))" : "\(phrase)*"
        }.joined(separator: " AND ")
    }

    /// The words that say something on their own, for what has only some of
    /// them: not one or two letters, and not "the" or "who", which half of all
    /// notes have. Nil when one word was typed, or none like that.
    var telling: TextMatcher? {
        guard phrases.count > 1 else { return nil }
        let terms = phrases.indices.filter { number in
            !isShort[number] && !needles[number].allSatisfy { Self.common.contains(String(decoding: $0, as: UTF8.self)) }
        }
        return terms.isEmpty ? nil : TextMatcher(terms: terms.map { phrases[$0].joined(separator: " ") })
    }

    private static let common: Set<String> = Set("""
        about after all also and any are because been before being but can could did does each either for from had has have her here him his how \
        into its just more most not off only other our out over own she should some such than that the their them then there these they this \
        those through too under until very via was were what when where which while who whom whose why will with would yet you your
        """.split(separator: " ").map(String.init))

    /// Any of the words.
    var ftsAnyExpression: String { phrases.map { "\"\($0.joined(separator: " "))\"*" }.joined(separator: " OR ") }

    /// All the words, in the order they were typed and next to each other.
    var asPhrase: TextMatcher { phrases.count < 2 ? self : TextMatcher(terms: [phrases.joined().joined(separator: " ")]) }

    /// Every term in the title or the file name.
    var ftsTitleExpression: String {
        phrases.map { "{title name} : \"\($0.joined(separator: " "))\"*" }.joined(separator: " AND ")
    }

    /// The typed words as `folded` writes a title.
    var foldedText: String { needles.joined().map { String(decoding: $0, as: UTF8.self) }.joined(separator: " ") }

    /// All the words next to each other, as they stand in `IndexRecord.lead`.
    var leadText: String { " " + foldedText + (isShort == [true] ? " " : "") }

    /// The one way a text is written before it is indexed: "が" as one
    /// character, not two, and Hebrew and Arabic without their vowel marks,
    /// which few people type.
    static func composed(_ text: String) -> String {
        guard !text.utf8.allSatisfy({ $0 < 0x80 }) else { return text }
        let text = text.precomposedStringWithCanonicalMapping
        // Mtavruli capitals are newer than SQLite's unicode61 cases, so fold
        // them to their Mkhedruli lowercase here, before indexing and
        // matching, or the index and the files would disagree.
        let dropMarks = text.unicodeScalars.contains(where: Folder.isVowelMark)
        let hasMtavruli = text.unicodeScalars.contains { (0x1C90...0x1CBA).contains($0.value) }
        guard dropMarks || hasMtavruli else { return text }
        return String(String.UnicodeScalarView(text.unicodeScalars.compactMap { scalar in
            if dropMarks, Folder.isVowelMark(scalar) { return nil }
            if (0x1C90...0x1CBA).contains(scalar.value), let lower = Unicode.Scalar(scalar.value - 0xBC0) { return lower }
            return scalar
        }))
    }

    /// Only the words, in lowercase and without accents. Stored with each
    /// title, so comparing titles costs nothing per row.
    static func folded(_ title: String) -> String {
        var folder = Folder()
        var words: [String] = []
        eachWord(in: title) { bytes, range in
            words.append(String(decoding: folder.fold(bytes, range), as: UTF8.self))
            return true
        }
        return words.joined(separator: " ")
    }

    /// True when every term is in one of the names or in the text.
    func allMatch(names: [String], text: String) -> Bool {
        guard signs.isEmpty else {
            return signs.allSatisfy { sign in (names + [text]).contains { !Self.places(of: [sign], in: $0, most: 1).isEmpty } }
        }
        var missing = Set(needles.indices)
        for (part, isText) in names.map({ ($0, false) }) + [(text, true)] where !missing.isEmpty {
            scan(part, isText: isText) { phrase, _ in
                missing.remove(phrase)
                return !missing.isEmpty
            }
        }
        return missing.isEmpty
    }

    /// How many of the terms are in one of the names or in the text.
    func countOfTerms(names: [String], text: String) -> Int {
        var found = Set<Int>()
        for (part, isText) in names.map({ ($0, false) }) + [(text, true)] where found.count < needles.count {
            scan(part, isText: isText) { phrase, _ in
                found.insert(phrase)
                return found.count < needles.count
            }
        }
        return found.count
    }

    func matches(in text: String, most: Int) -> [Range<Int>] {
        guard signs.isEmpty else { return Self.places(of: signs, in: text, most: most) }
        var found: [Range<Int>] = []
        scan(text, isText: true) { _, range in
            if found.last.map({ $0.upperBound <= range.lowerBound }) ?? true { found.append(range) }
            return found.count < most
        }
        return found
    }

    /// Byte for byte.
    private static func places(of signs: [String], in text: String, most: Int) -> [Range<Int>] {
        var text = text
        var found: [Range<Int>] = []
        text.withUTF8 { bytes in
            guard let base = bytes.baseAddress else { return }
            for sign in signs.map({ Array($0.utf8) }) {
                var at = 0
                var count = 0
                while count < most, let hit = memmem(base + at, bytes.count - at, sign, sign.count) {
                    let start = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(hit))
                    at = start + sign.count
                    count += 1
                    found.append(start..<at)
                }
            }
        }
        found.sort { $0.lowerBound < $1.lowerBound }
        var end = 0
        return Array(found.filter { range in
            defer { end = max(end, range.upperBound) }
            return range.lowerBound >= end
        }.prefix(most))
    }

    // MARK: - Snippet

    /// About 20 words around the first match, on one line. With `phrase`, the
    /// first place where all of it stands goes before a single word of it.
    func snippet(of text: String, phrase: TextMatcher? = nil) -> (text: String, matches: [SnippetMatch]) {
        let body = Self.bodyStart(of: text)
        var text = text
        text.makeContiguousUTF8()
        let start: String.Index
        if let match = phrase?.matches(in: String(text[body...]), most: 1).first ?? matches(in: String(text[body...]), most: 1).first {
            start = text.utf8.index(body, offsetBy: match.lowerBound)
        } else if let match = matches(in: text, most: 1).first {
            start = text.utf8.index(text.startIndex, offsetBy: match.lowerBound)
        } else {
            start = body
        }
        // Back to a word break, so the first word is whole.
        let first = start < body ? text.startIndex : body
        var from = text.index(start, offsetBy: -40, limitedBy: first) ?? first
        if from != first {
            from = text[from..<start].firstIndex(where: \.isWhitespace) ?? start
        }
        var to = text.index(start, offsetBy: 120, limitedBy: text.endIndex) ?? text.endIndex
        if to != text.endIndex, let gap = text[start..<to].lastIndex(where: \.isWhitespace), gap > start { to = gap }

        let words = text[from..<to].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty else { return ("", []) }
        let snippet = (from > first ? "…" : "") + words + (to < text.endIndex ? "…" : "")
        return (snippet, marks(in: snippet))
    }

    /// The words in a snippet, counted in characters.
    func marks(in snippet: String) -> [SnippetMatch] {
        matches(in: snippet, most: 50).map { range in
            let lower = snippet.utf8.index(snippet.startIndex, offsetBy: range.lowerBound)
            let upper = snippet.utf8.index(snippet.startIndex, offsetBy: range.upperBound)
            return SnippetMatch(
                location: snippet.distance(from: snippet.startIndex, to: lower),
                length: snippet.distance(from: lower, to: upper))
        }
    }

    /// Past the front matter, if any.
    static func bodyStart(of text: String) -> String.Index {
        guard text.hasPrefix("---\n") || text.hasPrefix("---\r\n"),
              let fence = text.range(of: #"\r?\n(---|\.\.\.)[ \t]*(\r?\n|$)"#, options: .regularExpression)
        else { return text.startIndex }
        return fence.upperBound
    }

    /// Past the front matter and the line that is the title already.
    static func afterTitle(in body: String, _ title: String) -> String.Index {
        let start = bodyStart(of: body)
        guard let first = body[start...].firstIndex(where: { !$0.isWhitespace }) else { return start }
        let line = body[first...].prefix { !$0.isNewline }
        // As a note's title is made of its first line.
        let name = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces).prefix(300)
        return composed(String(name)) == composed(title) ? line.endIndex : start
    }

    // MARK: - Scanning

    /// Reports each match as a range of UTF-8 offsets until told to stop.
    private func scan(_ text: String, isText: Bool, _ onMatch: (_ phrase: Int, _ range: Range<Int>) -> Bool) {
        guard !needles.isEmpty else { return }
        var firstBytes = [Bool](repeating: false, count: 256)
        for needle in needles { firstBytes[Int(needle[0].first ?? 0)] = true }
        var folder = Folder()
        Self.eachWord(in: text) { bytes, range in
            let first = bytes[range.lowerBound]
            // Most words end here. A word that starts outside ASCII is always
            // folded, because "É" has to match "e".
            guard first >= 0x80 || firstBytes[Int(Folder.lower(first))] else { return true }
            let word = folder.fold(bytes, range)
            for (index, needle) in needles.enumerated() {
                if isText, isShort[index], word != needle[0] { continue }
                guard let end = Self.end(of: needle, at: range, word, in: bytes, &folder) else { continue }
                if !onMatch(index, range.lowerBound..<end) { return false }
            }
            return true
        }
    }

    /// Where `needle` ends if it starts at the word in `range`.
    private static func end(
        of needle: [[UInt8]], at range: Range<Int>, _ word: [UInt8],
        in bytes: UnsafeBufferPointer<UInt8>, _ folder: inout Folder
    ) -> Int? {
        if needle.count == 1 { return word.starts(with: needle[0]) ? range.upperBound : nil }
        guard word == needle[0] else { return nil }
        var end = range.upperBound
        for (index, part) in needle.enumerated().dropFirst() {
            guard let next = nextWord(in: bytes, from: end) else { return nil }
            let word = folder.fold(bytes, next)
            guard index == needle.count - 1 ? word.starts(with: part) : word == part else { return nil }
            end = next.upperBound
        }
        return end
    }

    private static func eachWord(in text: String, _ body: (UnsafeBufferPointer<UInt8>, Range<Int>) -> Bool) {
        var text = text
        text.withUTF8 { bytes in
            var at = 0
            while let word = nextWord(in: bytes, from: at) {
                guard body(bytes, word) else { return }
                at = word.upperBound
            }
        }
    }

    private static func nextWord(in bytes: UnsafeBufferPointer<UInt8>, from: Int) -> Range<Int>? {
        var at = from
        var start: Int?
        while at < bytes.count {
            let byte = bytes[at]
            let isWord: Bool
            var length = 1
            if byte < 0x80 {
                isWord = (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
            } else {
                let scalar = Folder.scalar(in: bytes, at: at)
                length = scalar.length
                isWord = Folder.isWord(scalar.value, inside: start != nil)
            }
            if isWord {
                if start == nil { start = at }
            } else if let start {
                return start..<at
            }
            at += length
        }
        return start.map { $0..<bytes.count }
    }
}

/// Lowercases and drops accents.
struct Folder {
    private var known: [Unicode.Scalar: [UInt8]] = [:]

    static func lower(_ byte: UInt8) -> UInt8 { (65...90).contains(byte) ? byte + 32 : byte }

    mutating func fold(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(range.count)
        var at = range.lowerBound
        while at < range.upperBound {
            guard bytes[at] >= 0x80 else {
                out.append(Self.lower(bytes[at]))
                at += 1
                continue
            }
            let scalar = Self.scalar(in: bytes, at: at)
            at += scalar.length
            if Self.isPart(scalar.value) { return fold(String(decoding: bytes[range], as: UTF8.self)) }
            out += folded(scalar.value)
        }
        return out
    }

    /// A word with characters made of several.
    private mutating func fold(_ word: String) -> [UInt8] {
        TextMatcher.composed(word).unicodeScalars.reduce(into: []) { $0 += folded($1) }
    }

    private mutating func folded(_ scalar: Unicode.Scalar) -> [UInt8] {
        if let folded = known[scalar] { return folded }
        var out = ""
        for part in String(scalar).lowercased().precomposedStringWithCanonicalMapping.unicodeScalars where !Self.isAccent(part) {
            let plain = String(part).decomposedStringWithCanonicalMapping.unicodeScalars
            // Only Latin letters lose their accent: "が" is not "か". SQLite
            // leaves out "ǡ".
            if let base = plain.first, base.isASCII, part.value != 0x01E1, plain.dropFirst().allSatisfy(Self.isMark) {
                out.unicodeScalars.append(base)
            } else {
                out.unicodeScalars.append(part)
            }
        }
        known[scalar] = Array(out.utf8)
        return Array(out.utf8)
    }

    /// Joins the character before it: a mark, or a piece of a Korean syllable.
    private static func isPart(_ scalar: Unicode.Scalar) -> Bool {
        isMark(scalar) || (0x1100...0x11FF).contains(scalar.value)
    }

    /// The accents `unicode61` drops when they stand on their own.
    private static func isAccent(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 768..<800: 0x0802_9FDF & (UInt32(1) << (scalar.value - 768)) != 0
        case 800...817: 0x0003_61F8 & (UInt32(1) << (scalar.value - 800)) != 0
        default: false
        }
    }

    static func isVowelMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0591...0x05BD, 0x05BF, 0x05C1, 0x05C2, 0x05C4, 0x05C5, 0x05C7: true
        case 0x0610...0x061A, 0x064B...0x065F, 0x0670, 0x06D6...0x06DC, 0x06DF...0x06E4, 0x06E7, 0x06E8, 0x06EA...0x06ED: true
        default: false
        }
    }

    /// `bytes` come from a String, so they are valid UTF-8.
    static func scalar(in bytes: UnsafeBufferPointer<UInt8>, at: Int) -> (value: Unicode.Scalar, length: Int) {
        let lead = bytes[at]
        let length = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : 2
        var value = UInt32(lead) & (length == 4 ? 0x07 : length == 3 ? 0x0F : 0x1F)
        for offset in 1..<length where at + offset < bytes.count {
            value = value << 6 | UInt32(bytes[at + offset] & 0x3F)
        }
        return (Unicode.Scalar(value) ?? "\u{FFFD}", length)
    }

    static func isWord(_ scalar: Unicode.Scalar, inside: Bool) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber, .privateUse: true
        default: inside && isMark(scalar)
        }
    }

    static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: true
        default: false
        }
    }
}
