@testable import ContextStore
import Foundation
import Testing

/// Changes that add lines below lines of the person's, with where each is
/// from. Their own words stay as they are, whatever they type meanwhile.
@Suite struct LinesBelowTests {
    private let path = "Scratch/Note.md"

    @discardableResult
    private func add(_ added: [(line: String, below: String, at: Int?)], _ b: TurnBench, base: String? = nil, saving: AgentEditSaving = .hold) throws -> AgentReply {
        try b.ask(.edit(AgentEditRequest(
            path: path, base: base ?? NoteVersion.of(try b.bytes()),
            changes: added.map {
                AgentReplacement(find: $0.line, replace: $0.line + "\n" + $0.below, from: [AgentSource(about: $0.below, title: "Tom, 14 minutes in", words: "Nothing before eight.")], at: $0.at)
            }, turn: "t-1", agent: "sample-ai"), saving: saving))
    }

    @Test func sourcesAreKeptAndShown() throws {
        let b = TurnBench()
        try b.put("tests after 8pm only\n")
        try add([("tests after 8pm only", "The call center is live until 8.", nil)], b)
        let turn = try #require(try b.ws.agentTurn("t-1"))
        #expect(turn.changes[0].from?.first?.title == "Tom, 14 minutes in")
        let mark = try #require(Workspace.agentMarks(for: path, in: "tests after 8pm only\n", turns: [turn]).first)
        #expect(mark.from == turn.changes[0].from)
        // A record from before has none, and can still be read.
        let old = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: b.record)) as? [String: Any])
        var next = old
        next["changes"] = (old["changes"] as? [[String: Any]])?.map { $0.filter { $0.key != "from" } }
        try JSONSerialization.data(withJSONObject: next).write(to: b.record)
        #expect(try b.ws.agentTurn("t-1")?.changes[0].from == nil)
    }

    @Test func aLineThatStandsTwiceIsNamedByItsPlace() throws {
        let b = TurnBench()
        let text = "ask Tom\nother\nask Tom\n"
        try b.put(text)
        #expect(b.refusal { try add([("ask Tom", "He sends it.", nil)], b) } == .foundSeveral(change: 0, count: 2))
        #expect(b.refusal { try add([("ask Tom", "He sends it.", 3)], b) } != nil)
        try add([("ask Tom", "He sends it.", 14)], b)
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text() == "ask Tom\nother\nask Tom\nHe sends it.\n")
    }

    @Test func aPlaceCountsOnlyInItsOwnVersion() throws {
        let b = TurnBench()
        try b.put("ask Tom\nask Tom\n")
        let version = NoteVersion.of(try b.bytes())
        try b.put("ask Tom\nask Tom\nmore\n")
        let refused = b.refusal { try add([("ask Tom", "He sends it.", 8)], b, base: version) }
        guard case .stale = refused else { Issue.record("\(String(describing: refused))"); return }
    }

    @Test func typingBehindTheLineStaysOnTheLine() throws {
        let b = TurnBench()
        try b.put("start Jan 11\nnext\n")
        try add([("start Jan 11", "Ends Jan 22.", nil)], b)
        let typed = "start Jan 11, two weeks\nnext\n"
        let turn = try #require(try b.ws.agentTurn("t-1"))
        let mark = try #require(Workspace.agentMarks(for: path, in: typed, turns: [turn]).first)
        #expect(!mark.isConflicted)
        #expect((typed as NSString).substring(with: mark.range) == "start Jan 11, two weeks")
        #expect(mark.replacement == "start Jan 11, two weeks\nEnds Jan 22.")
        try b.put(typed)
        // Something else waits on the new text, and the first one still fits.
        try b.edit([("next", "NEXT")])
        try b.run(.keep(turn: "t-1", changes: [1]))
        #expect(try b.text() == "start Jan 11, two weeks\nNEXT\n")
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text() == "start Jan 11, two weeks\nEnds Jan 22.\nNEXT\n")
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text() == typed)
    }

    @Test func aNewLineBehindTheLineComesAfterWhatIsAdded() throws {
        let b = TurnBench()
        try b.put("start Jan 11\nnext")
        try add([("start Jan 11", "Ends Jan 22.", nil), ("next", "Then this.", nil)], b)
        try b.put("start Jan 11\nbring cables\nnext week")
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text() == "start Jan 11\nEnds Jan 22.\nbring cables\nnext week\nThen this.")
    }

    @Test func windowsLineEndsStay() throws {
        let b = TurnBench()
        try b.put("start\r\nnext\r\n")
        try b.edit([("start", "start\r\nEnds.")])
        try b.put("start soon\r\nnext\r\n")
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text().utf8.elementsEqual("start soon\r\nEnds.\r\nnext\r\n".utf8))
    }

    @Test func twoLinesMadeOneAsk() throws {
        let b = TurnBench()
        try b.put("start\nnext\n")
        try add([("start", "Ends.", nil), ("next", "Then.", nil)], b)
        try b.put("startnext\n")
        let report = try b.run(.keep(turn: "t-1"))
        #expect(report.conflicts.count == 1)
        #expect(try b.text() == "startnext\n")
    }

    /// "8" that became "80" is another word than the one it was for.
    @Test func aLastWordMadeLongerAsks() throws {
        let b = TurnBench()
        try b.put("tests after 8\nnext\n")
        try add([("tests after 8", "Until then it is live.", nil)], b)
        try b.put("tests after 80\nnext\n")
        #expect(try b.run(.keep(turn: "t-1")).conflicts.count == 1)
        #expect(try b.text() == "tests after 80\nnext\n")
    }

    /// The words are all there still, whatever stands right behind the last.
    @Test(arguments: [", soon", "…", "’s boss", "'s", "–", "”", "?", "s", "に", "。", " 🙂", "🙂", "**"])
    func whatIsTypedRightBehindTheLastWordTakesNothingAway(tail: String) throws {
        let b = TurnBench()
        try b.put("start\nask Tom\nnext\n")
        try add([("ask Tom", "He does.", nil)], b)
        let typed = "start\nask Tom\(tail)\nnext\n", turn = try #require(try b.ws.agentTurn("t-1"))
        let mark = try #require(Workspace.agentMarks(for: path, in: typed, turns: [turn]).first)
        #expect(!mark.isConflicted && (typed as NSString).substring(with: mark.named) == "ask Tom")
        try b.put(typed)
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text() == "start\nask Tom\(tail)\nHe does.\nnext\n")
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text() == typed)
    }

    /// The same in front of them, and on both sides.
    @Test(arguments: ["a", "re", "é", "に", "“", "(", "1", "🙂", "👨‍👩‍👧", "load ", "- ", "**", "ask", "ask ", "ask Tom", "no\n"], ["", "s", "…", " ask Tom"])
    func whatIsTypedRightInFrontTakesNothingAway(head: String, tail: String) throws {
        let b = TurnBench()
        try b.put("start\nask Tom\nnext\n")
        try add([("ask Tom", "He does.", nil)], b)
        let typed = "start\n\(head)ask Tom\(tail)\nnext\n", turn = try #require(try b.ws.agentTurn("t-1"))
        let mark = try #require(Workspace.agentMarks(for: path, in: typed, turns: [turn]).first)
        #expect(!mark.isConflicted && (typed as NSString).substring(with: mark.named) == "ask Tom")
        try b.put(typed)
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text() == "start\n\(head)ask Tom\(tail)\nHe does.\nnext\n")
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text() == typed)
    }

    /// The line was taken out. That the next one has the same words in it makes
    /// it no line of theirs.
    @Test(arguments: ["please ask Tom now", "please ask Tom", "don’t ask Tom"])
    func theWordsOfAnotherLineAreNotTheLine(next: String) throws {
        let b = TurnBench()
        try b.put("start\nask Tom\n\(next)\nend\n")
        try add([("ask Tom", "He does.", 6)], b)
        let turn = try #require(try b.ws.agentTurn("t-1"))
        for now in ["start\n\(next)\nend\n", "start\n\(next), I say\nend\n"] {
            #expect(Workspace.agentMarks(for: path, in: now, turns: [turn]).allSatisfy { $0.isConflicted }, "\(now)")
        }
    }

    /// A few letters at a time, in any script, in front of the lines, behind
    /// them and into them. The test knows each line by its number and looks for
    /// its words by itself: an addition waits for exactly as long as they stand
    /// there in one piece, at the end of that line.
    @Test(arguments: [1, 22, 333, 4_444, 55_555, 666_666])
    func anAdditionWaitsForAsLongAsTheWordsOfItsLineStandThere(seed: UInt64) throws {
        var random = Dice(state: seed), broken = 0, seen = 0
        let own = ["tests after 8", "7 people come", "ask Tom", "電話する", "8", "naïve café", "٨ أيام", "payroll"], letters = ["a", "t", " ", "8", "1", "é", "\u{301}", "に", "話", "٣", "🙂", "-", ".", "“", "ask ", "Tom"]
        func stands(_ words: String, in line: String) -> Bool {
            let line = Array(line), words = Array(words)
            guard line.count >= words.count else { return false }
            return (0...(line.count - words.count)).contains { i in
                zip(line[i...], words).allSatisfy { Array(String($0).utf8) == Array(String($1).utf8) }
                    && !(words[0].isNumber && i > 0 && line[i - 1].isNumber) && !(words[words.count - 1].isNumber && i + words.count < line.count && line[i + words.count].isNumber)
            }
        }
        for round in 0..<20 {
            let b = TurnBench()
            var lines = own.shuffled(using: &random)
            let first = lines
            try b.put((["Call"] + lines + ["end"]).joined(separator: "\n"))
            var at = 5
            try add(lines.map { line in defer { at += line.utf8.count + 1 }; return (line, "Below \(line).", at) }, b)
            let turn = try #require(try b.ws.agentTurn("t-1"))
            for step in 0..<12 {
                let i = Int.random(in: lines.indices, using: &random), count = lines[i].count
                let place = [0, count, Int.random(in: 0...count, using: &random)].randomElement(using: &random) ?? 0
                let index = lines[i].index(lines[i].startIndex, offsetBy: place)
                if Int.random(in: 0..<4, using: &random) == 0, place < count { lines[i].remove(at: index) } else { lines[i].insert(contentsOf: letters.randomElement(using: &random) ?? "", at: index) }
                let text = (["Call"] + lines + ["end"]).joined(separator: "\n"), marks = Workspace.agentMarks(for: path, in: text, turns: [turn])
                for (n, line) in lines.enumerated() {
                    let mark = try #require(marks.first { $0.change == n }), isThere = stands(first[n], in: line)
                    #expect(mark.isConflicted == !isThere, "seed \(seed), round \(round), step \(step): “\(first[n])” in “\(line)”")
                    seen += 1
                    guard isThere, !mark.isConflicted else { broken += 1; continue }
                    #expect((text as NSString).substring(with: mark.named) == first[n] && line.hasSuffix((text as NSString).substring(with: mark.range)))
                    let end = lines[...n].reduce(4) { $0 + 1 + ($1 as NSString).length }
                    #expect(NSMaxRange(mark.range) == end, "seed \(seed), round \(round), step \(step)")
                }
            }
        }
        #expect(broken > 50 && broken < seen / 2)
    }

    @Test func aLineGoesOnUnlessItSaysAnother() {
        for (words, line) in [("8pm", "at 8pm"), ("8pm", "1 8pm"), ("ask Tom", "taskask Tom"), ("ask", "ta ask")] { #expect(Workspace.goesOn(words, in: line), "\(line)") }
        for (words, line) in [("8pm", "18pm"), ("٨", "٣٨"), ("ask Tom", "ask  Tom")] { #expect(!Workspace.goesOn(words, in: line), "\(line)") }
        #expect(Workspace.places(of: "8", in: "é 80 8, 8") == [5, 8])
        for (words, line) in [("at 8", "at 8pm"), ("at 8", "at 8.30"), ("at 8", "at 8…"), ("ask Tom", "ask Tom’s boss"), ("ask Tom", "ask Tom")] { #expect(Workspace.goesOn(words, in: line), "\(line)") }
        for (words, line) in [("at 8", "at 80"), ("ask Tom", "ask To"), ("ask Tom", "ask Tom\u{301}"), ("ask Tom", "Ask Tom"), ("ok 👍", "ok 👍\u{1F3FD}")] { #expect(!Workspace.goesOn(words, in: line), "\(line)") }
    }

    /// Cut and pasted elsewhere it is still the same line.
    @Test(arguments: [
        "Call\ntests after 8pm\nstart Jan 11\nweb app\nwho owns it\n", "Call\nstart Jan 11\ntests after 8pm\nweb app\nwho owns it\n", "Call\nstart Jan 11\nweb app\nwho owns it\ntests after 8pm\n",
        "Call\nwho owns it\nnew\nweb app\nstart Jan 11\ntests after 8pm",
    ])
    func whatIsBelowALineGoesAlongWithIt(moved: String) throws {
        let b = TurnBench()
        try b.put("Call\nstart Jan 11\nweb app\ntests after 8pm\nwho owns it\n")
        try add([("tests after 8pm", "Until eight.", nil), ("web app", "Not payroll.", nil), ("who owns it", "Tom.", nil)], b)
        try b.put(moved)
        let turn = try #require(try b.ws.agentTurn("t-1"))
        #expect(Workspace.agentMarks(for: path, in: moved, turns: [turn]).allSatisfy { !$0.isConflicted })
        try b.run(.keep(turn: "t-1", changes: [1]))
        try b.run(.keep(turn: "t-1"))
        let all = moved.replacingOccurrences(of: "tests after 8pm", with: "tests after 8pm\nUntil eight.").replacingOccurrences(of: "web app", with: "web app\nNot payroll.").replacingOccurrences(of: "who owns it", with: "who owns it\nTom.")
        #expect(try b.text() == all)
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text() == moved)
    }

    /// And when it is written on in there, in front, behind and on both sides.
    @Test(arguments: ["", "- ", "re", "に", "“"], ["", " and not on Friday", "x", "…", "に"])
    func aMovedLineMayBeWrittenOnIn(head: String, tail: String) throws {
        for ending in ["\n", "\r\n"] { try moveAndWrite(head, tail, ending) }
    }

    private func moveAndWrite(_ head: String, _ tail: String, _ ending: String) throws {
        let b = TurnBench(), lines = ["Call", "start Jan 11", "web app", "tests after 8pm", "who owns it", ""], own = "tests after 8pm"
        try b.put(lines.joined(separator: ending))
        try b.ask(.edit(AgentEditRequest(
            path: path, base: NoteVersion.of(try b.bytes()),
            changes: [(own, "Until eight."), ("web app", "Not payroll.")].map {
                AgentReplacement(find: $0.0, replace: $0.0 + ending + $0.1, from: [AgentSource(about: $0.1, title: "Tom", words: "Nothing before eight.")])
            }, turn: "t-1", agent: "sample-ai"), saving: .hold))
        for order in [["Call", own, "start Jan 11", "web app", "who owns it", ""], ["Call", "start Jan 11", "web app", "who owns it", own, ""], ["Call", "start Jan 11", "web app", "who owns it", own]] {
            let typed = order.map { $0 == own ? head + own + tail : $0 }, text = typed.joined(separator: ending), turn = try #require(try b.ws.agentTurn("t-1"))
            let marks = Workspace.agentMarks(for: path, in: text, turns: [turn])
            #expect(marks.count == 2 && marks.allSatisfy { !$0.isConflicted }, "\(text)")
            #expect(marks.contains { (text as NSString).substring(with: $0.named) == own && (text as NSString).substring(with: $0.range) == own + tail })
            try b.put(text)
            try b.run(.keep(turn: "t-1"))
            let all = typed.flatMap { $0 == head + own + tail ? [$0, "Until eight."] : $0 == "web app" ? [$0, "Not payroll."] : [$0] }
            let after = try b.text()
            #expect(after.utf8.elementsEqual(all.joined(separator: ending).utf8), "\(after)")
            try b.run(.unkeep(turn: "t-1", changes: [0, 1]))
            #expect(try b.text().utf8.elementsEqual(text.utf8))
        }
    }

    /// Short ones too, which begin the line there, behind a mark at most.
    @Test(arguments: ["budget", "ask Tom", "web app", "電話は八時", "at 8"], ["", "- ", "- [ ] ", "- [", "  ", "2. "])
    func aShortMovedLineMayBeWrittenOnIn(own: String, head: String) throws {
        let tails = ["", ", ok", " and more", ": 40", "?", "…", " for the web, says the call"] + (own == "電話は八時" ? ["にする", "半"] : [])
        for ending in ["\n", "\r\n"] {
            for tail in tails where head + tail != "" {
                let b = TurnBench(), typed = head + own + tail
                // Another line has its words too.
                let lines = ["Call", "start Jan 11", "webs", own, "who owns it, \(own)", "no Friday", ""]
                try b.put(lines.joined(separator: ending))
                try b.ask(.edit(AgentEditRequest(
                    path: path, base: NoteVersion.of(try b.bytes()),
                    changes: [AgentReplacement(
                        find: own, replace: own + ending + "From the call.", from: [AgentSource(about: "From the call.", title: "Tom", words: "Yes.")],
                        at: lines[..<3].joined(separator: ending).utf8.count + ending.utf8.count)],
                    turn: "t-1", agent: "sample-ai"), saving: .hold))
                for order in [["Call", typed, "start Jan 11", "webs", "who owns it, \(own)", "no Friday", ""], ["Call", "start Jan 11, two weeks", "webs", "who owns it, \(own), I think", "no Friday", typed]] {
                    let text = order.joined(separator: ending), marks = Workspace.agentMarks(for: path, in: text, turns: [try #require(try b.ws.agentTurn("t-1"))])
                    #expect(marks.count == 1 && marks.allSatisfy { !$0.isConflicted && (text as NSString).substring(with: $0.range) == own + tail }, "\(text)")
                    try b.put(text)
                    try b.run(.keep(turn: "t-1"))
                    let after = try b.text(), all = order.flatMap { $0 == typed ? [$0, "From the call."] : [$0] }.joined(separator: ending)
                    #expect(after.utf8.elementsEqual(all.utf8), "\(after)")
                    try b.run(.unkeep(turn: "t-1", changes: [0]))
                    #expect(try b.text().utf8.elementsEqual(text.utf8))
                }
            }
        }
    }

    /// A line that begins with the same words need not be the one that is gone.
    @Test(arguments: [
        // "web" was written on in, "web app" deleted.
        (["web app", "start", "web"], ["start", "web app, later"]),
        (["web app", "start", "the web app is down"], ["start", "web app is down"]),
        (["web app", "start", "web thing, later"], ["start", "web app, later"]),
        (["web app", "start", "web app is down"], ["start", "web app is down"]),
        // Two that may be it.
        (["web app", "start", "no Friday", "price"], ["start", "web app, ok", "no Friday", "price", "web app, no"]),
        (["web app", "start", "no Friday", "price"], ["start", "web apps", "no Friday", "price", "web app, no"]),
        // Another word.
        (["web app", "start", "no Friday", "price"], ["start", "no Friday", "price", "web apps"]),
        (["予算", "start", "no Friday", "price"], ["start", "no Friday", "price", "予算書"]),
        (["アプリ", "start", "no Friday", "price"], ["start", "no Friday", "price", "アプリケーション"]),
        (["at 8", "start", "no Friday", "price"], ["start", "no Friday", "price", "at 80"]),
        (["web app", "start", "no Friday", "price"], ["start", "no Friday", "price", "8 web app"]),
    ])
    func aLineThatOnlyBeginsTheSameAsks(was: [String], now: [String]) throws {
        for ending in ["\n", "\r\n"] {
            let b = TurnBench(), text = now.joined(separator: ending)
            try b.put(was.joined(separator: ending))
            try b.ask(.edit(AgentEditRequest(
                path: path, base: NoteVersion.of(try b.bytes()),
                changes: [AgentReplacement(find: was[0], replace: was[0] + ending + "Not payroll.", from: [AgentSource(about: "Not payroll.", title: "Tom", words: "No.")], at: 0)],
                turn: "t-1", agent: "sample-ai"), saving: .hold))
            let turn = try #require(try b.ws.agentTurn("t-1"))
            #expect(Workspace.agentMarks(for: path, in: text, turns: [turn]).map(\.isConflicted) == [true], "\(text)")
        }
    }

    /// "ask Tom" stands in another line too, and that one is there as it was.
    @Test func whatIsBelowALineIsNeverBelowAnother() throws {
        let b = TurnBench(), now = "no Friday: 40\nprice\nwho owns the box? ask Tom\nask Tom, ok"
        try b.put("no Friday\nwho owns the box? ask Tom\nprice\nask Tom")
        try add([("ask Tom", "On call.", 42)], b)
        try b.put(now)
        let marks = Workspace.agentMarks(for: path, in: now, turns: [try #require(try b.ws.agentTurn("t-1"))])
        #expect(marks.filter { !$0.isConflicted }.map { (now as NSString).substring(with: $0.range) } == ["ask Tom, ok"])
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text() == now + "\nOn call.")
    }

    /// One line went to the end of another that was written in, and both have
    /// something below. What the page shows can be kept.
    @Test func thePageShowsWhatKeepTakes() throws {
        let b = TurnBench(), now = "Call\nso start Jan 11 who owns the box? ask Tom\nweb app\nmore\n"
        try b.put("Call\nstart Jan 11\nweb app\nwho owns the box? ask Tom\nmore\n")
        try add([("start Jan 11", "Two weeks.", nil), ("who owns the box? ask Tom", "Tom does.", nil)], b)
        try b.put(now)
        let shown = Workspace.agentMarks(for: path, in: now, turns: [try #require(try b.ws.agentTurn("t-1"))]).filter { !$0.isConflicted }.map(\.change)
        #expect(shown == [0])
        #expect(try b.run(.keep(turn: "t-1", changes: Set(shown))).conflicts.isEmpty)
        #expect(try b.text() == now.replacingOccurrences(of: "ask Tom", with: "ask Tom\nTwo weeks."))
    }

    // MARK: - One of several

    /// Adds "Tom does 0.", "Tom does 1." … below lines of the note, each named by
    /// its place.
    private func fill(_ lines: [String], _ chosen: [Int], _ ending: String, _ b: TurnBench) throws {
        try b.put(lines.joined(separator: ending))
        try b.ask(.edit(AgentEditRequest(
            path: path, base: NoteVersion.of(try b.bytes()),
            changes: chosen.map { i in
                AgentReplacement(
                    find: lines[i], replace: lines[i] + ending + "Tom does \(i).", from: [AgentSource(about: "Tom does \(i).", title: "Tom", words: "Yes.")],
                    at: lines[..<i].reduce(0) { $0 + $1.utf8.count + ending.utf8.count })
            }, turn: "t-1", agent: "sample-ai"), saving: .hold))
    }

    /// The line each addition is shown at, by its change. The page has \n only,
    /// whatever the file has.
    private func shown(_ b: TurnBench) throws -> [Int: Int] {
        let page = LineEndings.plain(try b.text()), turn = try #require(try b.ws.agentTurn("t-1"))
        return Dictionary(uniqueKeysWithValues: Workspace.agentMarks(for: path, in: page, turns: [turn]).filter { !$0.isConflicted }.map { mark in
            (mark.change, (page as NSString).substring(to: NSMaxRange(mark.range)).count { $0 == "\n" })
        })
    }

    private func lines(_ b: TurnBench) throws -> [String] { LineEndings.plain(try b.text()).components(separatedBy: "\n") }

    enum Other: CaseIterable { case waits, isKept, isKeptAndTypedIn, isDropped, isTakenBack }

    /// The words of the short line are in the other one too, and both were moved
    /// and typed in. What is decided about the other one changes nothing.
    @Test(arguments: [("- ask Tom", "Tom"), ("who owns the box? ask Tom", "ask Tom"), ("- the budget", "budget"), ("予算の話", "予算")], Other.allCases)
    func anAdditionIsKeptWhereThePageShowsIt(pair: (other: String, short: String), other: Other) throws {
        for ending in ["\n", "\r\n"] {
            for isShortFirst in [false, true] {
                let b = TurnBench(), was = isShortFirst ? ["Call", pair.short, pair.other, "end"] : ["Call", pair.other, pair.short, "end"]
                try fill(was, [1, 2], ending, b)
                let short = isShortFirst ? 0 : 1, long = 1 - short, mine = pair.short + "?!", theirs = pair.other + " later"
                try b.put((isShortFirst ? ["Call", theirs, mine, "end"] : ["Call", mine, theirs, "end"]).joined(separator: ending))
                func isAtItsLine(_ when: String) throws {
                    let at = try shown(b)[short]
                    #expect(try at.map { try lines(b)[$0] } == mine, "\(when), \(ending.debugDescription)")
                }
                try isAtItsLine("at first")
                // Nothing more is known about the other one when it isn't shown.
                if try shown(b)[long] != nil {
                    switch other {
                    case .waits: break
                    case .isDropped: try b.run(.drop(turn: "t-1", changes: [long]))
                    case .isKept, .isKeptAndTypedIn, .isTakenBack:
                        try b.run(.keep(turn: "t-1", changes: [long]))
                        #expect(try lines(b).joined(separator: "\n").contains("\(theirs)\nTom does \(long + 1)."))
                        if other == .isKeptAndTypedIn { try b.hand("Tom does \(long + 1).", "Tom does it \(long + 1).") }
                        if other == .isTakenBack { try b.run(.unkeep(turn: "t-1", changes: [long])) }
                    }
                    try isAtItsLine("\(other)")
                }
                let before = try lines(b), report = try b.run(.keep(turn: "t-1", changes: [short]))
                #expect(report.conflicts.isEmpty)
                let i = try #require(before.firstIndex(of: mine))
                #expect(try b.text().utf8.elementsEqual((before[...i] + ["Tom does \(short + 1)."] + before[(i + 1)...]).joined(separator: ending).utf8), "\(other), \(ending.debugDescription)")
            }
        }
    }

    /// The short line is gone, and its words stand in the other one. The page shows
    /// nothing for it, so Keep asks, also when only this one is asked about.
    @Test(arguments: ["\n", "\r\n"], [false, true]) func whatThePageLeavesOutIsAskedAbout(ending: String, isOtherKept: Bool) throws {
        let b = TurnBench()
        try fill(["- ask Tom", "Tom", "end"], [0, 1], ending, b)
        try b.put(["Tim?!", isOtherKept ? "- ask Tom" : "- ask Tom later", "end"].joined(separator: ending))
        if isOtherKept {
            #expect(try shown(b) == [0: 1])
            try b.run(.keep(turn: "t-1", changes: [0]))
        }
        #expect(try shown(b).isEmpty)
        let before = try b.bytes()
        #expect(try b.run(.keep(turn: "t-1", changes: [1])).conflicts.count == 1)
        #expect(try b.bytes() == before)
    }

    /// The file got other line ends than the text the additions were made for.
    @Test(arguments: [("\n", "\r\n"), ("\r\n", "\n")]) func anAdditionHasTheLineEndsOfTheNote(ends: (was: String, now: String)) throws {
        let b = TurnBench()
        try fill(["Call", "ask Tom", "budget", "end"], [1, 2], ends.was, b)
        let now = ["Call", "budget, ok", "ask Tom", "end"]
        try b.put(now.joined(separator: ends.now))
        #expect(try shown(b) == [1: 1, 0: 2])
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text().utf8.elementsEqual(["Call", "budget, ok", "Tom does 2.", "ask Tom", "Tom does 1.", "end"].joined(separator: ends.now).utf8))
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text().utf8.elementsEqual(now.joined(separator: ends.now).utf8))
    }

    /// The page has no mark at the start and one kind of line end, the file has
    /// both and keeps them.
    @Test func aMarkAtTheStartAndMixedLineEndsStay() throws {
        let b = TurnBench(), now = "\u{FEFF}budget, ok\nask Tom\r\nend\n"
        try b.put("\u{FEFF}ask Tom\r\nbudget\nend\n")
        try b.ask(.edit(AgentEditRequest(
            path: path, base: NoteVersion.of(try b.bytes()),
            changes: [("ask Tom", "\r\nTom does."), ("budget", "\n40.")].map { AgentReplacement(find: $0.0, replace: $0.0 + $0.1, from: [AgentSource(about: "x", title: "Tom", words: "Yes.")]) },
            turn: "t-1", agent: "sample-ai"), saving: .hold))
        try b.put(now)
        let page = "budget, ok\nask Tom\nend\n", marks = Workspace.agentMarks(for: path, in: page, turns: [try #require(try b.ws.agentTurn("t-1"))])
        #expect(marks.map { $0.isConflicted ? "asks" : (page as NSString).substring(with: $0.range) } == ["budget, ok", "ask Tom"])
        try b.run(.keep(turn: "t-1"))
        #expect(try lines(b) == ["\u{FEFF}budget, ok", "40.", "ask Tom", "Tom does.", "end", ""])
        try b.run(.undo(turn: "t-1"))
        #expect(try b.text().utf8.elementsEqual(now.utf8))
    }

    /// Lines with the same few words come, go, move and grow, and one addition
    /// after the other is kept, dropped or taken back. Keep writes each right
    /// below the line the page shows it at, or asks and writes nothing, and the
    /// others stay at theirs.
    @Test(arguments: [5, 58, 581, 5_813, 58_132, 581_321])
    func whateverIsDecidedTheOthersStayWhereTheyAre(seed: UInt64) throws {
        var random = Dice(state: seed), kept = 0, alone = 0
        func pick(_ some: [String]) -> String { some.randomElement(using: &random) ?? "" }
        let words = ["ask Tom", "Tom", "- ask Tom", "budget", "the budget", "budget plan", "price", "- [ ] price", "8", "tests at 8", "予算", "予算の話", "web", "web app", "no Friday"]
        for round in 0..<40 {
            let b = TurnBench(), ending = pick(["\n", "\r\n"]), note = Array(words.shuffled(using: &random).prefix(Int.random(in: 2...7, using: &random)))
            let chosen = note.indices.filter { _ in Bool.random(using: &random) }
            try fill(note, chosen.isEmpty ? [0] : chosen, ending, b)
            for step in 0..<4 {
                var now = try lines(b)
                for _ in 0..<Int.random(in: 1...3, using: &random) {
                    // Of what was kept they move and change nothing, but may type in it.
                    let i = Int.random(in: now.indices, using: &random), isAdded = now[i].hasPrefix("Tom does")
                    switch Int.random(in: 0..<4, using: &random) {
                    case 0, 1: if !isAdded { let line = now.remove(at: i); now.insert(line, at: Int.random(in: 0...now.count, using: &random)) }
                    case 2: now[i] += pick([", ok", " later", "?", " with Tom", "は"])
                    default: if !isAdded { now[i] = pick(["- ", "so ", "1. "]) + now[i] }
                    }
                }
                try b.put(now.joined(separator: ending))
                let marks = try shown(b), why: Comment = "seed \(seed), round \(round), step \(step)"
                guard let one = marks.keys.sorted().randomElement(using: &random), let at = marks[one] else { continue }
                alone += 1
                let isKept = Bool.random(using: &random), added = try #require(b.ws.agentTurn("t-1")?.changes.first { $0.id == one }).replace.components(separatedBy: ending).last ?? ""
                if isKept {
                    let conflicts = try b.run(.keep(turn: "t-1", changes: [one])).conflicts
                    #expect(conflicts.isEmpty, why)
                    if conflicts.isEmpty { now.insert(added, at: at + 1); kept += 1 }
                } else {
                    try b.run(.drop(turn: "t-1", changes: [one]))
                }
                #expect(try b.text().utf8.elementsEqual(now.joined(separator: ending).utf8), why)
                let after = try shown(b)
                for (other, line) in marks where other != one { #expect(after[other] == (isKept && line > at ? line + 1 : line), why) }
            }
        }
        #expect(kept > 20 && alone > kept)
    }

    /// Nothing is read outside a text, whatever a record says about what is decided.
    @Test func aDamagedPlaceOfADecidedChangeIsNoPlace() throws {
        let b = TurnBench()
        try fill(["- ask Tom", "Tom", "end"], [0, 1], "\n", b)
        try b.run(.drop(turn: "t-1", changes: [0]))
        var record = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: b.record)) as? [String: Any])
        var changes = try #require(record["changes"] as? [[String: Any]]), spot = try #require(changes[0]["spot"] as? [String: Any])
        for (start, length) in [(-4, 9), (2, 90_000), (90_000, 3), (3, -1)] {
            (spot["start"], spot["length"]) = (start, length)
            (changes[0]["spot"], changes[0]["lines"]) = (spot, [spot])
            record["changes"] = changes
            try JSONSerialization.data(withJSONObject: record).write(to: b.record)
            try b.put("start\n- ask Tom\nTom?!\nend")
            #expect(try shown(b) == [1: 2])
        }
    }

    /// Two lines made one far from where either was: nobody knows which goes first.
    @Test func twoMovedLinesMadeOneAsk() throws {
        let b = TurnBench()
        try b.put("Call\ntests after 8pm only\nweb app and portal\nwho owns it\nmore\n")
        try add([("tests after 8pm only", "Until eight.", nil), ("web app and portal", "Not payroll.", nil)], b)
        try b.put("Call\nwho owns it\nmore\ntests after 8pm only web app and portal\n")
        #expect(try b.run(.keep(turn: "t-1")).conflicts.count == 1)
        #expect(try b.text() == "Call\nwho owns it\nmore\ntests after 8pm only web app and portal\n")
    }

    /// Twice there, or only as a part of another line, nobody knows.
    @Test(arguments: ["web app\nstart\nweb app\nmore\n", "start\nthe web app\n", "start\nweb apps\nweb\n"])
    func aLineThatMayBeAnotherAsks(moved: String) throws {
        let b = TurnBench()
        try b.put("web app\nstart\nweb\n")
        try add([("web app", "Not payroll.", nil)], b)
        let turn = try #require(try b.ws.agentTurn("t-1"))
        for mark in Workspace.agentMarks(for: path, in: moved, turns: [turn]) where !mark.isConflicted {
            // It may only be where it always was.
            #expect(mark.named.location == 0, "\(moved)")
        }
    }

    /// An AI took out the line below one, and the next. Then the person joined
    /// the two that were left, and took the turn back.
    @Test func undoAfterTwoLinesWereJoined() throws {
        let b = TurnBench()
        try b.put("start Jan 11\nstart on the 11th\nold idea\nweb app\n")
        try b.edit([("start Jan 11\nstart on the 11th", "start Jan 11"), ("old idea\n", "")])
        try b.run(.keep(turn: "t-1"))
        try b.put("start Jan 11 web app\n")
        let report = try b.run(.undo(turn: "t-1"))
        #expect(report.conflicts.count == 1)
        #expect(try b.text() == "start Jan 11 web app\n")
    }

    /// Any edits, any typing: what is to be made is always in order, and an
    /// undo right after gives the same bytes.
    @Test(arguments: [99, 7_001, 31_337, 900_001])
    func editsNeverRunIntoEachOther(seed: UInt64) {
        var random = Dice(state: seed), count = 0
        func word() -> String { count += 1; return ["ab", "cd", "efg", "日本"][count % 4] + "\(count)x" }
        func line() -> String { (0..<Int.random(in: 1...4, using: &random)).map { _ in word() }.joined(separator: " ") }
        func typed(_ text: String) -> String {
            var lines = text.components(separatedBy: "\n")
            let i = lines.indices.randomElement(using: &random) ?? 0
            switch Int.random(in: 0..<7, using: &random) {
            case 0: lines[i] += [" ", ", ", "…", ""].randomElement(using: &random)! + word()
            case 1: lines.insert(line(), at: i)
            case 2, 3: if i > 0 { lines[i - 1] += [" ", ""].randomElement(using: &random)! + lines.remove(at: i) }
            case 4: lines.remove(at: i)
            case 5: lines[i] = lines[i].split(separator: " ").dropLast().joined(separator: " ")
            default: lines[i] = lines[i].replacingOccurrences(of: " ", with: "\n")
            }
            return lines.joined(separator: "\n")
        }
        func isInOrder(_ edits: [ByteEdit]) -> Bool { zip(edits, edits.dropFirst()).allSatisfy { $0.range.upperBound <= $1.range.lowerBound } }
        for round in 0..<600 {
            let lines = (0..<Int.random(in: 2...6, using: &random)).map { _ in Int.random(in: 0..<6, using: &random) == 0 ? "" : line() }, old = Array(lines.joined(separator: "\n").utf8)
            var edits: [ByteEdit] = [], at = 0
            for (i, one) in lines.enumerated() {
                let own = Array(one.utf8), end = at + own.count
                switch Int.random(in: 0..<6, using: &random) {
                case 0, 1: if !own.isEmpty { edits.append(ByteEdit(range: at..<end, replacement: own + Array("\n\(line())".utf8), changes: [i])) }
                case 2: if end < old.count { edits.append(ByteEdit(range: at..<(end + 1), replacement: [], changes: [i])) }
                case 3: if !own.isEmpty { edits.append(ByteEdit(range: at..<end, replacement: Array(line().utf8), changes: [i])) }
                case 4: edits.append(ByteEdit(range: at..<at, replacement: Array("\(line())\n".utf8), changes: [i]))
                default: break
                }
                at = end + 1
            }
            var mine = lines.joined(separator: "\n")
            for _ in 0..<Int.random(in: 0...3, using: &random) { mine = typed(mine) }
            let new = Array(mine.utf8), plan = TextMerge.rebase(edits, from: old, to: new)
            #expect(isInOrder(plan), "seed \(seed), round \(round): keep")
            let (kept, inverse) = TextMerge.apply(plan, to: new)
            #expect(TextMerge.apply(inverse, to: kept).text == new, "seed \(seed), round \(round): undo")
            var later = String(decoding: kept, as: UTF8.self)
            for _ in 0..<Int.random(in: 1...3, using: &random) { later = typed(later) }
            #expect(isInOrder(TextMerge.rebase(inverse, from: kept, to: Array(later.utf8))), "seed \(seed), round \(round): undo after typing")
        }
    }

    /// One that begins inside another is left out, never made half.
    @Test func editsOutOfOrderAreNotMade() {
        let text = Array("start web".utf8)
        let (out, inverse) = TextMerge.apply([ByteEdit(range: 0..<9, replacement: Array("all".utf8), changes: [0]), ByteEdit(range: 5..<5, replacement: Array("!".utf8), changes: [1])], to: text)
        #expect(out == Array("all".utf8) && inverse.map(\.changes) == [[0]])
    }

    /// ⌘Z took the lines off the page, and another program saved the note in
    /// between.
    @Test(arguments: ["start", "start, soon"], ["top\n|last\n", "from outside\ntop\n|last\n", "top\n|last\nfrom outside\n", "top\n|from outside\nlast\n"])
    func aKeepTakenBackWaitsAgain(line: String, around: String) throws {
        let b = TurnBench()
        try b.put("top\nstart\nother\nlast\n")
        try add([("top", "At last.", nil), ("start", "Ends Friday.", nil)], b)
        try b.put("top\n\(line)\nother\nlast\n")
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text() == "top\nAt last.\n\(line)\nEnds Friday.\nother\nlast\n")
        let now = around.replacingOccurrences(of: "|", with: "\(line)\nother\n")
        try b.put(now)
        try b.run(.unkeep(turn: "t-1", changes: [0, 1]))
        #expect(try b.ws.agentTurn("t-1")?.changes.map(\.state) == [.waiting, .waiting])
        #expect(try b.text() == now)
        // And can be kept again.
        try b.run(.keep(turn: "t-1"))
        #expect(try b.text() == now.replacingOccurrences(of: line, with: line + "\nEnds Friday.").replacingOccurrences(of: "top", with: "top\nAt last."))
    }

    /// Lines come, go and grow at random while the additions wait. The model
    /// is a list of lines that says which are the person's, and knows nothing
    /// of bytes.
    @Test(arguments: [3, 41, 592, 6535, 89_793, 238_462, 6_433_832, 79_502_884])
    func whateverIsTypedTheAdditionsStandBelowTheirLine(seed: UInt64) throws {
        var random = Dice(state: seed)
        for round in 0..<12 {
            struct Line { var text: String, below: String? = nil }
            let b = TurnBench()
            var count = 0
            func word() -> String { count += 1; return ["alpha", "bravo", "coral", "delta", "ember"][count % 5] + "\(count)x" }
            var lines = (0..<Int.random(in: 2...8, using: &random)).map { _ in Line(text: Bool.random(using: &random) ? word() + " " + word() : word()) }
            if Bool.random(using: &random) { lines.insert(Line(text: ""), at: 1) }
            let hasEnd = Bool.random(using: &random)
            func text(_ all: [Line], added: Bool) -> String {
                all.flatMap { added ? [$0.text] + ($0.below.map { [$0] } ?? []) : [$0.text] }.joined(separator: "\n") + (hasEnd ? "\n" : "")
            }
            try b.put(text(lines, added: false))
            for i in lines.indices where !lines[i].text.isEmpty && Bool.random(using: &random) { lines[i].below = "Added \(word())." }
            let chosen = lines.filter { $0.below != nil }
            guard !chosen.isEmpty else { continue }
            try add(chosen.map { ($0.text, $0.below ?? "", nil) }, b)
            for _ in 0..<Int.random(in: 0...5, using: &random) {
                let i = lines.indices.randomElement(using: &random) ?? 0
                switch Int.random(in: 0..<4, using: &random) {
                case 0: lines[i].text += (Bool.random(using: &random) || lines[i].text.isEmpty ? " " : ", ") + word()
                case 1: lines.insert(Line(text: word()), at: i + 1)
                case 2: lines.insert(Line(text: word()), at: i)
                default: if lines[i].below == nil, lines.count > 1 { lines.remove(at: i) }
                }
                // Not always seen on disk in between.
                if Bool.random(using: &random) { try b.put(text(lines, added: false)) }
            }
            let mine = text(lines, added: false)
            try b.put(mine)
            let report = try b.run(.keep(turn: "t-1"))
            #expect(report.conflicts.isEmpty, "seed \(seed), round \(round)")
            #expect(try b.text() == text(lines, added: true), "seed \(seed), round \(round)")
            try b.run(.undo(turn: "t-1"))
            #expect(try b.text() == mine, "seed \(seed), round \(round)")
        }
    }

    /// With the same few words again and again nobody can say which line is
    /// which. Then still: every line of theirs is there, in order, and each
    /// addition is right below a line that begins with the words it was for.
    @Test(arguments: [7, 70, 701, 7012, 70_123, 701_234])
    func linesThatAreAllAlikeLoseNothing(seed: UInt64) throws {
        var random = Dice(state: seed)
        for round in 0..<20 {
            let b = TurnBench()
            var lines = (0..<Int.random(in: 2...6, using: &random)).map { _ in ["go", "go go", "ask"].randomElement(using: &random) ?? "" }
            try b.put(lines.joined(separator: "\n"))
            var at = 0, asked: [(line: String, below: String, at: Int?)] = []
            for (i, line) in lines.enumerated() {
                if Bool.random(using: &random) { asked.append((line, "Added \(i).", at)) }
                at += line.utf8.count + 1
            }
            guard !asked.isEmpty else { continue }
            try add(asked, b)
            for _ in 0..<Int.random(in: 1...3, using: &random) {
                let i = lines.indices.randomElement(using: &random) ?? 0
                switch Int.random(in: 0..<3, using: &random) {
                case 0: lines[i] += " go"
                case 1: lines.insert("go", at: i)
                default: if lines.count > 1 { lines.remove(at: i) }
                }
            }
            let mine = lines.joined(separator: "\n")
            try b.put(mine)
            let report = try b.run(.keep(turn: "t-1"))
            let after = try b.text()
            guard report.conflicts.isEmpty else {
                #expect(after == mine, "seed \(seed), round \(round)")
                continue
            }
            let now = after.components(separatedBy: "\n")
            #expect(now.filter { !$0.hasPrefix("Added") } == lines, "seed \(seed), round \(round)")
            for one in asked {
                guard let i = now.firstIndex(of: one.below), i > 0 else { Issue.record("seed \(seed), round \(round): \(one.below) is gone"); continue }
                #expect(now[i - 1].hasPrefix(one.line), "seed \(seed), round \(round)")
            }
        }
    }
}

private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}
