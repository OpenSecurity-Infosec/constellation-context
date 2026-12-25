@testable import ContextStore
import Darwin
import Foundation
import Testing

@Suite struct HeaderMergeTests {
    private func join(_ base: String, _ mine: String, _ theirs: String) -> NoteMerge {
        NoteMerge.join(base: base, mine: mine, theirs: theirs, body: LineMerge.join)
    }

    @Test(arguments: ["\n", "# note\n", "  \n", "\n# note\n\n", "]\n"])
    func whatFollowsABlankLineOrACommentIsStillTheKeys(between: String) {
        func text(_ tags: String, _ desc: String, _ far: String) -> String {
            "---\n# top\ntags:\n  - \(tags)a\n\(between)  - \(tags)b\ndesc: |\n  one\n\(between)  \(desc)\nfar: \(far)\n---\nx\n"
        }
        #expect(join(text("", "two", "1"), text("new ", "TWO", "1"), text("", "two", "2")) == NoteMerge(text: text("new ", "TWO", "2"), lost: []))
    }

    @Test(arguments: [
        ("a: 1", "\"a\": 2", "a: 3", "\"a\": 2", ["a: 3"]),
        ("a: 1", "'a' : 2", "a: 1\nb: 1", "'a' : 2\nb: 1", []),
        ("'a': 1", "'a': 1\nc: 1", "a: 2", "a: 2\nc: 1", []),
        ("a: 1", "a: 1\n\"b\": 1", "a: 2\nb: 1", "a: 2\n\"b\": 1", ["b: 1"]),
        ("\"a:b\": 1\n\"a:c\": 1", "\"a:b\": 2\n\"a:c\": 1", "\"a:b\": 1\n\"a:c\": 3", "\"a:b\": 2\n\"a:c\": 3", []),
        // Case counts, as it does for `MarkdownDocument`.
        ("a: 1", "a: 1\nB: 1", "a: 2\nb: 1", "a: 2\nB: 1\nb: 1", []),
        // Taken out by one and changed by the other.
        ("a: 1\nb: 1", "b: 1", "a: 2\nb: 2", "b: 2", ["a: 2"]),
        ("a: 1\nb: 1", "a: 2\nb: 1", "b: 2", "b: 2\na: 2", []),
        // Only the spelling of é.
        ("a: e\u{301}\nb: 1", "a: \u{E9}\nb: 1", "a: e\u{301}\nb: 2", "a: \u{E9}\nb: 2", []),
    ])
    func keysAreComparedAsTheyAreRead(base: String, mine: String, theirs: String, expected: String, lost: [String]) {
        func note(_ header: String) -> String { "---\n\(header)\n---\nx\n" }
        let joined = join(note(base), note(mine), note(theirs))
        #expect(joined.text.utf8.elementsEqual(note(expected).utf8), "\(joined.text)")
        #expect(joined.lost == lost)
    }

    // MARK: - Made-up headers

    private struct Block: Equatable { var key: String; var text: String }
    private struct Made { var top = ""; var blocks: [Block] = []; var text: String { "---\n" + top + blocks.map(\.text).joined() + "---\nbody\n" } }

    private struct Maker {
        var dice: Dice
        var count = 0

        struct Dice: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }

        mutating func chance(_ one: Int) -> Bool { Int.random(in: 0..<one, using: &dice) == 0 }
        mutating func word() -> String { count += 1; return "w\(count)" }
        mutating func filler() -> String { ["\n", "# \(word()): x\n", "   \n", "  # \(word())\n", "\n\n"].randomElement(using: &dice)! }

        mutating func block(_ key: String) -> Block {
            var text = ["\(key):", "\(key) :", "\"\(key)\":", "'\(key)' :"][chance(3) ? Int.random(in: 0..<4, using: &dice) : 0]
            var lines: [String] = []
            for _ in 0...Int.random(in: 0..<4, using: &dice) { lines.append(word()) }
            func rows(_ make: (String) -> String) -> [String] { lines.map(make) }
            let rows: [String]
            switch Int.random(in: 0..<8, using: &dice) {
            case 0: text += " [\(lines.joined(separator: ", "))]\n"; rows = []
            case 1: text += "\n"; rows = lines.map { "  - \($0)\n" }
            case 2: text += "\n"; rows = lines.map { "- \($0): y\n" }
            case 3: text += "\n"; rows = lines.map { "   \($0):\n\t deep: \($0)\n" }
            case 4: text += " |\n"; rows = lines.map { "  \($0) key: no\n" }
            case 5: text += " >-\n"; rows = lines.map { "    \($0)\n" }
            case 6: text += " [\n"; rows = lines.map { " \($0),\n" } + ["]\n"] // broken, or nearly
            default: text += " \(lines[0]) # why: so\n"; rows = chance(4) ? ["\(lines[0]) and no colon\n"] : []
            }
            for row in rows {
                if chance(4) { text += filler() }
                text += row
            }
            if chance(5) { text += filler() }
            return Block(key: key, text: text)
        }

        mutating func header() -> Made {
            var made = Made()
            if chance(3) { made.top = "# \(word())\n" + (chance(2) ? "\n" : "  odd: \(word())\n") }
            for n in 0..<Int.random(in: 0..<7, using: &dice) { made.blocks.append(block("k\(n)")) }
            if chance(10), let twice = made.blocks.randomElement(using: &dice) { made.blocks.append(block(twice.key)) }
            return made
        }

        mutating func changed(_ base: Made, side: String) -> Made {
            var made = base
            if chance(6) { made.top = "# \(word())\n" }
            for _ in 0..<Int.random(in: 0..<4, using: &dice) {
                let at = made.blocks.indices.randomElement(using: &dice)
                switch (Int.random(in: 0..<5, using: &dice), at) {
                case (0, let at?): made.blocks.remove(at: at)
                case (1...3, let at?): made.blocks[at] = block(made.blocks[at].key)
                default:
                    let key = chance(3) ? "both" : side + word()
                    if !made.blocks.contains(where: { $0.key == key }) {
                        made.blocks.insert(block(key), at: Int.random(in: 0...made.blocks.count, using: &dice))
                    }
                }
            }
            return made
        }
    }

    @Test func sixThousandMadeUpHeaders() throws {
        var maker = Maker(dice: .init(state: 7)), both = 0, one = 0
        for round in 0..<6000 {
            let base = maker.header()
            let mine = maker.chance(8) ? base : maker.changed(base, side: "m"), theirs = maker.chance(8) ? base : maker.changed(base, side: "t")
            let crlf = maker.chance(4)
            func file(_ text: String) -> String { crlf ? text.replacingOccurrences(of: "\n", with: "\r\n") : text }
            let joined = NoteMerge.join(base: file(base.text), mine: maker.chance(2) ? mine.text : file(mine.text), theirs: file(theirs.text), body: LineMerge.join)

            func value(_ made: Made, _ key: String) -> [String] { made.blocks.filter { $0.key == key }.map(\.text) }
            func lines(_ text: String) -> Set<Substring> { Set(text.split(separator: "\n").filter { !$0.allSatisfy(\.isWhitespace) }) }
            var lost = Set<Substring>()
            /// Whose version it has to be.
            func isMine(_ b: String, _ m: String, _ t: String) -> Bool {
                if m == b || m == t { return false }
                if t != b { both += 1; lost.formUnion(lines(t).subtracting(lines(m)).subtracting(lines(b))) } else { one += 1 }
                return true
            }
            let top = isMine(base.top, mine.top, theirs.top) ? mine.top : theirs.top
            var here: [String] = [], added: [String] = []
            var keys: [String] = []
            for block in theirs.blocks + mine.blocks where !keys.contains(block.key) { keys.append(block.key) }
            let mineKeys = Set(keys.filter { isMine(value(base, $0).joined(), value(mine, $0).joined(), value(theirs, $0).joined()) })
            for (i, block) in theirs.blocks.enumerated() {
                guard mineKeys.contains(block.key) else { here.append(block.text); continue }
                let nth = theirs.blocks[..<i].count { $0.key == block.key }, all = value(mine, block.key)
                let isLast = !theirs.blocks[(i + 1)...].contains { $0.key == block.key }
                here += isLast ? Array(all.dropFirst(nth)) : all.count > nth ? [all[nth]] : []
            }
            for key in keys where mineKeys.contains(key) && value(theirs, key).isEmpty { added.append(value(mine, key).joined()) }

            var rest = LineEndings.plain(joined.text)
            #expect(!crlf || rest.replacingOccurrences(of: "\n", with: "\r\n") == joined.text)
            // What the person added is in there whole, wherever it went.
            for text in added {
                let range = try #require(rest.range(of: text, options: .literal), "round \(round)")
                #expect(rest[..<range.lowerBound].hasSuffix("\n"))
                rest.removeSubrange(range)
            }
            // Untouched there, it is the person's to the last byte.
            if theirs.text == base.text { rest = LineEndings.plain(joined.text) }
            let expected = theirs.text == base.text ? mine.text : here.isEmpty && added.isEmpty && top.isEmpty && !rest.hasPrefix("---") ? "body\n" : "---\n" + top + here.joined() + "---\nbody\n"
            try #require(rest == expected, "round \(round)\nBASE\n\(base.text)MINE\n\(mine.text)THEIRS\n\(theirs.text)GOT\n\(joined.text)")
            try #require(Set(joined.lost.map { $0[...] }) == lost, "round \(round)")
        }
        #expect(both > 1000 && one > 1000, "\(both) \(one)")
    }
}

/// How long joining takes, as processor time: the Mac may be busy.
@Suite(.serialized) struct MergeCostTests {
    static func cost(_ work: () -> Void) -> Double {
        func now() -> Double {
            var time = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
            return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
        }
        return (0..<3).map { _ in
            let start = now()
            work()
            return now() - start
        }.min()!
    }

    /// Four times the text may take six times as long; squared it is sixteen.
    static func expectLinear(_ size: Int, _ make: (Int) -> (String, String, String)) {
        func run(_ size: Int) -> Double {
            let (base, mine, theirs) = make(size)
            return cost { _ = NoteMerge.join(base: base, mine: mine, theirs: theirs, body: LineMerge.join) }
        }
        let small = run(size), large = run(size * 4)
        #expect(large < small * 7, "\(small) s, then \(large) s")
    }

    static func text(_ side: String, _ lines: Int) -> String {
        (0..<lines).map { "\(side)\($0 % 977) the \(side)\($0) of a \($0 % 13)\n" }.joined()
    }

    @Test func twoVeryDifferentTexts() {
        Self.expectLinear(2000) { (Self.text("b", $0), Self.text("m", $0), Self.text("t", $0)) }
    }

    /// Every word is in every old line, in an order that never fits, or in one
    /// line as long as the text.
    @Test func wordsThatAreEverywhere() {
        Self.expectLinear(1000) { n in
            (String(repeating: "one two three\n", count: n), "x\n", (0..<n).map { _ in "three two one\n" }.joined())
        }
        Self.expectLinear(1000) { n in
            ((0..<n).map { "w\($0) v\($0) " }.joined() + "\n", "x\n", (0..<n).map { "v\($0) w\($0)\n" }.joined())
        }
    }

    @Test(arguments: [false, true]) func everyOtherLineChanged(blanks: Bool) {
        // Mine changes one line of four and theirs another; between them are
        // lines that are all alike, or each its own.
        func text(_ n: Int, _ mine: Bool, _ theirs: Bool) -> String {
            (0..<n).map { i in
                switch i % 4 {
                case 0: "line \(i)\(mine ? " mine" : "")\n"
                case 2: "line \(i)\(theirs ? " theirs" : "")\n"
                default: blanks ? "\n" : "same \(i)\n"
                }
            }.joined()
        }
        let joined = LineMerge.join(base: text(12_000, false, false), mine: text(12_000, true, false), theirs: text(12_000, false, true))
        #expect(!joined.clash)
        #expect(joined.text == text(12_000, true, true))
        Self.expectLinear(10_000) { (text($0, false, false), text($0, true, false), text($0, false, true)) }
    }

    /// Lines the person moved a long way down stay together.
    @Test func aLongPassagePutInAboveManyEdits() {
        let base = (0..<9000).map { "line \($0)\n" }
        let mine = Self.text("new", 5000) + base.joined()
        let theirs = base.enumerated().map { $0.offset % 2 == 0 ? "changed \($0.element)" : $0.element }.joined()
        #expect(LineMerge.join(base: base.joined(), mine: mine, theirs: theirs) == (Self.text("new", 5000) + theirs, false))
    }
}
