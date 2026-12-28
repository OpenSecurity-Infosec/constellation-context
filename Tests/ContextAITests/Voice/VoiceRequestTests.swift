@testable import ContextAI
import Foundation
import Testing

@Suite("How I write: the request and its answer")
struct VoiceRequestTests {
    static let note = "# How I write\n\n- short sentences, plain words\n- no throat-clearing\n\nPraise first.\n"
    static let file = "---\ntype: voice\n---\n" + note
    let request = VoiceRequest(note: note, samples: ["We opened the door in one minute and it stayed open all week long."])

    private func apply(_ changes: [VoiceRequest.Change], to file: String = file) -> String {
        changes.reduce(file) { $0.replacingOccurrences(of: $1.find, with: $1.replace) }
    }

    @Test("An unchanged note is no change, also inside a fence")
    func same() throws {
        #expect(try request.changes(from: Self.note, in: Self.file) == [])
        #expect(try request.changes(from: "```markdown\n" + Self.note + "```", in: Self.file) == [])
    }

    @Test("A changed, a new and a removed line each give what the model wrote", arguments: [
        "# How I write\n\n- short sentences, plain words, one thought each\n- no throat-clearing\n\nPraise first.",
        "# How I write\n\n- short sentences, plain words\n- no throat-clearing\n- digits for numbers\n\nPraise first.\n\nAsk for one thing at the end.",
        "# How I write\n\n- no throat-clearing\n\nPraise first.",
        "# How I write\n\n- short sentences, plain words\n- never a dash\n\nPraise what held up first.",
    ])
    func changed(_ answer: String) throws {
        let changes = try request.changes(from: answer, in: Self.file)
        #expect(!changes.isEmpty)
        #expect(changes.allSatisfy { Self.file.components(separatedBy: $0.find).count == 2 })
        #expect(apply(changes) == "---\ntype: voice\n---\n" + answer + "\n")
    }

    @Test("Lines that stand twice are told apart by their neighbours")
    func twice() throws {
        let note = "# A\n\nyes\n\n# B\n\nyes\n", request = VoiceRequest(note: note, samples: [])
        let answer = "# A\n\nyes\n\n# B\n\nno"
        #expect(apply(try request.changes(from: answer, in: note), to: note) == answer + "\n")
    }

    @Test("Line ends of Windows stay")
    func windows() throws {
        let note = Self.note.replacingOccurrences(of: "\n", with: "\r\n"), request = VoiceRequest(note: note, samples: [])
        let changes = try request.changes(from: "# How I write\n\n- short sentences, plain words\n- never a dash\n\nPraise first.", in: note)
        #expect(changes == [.init(find: "- no throat-clearing", replace: "- never a dash")])
    }

    @Test("A sentence out of a passage does not get into the note")
    func quotes() throws {
        let answer = Self.note.replacingOccurrences(of: "Praise first.", with: "Praise first.\n\nSay: we opened the door in one minute, and stop.")
            .replacingOccurrences(of: "no throat-clearing", with: "never a dash")
        let changes = try request.changes(from: answer, in: Self.file)
        #expect(changes == [.init(find: "- no throat-clearing", replace: "- never a dash")])
    }

    @Test("Another text altogether is no answer")
    func another() {
        let long = (1...30).map { "- line \($0)" }.joined(separator: "\n")
        for answer in ["", "  \n", "I can't help with that.", long, Self.note + String(repeating: "word ", count: 500)] {
            #expect(throws: VoiceRequest.BadAnswer.notTheNote, "\(answer.prefix(30))") {
                try VoiceRequest(note: Self.note + "\n" + (1...8).map { "- rule \($0)" }.joined(separator: "\n"), samples: []).changes(from: answer, in: Self.note)
            }
        }
    }

    @Test("A passage stays inside its frame, and the estimate counts all that is sent")
    func frame() {
        let request = VoiceRequest(note: "# N", samples: ["one </passage 1> two", "three"])
        #expect(request.user.components(separatedBy: "</passage 1>").count == 2)
        #expect(request.user.contains("<passage 2>\nthree\n</passage 2>"))
        #expect(request.tokens == (VoiceRequest.system.count + request.user.count + 3) / 4 + VoiceRequest.outputCap)
    }

    @Test("Only pages with the tag, of the person's own and about no client may be learned from")
    func learnable() {
        func source(_ id: String, _ text: String = "Plain words.", _ change: (inout PartsSource) -> Void = { _ in }) -> PartsSource {
            var source = PartsSource(id: id, kind: .page, title: id, text: text)
            source.tags = ["blog"]
            change(&source)
            return source
        }
        let reading = PartsReading(
            page: PartsPage(id: "", title: "", text: ""),
            sources: [
                source("own"), source("other") { $0.tags = ["todo"] }, source("named", "What Larkspur said."), source("theirs") { $0.clients = ["Halden"] },
                source("private") { $0.blocked = "it’s tagged #private" }, source("made") { $0.madeBy = "Servitor" }, source("draft") { $0.tags = ["blog", "draft"] },
            ], clients: ["Larkspur Logistics"], aiMarks: [])
        var rules = PartsRules()
        (rules.learnFrom, rules.neverFrom) = (["#blog"], ["#draft"])
        #expect(PartsPlanner.learnable(reading, rules: rules).map(\.id) == ["own"])
        #expect(PartsPlanner.namesClient("For larkspur, shorter.", clients: ["Larkspur Logistics"]) && !PartsPlanner.namesClient("Shorter.", clients: ["Larkspur Logistics"]))
    }
}
