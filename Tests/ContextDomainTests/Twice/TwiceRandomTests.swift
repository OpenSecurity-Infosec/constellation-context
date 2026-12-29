@testable import ContextDomain
import Foundation
import Testing

/// Numbers that are the same each time, so a failure can be run again.
struct TwiceDice: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: Int) { state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
}

/// The person's changes on a page of random lines. What each line should say
/// afterwards is written down here line by line as the page is made up; none
/// of it is asked from the product.
@Suite struct TwiceRandomTests {
    private struct Made {
        /// What the line says, and what the person would make of it. Nil: they
        /// would leave it alone.
        var line: String
        var wanted: String?
    }

    private static let names = ["Priya", "Tom", "Ada", "Sam", "Dana", "Jun", "Zoë", "Øyvind"]
    private static let things = ["kickoff", "access", "retest", "script", "budget", "badge"]

    private static func word(_ dice: inout TwiceDice) -> String { things.randomElement(using: &dice)! }

    /// One line for each kind of change, and lines that must be left alone.
    private static func line(_ kind: Int, _ dice: inout TwiceDice) -> Made {
        let name = names.randomElement(using: &dice)!, thing = word(&dice), other = word(&dice)
        let roll = Int.random(in: 0..<10, using: &dice)
        switch kind {
        case 0:
            switch roll {
            case 0...5: return Made(line: "\(name) told the client of \(thing)", wanted: "\(name) told the customer of \(thing)")
            case 6: return Made(line: "all clients want \(thing)")
            case 7: return Made(line: "the `client` in code, \(name)")
            case 8: return Made(line: "Client \(thing)")
            default: return Made(line: "\(thing) by \(name)")
            }
        case 1:
            let month = Int.random(in: 1...12, using: &dice), day = Int.random(in: 1...28, using: &dice)
            let long = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"][month - 1]
            switch roll {
            case 0...6: return Made(line: "\(month)/\(day) \(thing) with \(name)", wanted: "\(long) \(day) \(thing) with \(name)")
            case 7: return Made(line: "docs/\(month)/\(day) \(thing)")
            case 8: return Made(line: "\(thing) 13/\(day + 12) \(name)")
            default: return Made(line: "\(thing) at \(day):30")
            }
        case 2:
            switch roll {
            case 0...6: return Made(line: "- \(thing): \(name) and \(other)", wanted: "- **\(thing)** \(name) and \(other)")
            case 7: return Made(line: "- \(thing) \(name)")
            case 8: return Made(line: "\(thing) \(name)")
            default: return Made(line: "- **\(thing)** \(name)")
            }
        default:
            let day = Int.random(in: 1...28, using: &dice), low = name.lowercased()
            switch roll {
            case 0...6: return Made(line: "call \(low) dec \(day) \(thing)", wanted: "Dec \(day), \(name), \(thing)")
            case 7: return Made(line: "call \(low) or tom dec \(day) \(thing)")
            case 8: return Made(line: "\(thing) \(low)")
            default: return Made(line: "Dec \(day), \(name), \(thing)")
            }
        }
    }

    @Test(arguments: 0..<600) func onlyWhatThePersonWouldDoIsOffered(seed: Int) throws {
        var dice = TwiceDice(seed + 1)
        let kind = seed % 4
        let made = (0..<Int.random(in: 4...25, using: &dice)).map { _ in Self.line(kind, &dice) }
        // The person does two of them, or three, in any order.
        let open = made.indices.filter { made[$0].wanted != nil }.shuffled(using: &dice)
        let mine = Array(open.prefix(Int.random(in: 1...3, using: &dice)))
        var lines = made.map(\.line)
        for index in mine { lines[index] = try #require(made[index].wanted) }
        func start(_ index: Int) -> Int { lines[..<index].reduce(0) { $0 + $1.utf16.count + 1 } }
        let page = lines.joined(separator: "\n")
        let changes = mine.reversed().map { LineChange(start: start($0), before: made[$0].line, after: lines[$0]) }
        let offer = Twice.rules(in: changes).lazy.compactMap { Twice.offer($0, after: changes, in: page) }.first
        guard let offer else {
            // It may keep quiet, but not when the same word was changed twice.
            #expect(mine.count < 2 || open.count - mine.count < 2 || kind != 0, "seed \(seed): \(page)")
            return
        }
        #expect(mine.count >= 2)
        let text = NSMutableString(string: page)
        for place in offer.places.reversed() {
            #expect((page as NSString).substring(with: place.range) == place.old)
            text.replaceCharacters(in: place.range, with: place.new)
        }
        let after = (text as String).components(separatedBy: "\n")
        #expect(after.count == lines.count)
        for (index, line) in after.enumerated() where line != lines[index] {
            #expect(line == made[index].wanted && !mine.contains(index), "seed \(seed): \(lines[index]) became \(line)")
        }
        // Every place is one of the open ones, once, and in order.
        #expect(offer.places.count <= open.count - mine.count)
        let all = (offer.done.map(\.range) + offer.places.map(\.range) + offer.unsure.map(\.range)).sorted { $0.location < $1.location }
        #expect(zip(all, all.dropFirst()).allSatisfy { NSMaxRange($0) <= $1.location })
    }

    /// Lines of every kind between those of the person: tasks, numbers,
    /// quotes, links, code. A yes gives each line what is written down here,
    /// or leaves it; what stands before the words, and every link, is as it was.
    @Test(arguments: 0..<400) func headsAndLinksComeOutWhole(seed: Int) throws {
        var dice = TwiceDice(seed + 5_000)
        let heads = ["- ", "- ", "- ", "* ", "", "", "1. ", "12) ", "- [ ] ", "- [x] ", "> ", "> - ", "  - ", "\t- "]
        let whole = ["[[Plan: Q3]]", "[docs: setup](https://a.example/x)", "`port: 80`", "![shot: one](a.png)", "https://a.example/b:c", "(once: more)"]
        let shapes: [(String, String) -> String] = [{ "**\($0)** \($1)" }, { "\($1) (\($0))" }, { "\($0) \u{2013} \($1)" }]
        let shape = shapes[seed % shapes.count], mineHead = seed % 2 == 0 ? "- " : ""
        struct Row { var head: String, words: String, wanted: String?, link: String? }
        var rows: [Row] = (0..<Int.random(in: 6...20, using: &dice)).map { _ in
            let head = heads.randomElement(using: &dice)!, key = Self.word(&dice), name = Self.names.randomElement(using: &dice)!, link = whole.randomElement(using: &dice)!
            switch Int.random(in: 0..<8, using: &dice) {
            case 0: return Row(head: head, words: "\(link) \(name)", wanted: nil, link: link)
            case 1: return Row(head: head, words: "\(key): see \(link)", wanted: shape(key, "see \(link)"), link: link)
            case 2: return Row(head: head, words: "\(key) \(link)", wanted: nil, link: link)
            case 3: return Row(head: head, words: "\(key) \(name)", wanted: nil, link: nil)
            default: return Row(head: head, words: "\(key): \(name)", wanted: shape(key, name), link: nil)
            }
        }
        let two = Self.things.shuffled(using: &dice).prefix(2), who = Self.names.shuffled(using: &dice).prefix(2)
        for (key, name) in zip(two, who) { rows.insert(Row(head: mineHead, words: "\(key): \(name)", wanted: shape(key, name), link: nil), at: Int.random(in: 0...rows.count, using: &dice)) }
        let mine = zip(two, who).map { key, name in rows.lastIndex { $0.head == mineHead && $0.words == "\(key): \(name)" }! }
        var lines = rows.map { $0.head + $0.words }
        let before = lines
        for index in mine { lines[index] = rows[index].head + rows[index].wanted! }
        let page = lines.joined(separator: "\n")
        let changes = mine.reversed().map { index in LineChange(start: lines[..<index].reduce(0) { $0 + $1.utf16.count + 1 }, before: before[index], after: lines[index]) }
        guard let offer = Twice.rules(in: changes).lazy.compactMap({ Twice.offer($0, after: changes, in: page) }).first else { return }
        let text = NSMutableString(string: page)
        for place in offer.places.reversed() { text.replaceCharacters(in: place.range, with: place.new) }
        let after = (text as String).components(separatedBy: "\n")
        #expect(after.count == lines.count)
        for (index, line) in after.enumerated() where line != lines[index] {
            let row = rows[index]
            #expect(line.hasPrefix(row.head) && row.wanted.map { line == row.head + $0 } == true && row.link.map(line.contains) != false, "seed \(seed): \(lines[index]) became \(line)")
            // A task or a number is not what the person changed.
            #expect(row.head.contains("[") == false && row.head.first?.isNumber != true && row.head.contains(">") == false && row.head.isEmpty == mineHead.isEmpty, "seed \(seed): \(lines[index])")
        }
    }

    @Test func thoseAreSeldomQuietToo() throws {
        // The test above says nothing when nothing is offered.
        let page = "- a one: Tom\n- b two: Ada\n- c three: Sam\n- [ ] d four: Jun\n- e five: see [[Plan: Q3]]"
        for (one, two) in [("- **a one** Tom", "- **b two** Ada"), ("- Tom (a one)", "- Ada (b two)"), ("- a one \u{2013} Tom", "- b two \u{2013} Ada")] {
            var sheet = TwiceSheet(page)
            sheet.change("- a one: Tom", one)
            sheet.change("- b two: Ada", two)
            #expect(sheet.offer?.places.count == 2)
        }
    }

    /// The quiet cases above are few: most of the time there is an offer, and
    /// it has every place.
    @Test func itIsSeldomQuiet() throws {
        for kind in 0..<4 {
            var offers = 0, chances = 0, missed = 0
            for seed in 0..<200 {
                var dice = TwiceDice(seed * 7 + 3)
                let made = (0..<14).map { _ in Self.line(kind, &dice) }, open = made.indices.filter { made[$0].wanted != nil }
                guard open.count >= 5 else { continue }
                var lines = made.map(\.line)
                for index in open.prefix(2) { lines[index] = try #require(made[index].wanted) }
                let page = lines.joined(separator: "\n")
                let changes = open.prefix(2).reversed().map { index in LineChange(start: lines[..<index].reduce(0) { $0 + $1.utf16.count + 1 }, before: made[index].line, after: lines[index]) }
                chances += 1
                guard let offer = Twice.rules(in: changes).lazy.compactMap({ Twice.offer($0, after: changes, in: page) }).first else { continue }
                offers += 1
                missed += open.count - 2 - offer.places.count
            }
            print("TWICE kind \(kind): \(offers) of \(chances), \(missed) places left out")
            #expect(offers * 10 >= chances * 6, "kind \(kind): \(offers) of \(chances)")
        }
    }

    // MARK: - The history

    /// Random edits by everybody. The oracle keeps the page as a list of
    /// lines, each a thing of its own that knows who touched it.
    @Test(arguments: 0..<300) func theHistoryKnowsWhatEachLineSaid(seed: Int) throws {
        final class Line {
            var text: [UInt16]
            /// What it said when the person came, and when they last changed it.
            var before: [UInt16]?, at = 0
            init(_ text: [UInt16]) { self.text = text }
        }
        var dice = TwiceDice(seed + 11), clock = 0
        var lines = (0..<6).map { Line(Array("line \($0) with Zoë 👍🏽 words".utf16)) }
        var history = HandHistory()
        let letters = Array("ab c😀é".utf16)
        for _ in 0..<60 {
            clock += 1
            let index = Int.random(in: 0..<lines.count, using: &dice), line = lines[index]
            let start = lines[..<index].reduce(0) { $0 + $1.text.count + 1 }
            // Never half a sign: the editor doesn't cut those either.
            func whole(_ at: Int, in units: [UInt16]) -> Int { at < units.count && UTF16.isTrailSurrogate(units[at]) ? at - 1 : at }
            let from = whole(Int.random(in: 0...line.text.count, using: &dice), in: line.text)
            let length = whole(min(line.text.count, from + Int.random(in: 0...4, using: &dice)), in: line.text) - from
            let source: HandHistory.Source = [.hand, .hand, .hand, .other, .step].randomElement(using: &dice)!
            var edit = HandEdit(at: start + from, old: Array(line.text[from..<from + length]), new: [])
            switch Int.random(in: 0..<10, using: &dice) {
            case 0:
                // A line break in the middle of it, or at an edge.
                edit = HandEdit(at: start + from, old: [], new: [0x0A])
                let rest = Line(Array(line.text[from...]))
                if from == 0 {
                    lines.insert(Line([]), at: index)
                } else if from == line.text.count {
                    lines.insert(rest, at: index + 1)
                } else {
                    line.text = Array(line.text[..<from])
                    line.before = nil
                    lines.insert(rest, at: index + 1)
                }
            case 1 where index + 1 < lines.count:
                // Joined with the next one.
                edit = HandEdit(at: start + line.text.count, old: [0x0A], new: [])
                line.text += lines[index + 1].text
                line.before = nil
                lines.remove(at: index + 1)
            case 2:
                // A whole line above it.
                edit = HandEdit(at: start, old: [], new: letters + [0x0A])
                lines.insert(Line(letters), at: index)
            default:
                edit.new = Array(letters.prefix(whole(Int.random(in: 0...letters.count, using: &dice), in: letters)))
                guard edit.old != edit.new else { continue }
                let was = line.text
                line.text.replaceSubrange(from..<from + length, with: edit.new)
                switch source {
                case .hand:
                    if line.before == nil, was.contains(where: { $0 != 0x20 }) { line.before = was }
                    if line.before != nil { line.at = clock }
                case .other: line.before = nil
                case .step: if line.before == line.text { line.before = nil }
                }
            }
            let page = lines.map { String(decoding: $0.text, as: UTF16.self) }.joined(separator: "\n") as NSString
            history.follow([edit], by: source, in: page)
            let known = lines.filter { $0.before != nil }.sorted { $0.at > $1.at }
            let wanted: [(Int, [UInt16], [UInt16])] = known.first.map { $0.before == $0.text } ?? true ? [] : known.filter { $0.before != $0.text }.map { line in
                (lines[..<lines.firstIndex { $0 === line }!].reduce(0) { $0 + $1.text.count + 1 }, line.before!, line.text)
            }
            let found = history.changes(in: page)
            #expect(found.map(\.start) == wanted.map(\.0) && found.map(\.before) == wanted.map(\.1) && found.map(\.after) == wanted.map(\.2), "seed \(seed), step \(clock)")
        }
    }

    @Test func theHistoryIsSmall() {
        var history = HandHistory()
        let page = (0..<200).map { "line \($0)" }.joined(separator: "\n") as NSString
        for number in 0..<200 {
            let line = page.range(of: "line \(number)")
            history.follow([HandEdit(at: line.location, old: Array("x".utf16), new: Array("l".utf16))], by: .hand, in: page)
        }
        #expect(history.count == HandHistory.most)
        history.forget()
        #expect(history.isEmpty && history.changes(in: page).isEmpty)
        // A very long line is not kept.
        let long = String(repeating: "word ", count: 1_000) as NSString
        history.follow([HandEdit(at: 0, old: [], new: Array("w".utf16))], by: .hand, in: long)
        #expect(history.isEmpty)
    }

    /// A long page, in processor time: no line of it is looked through twice.
    @Test func aLongPageTakesNoTime() throws {
        var lines = (0..<12_000).map { "line \($0) for the client, with `code`, a [link](https://example.com/\($0)) and 3/\($0 % 28 + 1)" }
        let before = Array(lines[..<2])
        for index in 0..<2 { lines[index] = lines[index].replacingOccurrences(of: "client", with: "customer") }
        let page = lines.joined(separator: "\n")
        let changes = [1, 0].map { LineChange(start: $0 == 0 ? 0 : lines[0].utf16.count + 1, before: before[$0], after: lines[$0]) }
        let short = TwicePage(lines[..<1_200].joined(separator: "\n"))
        func time(_ page: TwicePage) -> Double {
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            _ = Twice.rules(in: changes).compactMap { Twice.offer($0, after: changes, in: page) }
            return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6
        }
        let one = time(short), ten = time(TwicePage(page))
        print("TWICE \(Int(one)) ms for 1,200 lines, \(Int(ten)) ms for 12,000")
        #expect(ten < one * 40 + 50)
    }
}
