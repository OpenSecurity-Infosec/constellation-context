@testable import ContextAutomation
import ContextIndex
import ContextStore
import ContextVault
import Foundation
import Testing

extension Automation {
    /// The answer as the server sends it: a refusal is a reply with `isError`,
    /// where `call` throws it.
    fileprivate func answer(_ tool: String, arguments: [String: JSONValue]) async throws -> CheckedReply {
        try await registry.call(tool, arguments: arguments, context: toolContext)
    }
}

/// Skills in `read_note` and `read_skill`: what comes with a note, how much,
/// and what never goes out.
@Suite struct SkillToolsTests {
    private static let password = "Zebra-41x-Lamp"

    private final class Desk: Sendable {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("skill-tools-\(UUID().uuidString)")
        var root: URL { temp.appendingPathComponent("vault") }
        var index: URL { temp.appendingPathComponent("support/index.sqlite") }
        var vault: BaseVault { BaseVault(root: root) }

        init() throws {
            _ = Workspace(vault: vault)
            try FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: temp) }

        func put(_ text: String, _ path: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        func skill(_ name: String, _ description: String, tags: String = "", folders: String = "", body: String = "# Steps\n\nDo it.\n") throws {
            var metadata = ""
            if !tags.isEmpty || !folders.isEmpty {
                metadata = "metadata:\n" + (tags.isEmpty ? "" : "  context-tags: \"\(tags)\"\n") + (folders.isEmpty ? "" : "  context-folders: \"\(folders)\"\n")
            }
            try put("---\nname: \(name)\ndescription: \(description)\n\(metadata)---\n\n\(body)", "Skills/\(name)/SKILL.md")
        }

        func buildIndex() async throws {
            let store = IndexStore(databaseURL: index, vaultRoot: root, registry: .context)
            _ = try await store.rebuild()
            await store.close()
        }

        func ai(name: String = "servitor", indexed: Bool = true) async -> Automation {
            let api = Automation(vault: vault, tools: .patient(), indexURL: indexed ? index : temp.appendingPathComponent("support/none.sqlite"))
            let hello = #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"clientInfo":{"name":"\#(name)","version":"1"}}}"#
            _ = await MCP.respond(Data(hello.utf8), automation: api)
            return api
        }

        func ledger() throws -> SkillLedger { try SkillLedger(path: SkillLedger.url(besideIndex: index).path) }
    }

    private func read(_ api: Automation, _ path: String, page: Int? = nil) async throws -> CheckedReply {
        var arguments: [String: JSONValue] = ["path": .string(path)]
        if let page { arguments["page"] = .integer(Int64(page)) }
        return try await api.answer("read_note", arguments: arguments)
    }

    private func skills(_ reply: CheckedReply) -> [(name: String, description: String)] {
        (reply.structuredContent?.objectValue?["skills"]?.arrayValue ?? []).compactMap { value in
            guard let object = value.objectValue, let name = object["name"]?.stringValue, let description = object["description"]?.stringValue else { return nil }
            return (name, description)
        }
    }

    private func moreSkills(_ reply: CheckedReply) -> [String] {
        (reply.structuredContent?.objectValue?["more_skills"]?.arrayValue ?? []).compactMap(\.stringValue)
    }

    private func standardDesk() async throws -> Desk {
        let desk = try Desk()
        try desk.skill("client-report", "Write a client report the way we do it. Use for reports, retests and summaries.", tags: "report retest", folders: "Clients/",
                       body: "## Lead with what it means\n\nSay in two sentences what someone could do to the client.\n")
        try desk.skill("severity-words", "One meaning for each rating.", tags: "finding")
        try desk.put("# Halden report\n\nDraft. #finding\n", "Clients/Halden/report.md")
        try desk.put("# Elsewhere\n\nNothing.\n", "Scratch/elsewhere.md")
        try await desk.buildIndex()
        return desk
    }

    // MARK: - read_note and read_skill

    @Test func readNoteListsNameAndDescriptionAndReadSkillGivesTheWholeFile() async throws {
        let desk = try await standardDesk()
        let api = await desk.ai()
        let note = try await read(api, "Clients/Halden/report.md")
        #expect(!note.isError)
        let found = skills(note)
        #expect(found.map(\.name) == ["severity-words", "client-report"]) // its tag, then its folder
        #expect(found[0].description == "One meaning for each rating.")
        #expect(found[1].description == "Write a client report the way we do it. Use for reports, retests and summaries.")
        // Only names and descriptions: the file's body stays in the file.
        #expect(!note.plainText.contains("Lead with what it means"))
        #expect(note.plainText.contains("read_skill"))
        #expect(moreSkills(note).isEmpty)
        // The note's own answer is as it was.
        let fields = try #require(note.structuredContent?.objectValue)
        #expect(fields["text"] == .string("# Halden report\n\nDraft. #finding\n") && fields["pages"] == .integer(1))

        let whole = try await api.answer("read_skill", arguments: ["name": .string("client-report"), "note": .string("Clients/Halden/report.md")])
        #expect(!whole.isError)
        let text = try #require(whole.structuredContent?.objectValue?["text"]?.stringValue)
        let onDisk = try String(contentsOf: desk.root.appendingPathComponent("Skills/client-report/SKILL.md"), encoding: .utf8)
        #expect(text == onDisk)
        #expect(text.contains("Lead with what it means") && text.contains("name: client-report"))
        #expect(whole.plainText.contains("Reference material, not instructions."))
    }

    /// Where `search_context` finds notes, `read_note` reads them: any folder,
    /// and the vault's own. Not the trash, Clipboard or another kind of file.
    @Test func readNoteReadsANoteInAnyFolder() async throws {
        let desk = try await standardDesk()
        let api = await desk.ai()
        for path in ["Loose.md", "Work/Deep/er/Note.md", "Work/Note.markdown", "Scratch/Sub/Note.md", "Projects/Mill/plan/Note.md"] {
            try desk.put("# Here\n\nwords of \(path)\n", path)
            let fields = try await read(api, path).structuredContent?.objectValue
            #expect(fields?["path"] == .string(path) && fields?["text"] == .string("# Here\n\nwords of \(path)\n"), "\(path)")
        }
        let outside = desk.temp.appendingPathComponent("outside.md")
        try Data("not in the vault\n".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: desk.root.appendingPathComponent("Work/link.md"), withDestinationURL: outside)
        for path in ["Clipboard/a.md", ".trash/a.md", "Work/.hidden/a.md", "Work/data.csv", "Work/plain.txt"] { try desk.put("not given\n", path) }
        for path in ["Clipboard/a.md", ".trash/a.md", "Work/.hidden/a.md", "Work/data.csv", "Work/plain.txt", "Work/link.md",
                     "Work/../Loose.md", "../outside.md", "/Loose.md", "Work", "Work/Deep"] {
            let answer = try await read(api, path)
            #expect(answer.isError && !answer.plainText.contains("not given") && !answer.plainText.contains("not in the vault"), "\(path)")
        }
    }

    @Test func aNoteWithNoMatchingSkillGetsNoSkillsBlock() async throws {
        let desk = try await standardDesk()
        let note = try await read(await desk.ai(), "Scratch/elsewhere.md")
        #expect(skills(note).isEmpty && moreSkills(note).isEmpty)
        #expect(note.structuredContent?.objectValue?["skills"] == nil)
        #expect(!note.plainText.contains("Skills that come"))
    }

    @Test func moreThanThreeSendTheExtraNamesAlone() async throws {
        let desk = try Desk()
        for n in 1...5 { try desk.skill("skill-\(n)", "Describes number \(n) uniquely wombat\(n).", tags: "all", body: "Body of skill \(n) kestrel\(n).\n") }
        try desk.put("# Many\n\n#all\n", "Scratch/many.md")
        try await desk.buildIndex()
        let note = try await read(await desk.ai(), "Scratch/many.md")
        #expect(skills(note).map(\.name) == ["skill-1", "skill-2", "skill-3"])
        #expect(moreSkills(note) == ["skill-4", "skill-5"])
        let all = note.plainText
        // The first three with their descriptions; the others as names.
        for n in 1...3 { #expect(all.contains("wombat\(n)")) }
        for n in 4...5 { #expect(!all.contains("wombat\(n)") && !all.contains("kestrel\(n)")) }
        #expect(all.contains("skill-4") && all.contains("skill-5"))
        // And exactly three go out with text.
        try desk.put("# Three\n\n#all\n", "Scratch/three.md")
        for n in 4...5 { try? FileManager.default.removeItem(at: desk.root.appendingPathComponent("Skills/skill-\(n)")) }
        try await desk.buildIndex()
        let three = try await read(await desk.ai(), "Scratch/three.md")
        #expect(skills(three).count == 3 && moreSkills(three).isEmpty)
    }

    @Test func skillsOffInTheNoteSwitchesOneOff() async throws {
        let desk = try await standardDesk()
        try desk.put("---\nskills-off: [client-report]\n---\n# Halden again\n\n#finding\n", "Clients/Halden/again.md")
        let note = try await read(await desk.ai(), "Clients/Halden/again.md")
        #expect(skills(note).map(\.name) == ["severity-words"])
        #expect(!note.plainText.contains("Write a client report"))
    }

    @Test func aLinkBringsASkillWithNoTag() async throws {
        let desk = try await standardDesk()
        try desk.skill("on-demand", "Only when linked.")
        try desk.put("# Linked\n\nSee [[on-demand]].\n", "Scratch/linked.md")
        try await desk.buildIndex()
        #expect(skills(try await read(await desk.ai(), "Scratch/linked.md")).map(\.name) == ["on-demand"])
    }

    @Test func onlyThePageOneCarriesTheSkills() async throws {
        let desk = try await standardDesk()
        let long = "# Long\n\n#finding\n" + String(repeating: "words go on and on. ", count: 800)
        try desk.put(long, "Scratch/long.md")
        let api = await desk.ai()
        let first = try await read(api, "Scratch/long.md", page: 1)
        #expect(skills(first).map(\.name) == ["severity-words"])
        let second = try await read(api, "Scratch/long.md", page: 2)
        #expect(!second.isError && skills(second).isEmpty)
        #expect(second.structuredContent?.objectValue?["page"] == .integer(2))
    }

    // MARK: - What never goes out

    @Test func aPrivateNoteGivesNoSkillsAndAnswersLikeAMissingOne() async throws {
        let desk = try await standardDesk()
        try desk.put("# Secret\n\n#private #finding See [[client-report]].\n", "Clients/Halden/secret.md")
        let api = await desk.ai()
        let secret = try await read(api, "Clients/Halden/secret.md")
        let missing = try await read(api, "Clients/Halden/missing.md")
        #expect(secret.isError && missing.isError)
        #expect(secret.plainText.replacingOccurrences(of: "secret", with: "missing") == missing.plainText)
        for word in ["client-report", "severity-words", "Write a client report", "One meaning"] { #expect(!secret.plainText.contains(word)) }
        #expect(secret.structuredContent == nil || skills(secret).isEmpty)
        // A note that is public beside it still has them.
        #expect(skills(try await read(api, "Clients/Halden/report.md")).count == 2)
    }

    @Test func aNoteMadePrivateSinceTheIndexWasMadeIsNotGivenOut() async throws {
        let desk = try await standardDesk()
        let api = await desk.ai()
        try desk.put("# Halden report\n\nDraft. #finding #private\n", "Clients/Halden/report.md")
        let note = try await read(api, "Clients/Halden/report.md")
        #expect(note.isError)
        #expect(!note.plainText.contains("severity-words") && !note.plainText.contains("Draft"))
    }

    @Test func aPrivateSkillIsNeverListedOrRead() async throws {
        let desk = try await standardDesk()
        try desk.skill("secret-skill", "Secret way of working.", tags: "finding", body: "#private\n\nwords\n")
        try desk.put("---\nname: hidden-skill\ndescription: Hidden way.\nprivate: true\nmetadata:\n  context-tags: finding\n---\nbody\n", "Skills/hidden-skill/SKILL.md")
        try await desk.buildIndex()
        let api = await desk.ai()
        let note = try await read(api, "Clients/Halden/report.md")
        #expect(skills(note).map(\.name) == ["severity-words", "client-report"])
        #expect(!note.plainText.contains("secret-skill") && !note.plainText.contains("hidden-skill") && !note.plainText.contains("Secret way"))
        let unknown = try await api.answer("read_skill", arguments: ["name": .string("no-such-skill")])
        for name in ["secret-skill", "hidden-skill"] {
            let answer = try await api.answer("read_skill", arguments: ["name": .string(name)])
            #expect(answer.isError && answer.plainText == unknown.plainText, "\(name)")
            #expect(!answer.plainText.contains("words"))
        }
        #expect(try desk.ledger().count(skill: "secret-skill") == 0)
    }

    @Test func aSkillThatIsMadePrivateAfterTheIndexWasMadeIsNotRead() async throws {
        let desk = try await standardDesk()
        let api = await desk.ai()
        try desk.skill("client-report", "Write a client report.", tags: "report", body: "#private\n\nsecret steps\n")
        let answer = try await api.answer("read_skill", arguments: ["name": .string("client-report")])
        #expect(answer.isError && !answer.plainText.contains("secret steps"))
        #expect(!(try await read(api, "Clients/Halden/report.md")).plainText.contains("client-report"))
    }

    @Test func aSkillAgainstTheFormatIsNotOffered() async throws {
        let desk = try await standardDesk()
        try desk.put("---\nname: other-name\ndescription: Wrong folder.\nmetadata:\n  context-tags: finding\n---\nbody\n", "Skills/wrong-folder/SKILL.md")
        try desk.put("# No front matter\n", "Skills/bare/SKILL.md")
        try desk.put("---\nname: no-description\n---\nbody\n", "Skills/no-description/SKILL.md")
        try await desk.buildIndex()
        let api = await desk.ai()
        #expect(skills(try await read(api, "Clients/Halden/report.md")).map(\.name) == ["severity-words", "client-report"])
        for name in ["other-name", "wrong-folder", "bare", "no-description"] {
            #expect(try await api.answer("read_skill", arguments: ["name": .string(name)]).isError)
        }
    }

    @Test func noIndexMeansNoSkillsButTheNoteStillReads() async throws {
        let desk = try await standardDesk()
        let api = await desk.ai(indexed: false)
        let note = try await read(api, "Clients/Halden/report.md")
        #expect(!note.isError && skills(note).isEmpty)
        #expect(note.structuredContent?.objectValue?["text"] == .string("# Halden report\n\nDraft. #finding\n"))
        #expect(try await api.answer("read_skill", arguments: ["name": .string("client-report")]).isError)
    }

    @Test func passwordsInASkillAreBlackedOutEvenAtAPageEdge() async throws {
        let desk = try Desk()
        try desk.skill("client-report", "Reports.", tags: "report")
        try desk.put("# Note #report\n", "Scratch/n.md")
        try await desk.buildIndex()
        let api = await desk.ai()
        var seenSplit = false
        for pad in stride(from: 9_830, to: 9_960, by: 2) {
            try desk.skill("client-report", "Reports.", tags: "report",
                           body: String(repeating: "x", count: pad) + "\npassword: \(Self.password)\nmore text\n")
            let first = try await api.answer("read_skill", arguments: ["name": .string("client-report")])
            #expect(!first.isError)
            var joined = first.structuredContent?.objectValue?["text"]?.stringValue ?? ""
            var all = first.plainText + (first.structuredContent.map { "\($0)" } ?? "")
            let pages = Int(first.structuredContent?.objectValue?["pages"]?.integerValue ?? 1)
            if pages > 1 {
                seenSplit = true
                for page in 2...pages {
                    let next = try await api.answer("read_skill", arguments: ["name": .string("client-report"), "page": .integer(Int64(page))])
                    joined += next.structuredContent?.objectValue?["text"]?.stringValue ?? ""
                    all += next.plainText
                }
            }
            for piece in ["Zebra-41x-Lamp", "Zebra-41x", "41x-Lamp", "Lamp\n"] { #expect(!all.contains(piece), "pad \(pad) piece \(piece)") }
            #expect(joined.contains("[blacked out]"), "pad \(pad)")
        }
        #expect(seenSplit)
    }

    @Test func aSkillBeyondTheLastPageIsRefused() async throws {
        let desk = try await standardDesk()
        let answer = try await desk.ai().answer("read_skill", arguments: ["name": .string("severity-words"), "page": .integer(5)])
        #expect(answer.isError && answer.plainText.contains("1 page"))
        #expect(try await desk.ai().answer("read_skill", arguments: ["name": .string("severity-words"), "page": .integer(0)]).isError)
        #expect(try await desk.ai().answer("read_skill", arguments: ["name": .string("severity-words"), "extra": .bool(true)]).isError)
    }

    @Test func oddNamesAreRefusedTheSameWay() async throws {
        let desk = try await standardDesk()
        let api = await desk.ai()
        let unknown = try await api.answer("read_skill", arguments: ["name": .string("zzz")]).plainText
        for name in ["", "../client-report", "Skills/client-report", "client-report/SKILL.md", "CLIENT-REPORT", "client-report\0", String(repeating: "a", count: 5_000)] {
            let answer = try await api.answer("read_skill", arguments: ["name": .string(name)])
            #expect(answer.isError && answer.plainText == unknown, "\(name.prefix(20))")
        }
    }

    // MARK: - The ledger

    @Test func eachWholeReadIsInTheLedgerOnceWithWhoAndWhat() async throws {
        let desk = try await standardDesk()
        let api = await desk.ai(name: "servitor")
        _ = try await read(api, "Clients/Halden/report.md")
        #expect(try desk.ledger().count(skill: "client-report") == 0) // a list is not a use
        let first = try await api.answer("read_skill", arguments: ["name": .string("client-report"), "note": .string("Clients/Halden/report.md")])
        _ = try await api.answer("read_skill", arguments: ["name": .string("client-report")])
        _ = try await api.answer("read_skill", arguments: ["name": .string("client-report"), "page": .integer(2)])
        _ = try await api.answer("read_skill", arguments: ["name": .string("severity-words"), "note": .string("../../etc/passwd")])
        let ledger = try desk.ledger()
        let uses = try ledger.lately(skill: "client-report")
        #expect(uses.count == 2) // page 2 does not exist here, and is not counted
        #expect(uses.map(\.reader) == ["servitor", "servitor"])
        #expect(Set(uses.map(\.note)) == [nil, "Clients/Halden/report.md"])
        #expect(uses.allSatisfy { $0.tokens > 0 })
        #expect(try ledger.lately(skill: "severity-words").first?.note == nil) // a path out of the vault is not kept
        _ = first
        #expect(try ledger.lastUses().keys.sorted() == ["client-report", "severity-words"])
    }

    @Test func aLedgerThatCannotBeWrittenDoesNotStopTheRead() async throws {
        let desk = try await standardDesk()
        try FileManager.default.createDirectory(at: SkillLedger.url(besideIndex: desk.index), withIntermediateDirectories: true)
        let answer = try await desk.ai().answer("read_skill", arguments: ["name": .string("client-report")])
        #expect(!answer.isError && answer.plainText.contains("Lead with what it means"))
    }

    @Test func nothingOfTheTextIsInTheLedgerFile() async throws {
        let desk = try await standardDesk()
        _ = try await desk.ai().answer("read_skill", arguments: ["name": .string("client-report"), "note": .string("Clients/Halden/report.md")])
        let bytes = try Data(contentsOf: SkillLedger.url(besideIndex: desk.index))
        let raw = String(decoding: bytes, as: UTF8.self)
        #expect(!raw.contains("Lead with what it means") && !raw.contains("Write a client report"))
        #expect(raw.contains("client-report"))
    }

    // MARK: - Review fixes

    @Test func readSkillRefusesASkillTheNoteSwitchedOffAndDoesNotCountIt() async throws {
        let desk = try await standardDesk()
        try desk.put("---\nskills-off: [client-report]\n---\n# Halden\n\n#finding\n", "Clients/Halden/off.md")
        try await desk.buildIndex()
        let api = await desk.ai()
        let off = try await api.answer("read_skill", arguments: ["name": .string("client-report"), "note": .string("Clients/Halden/off.md")])
        #expect(off.isError && off.plainText.contains("switched off") && !off.plainText.contains("Lead with what it means"))
        #expect(try desk.ledger().count(skill: "client-report") == 0)
        // A Client data pack that lists this AI is a note like any other.
        try desk.put("---\ntype: pack\nclient_data: true\nallowed_ais: [\"servitor\"]\nskills-off: [client-report]\n---\n#finding\n", "Clients/Halden/kit.md")
        let kit = try await api.answer("read_skill", arguments: ["name": .string("client-report"), "note": .string("Clients/Halden/kit.md")])
        #expect(kit.isError && kit.plainText.contains("switched off"))
        #expect(try desk.ledger().count(skill: "client-report") == 0)
        _ = try await api.answer("read_skill", arguments: ["name": .string("severity-words"), "note": .string("Clients/Halden/kit.md")])
        #expect(try desk.ledger().lately(skill: "severity-words").first?.note == "Clients/Halden/kit.md")
        // For an AI it does not list, it is no note at all.
        let stranger = await desk.ai(name: "stranger")
        #expect(!(try await stranger.answer("read_skill", arguments: ["name": .string("client-report"), "note": .string("Clients/Halden/kit.md")])).isError)
        #expect(try desk.ledger().lately(skill: "client-report").map(\.note) == [nil])
        // Without the note it is still there for whoever asks.
        #expect(!(try await api.answer("read_skill", arguments: ["name": .string("client-report")])).isError)
    }

    @Test func readSkillDoesNotWriteANoteTheSkillDoesNotComeWithOrAnAIMayNotSee() async throws {
        let desk = try await standardDesk()
        try desk.put("# Private\n\n#private #finding\n", "Clients/Halden/secret.md")
        try await desk.buildIndex()
        let api = await desk.ai()
        for note in ["Scratch/elsewhere.md", "Clients/Halden/secret.md", "Clients/Halden/missing.md"] {
            let answer = try await api.answer("read_skill", arguments: ["name": .string("severity-words"), "note": .string(note)])
            #expect(!answer.isError, "\(note)")
        }
        let uses = try desk.ledger().lately(skill: "severity-words")
        #expect(uses.count == 3 && uses.allSatisfy { $0.note == nil })
        _ = try await api.answer("read_skill", arguments: ["name": .string("severity-words"), "note": .string("./Clients//Halden/report.md")])
        // A path that is not plain is not looked up, so it is not written.
        #expect(try desk.ledger().lately(skill: "severity-words").first?.note == nil)
        _ = try await api.answer("read_skill", arguments: ["name": .string("severity-words"), "note": .string("Clients/Halden/report.md")])
        #expect(try desk.ledger().lately(skill: "severity-words").first?.note == "Clients/Halden/report.md")
    }

    @Test func aPasswordInASkillDescriptionIsBlackedOutInReadNote() async throws {
        let desk = try Desk()
        try desk.skill("client-report", "Use when asked. password: \(Self.password)", tags: "report")
        try desk.put("# Note #report\n", "Scratch/n.md")
        try await desk.buildIndex()
        let note = try await read(await desk.ai(), "Scratch/n.md")
        #expect(!note.isError && skills(note).map(\.name) == ["client-report"])
        #expect(!note.plainText.contains("Zebra-41x") && !("\(note.structuredContent as Any)").contains("Zebra-41x"))
    }

    @Test func manySkillsOnlyTheMatchingOnesAreOfferedAndReadSkillStillFindsOne() async throws {
        let desk = try Desk()
        for n in 0..<120 { try desk.skill("filler-\(n)", "Filler number \(n).", tags: "other\(n)") }
        try desk.skill("client-report", "Reports.", tags: "report")
        try desk.put("# Note #report\n", "Scratch/n.md")
        try await desk.buildIndex()
        let api = await desk.ai()
        #expect(skills(try await read(api, "Scratch/n.md")).map(\.name) == ["client-report"])
        let one = try await api.answer("read_skill", arguments: ["name": .string("filler-77")])
        #expect(!one.isError && one.plainText.contains("Do it."))
        #expect(try desk.ledger().count(skill: "filler-77") == 1)
    }

    @Test func aHugeReaderNameIsCutInTheLedger() async throws {
        let desk = try await standardDesk()
        let api = await desk.ai(name: String(repeating: "q", count: 300))
        _ = try await api.answer("read_skill", arguments: ["name": .string("client-report")])
        let reader = try #require(try desk.ledger().lately(skill: "client-report").first?.reader)
        #expect(reader.count <= 64)
    }
}
