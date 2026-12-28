@testable import ContextAI
import Foundation
import Testing

@Suite struct DropTests {
    static let lines = ["walkthrough notes, Jan 14", "1. shared password on the", "lab printer", "2. door code on a sticky note - HIGH", "3. guest network named guest-old", "password: hunter2"]
    static let request = RowSortRequest(noun: "finding", lines: lines, columns: [
        .init(key: "severity", title: "Severity", words: ["High", "Medium", "Low"]), .init(key: "status", title: "Status", words: ["Open", "Fixed"]), .init(key: "room", title: "Room"),
    ])
    private static let open = TextGuard(isPrivate: { $0.contains("SECRET") }, cover: { $0.replacingOccurrences(of: "hunter2", with: "[blacked out]") }, holdsMark: { $0.contains("[blacked out]") })

    private func answer(_ rows: [[String: Any]]) -> String { String(decoding: (try? JSONSerialization.data(withJSONObject: ["rows": rows])) ?? Data(), as: UTF8.self) }
    private func client(_ fake: FakeModel) -> ModelClient { ModelClient(apiKey: "k", transport: fake) }

    @Test func linesBecomeRowsAndGuessesSayThatTheyAre() throws {
        let rows = try #require(RowSortReply.parse("Here:\n```json\n" + answer([
            ["lines": [2, 3], "name": "Shared password on the lab printer", "values": ["severity": "medium", "status": "Open"]],
            ["lines": [4], "name": "door code on a sticky note", "values": ["severity": "High", "room": "door"]],
        ]) + "\n```", for: Self.request))
        #expect(rows.map(\.lines) == [[1, 2], [3]])
        // As the photo has it, and with the column's own spelling.
        #expect(rows[0].name == "shared password on the lab printer")
        #expect(rows[0].values == ["severity": SortedValue("Medium", isGuess: true), "status": SortedValue("Open", isGuess: true)])
        // "HIGH" stands in the line, so nobody guessed. "door" is part of the
        // name, and that it is a room is the model's idea.
        #expect(rows[1].values == ["severity": SortedValue("High", isGuess: false), "room": SortedValue("door", isGuess: true)])
    }

    /// The same word means something else in the name.
    @Test func aWordOfTheNameIsNoValueThatWasRead() throws {
        let request = RowSortRequest(noun: "finding", lines: ["Open port 8080 on the printer", "Low battery in the badge reader - low"], columns: Self.request.columns)
        let rows = try #require(RowSortReply.parse(answer([
            ["lines": [1], "name": "Open port 8080 on the printer", "values": ["status": "Open"]],
            ["lines": [2], "name": "Low battery in the badge reader", "values": ["severity": "Low"]],
        ]), for: request))
        #expect(rows[0].values == ["status": SortedValue("Open", isGuess: true)])
        #expect(rows[1].values == ["severity": SortedValue("Low", isGuess: false)])
    }

    /// Models write null for what they leave out, and numbers without quotes.
    @Test func oneOddValueDoesNotLoseTheList() throws {
        let request = RowSortRequest(noun: "finding", lines: ["Door code - 3", "Guest network", "Badge reader"], columns: [
            .init(key: "number", title: "Number"), .init(key: "severity", title: "Severity", words: ["High", "Low"]), .init(key: "seen", title: "Seen", words: ["true", "false"]),
        ])
        let reply = """
        {"rows": [{"lines": [1], "name": "Door code", "values": {"number": 3, "severity": null, "seen": true}}, {"lines": ["2"], "name": null, "values": {"severity": ["High"]}},
        "Badge reader", {"name": "Badge reader"}, {"lines": [-9223372036854775808, 1e30, null, 3], "name": 7, "values": null}]}
        """
        let rows = try #require(RowSortReply.parse(reply, for: request))
        #expect(rows.map(\.name) == ["Door code", "Guest network", "Badge reader"] && rows.map(\.lines) == [[0], [1], [2]])
        #expect(rows[0].values == ["number": SortedValue("3", isGuess: false), "seen": SortedValue("true", isGuess: true)])
        #expect(rows[1].values.isEmpty && rows[2].values.isEmpty)
    }

    @Test func nothingMadeUpGetsThrough() throws {
        let rows = try #require(RowSortReply.parse(answer([
            ["lines": [4, 99, 0, -3], "name": "Door code found by Ada", "values": ["severity": "Critical", "room": "Room 12", "owner": "Ada"]],
            ["lines": [4], "name": "door code"],
            ["lines": [5], "name": "guest"],
            ["lines": [], "name": "guest network"],
        ]), for: Self.request))
        #expect(rows.count == 2)
        #expect(rows[0].lines == [3] && rows[0].values.isEmpty)
        // A name that isn't in the photo is replaced by the line.
        #expect(rows[0].name == Self.lines[3])
        #expect(rows[1].name == "guest")
        // Part of a word is no piece of the line.
        #expect(RowSortReply.parse(answer([["lines": [5], "name": "guest net"]]), for: Self.request)?.first?.name == Self.lines[4])
        #expect(RowSortReply.parse("no list here", for: Self.request) == nil)
    }

    @Test func passwordsAreBlackedOutInWhatIsSent() async throws {
        let fake = FakeModel()
        fake.reply = answer([["lines": [6], "name": "password: hunter2"], ["lines": [5], "name": "guest network"]])
        let rows = try await RowSorter(client: client(fake), textGuard: Self.open, coverLines: { $0 }).rows(of: Self.request)
        let sent = fake.messages.map { $0["content"] ?? "" }.joined()
        #expect(sent.contains("password: [blacked out]") && !sent.contains("hunter2"))
        #expect(rows.map(\.name) == ["password: hunter2", "guest network"])
    }

    /// The lines are covered together and before they get their numbers.
    @Test func linesAreCoveredBeforeTheyAreNumbered() async throws {
        let fake = FakeModel(), request = RowSortRequest(noun: "x", lines: ["Guest wifi password", "Tr0ub4dor", "Door code"], columns: [])
        fake.reply = answer([["lines": [3], "name": "Door code"]])
        func sorter(_ cover: @escaping @Sendable ([String]) -> [String]) -> RowSorter { RowSorter(client: client(fake), textGuard: Self.open, coverLines: cover) }
        let rows = try await sorter { lines in lines.indices.map { $0 > 0 && lines[$0 - 1].hasSuffix("password") ? "[blacked out]" : lines[$0] } }.rows(of: request)
        #expect(rows.map(\.name) == ["Door code"] && fake.postCalls == 1)
        let sent = fake.messages.map { $0["content"] ?? "" }.joined()
        #expect(sent.contains("1. Guest wifi password\n2. [blacked out]\n3. Door code") && !sent.contains("Tr0ub4dor"))
        // Numbers for other lines would sort the wrong ones.
        await #expect(throws: RowSortError.noRows) { try await sorter { Array($0.dropLast()) }.rows(of: request) }
        #expect(fake.postCalls == 1)
    }

    @Test func nothingIsSentWhenItMayNotBe() async throws {
        let fake = FakeModel()
        let sorter = RowSorter(client: client(fake), textGuard: Self.open, coverLines: { $0 })
        await #expect(throws: AIActionError.privateNote) { try await sorter.rows(of: .init(noun: "x", lines: ["SECRET"], columns: [])) }
        await #expect(throws: AIActionError.clientData) { try await sorter.rows(of: Self.request, refusal: { .clientData }) }
        await #expect(throws: RowSortError.tooMuch) { try await sorter.rows(of: .init(noun: "x", lines: Array(repeating: "a", count: 201), columns: [])) }
        await #expect(throws: RowSortError.tooMuch) { try await sorter.rows(of: .init(noun: "x", lines: [], columns: [])) }
        #expect(fake.postCalls == 0)
    }

    /// It was made private while the model was thinking.
    @Test func anAnswerThatComesTooLateIsNotShown() async throws {
        let fake = FakeModel(), asked = DropCounter()
        fake.reply = answer([["lines": [2], "name": "shared"]])
        await #expect(throws: AIActionError.privateNote) {
            try await RowSorter(client: client(fake), textGuard: Self.open, coverLines: { $0 }).rows(of: Self.request, refusal: { asked.next() > 1 ? .privateNote : nil })
        }
        #expect(fake.postCalls == 1)
    }

    @Test func anEmptyAnswerIsNoList() async throws {
        for reply in ["{\"rows\": []}", "sorry", ""] {
            let fake = FakeModel()
            fake.reply = reply
            await #expect(throws: (any Error).self) { try await RowSorter(client: client(fake), textGuard: Self.open, coverLines: { $0 }).rows(of: Self.request) }
        }
    }

    // MARK: - The fix

    private static let file = "func total(_ items: [Int]) -> Int {\n    items.reduce(0, +)\n}\n\nprint(totl([1, 2]))\nlet token = \"hunter2\"\n"
    private static let fix = FixRequest(fileName: "main.swift", file: file, error: "main.swift:5:7: error: cannot find 'totl' in scope")

    private func change(_ find: String, _ replace: String, _ summary: String = "The name was misspelled.") -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: ["summary": summary, "changes": [["find": find, "replace": replace]]])) ?? Data(), as: UTF8.self)
    }

    @Test func aFixIsTheWholeFileWithOneChange() async throws {
        let fake = FakeModel()
        fake.reply = "```json\n" + change("print(totl(", "print(total(") + "\n```"
        let fix = try await Fixer(client: client(fake), textGuard: Self.open).fix(for: Self.fix)
        #expect(fix.summary == "The name was misspelled.")
        #expect(fix.fixed == Self.file.replacingOccurrences(of: "totl", with: "total"))
        let sent = fake.messages.map { $0["content"] ?? "" }.joined()
        #expect(sent.contains("cannot find 'totl'") && sent.contains("main.swift") && !sent.contains("hunter2"))
    }

    /// Whichever line ends the model writes, the file keeps its own.
    @Test func aFixFitsAFileWithWindowsLineEnds() async throws {
        let file = "{\r\n  \"host\": \"lk-1\"\r\n  \"port\": 22\r\n}\r\n", fixed = "{\r\n  \"host\": \"lk-1\",\r\n  \"port\": 22\r\n}\r\n"
        for (find, replace) in [("\"lk-1\"\n  \"port\"", "\"lk-1\",\n  \"port\""), ("\"lk-1\"\r\n  \"port\"", "\"lk-1\",\r\n  \"port\""), ("\"lk-1\"\r\n  \"port\"", "\"lk-1\",\n  \"port\""), ("\"lk-1\"", "\"lk-1\",")] {
            let fake = FakeModel()
            fake.reply = change(find, replace)
            let fix = try await Fixer(client: client(fake), textGuard: Self.open).fix(for: .init(fileName: "hosts.json", file: file, error: "SyntaxError: x"))
            #expect(Array(fix.fixed.utf8) == Array(fixed.utf8), "\(find.debugDescription)")
        }
        // More lines for one: they end as the others do.
        let fake = FakeModel()
        fake.reply = change("\"port\": 22", "\"port\": 22,\n  \"up\": true")
        let fix = try await Fixer(client: client(fake), textGuard: Self.open).fix(for: .init(fileName: "hosts.json", file: file, error: "SyntaxError: x"))
        #expect(!fix.fixed.replacingOccurrences(of: "\r\n", with: "").utf8.contains(10))
    }

    @Test func aFixThatDoesNotFitIsNone() async throws {
        for (reply, why) in [
            (change("prnt(", "print("), ""), (change("items", "all"), ""), (change("let token = \"[blacked out]\"", "x"), nil), ("I can’t tell.", ""),
            (#"{"summary": "The error is from another file.", "changes": []}"#, "The error is from another file."),
        ] as [(String, String?)] {
            let fake = FakeModel()
            fake.reply = reply
            do {
                _ = try await Fixer(client: client(fake), textGuard: Self.open).fix(for: Self.fix)
                Issue.record("a fix from \(reply)")
            } catch let error as FixError { #expect(error == .noFix(why ?? "?"), "\(reply)") } catch { #expect(error as? AIActionError == .blackedOutReply && why == nil, "\(reply)") }
        }
    }

    @Test func aFixIsNotAskedForWhenItMayNotBe() async throws {
        let fake = FakeModel(), fixer = Fixer(client: client(fake), textGuard: Self.open)
        await #expect(throws: AIActionError.privateNote) { try await fixer.fix(for: .init(fileName: "a", file: "SECRET", error: "Error: x")) }
        await #expect(throws: AIActionError.privateNote) { try await fixer.fix(for: Self.fix, refusal: { .privateNote }) }
        await #expect(throws: FixError.tooLarge) { try await fixer.fix(for: .init(fileName: "a", file: String(repeating: "a", count: 200_000), error: "Error: x")) }
        #expect(fake.postCalls == 0)
    }
}

private final class DropCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}
