@testable import ContextAutomation
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import os
import Testing

/// The person hands lines over in a made-up vault; AIs connect with a name.
private final class Table {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("handed-\(UUID().uuidString)")
    let settings: URL
    let workspace: Workspace
    let note: UUID

    init(_ text: String = "- [ ] Find a venue\n- [ ] Call the bank\n") throws {
        settings = root.appendingPathComponent(".context/test-settings.json")
        workspace = Workspace(vault: BaseVault(root: root))
        guard case .note(let id) = try workspace.apply(.createNote(.scratch, text: text)) else { throw WorkspaceError.noSuchNote }
        note = id
        workspace.flushAll()
        try allow("writes")
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    var file: URL { workspace.store(for: .scratch).fileURL(id: note) ?? root }
    func text() throws -> String { String(decoding: try Data(contentsOf: file), as: UTF8.self) }
    func put(_ text: String) throws { try Data(text.utf8).write(to: file, options: .atomic) }

    func allow(_ level: String, trusted: Bool = true) throws {
        try Data("{\"ais\": {\"known\": {\"helper\": {\"may\": \"\(level)\"}}, \"trustedEditsSaveRightAway\": \(trusted)}}".utf8).write(to: settings)
    }

    func hand(_ line: Int = 0, to agent: String = "helper", plan: Bool = false, drafts: Bool = false) throws {
        let words = try text().components(separatedBy: "\n")[line]
        try workspace.apply(.handedLine(.hand(.scratch, note: note, line: line, text: words, to: agent, at: Date(), plan: plan, drafts: drafts)))
    }

    /// Its own process, as far as one test can: a new workspace each time.
    func ai(_ name: String? = "helper", wait: HandedLineTools.Wait? = nil, afterHash: (@Sendable (URL) throws -> Void)? = nil) async throws -> Automation {
        var take = TakeTool(), report = ReportTool()
        if let wait { take.waitForSave = wait; report.waitForSave = wait }
        report.afterHash = afterHash
        let api = Automation(vault: BaseVault(root: root), tools: ToolRegistry([take, report]), openLink: { _ in },
                             indexURL: root.appendingPathComponent(".context/none.sqlite"), levels: AILevels(settingsURL: settings))
        let info: JSONValue = .object(name.map { ["clientInfo": .object(["name": .string($0), "version": .string("1")])] } ?? [:])
        _ = await MCP.respond(try JSONEncoder().encode(JSONValue.object([
            "jsonrpc": .string("2.0"), "id": .integer(0), "method": .string("initialize"), "params": info,
        ])), automation: api)
        return api
    }
}

private extension Automation {
    func draft(_ key: String = "draft") async throws -> CheckedReply {
        try await registry.call("take", arguments: ["key": .string(key), "plan": .bool(true), "drafts": .bool(true)], context: toolContext)
    }

    func plan(_ key: String = "review") async throws -> CheckedReply {
        try await registry.call("take", arguments: ["key": .string(key), "plan": .bool(true)], context: toolContext)
    }

    func review(_ step: CheckedReply, key: String = "review1") async throws -> CheckedReply {
        try await ask("report", ["line": try #require(step["line"]), "key": key, "step": try #require(step["step"]),
                                 "text": "Reviewed", "status": "working"])
    }

    func ask(_ tool: String, _ arguments: [String: String]) async throws -> CheckedReply {
        try await registry.call(tool, arguments: arguments.mapValues(JSONValue.string), context: toolContext)
    }

    func take(_ key: String = "k") async throws -> String? { try await ask("take", ["key": key])["line"] }

    func report(_ line: String, _ text: String = "Yes", _ status: String = "done", key: String = "r") async throws -> CheckedReply {
        try await ask("report", ["line": line, "key": key, "status": status, "text": text])
    }
}

private extension CheckedReply {
    subscript(_ key: String) -> String? { structuredContent?.objectValue?[key]?.stringValue }
}

@Suite struct HandedLineToolTests {
    @Test func draftsNeedTheirOwnHandoffAndOnlyWriteTheCurrentStep() async throws {
        let text = "- [ ] Plan: Venue\n  - [ ] Draft: Welcome\n  - [ ] Draft: Price\n  - [ ] Draft: Access\n  - [ ] Send invitation\n"
        let review = try Table(text)
        try review.hand(plan: true)
        #expect(try await review.ai().draft()["line"] == nil)
        let t = try Table(text)
        try t.hand(plan: true, drafts: true)
        #expect(try await t.ai().take() == nil)
        #expect(try await t.ai().plan()["line"] == nil)
        let first = try await t.ai().draft()
        let line = try #require(first["line"])
        #expect(first["stepText"] == "Draft: Welcome" && first.structuredContent?.objectValue?["drafts"] == .bool(true))
        try t.hand(plan: true)
        #expect(try await t.ai().plan()["line"] == nil)
        try t.put(text.replacingOccurrences(of: "Draft: Price", with: "~~Draft: Price~~"))
        let reply = ["line": line, "key": "first", "step": try #require(first["step"]), "status": "working", "text": "Welcome to the hall."]
        for _ in 0..<2 { #expect(try await t.ai().ask("report", reply)["state"] == "saved") }
        let saved = try t.text()
        #expect(saved.components(separatedBy: "(draft): Welcome to the hall.").count == 2)
        let next = try await t.ai().draft()
        #expect(next["stepText"] == "Draft: Access")
        try t.put(saved.replacingOccurrences(of: "Draft: Access", with: "! Ask first"))
        #expect(try await t.ai().review(next).isError)
        #expect(try await t.ai().draft().isError)
        try t.put(saved.replacingOccurrences(of: "[ ] Draft: Access", with: "[x] Draft: Access"))
        let stopped = try await t.ai().draft()
        #expect(stopped.isError && !stopped.plainText.contains("Send invitation"))
        #expect(try await t.ai().report(line, "Stopped", "stopped").isError)
        #expect(try await t.ai().report(line).isError)
        try t.put(saved.replacingOccurrences(of: "[ ] Draft: Access", with: "[x] Draft: Access").replacingOccurrences(of: "[ ] Send", with: "[x] Send"))
        #expect(try await t.ai().draft().structuredContent?.objectValue?["step"] == .null)
        #expect(try await t.ai().report(line)["state"] == "saved")
    }

    @Test func draftSuggestionsWaitForAcceptance() async throws {
        let text = "- [ ] Plan: Hall\n  - [ ] Draft: Directions\n  - [ ] Draft: Welcome\n"
        let t = try Table(text)
        try t.hand(plan: true, drafts: true)
        try t.allow("reads")
        let step = try await t.ai().draft()
        #expect(step["reports"] == "refused")
        #expect(try await t.ai().review(step).isError)
        try t.allow("suggests")
        #expect(try await t.ai().review(step)["state"] == "waiting")
        #expect(try await t.ai().draft().isError)
        #expect(try t.text() == text)
    }

    @Test func reviewRereadsTheListAndSkipsCrossedOutSteps() async throws {
        let title = "- [ ] Plan: Venue\n"
        let t = try Table(title + "  - [ ] Capacity\n  - [ ] Cost\n  - [ ] Address\n- [ ] Unrelated\n")
        try t.hand(plan: true)
        #expect(try await t.ai().take() == nil)
        let first = try await t.ai().plan()
        #expect(first["stepText"] == "Capacity")
        #expect(!first.plainText.contains("Cost"))
        let line = try #require(first["line"])
        try t.put(title + "  - [ ] Capacity\n  - [ ] ~~Cost~~\n  - [x] Date\n  - [ ] Access\n  - [ ] Address\n- [ ] Unrelated\n")
        #expect(try await t.ai().review(first)["state"] == "saved")
        #expect(try await t.ai().review(first)["state"] == "saved")
        let second = try await t.ai().plan()
        #expect(second["line"] == line && second["stepText"] == "Access")
        #expect(try await t.ai().report(line).isError)
        try t.put(try t.text().replacingOccurrences(of: "[ ] Access", with: "[x] Access"))
        #expect(try await t.ai().review(second, key: "stale").isError)
        let last = try await t.ai().plan()
        #expect(last["stepText"] == "Address")
        #expect(try await t.ai().review(last, key: "review2")["state"] == "saved")
        let end = try await t.ai().plan()
        #expect(end["line"] == line && end.structuredContent?.objectValue?["step"] == .null)
        #expect(try await t.ai().report(line)["state"] == "saved")
        #expect(try t.text().components(separatedBy: "Reviewed").count == 3)
        #expect(try t.text().hasPrefix(title))
    }

    @Test func unsavedChangesBlockOnlyTheirPlanAndRetryChecksPermissionsAgain() async throws {
        let text = "- [ ] Plan: Venue\n  - [ ] Capacity\n  - [ ] Price\n  - [ ] Access\n"
        let t = try Table(text)
        try t.hand(plan: true)
        let first = try await t.ai().plan()
        try #require(first["stepText"] == "Capacity")
        try t.workspace.apply(.renameNote(.scratch, id: t.note, name: "Moved"))
        try t.workspace.apply(.stageText(.scratch, id: t.note, text: text.replacingOccurrences(of: "Price", with: "~~Price~~")))
        for reply in [try await t.ai().plan(), try await t.ai().review(first)] {
            #expect(reply.isError && reply.plainText.contains("busy"))
            #expect(reply["stepText"] == nil && !reply.plainText.contains("Venue"))
        }
        #expect(try t.text() == text)
        try t.allow("reads")
        t.workspace.flushAll()
        #expect(try await t.ai().review(first).isError)
        #expect(try !t.text().contains("Reviewed"))
        try t.allow("writes")
        guard case .note(let other) = try t.workspace.apply(.createNote(.scratch, text: "Elsewhere")) else {
            Issue.record("No second note"); return
        }
        try t.workspace.apply(.stageText(.scratch, id: other, text: "Still typing"))
        #expect(try await t.ai().review(first)["state"] == "saved")
        let next = try await t.ai().plan()
        #expect(next["stepText"] == "Access" && next["line"] == first["line"])
        #expect(next["path"]?.hasSuffix("Moved.md") == true)
        #expect(t.workspace.store(for: .scratch).isUnsaved(id: other))
        try t.workspace.apply(.stageText(.scratch, id: t.note, text: "#private\n" + (try t.text())))
        #expect(try await t.ai().review(first)["state"] == "saved")
        t.workspace.flushAll()
        #expect(try await t.ai().plan()["line"] == nil)
        #expect(try await t.ai().review(next, key: "last").isError)
    }

    @Test(arguments: [false, true])
    func retryAfterSavingStaysOnTheSamePlan(tickParent: Bool) async throws {
        let text = "- [ ] Plan: Venue\n  - [ ] Capacity\n  - [ ] Price\n"
        let t = try Table(text)
        try t.hand(plan: true)
        let ws = t.workspace, id = t.note
        let second = "- [ ] Plan: Unrelated"
        guard case .note(let other) = try ws.apply(.createNote(.scratch, text: second + "\n  - [ ] Other")) else {
            Issue.record("No second note"); return
        }
        try ws.apply(.handedLine(.hand(.scratch, note: other, line: 0, text: second, to: "helper", at: Date().addingTimeInterval(10), plan: true)))
        let changed = tickParent ? text.replacingOccurrences(of: "[ ] Plan", with: "[x] Plan") : text.replacingOccurrences(of: "Capacity", with: "~~Capacity~~")
        try ws.apply(.stageText(.scratch, id: id, text: changed))
        let result = try await t.ai(wait: {
            ws.flushAll()
            try ws.apply(.renameNote(.scratch, id: id, name: "New name"))
        }).plan()
        #expect(try t.text() == changed)
        if tickParent {
            #expect(result.isError && result.plainText.contains("busy"))
            #expect(result["line"] == nil && !result.plainText.contains("Unrelated"))
            #expect(try await t.ai().plan("fresh")["stepText"] == "Other")
        } else {
            #expect(result["stepText"] == "Price")
            #expect(result["path"]?.hasSuffix("New name.md") == true)
        }
    }

    @Test(arguments: [false, true])
    func retryOfReportRechecksPermissionAfterRename(revoke: Bool) async throws {
        let text = "- [ ] Plan: Venue\n  - [ ] Capacity\n  - [ ] Price\n"
        let t = try Table(text)
        try t.hand(plan: true)
        let first = try await t.ai().plan()
        let ws = t.workspace, id = t.note, settings = t.settings
        try ws.apply(.stageText(.scratch, id: id, text: text.replacingOccurrences(of: "Price", with: "~~Price~~")))
        let reply = try await t.ai(wait: {
            ws.flushAll()
            try ws.apply(.renameNote(.scratch, id: id, name: "Renamed"))
            if revoke { try Data("{}".utf8).write(to: settings, options: .atomic) }
        }).review(first)
        #expect(reply.isError == revoke)
        #expect(try t.text().contains("Reviewed") == !revoke)
        if !revoke { #expect(reply["path"]?.hasSuffix("Renamed.md") == true) }
    }

    @Test func handingThePlanBackResumesAfterAPauseAndRetiresTheOldSession() async throws {
        let t = try Table("- [ ] Plan: Venue\n  - [ ] Capacity\n  - [ ] ! Cost\n  - [ ] Access\n")
        try t.hand(plan: true)
        let first = try await t.ai().plan()
        #expect(try await t.ai().review(first)["state"] == "saved")
        let paused = try await t.ai().plan()
        #expect(paused["stepText"] == "! Cost")
        try t.put(try t.text().replacingOccurrences(of: "[ ] ! Cost", with: "[x] ! Cost"))
        #expect(try await t.ai().plan("new")["line"] == nil)
        try t.hand(plan: true)
        #expect(try await t.ai().plan()["line"] == nil)
        let resumed = try await t.ai().plan("new")
        #expect(resumed["stepText"] == "Access" && resumed["line"] != first["line"])
        let old = try #require(first["line"])
        #expect(try await t.ai().report(old, "Late", "stopped").isError)
        #expect(try await t.ai().review(resumed, key: "next")["state"] == "saved")
        #expect(try await t.ai().plan("new").structuredContent?.objectValue?["step"] == .null)
        #expect(try t.text().components(separatedBy: "Reviewed").count == 3)
        #expect(try !t.text().contains("Late"))
    }

    @Test func planStopsForPermissionAmbiguityAndPendingEdits() async throws {
        let title = "- [ ] Plan: Venue\n"
        let t = try Table(title + "  - [ ] Check availability\n  - [ ] Later\n")
        try t.hand(plan: true)
        let initial = try await t.ai().plan()
        let claim = try #require(initial["line"])
        let paused = title + "  - [ ] ! Book ~~Monday~~ Tuesday\n  - [ ] Later\n"
        try t.put(paused)
        #expect(try await t.ai().report(claim, "Stopped", "stopped").isError)
        #expect(try await t.ai().report(claim, "Done", "done").isError)
        #expect(try await t.ai().review(initial).isError)
        #expect(try t.text() == paused)
        let wait = try await t.ai().plan()
        #expect(wait["line"] == claim)
        #expect(wait["stepText"] == "! Book ~~Monday~~ Tuesday")
        #expect(try await t.ai().review(wait).isError)
        try t.put(title + "  - [ ] Check ~~old~~ price\n")
        #expect(try await t.ai().plan().isError)
        try t.put(title + "  - [ ] One\n  - [ ] One\n")
        #expect(try await t.ai().plan().isError)
        try t.put(title + "  - [ ] password: hunter2horse9\n")
        #expect(try await t.ai().plan().isError)
        try t.put(title + "  - [ ] One\n  - [ ] Two\n")
        try t.allow("suggests")
        let first = try await t.ai().plan()
        #expect(try await t.ai().review(first)["state"] == "waiting")
        #expect(try await t.ai().plan().isError)
        #expect(throws: HandedLineError.changed) { try t.hand(plan: true) }
        #expect(try await t.ai().plan("new")["line"] == nil)
        #expect(try t.text() == title + "  - [ ] One\n  - [ ] Two\n")
    }

    @Test func takeWorkAndAnswer() async throws {
        let t = try Table()
        try t.hand()
        let ai = try await t.ai()
        let taken = try await ai.ask("take", ["key": "k"])
        #expect(taken["text"] == "Find a venue")
        #expect(taken["reports"] == "saved")
        #expect(!taken.plainText.contains("bank"))
        let line = try #require(taken["line"])
        #expect(try await ai.report(line, "Looking", "working", key: "1")["state"] == "saved")
        #expect(try await ai.report(line, "The old mill", key: "2")["state"] == "saved")
        // Another connection sends the same again.
        #expect(try await t.ai().report(line, "The old mill", key: "2")["state"] == "saved")
        #expect(try t.text() == "- [ ] Find a venue\n  - helper (working): Looking\n  - helper: The old mill\n- [ ] Call the bank\n")
        #expect(try await ai.take("next") == nil)
    }

    @Test func nobodyElseGetsIt() async throws {
        let t = try Table()
        try t.hand()
        let nothing = try await t.ai().registry.call("take", arguments: ["key": .string("k")], context: try await t.ai("stranger").toolContext)
        #expect(nothing.plainText == "Nothing is handed to you right now.")
        #expect(try await t.ai(nil).ask("take", ["key": "k"]).isError)
        let line = try #require(try await t.ai().take())
        try Data("{\"ais\": {\"known\": {\"stranger\": {\"may\": \"writes\"}}}}".utf8).write(to: t.settings)
        #expect(try await t.ai("stranger").report(line).isError)
    }

    @Test func readsSuggestsAndWrites() async throws {
        let t = try Table()
        let before = try t.text()
        try t.hand()
        try t.allow("reads")
        let ai = try await t.ai()
        let taken = try await ai.ask("take", ["key": "k"])
        #expect(taken["reports"] == "refused")
        let line = try #require(taken["line"])
        let refused = try await ai.report(line)
        #expect(refused.isError)
        #expect(refused.plainText.contains("may read notes but not change them"))
        #expect(try t.text() == before)

        try t.allow("suggests")
        #expect(try await ai.report(line, "One", "working", key: "1")["state"] == "waiting")
        try t.allow("writes", trusted: false)
        #expect(try await ai.report(line, "Two", "working", key: "2")["state"] == "waiting")
        #expect(try t.text() == before)

        try t.allow("writes")
        #expect(try await ai.report(line, "Three", key: "3")["state"] == "saved")
        #expect(try t.text() == "- [ ] Find a venue\n  - helper: Three\n- [ ] Call the bank\n")
    }

    /// A private note, a hidden one and none at all: one and the same answer.
    @Test(arguments: ["#private", "---\nprivate: true\n---"])
    func privateIsLikeMissing(mark: String) async throws {
        let t = try Table()
        let ai = try await t.ai()
        let never = try await ai.report("w-000000000000"), nothing = try await ai.ask("take", ["key": "a"])
        try t.hand()
        try t.hand(1)
        let line = try #require(try await ai.take("mine"))
        let text = try t.text()
        try t.put(mark + "\n" + text)
        #expect(try await ai.report(line) == never)
        func malformed(_ claim: String) async throws -> CheckedReply {
            try await ai.registry.call("report", arguments: [
                "line": .string(claim), "key": .string("r"), "status": .string("working"), "text": .string("Answer"), "step": .integer(1),
            ], context: ai.toolContext)
        }
        let missing = try await malformed("w-000000000000")
        #expect(missing.isError)
        #expect(try await malformed(line) == missing)
        #expect(try await ai.ask("take", ["key": "mine"]) == nothing)
        #expect(try await ai.ask("take", ["key": "b"]) == nothing)
        #expect(try t.text() == mark + "\n" + text)
    }

    @Test func aCompanionThatSaysPrivateCounts() async throws {
        let t = try Table()
        let ai = try await t.ai()
        try t.hand()
        let line = try #require(try await ai.take())
        let companion = t.file.appendingPathExtension("md")
        try Data("#private\n".utf8).write(to: companion)
        #expect(try await ai.report(line).isError)
        #expect(try await ai.take("b") == nil)
        try FileManager.default.removeItem(at: companion)
        #expect(try await !ai.report(line).isError)
    }

    @Test func badArgumentsChangeNothing() async throws {
        let t = try Table()
        let before = try t.text()
        try t.hand()
        let ai = try await t.ai(), line = try #require(try await t.ai().take())
        for arguments in [
            ["line": line, "key": "", "status": "done", "text": "x"], ["line": line, "key": "k", "status": "later", "text": "x"],
            ["line": line, "key": "k", "status": "done", "text": " "], ["line": line, "key": "k", "status": "done", "text": BlackOut.mark],
            ["line": line, "key": "k", "status": "done"], ["line": line, "key": "k", "status": "done", "text": "x", "path": "y"],
        ] { #expect(try await ai.ask("report", arguments).isError) }
        #expect(try await ai.ask("take", [:]).isError)
        #expect(try await ai.ask("take", ["key": String(repeating: "k", count: 129)]).isError)
        #expect(try t.text() == before)
    }

    enum PeerSave: CaseIterable { case answer, batch, hidden, companion, revoke, recall, continuous, continuouslyHidden }

    /// Swap the note at the exact point where the gate reopens its hashed
    /// version to check for private text. The first read must never suffice.
    @Test(arguments: PeerSave.allCases)
    func reportDuringPeerSave(change: PeerSave) async throws {
        let t = try Table()
        try t.hand()
        let line = try #require(try await t.ai().take())
        let ws = t.workspace, id = t.note, settings = t.settings
        let hidden = change == .hidden || change == .continuouslyHidden
        let peer = (hidden ? "#private\n" : "") + (try t.text()) + "  - helper: Other answer\n"
        let continuous = change == .continuous || change == .continuouslyHidden
        if change == .continuouslyHidden { try t.put(peer) }
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let ai = try await t.ai(afterHash: { url in
            let count = attempts.withLock { $0 += 1; return $0 }
            guard count == 1 || continuous || (change == .batch && count <= 6) else { return }
            try Data(peer.utf8).write(to: url, options: .atomic)
            switch change {
            case .companion: try Data("#private\n".utf8).write(to: url.appendingPathExtension("md"))
            case .revoke: try Data("{}".utf8).write(to: settings, options: .atomic)
            case .recall:
                try ws.apply(.handedLine(.recall(.scratch, note: id, line: 0, text: "- [ ] Find a venue", from: "helper", at: Date())))
            default: break
            }
        })
        let reply = try await ai.report(line)
        let reads = attempts.withLock { $0 }
        switch change {
        case .answer, .batch:
            #expect(reads == (change == .batch ? 7 : 2))
            #expect(reply["state"] == "saved")
            #expect(try await t.ai().report(line)["state"] == "saved")
            #expect(try t.text() == "- [ ] Find a venue\n  - helper: Yes\n- [ ] Call the bank\n  - helper: Other answer\n")
            return
        case .hidden, .companion, .recall, .continuous, .continuouslyHidden:
            #expect(reads == (continuous ? 7 : hidden ? 2 : 1))
            let missing = try await t.ai().report("w-000000000000")
            #expect(reply == missing)
        case .revoke:
            #expect(reads == 2 && reply.isError && reply.plainText.contains("may read notes but not change them"))
        }
        #expect(try t.text() == peer)
    }

    /// Several sessions at once: each line goes to one of them, and answers
    /// sent twice at the same moment are there once.
    @Test func manyAtOnce() async throws {
        let t = try Table((0..<6).map { "- [ ] task number \($0)\n" }.joined())
        for line in 0..<6 { try t.hand(line) }
        var sessions: [Automation] = []
        for _ in 0..<6 { sessions.append(try await t.ai()) }
        let lines = try await withThrowingTaskGroup(of: String?.self) { group in
            for (i, ai) in sessions.enumerated() { group.addTask { try await ai.take("s\(i)") } }
            return try await group.reduce(into: [String]()) { if let line = $1 { $0.append(line) } }
        }
        #expect(Set(lines).count == 6)
        try await withThrowingTaskGroup(of: String?.self) { group in
            for (i, line) in lines.enumerated() {
                for ai in [sessions[i], sessions[(i + 1) % 6]] {
                    group.addTask {
                        let response = try await ai.report(line, "answer")
                        return response.isError || response["state"] != "saved" ? response.plainText : nil
                    }
                }
            }
            for try await error in group { #expect(error == nil) }
        }
        #expect(try t.text() == (0..<6).map { "- [ ] task number \($0)\n  - helper: answer\n" }.joined())
    }

    @Test func theToolsSayWhatTheyAre() {
        for tool in [TakeTool(), ReportTool()] as [any ContextTool] {
            #expect(!tool.readOnlyHint)
            #expect(!tool.destructiveHint)
            #expect(tool.inputSchema.objectValue?["additionalProperties"] == .bool(false))
        }
    }
}
