import ContextDomain
import Foundation
import Testing

@Suite struct BlackOutTests {
    typealias Examples = BlackOutExamples

    @Test func everyExampleIsCoveredAndNothingElse() {
        let all = Examples.covered + Examples.moreCovered + Examples.sentenceCovered
        #expect(all.count >= 150)
        for example in all {
            let covered = BlackOut.cover(Examples.plain(example))
            #expect(covered.text == Examples.expected(example, mark: BlackOut.mark))
            #expect(covered.spots.count == Examples.secrets(example).count, "\(covered.text)")
            // An answer is looked at twice, and the second look adds nothing.
            #expect(BlackOut.cover(covered.text).spots.isEmpty, "\(covered.text)")
        }
    }

    @Test func ordinaryTextStays() {
        let all = Examples.kept + Examples.moreKept + Examples.sentenceKept
        #expect(all.count >= 150)
        for example in all {
            #expect(BlackOut.cover(Examples.plain(example)).text == Examples.plain(example))
        }
    }

    /// Eleven kinds of secret in nine languages, with nine colons and "is".
    @Test(arguments: BlackOutLabelTable.languages.indices) func everyLabelInEveryLanguage(index: Int) {
        let language = BlackOutLabelTable.languages[index], examples = BlackOutLabelTable.examples(language)
        #expect(language.words.count == BlackOutLabelTable.kinds.count && examples.count >= 150)
        for example in examples + (index == 0 ? BlackOutLabelTable.others : []) {
            #expect(BlackOut.cover(Examples.plain(example)).text == Examples.expected(example, mark: BlackOut.mark), "\(language.name)")
        }
    }

    @Test func pinsAndCodesInOrdinarySentencesStay() {
        #expect(BlackOutLabelTable.ordinary.count >= 60)
        for sentence in BlackOutLabelTable.ordinary { #expect(BlackOut.cover(sentence).text == sentence) }
    }

    /// When one of these is mended, move it to `covered`.
    @Test func knownGapsAreStillGaps() {
        for example in Examples.missed {
            #expect(BlackOut.cover(Examples.plain(example)).text != Examples.expected(example, mark: BlackOut.mark), "\(example)")
        }
    }

    @Test func theMarkTellsNothing() {
        let short = BlackOut.cover("password: abc1").text, long = BlackOut.cover("password: " + String(repeating: "aB3$", count: 50)).text
        #expect(short == long && short == "password: [blacked out]")
    }

    @Test func oneSecretTwiceCountsOnce() {
        let covered = BlackOut.cover("password: hunter22\npassword: hunter22\npassword: Winter77")
        #expect(covered.spots.count == 3 && covered.count == 2)
        #expect(BlackOut.line(0) == nil && BlackOut.line(1) == "1 password or key was blacked out.")
        #expect(BlackOut.line(2) == "2 passwords or keys were blacked out.")
    }

    @Test func aLabelMayStandApart() {
        #expect(BlackOut.cover(value: "hunter22", label: "Password")?.text == BlackOut.mark)
        #expect(BlackOut.cover(value: "swordfish", label: "db_password")?.count == 1)
        #expect(BlackOut.cover(value: "4821", label: "PIN")?.count == 1)
        #expect(BlackOut.cover(value: "hunter22", label: "Пароль")?.count == 1)
        for (value, label) in [("hunter22", "note"), ("changed monthly", "password"), ("", "password"), ("", ""), ("4096", "max_tokens"), (BlackOut.mark, "password")] {
            #expect(BlackOut.cover(value: value, label: label) == nil, "\(label)")
        }
    }

    @Test func theMarkIsKnownWhenItComesBack() {
        for text in ["[blacked out]", "a [Blacked Out] b", "\\[blacked out\\]", "[blacked\u{200B}out]", "[bla\u{AD}cked  out]", "[blacked\nout]", "[blacked\r\n  out ]",
                     "[blacked\u{A0}out]", "［ｂｌａｃｋｅｄ　ｏｕｔ］", "é [ＢLACKED\tout]", "[blacked \u{3BF}ut]", "[bl\u{430}\u{441}ked out]",
                     "[blacked-out]", "[BLACKED_OUT]", "[blacked_out]", "[blacked\u{2010}out]", "[blacked\u{2013}out]", "[blacked\u{2014}out]",
                     "[blacked\u{2212}out]", "[ blacked - out ]", "[blacked\u{A0}-\u{A0}out]", "［ｂｌａｃｋｅｄ－ｏｕｔ］", "x [BlAcKeD-oUt] y"] { #expect(BlackOut.holdsMark(text), "\(text.debugDescription)") }
        for text in ["", "it was blacked out", "[blacked]", "[blacked it out]", "blacked out]", "the windows were blacked out",
                     "blacked-out", "[blacked-out", "blacked out]", "the password was blacked-out yesterday"] { #expect(!BlackOut.holdsMark(text), "\(text.debugDescription)") }
    }

    /// Tabs between a label and plain words stay whole, in every language's
    /// words for a secret: separators are tabs, tab runs, and tab with space.
    @Test func harmlessTabbedTextStaysInNineLanguages() {
        var texts: [String] = []
        for language in BlackOutLabelTable.languages {
            for words in language.words {
                for word in words {
                    texts.append("\(word)\tchanged monthly")
                    texts.append("\(word)\t\tsee the drawer")
                    texts.append("\(word) \t belong in the drawer")
                    texts.append("\(word)\t \tstill the same words")
                }
            }
            // The language's own "is", with tabs around it and plain words after.
            let link = language.links[0].0.replacingOccurrences(of: " ", with: "\t")
            if language.links[0].0.contains(" ") {
                for words in language.words { for word in words { texts.append("\(word)\(link)changed monthly") } }
            }
        }
        #expect(texts.count >= 200, "only \(texts.count) texts")
        for text in texts { #expect(BlackOut.cover(text).text == text, "\(text.debugDescription)") }
    }

    @Test func tabsCoverLikeSpaces() {
        for text in ["password\thunter22", "password\t\tZq8vLm2xRt5wKp9n", "password \t hunter22", "password\tis hunter22",
                     "The password\tis\thunter22.", "--password\thunter22", "PIN\t4821"] {
            let covered = BlackOut.cover(text)
            #expect(!covered.text.contains("hunter22") && !covered.text.contains("Zq8vLm2xRt5wKp9n") && !covered.text.contains("4821"), "\(text.debugDescription) -> \(covered.text.debugDescription)")
            #expect(covered.spots.count == 1, "\(text.debugDescription) -> \(covered.text.debugDescription)")
        }
        let tsv = "host\tuser\tpassword\nmail1\tbob\thunter22\nshop\tada\tswordfish\n"
        #expect(BlackOut.cover(tsv).text == "host\tuser\tpassword\nmail1\tbob\t\(BlackOut.mark)\nshop\tada\t\(BlackOut.mark)\n")
        // A dash at the very end, after a space: must not read past the text.
        #expect(BlackOut.cover("PGPASSWORD=⟦mangotree⟧ psql -").spots.count == 1)
        #expect(BlackOut.cover("a trailing dash -").text == "a trailing dash -")
    }

    @Test func pagesNeverCutAMarkAndKnowWhereTheyWere() {
        let secret = "gh" + "p_" + String(repeating: "aB3x", count: 9)
        for lead in 0..<40 {
            let text = String(repeating: "é", count: lead) + " " + secret + " \(secret)\nend of it " + String(repeating: "x", count: 45)
            let covered = BlackOut.cover(text), pages = covered.pages(characters: 20), bytes = Array(text.utf8)
            #expect(pages.map(\.text).joined() == covered.text)
            #expect(pages.allSatisfy { $0.text.count <= 20 })
            #expect(pages.filter { $0.text.contains(BlackOut.mark) }.count == pages.filter { !$0.secrets.isEmpty }.count)
            #expect(pages.reduce(0) { $0 + $1.text.components(separatedBy: BlackOut.mark).count - 1 } == 2)
            #expect(pages.first?.source.lowerBound == 0 && pages.last?.source.upperBound == bytes.count)
            #expect(zip(pages, pages.dropFirst()).allSatisfy { $0.source.upperBound == $1.source.lowerBound })
            for page in pages { #expect(BlackOut.cover(String(decoding: bytes[page.source], as: UTF8.self)).text == page.text) }
        }
        #expect(BlackOut.cover("").pages(characters: 5).map(\.text) == [""])
    }

    @Test func passagesAreReadTogether() {
        let area = PassageArea(page: 1, x: 0, y: 0, width: 0.5, height: 0.1)
        let split = CoveredPassages([
            Passage(id: "p1#1", text: "Password:", place: "", areas: []), Passage(id: "p1#2", text: "hunter22", place: "", areas: [area]),
            Passage(id: "p1#3", text: "Bye", place: "", areas: []),
        ])
        #expect(split.passages.map(\.text) == ["Password:", BlackOut.mark, "Bye"])
        #expect(split.passages.map(\.id) == ["p1#1", "p1#2", "p1#3"])
        #expect(split.secrets.map(\.count) == [0, 1, 0] && split.areasToCover == [area])
        let key = ["-----BEGIN PRI" + "VATE KEY-----", "MIIEmadeup0x7Kd93LmQ25vT71Zb64", "-----END PRI" + "VATE KEY-----", "after"]
        let lines = CoveredPassages(key.enumerated().map { Passage(id: "p1#\($0 + 1)", text: $1, place: "") })
        #expect(lines.passages.map(\.text) == [BlackOut.mark, BlackOut.mark, BlackOut.mark, "after"])
        #expect(Set(lines.secrets.joined()).count == 1 && lines.areasToCover == nil)
        #expect(CoveredPassages([]).areasToCover == [])
    }
}

@Suite struct BlackOutFuzzTests {
    /// Letters and digits the filler never has four of in a row.
    static func secret(_ length: Int, _ random: inout Seeded) -> String {
        let letters = Array("QWXZKJVBqwxzkjvb0123456789")
        while true {
            let made = String((0..<length).map { _ in letters.randomElement(using: &random)! })
            if made.contains(where: \.isNumber), made.contains(where: \.isLowercase), made.contains(where: \.isUppercase), Set(made).count > 4, !made.first!.isNumber { return made }
        }
    }

    static func filler(_ random: inout Seeded) -> String {
        [
            "Some words about the harbour.", "", "- one\n- two", "> quoted **bold** text", "# Heading", "| a | b |\n|---|---|\n| 1 | 2 |", "```swift\nlet a = 1\n```",
            "Grüße 👩‍👩‍👧 e\u{301}\u{301} \u{202E}rtl", "[link](https://example.com/a?b=c#d)", "![[Picture.png|300]]", "---", "a: b", "\"", "'", "`", "((((", "$x^2$", "\t", "\u{0}", "<b>x</b>", "The password is changed monthly.", "\\",
            "password:", "-----", "https://", "token", "&", "it's", "name,value\na,b",
        ].randomElement(using: &random)!
    }

    /// One secret in one of the shapes, and the text it is in.
    static func planted(_ random: inout Seeded) -> (secret: String, text: String) {
        let long = secret(Int.random(in: 24...60, using: &random), &random), short = secret(Int.random(in: 8...20, using: &random), &random)
        let half = long.index(long.startIndex, offsetBy: 22)
        let shapes: [(String, String)] = [
            (long, "sk-" + "ant-\(long)"), (long, "xo" + "xb-\(long)"), (long, "gl" + "pat-\(long)"), (long, "see `sk_" + "live_\(long)`."),
            (long, "ey" + "Jhbmadeup12.\(long).\(long)"), (long, "ey" + "Jhbmadeup12.\(long.prefix(upTo: half))\n\(long.suffix(from: half))"),
            (long, "Authorization: Bearer \(long)"), (long, "Bearer \(long)"), (long, "-----BEGIN PRI" + "VATE KEY-----\n\(long)\n-----END PRI" + "VATE KEY-----"),
            (long, "> -----BEGIN RSA PRI" + "VATE KEY-----\n> \(long)\n> \(long)"), (long, "api_key: \(long.prefix(upTo: half))\n  \(long.suffix(from: half))"),
            (short, "password: \(short)"), (short, "**Passwort:** `\(short)`"), (short, "DB_PASSWORD=\"\(short)\""), (short, "{\"password\":\"\(short)\",\"x\":1}"),
            (short, "https://bob:\(short)@example.com/x"), (short, "Server=a;Password=\(short);Encrypt=1"), (short, "| Password |\n|---|\n| \(short) |"),
            (short, "| Password | \(short) |"), (short, "user,password\nbob,\(short)"), (short, "password:\n\n    \(short)"), (short, "The password is \(short)."), (short, "- pwd = '\(short)'"),
            (short, "> client_secret: \(short)"), (short, "--password \(short)"), (short, "<password>\(short)</password>"), (short, "Password\n\(short)"),
        ]
        return shapes.randomElement(using: &random)!
    }

    static func leaks(_ secret: String, in text: String) -> Bool {
        let letters = Array(secret)
        return (0...(letters.count - 4)).contains { text.contains(String(letters[$0..<$0 + 4])) }
    }

    @Test(arguments: 1...8) func nothingLeaksFromRandomMarkdown(seed: UInt64) {
        var random = Seeded(state: seed)
        for round in 0..<150 {
            var parts: [String] = [], secrets: [String] = []
            for _ in 0..<Int.random(in: 1...8, using: &random) { parts.append(Self.filler(&random)) }
            for _ in 0..<Int.random(in: 1...3, using: &random) {
                let (secret, text) = Self.planted(&random)
                secrets.append(secret)
                parts.insert(text, at: Int.random(in: 0...parts.count, using: &random))
            }
            let newline = ["\n", "\r\n", "\n\n"].randomElement(using: &random)!
            let text = parts.joined(separator: newline)
            let covered = BlackOut.cover(text)
            for secret in secrets { #expect(!Self.leaks(secret, in: covered.text), "seed \(seed), round \(round): \(text.debugDescription)\n\(covered.text.debugDescription)") }
            #expect(covered.count >= 1)
            #expect(covered.pages(characters: 30).map(\.text).joined() == covered.text)
        }
    }

    @Test(arguments: 1...4) func brokenBytesAndCutsNeverCrash(seed: UInt64) {
        var random = Seeded(state: seed &* 7919)
        for _ in 0..<400 {
            var bytes = Array((BlackOutExamples.covered + BlackOutExamples.moreCovered).randomElement(using: &random)!.utf8)
            for _ in 0..<Int.random(in: 0...6, using: &random) where !bytes.isEmpty {
                let at = Int.random(in: 0..<bytes.count, using: &random)
                switch Int.random(in: 0..<4, using: &random) {
                case 0: bytes[at] = UInt8.random(in: 0...255, using: &random)
                case 1: bytes.remove(at: at)
                case 2: bytes.insert(contentsOf: [0xF0, 0x9F, 0x91, 0xA9, 0xE2, 0x80, 0x8D].prefix(Int.random(in: 1...7, using: &random)), at: at)
                default: bytes = Array(bytes[..<at])
                }
            }
            let text = String(decoding: bytes, as: UTF8.self), covered = BlackOut.cover(text)
            let source = Array(text.utf8)
            // What isn't covered is untouched, byte for byte.
            var rebuilt: [UInt8] = [], at = 0
            for spot in covered.spots { rebuilt += source[at..<spot.source.lowerBound] + Array(BlackOut.mark.utf8); at = spot.source.upperBound }
            #expect(rebuilt + source[at...] == Array(covered.text.utf8))
            #expect(!covered.text.contains("\u{FFFD}") || text.contains("\u{FFFD}"))
        }
    }

    /// Twice the text takes about twice the time. Reading everything over
    /// again would make it four times. Only this thread's own time counts, and
    /// the least of a few tries: a busy or hot Mac slows down in the middle of
    /// one, and never makes it faster.
    @Test(arguments: ["the quick brown fox ", "password: ", "password:\n", "password is ", "the password is the thing and ", "password\t", "password\t\t", "host\tuser\tpassword\tmail\tbob\thunter22\t", "\t"]) func timeGrowsWithLength(piece: String) {
        func time(_ megabytes: Int) -> Double {
            let text = String(repeating: piece, count: megabytes * 1_000_000 / piece.utf8.count)
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            _ = BlackOut.cover(text)
            return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start)
        }
        var one = Double.infinity, two = one, four = one
        func steady() -> Bool { two / one < 3 && four / two < 3 && four / one < 7 }
        for _ in 0..<5 {
            (one, two, four) = (min(one, time(1)), min(two, time(2)), min(four, time(4)))
            if steady() { break }
        }
        #expect(steady(), "1, 2 and 4 MB took \(one), \(two), \(four) ns")
    }

    /// Each of these made a careless scanner read the same bytes again and
    /// again. The limit is far above what a slow Mac needs, and far below what
    /// reading them over would take.
    @Test func hostileTextStaysLinear() {
        let start = ContinuousClock.now
        for piece in ["-----BEGIN PRI" + "VATE KEY-----", "sk-", "://", "https://a:", "password: ", "password=\"", "password='\"", "a:b@", "|password", "a,b,password\n",
                      "password is ", "token: a.b.", "Password\n", "eyJ", "`", "password: `", "cookie: a=", "-p a",
                      "password\t", "password\t\t\t", "\t", "password\tis\t", "host\tpassword\n"] {
            _ = BlackOut.cover(String(repeating: piece, count: 50_000 / piece.utf8.count))
        }
        #expect(ContinuousClock.now - start < .seconds(600))
    }
}

/// The same numbers on every run (SplitMix64).
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
