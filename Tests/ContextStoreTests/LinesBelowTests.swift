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
