import Foundation

/// For texts that go to an AI together: a note with a call in it, and passages
/// of other notes. What is said on a call has no label beside it. One asks for
/// the password, and somebody else says it, minutes later or in another note.
extension BlackOut {
    /// Each text with its secrets blacked out, by these rules:
    ///
    /// - What is blacked out in one place is blacked out in every place, also
    ///   with other capitals, or with signs or spaces between its letters.
    /// - Once anything in `page` speaks of a password, a PIN, a key or a token,
    ///   every word that looks like one is blacked out, wherever it stands.
    ///   Another note that speaks of one is only about itself. A bare "key",
    ///   "secret" or "token" is not enough for plain numbers: a budget is none.
    ///   A bare "code" is, for what stands on its line and the three below.
    /// - `Fjord!2027` looks like nothing else, whatever anybody speaks of.
    /// - `values` are secrets that somebody else found in there.
    ///
    /// `page` is the whole note. Each of `others` is one other note, in pieces.
    public static func coverTogether(_ page: String, _ others: [[String]] = [], hiding values: [String] = []) -> (page: String, others: [[String]]) {
        var texts = ([[page]] + others).map(Pieces.init)
        var secrets = SecretValues(values), open = SecretWords.Sort.sure
        for i in texts.indices {
            texts[i].hide(coverShapes(texts[i].text).spots.map(\.source))
            let sort = max(open, texts[i].hidden.isEmpty ? SecretWords.sort(in: texts[i].text) : .numbers)
            if i == 0 { open = sort }
            texts[i].hide(SecretWords.find(in: texts[i].text, sort))
            if sort < .numbers { texts[i].hide(SecretWords.numbersNearACode(in: texts[i].text)) }
            for range in texts[i].hidden { secrets.add(String(decoding: texts[i].bytes[range], as: UTF8.self)) }
        }
        let all = texts.map { text in
            var text = text
            text.hide(secrets.places(in: text.text))
            return text.covered
        }
        return (all[0][0], Array(all.dropFirst()))
    }

    /// Texts that belong together, one below the other, and what to hide in them.
    private struct Pieces {
        let text: String, bytes: [UInt8]
        private let places: [Range<Int>]
        private(set) var hidden: [Range<Int>] = []

        init(_ pieces: [String]) {
            var bytes: [UInt8] = [], places: [Range<Int>] = []
            for piece in pieces {
                if !places.isEmpty { bytes.append(0x0A) }
                places.append(bytes.count..<(bytes.count + piece.utf8.count))
                bytes += piece.utf8
            }
            (self.bytes, self.places, text) = (bytes, places, String(decoding: bytes, as: UTF8.self))
        }

        /// In order and apart from each other, whatever comes in.
        mutating func hide(_ more: [Range<Int>]) {
            guard !more.isEmpty else { return }
            var out: [Range<Int>] = []
            for range in (hidden + more).sorted(by: { $0.lowerBound < $1.lowerBound }) where !range.isEmpty {
                if let last = out.last, range.lowerBound <= last.upperBound {
                    out[out.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
                } else { out.append(range) }
            }
            hidden = out
        }

        var covered: [String] {
            var next = 0
            return places.map { place in
                var out: [UInt8] = [], at = place.lowerBound
                while next < hidden.count, hidden[next].upperBound <= place.lowerBound { next += 1 }
                var i = next
                while i < hidden.count, hidden[i].lowerBound < place.upperBound {
                    out += bytes[at..<max(at, hidden[i].lowerBound)]
                    out += Array(BlackOut.mark.utf8)
                    at = min(place.upperBound, hidden[i].upperBound)
                    i += 1
                }
                return String(decoding: out + bytes[at..<place.upperBound], as: UTF8.self)
            }
        }
    }
}

// MARK: - The same secret in another place

/// Secrets by their letters and digits alone, so that "Tr0ub4dor & 3X" is
/// "tr0ub4dor&3x" and "4-4-1-7" is "4417".
struct SecretValues {
    private var known: Set<[UInt32]> = []
    /// How long they are, by their first three letters: one walk finds all.
    private var byStart: [[UInt32]: Set<Int>] = [:]

    init(_ values: [String]) { for value in values { add(value) } }

    mutating func add(_ value: String) {
        let letters = Self.letters(of: value).map(\.letter)
        guard letters.count > 2, known.insert(letters).inserted else { return }
        byStart[Array(letters.prefix(3)), default: []].insert(letters.count)
    }

    func places(in text: String) -> [Range<Int>] { found(in: text).map(\.place) }

    /// Each place with the letters that stand there.
    func found(in text: String) -> [(place: Range<Int>, letters: [UInt32])] {
        guard !byStart.isEmpty else { return [] }
        let all = Self.letters(of: text), bytes = Array(text.utf8)
        var out: [(place: Range<Int>, letters: [UInt32])] = []
        for i in all.indices.dropLast(2) {
            guard let counts = byStart[[all[i].letter, all[i + 1].letter, all[i + 2].letter]] else { continue }
            for count in counts where i + count <= all.count {
                let value = all[i..<(i + count)].map(\.letter)
                guard known.contains(value), let place = place(of: value, i...(i + count - 1), all, bytes) else { continue }
                out.append((place, value))
            }
        }
        return out
    }

    private func place(of value: [UInt32], _ found: ClosedRange<Int>, _ all: [Letter], _ bytes: [UInt8]) -> Range<Int>? {
        func isDigit(_ letter: UInt32) -> Bool { (48...57).contains(letter) }
        let isNumber = value.allSatisfy(isDigit)
        for i in found.dropLast() where all[i].end < all[i + 1].start {
            let between = bytes[all[i].end..<all[i + 1].start]
            // Never over a line, and a time or an amount is no PIN.
            guard between.count <= 6, !between.contains(0x0A), !isNumber || between.allSatisfy({ $0 == 0x20 || $0 == 0x2D }) else { return nil }
        }
        var first = found.lowerBound, last = found.upperBound
        func joins(_ a: Int, _ b: Int) -> Bool { all.indices.contains(a) && all.indices.contains(b) && all[a].end == all[b].start }
        if value.contains(where: isDigit), !isNumber {
            // Letters and digits stand for themselves, also inside a longer word.
            // Chinese, Japanese and Korean have no gaps, so there a word ends
            // where the letters change: "密码是Kofu88tt".
            func isGapless(_ letter: UInt32) -> Bool { (0x3040...0xD7AF).contains(letter) }
            let mayBeGapless = value.contains(where: isGapless)
            while joins(first - 1, first), mayBeGapless || !isGapless(all[first - 1].letter) { first -= 1 }
            while joins(last, last + 1), mayBeGapless || !isGapless(all[last + 1].letter) { last += 1 }
        } else {
            // A plain word or number is another one in a longer one.
            guard !joins(first - 1, first), !joins(last, last + 1) else { return nil }
            func goesOn(_ a: Int, _ b: Int) -> Bool {
                all.indices.contains(a) && all.indices.contains(b) && isDigit(all[a].letter) && isDigit(all[b].letter)
                    && all[b].start - all[a].end == 1 && [0x2D, 0x2E, 0x3A, 0x2C, 0x2F].contains(bytes[all[a].end])
            }
            if isNumber, goesOn(first - 1, first) || goesOn(last, last + 1) { return nil }
        }
        return all[first].start..<all[last].end
    }

    private struct Letter { var letter: UInt32, start: Int, end: Int }

    /// Without capitals, accents and wide forms.
    private static func letters(of text: String) -> [Letter] {
        var out: [Letter] = [], at = 0, folded: [Unicode.Scalar: UInt32] = [:]
        out.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            let start = at, value = scalar.value
            at += scalar.utf8.count
            if value < 128 {
                switch value {
                case 48...57, 97...122: out.append(Letter(letter: value, start: start, end: at))
                case 65...90: out.append(Letter(letter: value | 0x20, start: start, end: at))
                default: break
                }
            } else if scalar.properties.generalCategory == .nonspacingMark {
                // An accent on its own belongs to the letter before it.
                if let last = out.indices.last, out[last].end == start { out[last].end = at }
            } else if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                let letter = folded[scalar] ?? String(scalar).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).unicodeScalars.first?.value ?? value
                folded[scalar] = letter
                out.append(Letter(letter: letter, start: start, end: at))
            }
        }
        return out
    }
}

// MARK: - Words that look like a secret

/// Tells a word that may be a password from every other one with digits or
/// signs in it. It is only asked where somebody speaks of a password, so when
/// in doubt it is one.
enum SecretWords {
    /// What is taken for one: only what looks like nothing else, every mixed
    /// word, or numbers too.
    enum Sort: Int, Comparable {
        case sure, words, numbers
        static func < (a: Sort, b: Sort) -> Bool { a.rawValue < b.rawValue }
    }

    /// By what is spoken of in there.
    static func sort(in text: String) -> Sort {
        let lines = text.split(whereSeparator: \.isNewline).lazy.map { SecretTalk(String($0)) }
        if lines.contains(where: { $0.namesACode || SecretTalk.listen(to: [$0]).speak[0] }) { return .numbers }
        return speak(of: Array(text.utf8)) ? .words : .sure
    }

    /// "Did you change the code?" "To 4417, yes." Nobody can tell what code it is,
    /// so the number beside it is hidden, and not those in the rest of the text.
    static func numbersNearACode(in text: String) -> [Range<Int>] {
        guard text.utf8.contains(where: isDigit) else { return [] }
        var out: [Range<Int>] = [], start = 0, left = 0, isCounted = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            defer { start += line.utf8.count + 1 }
            guard line.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            let talk = SecretTalk(String(line))
            if talk.mentions.contains(.code) { left = 4 }
            // "How many lines?" "4400."
            defer { isCounted = talk.asksHowMuch }
            guard left > 0 else { continue }
            left -= 1
            guard !isCounted else { continue }
            out += find(in: String(line), .numbers).filter { range in Array(line.utf8)[range].allSatisfy(isDigit) }.map { (start + $0.lowerBound)..<(start + $0.upperBound) }
        }
        return out
    }

    /// Whether anybody speaks of a password, a PIN, a key, a token or the like,
    /// in the languages of `SecretShapes`: in one word or in two.
    static func speak(of text: [UInt8]) -> Bool { hasTerm(text, and: keys) { _ in true } }

    /// Whether one of the words of `SecretShapes` is in there, of the kinds that
    /// are asked for, or one of `others`.
    static func hasTerm(_ text: [UInt8], and others: Set<String> = [], _ isWanted: (SecretShapes.Kind) -> Bool) -> Bool { firstTerm(text, and: others, isWanted) != nil }

    /// Which of `words` it is, or ends with.
    static func firstTerm(_ words: [String], _ isWanted: (SecretShapes.Kind) -> Bool) -> Int? {
        let text = Array(words.joined(separator: " ").utf8)
        return firstTerm(text, and: [], isWanted).map { text[..<$0].count { $0 == 0x20 } }
    }

    /// Where it ends.
    private static func firstTerm(_ text: [UInt8], and others: Set<String>, _ isWanted: (SecretShapes.Kind) -> Bool) -> Int? {
        let bytes = Array(String(decoding: text, as: UTF8.self).lowercased().utf8)
        var word: [UInt8] = [], starts: [Bool] = [], isStart = true
        /// `end` is right behind a word.
        func names(_ isEnd: Bool) -> Bool {
            guard let last = word.last else { return false }
            return SecretShapes.termsByLast[Int(last)].contains { term in
                let start = word.count - term.word.count
                guard start >= 0, word[start...].elementsEqual(term.word), !term.isWhole || starts[start] && isEnd, isWanted(term.kind) else { return false }
                // "Passwords", and "pass word", but no two halves of others.
                return term.isWhole || last >= 128 || starts[start] || !starts[(start + 1)...].contains(true)
            }
        }
        func isPlain(_ byte: UInt8) -> Bool { byte >= 128 || (97...122).contains(byte) }
        for (i, byte) in bytes.enumerated() {
            guard isPlain(byte) else {
                if ![0x20, 0x2D, 0x5F, 0x27].contains(byte) { word.removeAll(keepingCapacity: true); starts.removeAll(keepingCapacity: true) }
                isStart = true
                continue
            }
            word.append(byte)
            starts.append(isStart)
            isStart = false
            let isEnd = i + 1 == bytes.count || !isPlain(bytes[i + 1])
            if names(isEnd) { return i }
            guard isEnd else { continue }
            if !others.isEmpty {
                let begin = starts.lastIndex(of: true) ?? 0
                if others.contains(String(decoding: word[begin...], as: UTF8.self)) || word[begin...].elementsEqual("fi".utf8) && word[..<begin].suffix(2).elementsEqual("wi".utf8) { return i }
            }
            // No word for a secret is longer.
            if word.count > 96 { word.removeFirst(word.count - 48); starts.removeFirst(starts.count - 48) }
        }
        return nil
    }

    /// These are ordinary words too, and no labels. Here they are enough.
    private static let keys = Set("""
        wifi wlan key keys code codes combination schlüssel schluessel zahlenkombination clé clés clef llave llaves clave claves código códigos codigo chiave chiavi codice codici \
        chave chaves sleutel sleutels nyckel nøgle nøkkel avain klucz kod ключ код 钥匙 鑰匙 鍵 コード 코드 열쇠
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// The words that look like a secret, as UTF-8 offsets.
    static func find(in text: String, _ sort: Sort = .numbers) -> [Range<Int>] {
        let bytes = Array(text.utf8)
        var out: [Range<Int>] = [], at = 0
        func isOne(_ range: Range<Int>) -> Bool {
            let word = String(decoding: bytes[range], as: UTF8.self)
            return sort == .sure ? isSure(word) && looksSecret(word) : looksSecret(word) || sort == .numbers && (isCode(range, bytes) || isShort(word))
        }
        while at < bytes.count {
            guard !isGap(bytes, at) else { at += 1; continue }
            let start = at
            while at < bytes.count, !isGap(bytes, at) { at += 1 }
            var range = start..<at
            guard range.count > 3, bytes[range].contains(where: { !isLetter($0) }) else { continue }
            // Scripts without spaces: only what stands between their letters.
            if bytes[range].contains(where: { $0 >= 0xE3 }) {
                var from = range.lowerBound, i = from
                while i <= range.upperBound {
                    let isOwn = i == range.upperBound || bytes[i] >= 0xE3
                    if isOwn, let there = trimmed(from..<i, bytes), isOne(there) { out.append(there) }
                    // On to the next letter, all of its bytes.
                    i += 1
                    while i < range.upperBound, bytes[i] & 0xC0 == 0x80 { i += 1 }
                    if isOwn { from = i }
                }
                continue
            }
            guard let inner = trimmed(range, bytes) else { continue }
            range = inner
            if isOne(range) { out.append(range) }
        }
        return out
    }

    /// Between two words: spaces, and what Markdown and code put around them.
    private static func isGap(_ bytes: [UInt8], _ at: Int) -> Bool {
        switch bytes[at] {
        case 0...32, 34, 40, 41, 60, 62, 91, 93, 96, 123, 124, 125: true // "()<>[]`{|}
        case 42, 95, 126, 61: // Two of * _ ~ = are bold and the like.
            at + 1 < bytes.count && bytes[at + 1] == bytes[at] || at > 0 && bytes[at - 1] == bytes[at]
        case 0xC2: at + 1 < bytes.count && bytes[at + 1] == 0xA0
        case 0xA0: at > 0 && bytes[at - 1] == 0xC2
        // Curly quotes, long dashes, "…" and arrows.
        case 0xE2: at + 1 < bytes.count && (bytes[at + 1] == 0x80 || bytes[at + 1] == 0x86)
        case 0x80...0xBF: at > 0 && bytes[at - 1] == 0xE2 && (bytes[at] == 0x80 || bytes[at] == 0x86) || at > 1 && bytes[at - 2] == 0xE2 && (bytes[at - 1] == 0x80 || bytes[at - 1] == 0x86)
        default: false
        }
    }

    private static func isLetter(_ byte: UInt8) -> Bool { byte >= 128 || (65...90).contains(byte & 0xDF) }
    private static func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }

    /// Without what belongs to the sentence.
    private static func trimmed(_ range: Range<Int>, _ bytes: [UInt8]) -> Range<Int>? {
        var (from, to) = (range.lowerBound, range.upperBound)
        while from < to, [39, 42, 44, 46, 58, 59, 45, 95, 61].contains(bytes[from]) { from += 1 }
        while from < to, [39, 42, 44, 46, 58, 59, 45, 95, 61, 33, 63].contains(bytes[to - 1]) { to -= 1 }
        return from < to ? from..<to : nil
    }

    /// "Zebra!94kk": letters and digits with a sign right among them.
    private static func isSure(_ word: String) -> Bool {
        let bytes = Array(word.utf8)
        return bytes.count > 7 && bytes.count(where: isLetter) > 2 && bytes.count(where: isDigit) > 1 && bytes.dropFirst().dropLast().contains { [33, 36, 37, 42, 63, 64, 94].contains($0) }
    }

    /// "ab12x", "k9m2": too short to be told from a name of something by itself.
    private static func isShort(_ word: String) -> Bool {
        let bytes = Array(word.utf8)
        return (4...5).contains(word.count) && isLetter(bytes[0]) && bytes.contains(where: isDigit) && bytes.allSatisfy { isLetter($0) || isDigit($0) } && !isPlain(word)
    }

    /// "It's 4417.", "4417 for the card": four to eight digits that end what
    /// somebody says, or go on with a small word. Where digits count something,
    /// or are a year or the number of a thing, that thing follows or a word
    /// stands before them.
    private static func isCode(_ range: Range<Int>, _ bytes: [UInt8]) -> Bool {
        guard (4...8).contains(range.count), bytes[range].allSatisfy(isDigit) else { return false }
        if range.count == 4, [[49, 57], [50, 48]].contains(Array(bytes[range].prefix(2))) { return false }
        var end = range.upperBound
        while end < bytes.count, [32, 9, 34, 39, 42, 96, 41, 0xE2, 0x80, 0x9D, 0x99].contains(bytes[end]) { end += 1 }
        if end > range.upperBound, end < bytes.count, isLetter(bytes[end]) {
            let next = bytes[end...].prefix(while: isLetter), more = bytes[next.endIndex...].drop { $0 == 32 }.first
            guard goesOnBehindCode(String(decoding: next, as: UTF8.self).lowercased()), more.map(isDigit) != true else { return false }
        } else {
            guard end == bytes.count || [10, 13, 46, 44, 33, 63, 59].contains(bytes[end]) else { return false }
        }
        if end + 1 < bytes.count, isDigit(bytes[end + 1]) { return false }
        var start = range.lowerBound
        while start > 0, [32, 9, 35, 34, 42, 96].contains(bytes[start - 1]) { start -= 1 }
        var word = start
        while word > 0, isLetter(bytes[word - 1]) || bytes[word - 1] == 46 { word -= 1 }
        if numbered.contains(String(decoding: bytes[word..<start], as: UTF8.self).lowercased().filter { $0 != "." }) { return false }
        // "The rent is 1450": the last few words say what is counted.
        let sentence = bytes[..<start].suffix(60).split { [10, 13, 33, 46, 63].contains($0) }.last.map { String(decoding: $0, as: UTF8.self).lowercased() } ?? ""
        if start > 0, ![10, 13, 33, 46, 63].contains(bytes[start - 1]), sentence.split(whereSeparator: { !$0.isLetter }).suffix(3).contains(where: { money.contains(String($0)) }) { return false }
        // The number of a caption stands alone above its time.
        if start == 0 || bytes[start - 1] == 10 {
            var line = end
            while line < bytes.count, [10, 13].contains(bytes[line]) { line += 1 }
            let next = bytes[line...].prefix { $0 != 10 }
            if String(decoding: next, as: UTF8.self).contains("-->") { return false }
        }
        return true
    }

    /// The end of a number of four to eight digits that begins at word `i`,
    /// together or apart: "4417", "4 4 1 7", "31, 7, 22". Nil where it counts
    /// something or is a year, a date, an amount, a phone or the number of a
    /// thing. `isLast` is for one that somebody answers with: then any word may
    /// follow that is nothing to count.
    static func number(_ i: Int, _ words: [String], isLast: Bool = false, least: Int = 4) -> Int? {
        guard let end = digits(i, words, least: least) else { return nil }
        guard end < words.count, words[end] != "," else { return end }
        let next = words[end]
        if goesOnBehindCode(next) { return end }
        guard isLast, next.contains(where: \.isLetter), !amounts.contains(next), !money.contains(next), !SecretShapes.units.contains(next), !more.contains(next), !people.contains(next), !(next.count > 3 && next.hasSuffix("s")) else { return nil }
        return end
    }

    /// The same, whatever stands behind it.
    static func digits(_ i: Int, _ words: [String], least: Int = 4) -> Int? {
        func isNumber(_ at: Int) -> Bool { words.indices.contains(at) && words[at].utf8.allSatisfy(isDigit) }
        guard isNumber(i), !isNumber(i - 1), i == 0 || !numbered.contains(words[i - 1]) && !["$", "€", "£", "¥"].contains(words[i - 1]) && !counts.contains(words[i - 1]) else { return nil }
        var parts = [words[i].count], end = i + 1
        while true {
            if isNumber(end) { parts.append(words[end].count); end += 1 } else if end < words.count, words[end] == ",", isNumber(end + 1), max(words[end + 1].count, parts[parts.count - 1]) < 3 { parts.append(words[end + 1].count); end += 2 } else { break }
        }
        guard (least...8).contains(parts.reduce(0, +)), parts != [4, 2, 2], parts != [3, 4], !(parts == [4] && (1950..<2040).contains(Int(words[i]) ?? 0)) else { return nil }
        return end
    }

    /// "Four four one seven", in digits or as they are said.
    static func saidDigits(_ i: Int, _ words: [String]) -> String? {
        guard digitWords.contains(words[i]), i == 0 || !digitWords.contains(words[i - 1]) else { return nil }
        let run = words[i...].prefix { digitWords.contains($0) || $0 == "," }.filter { $0 != "," }
        return run.count > 3 ? run.joined(separator: " ") : nil
    }

    /// "4417 for the card", "4417 and then the hash", and not "4417 people".
    static func goesOnBehindCode(_ word: String) -> Bool { (SecretShapes.functionWords.contains(word) || behind.contains(word)) && !amounts.contains(word) }
    private static let behind = set("here there again please hash pound star button raute sternchen dann danach puis ensuite y luego después now jetzt right okay ok hit press opens works gets says said works öffnet geht marche ouvre abre funciona")
    private static let amounts = set("a an of von per pro par por each every least most more less than un une ein eine")

    /// "Around 4500", "from 1200 to 3400"
    private static let counts = set("from about around over under than nearly almost roughly plus minus up etwa ungefähr fast rund über ca knapp environ presque casi unos unas sobre")
    private static let people = set("people leute personen personnes personas gäste stück mal kilo kilometer meter")
    /// Where one of these is said, a number is an amount.
    static let money = set("""
        price prices cost costs rent budget deposit salary fee fees pay pays paid total sales sold sell revenue spend charge charges worth offer offers quote quotes invoice euro euros eur dollar dollars usd pound pounds quid franc francs chf gbp \
        preis preise kostet kosten miete kaution gehalt zahlen zahle zahlt bezahlt umsatz verkauft angebot angebote rechnung budgets prix coûte coûtent loyer caution salaire payer paie payé vendu ventes devis offre offres facture \
        precio cuesta cuestan alquiler fianza presupuesto sueldo pagar paga pago vendió ventas vendido oferta ofertas factura
        """)
    /// What somebody asks about who wants an amount, or the number of a thing.
    static let paid = money.union(set("much many expensive viel viele teuer combien cher cuánto cuántos cuántas cuánta")), countedOrPaid = paid.union(numbered)
    /// "A six digit code", "it wants four digits"
    static let digitCounts = set("3 4 5 6 7 8 three four five six seven eight drei vier fünf sechs sieben acht trois quatre cinq sept huit tres cuatro cinco seis siete ocho")
    private static let digitWords = set("""
        zero oh one two three four five six seven eight nine double null eins zwei zwo drei vier fünf sechs sieben acht neun \
        zéro un deux trois quatre cinq sept huit neuf cero uno dos tres cuatro cinco seis siete ocho nueve
        """)

    /// What has a number and is no secret: "room 4418", "port 8443".
    private static let numbered = Set("""
        room raum zimmer sala salle port ports ticket tickets issue issues invoice inv rechnung factura facture order bestellung auftrag commande pedido page seite line zeile ext extension \
        durchwahl floor building house bus train flight flug zug build version commit pr rfc iso din error fehler status year jahr since seit until bis about around \
        über ca über approx roughly almost nearly zip plz postcode chapter section kapitel eur usd euro dollars chf gbp
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Letters with digits or signs among them, and none of the many things
    /// that are written like that.
    static func looksSecret(_ word: String) -> Bool {
        // "#private", "$HOME", "@tom"
        if let first = word.first, "#$@".contains(first) { return looksSecret(String(word.dropFirst())) }
        guard (6...200).contains(word.count) else { return false }
        let bytes = Array(word.utf8)
        guard bytes.contains(where: isLetter) else { return bytes.count(where: isDigit) > 3 && bytes.contains { [33, 35, 38, 42, 63, 64, 94].contains($0) } && !isAddress(word) }
        let hasDigit = bytes.contains(where: isDigit), hasSign = bytes.contains { signs.contains($0) }
        guard hasDigit || hasSign, !isAddress(word) else { return false }
        if hasSign { return !isAmount(word) && !isJoined(word) }
        return !isPlain(word)
    }

    /// Nobody puts these inside of a word: ! # $ % * ? @ \ ^ ~
    private static let signs: Set<UInt8> = [33, 35, 36, 37, 42, 63, 64, 92, 94, 126]

    /// "Tom+Ada", "$400/day", "page.md#start": every piece is plain by itself.
    private static func isJoined(_ word: String) -> Bool {
        let pieces = word.split { "/+&=,;:#".contains($0) }.map(String.init)
        return pieces.count > 1 && pieces.indices.allSatisfy { i in
            let piece = pieces[i]
            // "issue#1234", but not "halden#4417".
            if piece.count > 3, piece.allSatisfy(\.isNumber) { return i > 0 && (counted.contains(pieces[i - 1].lowercased()) || numbered.contains(pieces[i - 1].lowercased())) }
            return !piece.utf8.contains(where: signs.contains) && isPlain(piece) || isAmount(piece)
        }
    }

    /// A site, a mail address, a path or the name of a file.
    static func isAddress(_ word: String) -> Bool {
        if word.contains("://") || word.contains(":\\") || word.hasPrefix("www.") || word.hasPrefix("mailto:") { return true }
        // A pattern for each word would take longer than all the rest.
        if word.contains("@"), word.wholeMatch(of: /[\p{L}\p{N}._%+\-]+@[\p{L}\p{N}\-]+(\.[\p{L}\p{N}\-]+)*\.\p{L}{2,}/) != nil { return true }
        guard word.contains(".") || word.contains("/") else { return false }
        if ["/", "~/", "./", "../"].contains(where: word.hasPrefix) { return true }
        let last = word.split(separator: "/").last.map(String.init) ?? word
        if let dot = last.lastIndex(of: "."), dot > last.startIndex, files.contains(last[last.index(after: dot)...].prefix { $0.isLetter || $0.isNumber }.lowercased()) { return true }
        guard let site = word.wholeMatch(of: /[a-z0-9\-]+(?:\.[a-z0-9\-]+)*\.([a-z]{2,8})(?::[0-9]{1,5})?(?:\/.*)?/) else { return false }
        return sites.contains(String(site.1))
    }

    private static let sites = set("com org net io dev app ai de at ch fr es it nl be pl pt se no dk fi uk ie eu us ca au nz jp cn kr in br mx co me tv info biz gov edu mil int example test invalid local localhost internal intranet lan home cloud xyz sh so gg ly to cc onion arpa")
    private static let files = Set("""
        md markdown txt pdf doc docx xls xlsx csv tsv ppt pptx pages numbers key png jpg jpeg gif heic svg webp zip gz tar dmg pkg app swift json yml yaml toml xml html htm css js ts tsx jsx py rb go rs java kt c h m mm cpp cs sh zsh \
        sql sqlite db log mov mp3 mp4 m4a wav vtt srt eml ics conf cfg ini plist lock excalidraw sketch fig psd epub rtf odt
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// "$20,000", "US$400", "400€", "20%-30%", "$1.5m/year"
    private static func isAmount(_ word: String) -> Bool {
        word.wholeMatch(of: /(?:[A-Za-z]{0,3}[$€£¥][0-9][0-9.,]*(?:[a-zA-Z]{1,3})?|[~≥≤<>+\-]?[0-9][0-9.,]*(?:[$€£¥%]|[a-zA-Z]{1,5})?)(?:[\/\-–][$€£¥]?[\p{L}0-9.,]+[%€]?)*/) != nil
    }

    /// Letters and digits that mean something: times, dates, amounts, versions,
    /// numbers of tickets, and words put together.
    static func isPlain(_ word: String) -> Bool {
        if word.wholeMatch(of: /[A-Z][A-Z0-9]{1,9}(?:-[0-9]{1,6}){1,3}/) != nil { return true }
        // "2027-01-11T10:00Z", "14:05:11.250Z"
        if word.wholeMatch(of: /(?:[0-9]{4}-[0-9]{2}-[0-9]{2})?T?[0-9]{1,2}:[0-9]{2}(?::[0-9]{2})?(?:[.,][0-9]+)?(?:Z|[+\-][0-9:]+|[AaPp]\.?[Mm]\.?|h|ish)?/) != nil { return true }
        if word.wholeMatch(of: /[vV]?[0-9]+(?:\.[0-9]+)+(?:[\-.+]?(?:alpha|beta|rc|dev|pre|sp|build|final|a|b)[.\-]?[0-9]*)?/) != nil { return true }
        let small = word.lowercased(), solid = small.filter { $0.isLetter || $0.isNumber }
        if SecretShapes.namesWithDigits.contains(solid) { return true }
        let pieces = small.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        // "Larkspur-77" may be one. "phase-2", "24-hour" and "3-year-old" are not.
        for (i, piece) in pieces.enumerated() where !isPlainPiece(piece) {
            guard piece.allSatisfy(\.isNumber) else { return false }
            let before = i > 0 ? pieces[i - 1] : nil
            if let before, before.allSatisfy(\.isNumber) || counted.contains(before) || months.contains(String(before.prefix(3))) || products.contains(before) { continue }
            // "Q3-2027", "Python3.12"
            if let before, before.contains(where: \.isNumber), piece.count < 4 || piece.count == 4 && (piece.hasPrefix("19") || piece.hasPrefix("20")) { continue }
            if before == nil, piece.count < 4 || pieces.count > 1 && (SecretShapes.units.contains(pieces[1]) || months.contains(String(pieces[1].prefix(3)))) { continue }
            if before != nil, i + 1 < pieces.count, SecretShapes.units.contains(pieces[i + 1]) || months.contains(String(pieces[i + 1].prefix(3))) { continue }
            return false
        }
        return true
    }

    private static func isPlainPiece(_ piece: String) -> Bool {
        if piece.allSatisfy(\.isLetter) || piece.count == 1 { return true }
        if SecretShapes.namesWithDigits.contains(piece) { return true }
        guard piece.contains(where: \.isLetter) else { return false }
        let number = piece.prefix(while: \.isNumber), unit = piece.dropFirst(number.count)
        if !number.isEmpty { return unit.allSatisfy(\.isLetter) && (SecretShapes.units.contains(String(unit)) || more.contains(String(unit)) || months.contains(String(unit.prefix(3))) && unit.count <= 9) || piece.wholeMatch(of: /[0-9]+(?:x[0-9]+)+/) != nil }
        let name = String(piece.prefix(while: \.isLetter)), rest = piece.dropFirst(name.count)
        guard rest.allSatisfy(\.isNumber) else { return false }
        return products.contains(name) || counted.contains(name) || months.contains(String(name.prefix(3))) && name.count <= 9 && rest.count <= 2
    }

    /// "Issue#1234"
    static func isNumbered(_ word: String) -> Bool { counted.contains(word) || numbered.contains(word) }

    /// "Four" is "4".
    static let digits: [String: String] = Dictionary([
        "zero one two three four five six seven eight nine", "null eins zwei drei vier fünf sechs sieben acht neun", "zéro un deux trois quatre cinq six sept huit neuf", "cero uno dos tres cuatro cinco seis siete ocho nueve", "oh _ zwo",
    ].flatMap { $0.split(separator: " ").enumerated().map { (String($1), String($0)) } }) { first, _ in first }

    static func set(_ list: String) -> Set<String> { Set(list.split(whereSeparator: \.isWhitespace).map(String.init)) }

    /// Units that `SecretShapes` has no use for.
    private static let more = set("am pm uhr k m mio mrd bn bio g kg t km cm mm mi ft in lb oz l ml eur usd gbp chf euro euros dollar dollars w kw kwh mw v a mah hz khz mhz ghz fps dpi rpm ppm tb pb gib mib kib gbit mbit kbit mbps gbps px pt em rem vh vw µs us ns ish er ers en fach mal nights night")
    /// The beginnings of the months, in a few languages.
    private static let months = set("jan feb mar mär apr may mai jun jul aug sep oct okt nov dec dez ene abr ago dic fév avr aoû déc fev set out")
    /// What people count: "phase-12", "covid19".
    private static let counted = set("phase step stage part level tier week day month year quarter version sprint round group team room floor page line row column table figure fig chapter section appendix annex question item task track top covid no nr num number vol issue ticket version v q fy kw cw h release build port layer adr rfc iso din en ieee cve cwe block slot gate seat route line platz raum zimmer woche tag phase teil stufe schritt seite kapitel abschnitt frage")
    /// What is sold with a number behind its name.
    private static let products = set("ios ipados macos osx watchos tvos visionos iphone ipad macbook windows win server office exchange android pixel galaxy ubuntu debian swift python php java jdk node nodejs html css http gpt claude opus sonnet haiku llama gemini mp mpeg usb hdmi cat wifi wpa sha aes rsa utf base ps xbox")
}
