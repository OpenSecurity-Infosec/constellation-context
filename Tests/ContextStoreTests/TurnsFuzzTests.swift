@testable import ContextStore
import Foundation
import Testing

/// Random hand edits, AI edits, keeps, drops, undos and answers over three
/// notes and three turns, against a plain model of each note as ten words.
/// After every step each file must equal its model byte for byte. Seeded, so
/// a failure repeats.
@Suite struct TurnsFuzzTests {
    @Test(arguments: [11, 222, 3333, 44444, 555_555, 6_666_666, 77_777_777, 888_888_888])
    func filesAlwaysMatchTheModel(seed: UInt64) throws {
        var model = try TurnModel(seed: seed)
        for step in 0..<40 {
            try model.step()
            guard model.matches("seed \(seed), step \(step)") else { return }
        }
        try model.undoEverything()
        _ = model.matches("seed \(seed), end")
    }
}

private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        // SplitMix64.
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private struct TurnModel {
    struct Change {
        var turn: String
        var id: Int
        var path: String
        var word: Int
        var find: String
        var replace: String
        /// Set by a save: the word it replaced, and when.
        var replaced = ""
        var savedAt = 0
    }

    let bench = TurnBench()
    let paths = ["Scratch/A.md", "Scratch/B.md", "Scratch/C.md"]
    let turns = ["t-1", "t-2", "t-3"]
    var random: Seeded
    var words: [String: [String]] = [:]
    var changes: [Change] = []
    var count = 0

    init(seed: UInt64) throws {
        random = Seeded(state: seed)
        for path in paths {
            words[path] = (0..<10).map { "start\($0)x" }
            try bench.put(text(path), at: path)
        }
    }

    func text(_ path: String) -> String { (words[path] ?? []).joined(separator: " ") + "\n" }

    func matches(_ label: String) -> Bool {
        for path in paths {
            let file = try? bench.bytes(path)
            #expect(file == Data(text(path).utf8), "\(label), \(path)")
            if file != Data(text(path).utf8) { return false }
        }
        let list = bench.ws.agentTurns()
        #expect(list.damaged.isEmpty, "\(label)")
        return list.damaged.isEmpty
    }

    /// A word used nowhere before.
    mutating func fresh(_ kind: String) -> String {
        count += 1
        return "\(kind)\(count)x"
    }

    func states(_ turn: String) throws -> [Int: AgentChange.State] {
        let all = try bench.ws.agentTurn(turn)?.changes ?? []
        return Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.state) })
    }

    mutating func step() throws {
        let turn = turns.randomElement(using: &random) ?? "t-1", path = paths.randomElement(using: &random) ?? ""
        switch Int.random(in: 0..<100, using: &random) {
        case 0..<30:
            let place = Int.random(in: 0..<10, using: &random), word = fresh("hand")
            words[path]?[place] = word
            try bench.put(text(path), at: path)
        case 30..<60:
            try edit(path, turn)
        case 60..<75:
            let waiting = try states(turn).filter { $0.value == .waiting }.keys.sorted()
            guard !waiting.isEmpty else { return }
            let some = Set(waiting.filter { _ in Bool.random(using: &random) })
            try carryOut(.keep(turn: turn, changes: some.isEmpty ? nil : some), turn)
        case 75..<85:
            if try !states(turn).isEmpty { try bench.run(.drop(turn: turn)) }
        default:
            guard try !states(turn).isEmpty else { return }
            // Half the time, undo only some of the turn's notes.
            let touched = try bench.ws.agentTurn(turn)?.paths ?? []
            if Bool.random(using: &random), !touched.isEmpty {
                var subset = Set(touched.filter { _ in Bool.random(using: &random) })
                if subset.isEmpty, let first = touched.first { subset = [first] }
                try carryOut(.undo(turn: turn, paths: subset), turn)
            } else {
                try carryOut(.undo(turn: turn), turn)
            }
        }
    }

    mutating func edit(_ path: String, _ turn: String) throws {
        let chosen = (0..<10).shuffled(using: &random).prefix(Int.random(in: 1...3, using: &random))
        let new = chosen.map { Change(turn: turn, id: 0, path: path, word: $0, find: words[path]?[$0] ?? "", replace: fresh("ai")) }
        let saving: AgentEditSaving = Bool.random(using: &random) ? .hold : .rightAway
        do {
            let reply = try bench.edit(new.map { ($0.find, $0.replace) }, at: path, turn: turn, saving: saving)
            for (var change, id) in zip(new, reply.added) {
                change.id = id
                changes.append(change)
                if saving == .rightAway { save(changes.count - 1) }
            }
        } catch AgentEditError.alreadyWaiting {
            // Refused: the model stays, and the next check proves the file did.
        }
    }

    mutating func save(_ i: Int) {
        let change = changes[i]
        count += 1
        changes[i].savedAt = count
        changes[i].replaced = words[change.path]?[change.word] ?? ""
        words[change.path]?[change.word] = change.replace
    }

    /// Runs a command, brings the model along by the states that changed, and
    /// answers each conflict one way or the other.
    mutating func carryOut(_ command: TurnCommand, _ turn: String, always choice: TurnChoice? = nil) throws {
        let before = try states(turn)
        // As a screen does: with exactly what it showed.
        let report = try bench.run(command, seen: before)
        let after = try states(turn)
        let mine = changes.indices.filter { changes[$0].turn == turn }
        for i in mine where before[changes[i].id] == .waiting && after[changes[i].id] == .kept { save(i) }
        let undone = mine.filter { before[changes[$0].id] == .kept && after[changes[$0].id] == .undone }
        for i in undone.sorted(by: { changes[$0].savedAt > changes[$1].savedAt }) {
            words[changes[i].path]?[changes[i].word] = changes[i].replaced
        }
        for conflict in report.conflicts {
            #expect(conflict.current == text(conflict.path))
            if case .settle = command { Issue.record("An answer to a fresh conflict was asked again"); continue }
            try carryOut(.settle(conflict, choice ?? (Bool.random(using: &random) ? .current : .other)), turn, always: choice)
        }
    }

    mutating func undoEverything() throws {
        for turn in turns where try !states(turn).isEmpty {
            try carryOut(.undo(turn: turn), turn, always: .other)
            #expect(try bench.ws.agentTurn(turn)?.canUndo == false)
        }
    }
}
