import AppKit
import ContextAI
@testable import ContextApp
@testable import ContextAutomation
@testable import ContextDocuments
import ContextDomain
import ContextIndex
@testable import ContextStore
import ContextVault
import Foundation
import SwiftUI
import Testing

/// Board 19: a pack on the screen. Temp vaults, a private pasteboard and a
/// model that only listens.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(60))) struct PackViewTests {
    private func larkspur(clientData: Bool = true) async throws -> PackDesk {
        // The tag is looked up in a list, so the paths must be known first.
        let tagged = (1...7).map { "Scratch/VPN note \($0).md" }
        let desk = try PackDesk(tags: ["vpn": tagged])
        var manifest = try await desk.larkspur()
        #expect(desk.taggedNotes == tagged)
        manifest.clientData = clientData
        try await desk.open(manifest)
        return desk
    }

    // MARK: - The numbers

    @Test func theSumsOnTheScreenAreTheEnginesOwn() async throws {
        let desk = try await larkspur()
        defer { desk.end() }
        for (agent, app) in [("servitor", "Servitor"), ("claude-code", "Claude Code")] {
            desk.pack.show(for: agent)
            try await desk.counted()
            let sent = try await desk.engine(try #require(ClientApp.written(app)), agent: agent)
            #expect(desk.pack.total == sent.total && sent.total > 1_000)
            #expect(desk.pack.rows.map(\.cost) == sent.items.map(\.tokens))
            #expect(desk.pack.rows.filter { $0.leftOut == nil }.reduce(0) { $0 + $1.cost } == desk.pack.total)
        }
        // Servitor receives standard-size pictures. A words-only copy
        // leaves them out, which the displayed total must account for.
        desk.pack.show(for: "servitor")
        try await desk.counted()
        let illustrated = desk.pack.total
        let sent = try #require(desk.pack.seen?.result)
        #expect(sent.items[1].pictures == 1)
        #expect(sent.items[2].pictures == 2)
        let words = try await desk.engine(.wordsOnly, agent: "servitor")
        #expect(words.items.allSatisfy { $0.pictures == 0 })
        #expect(illustrated > words.total)
        desk.pack.show(for: nil)
        try await desk.counted()
        #expect(desk.pack.total == illustrated)
    }

    @Test func eachRowSaysWhatOfItGoes() async throws {
        let desk = try await larkspur()
        defer { desk.end() }
        let rows = desk.pack.rows
        #expect(rows.map(\.title) == ["Larkspur findings", "VPN portal.png", "Statement of work.pdf", "Larkspur network", "hosts.sqlite", "Everything tagged #vpn"])
        #expect(rows.map(\.detail) == [
            "the note, as it is right now", "the picture itself", "pages 3 and 4, 1 part blacked out", "its name only, for now",
            "its name and size, no rows are copied", "7 notes today, short versions",
        ])
        #expect(rows.allSatisfy { $0.leftOut == nil && $0.cost > 0 })
        #expect(rows[2].thumb.shape == .pages && rows[2].thumb.images.count == 2 && rows[1].thumb.shape == .picture)
        #expect(desk.pack.weight == "The two PDF pages are over half of it.")
        try await desk.files.until("the board is drawn small") { desk.pack.rows[3].thumb.shape == .picture }
        #expect(desk.pack.path == "Scratch/Larkspur.md" && desk.pack.name == "Larkspur")
    }

    // MARK: - Words only

    @Test func sendingTheWordsOnlyChangesWhatGoesByWhatItSaid() async throws {
        let desk = try await larkspur(clientData: false)
        defer { desk.end() }
        let before = desk.pack.total, saving = try #require(desk.pack.saving)
        #expect(saving.row == desk.pack.rows[2] && saving.title == "Send their words only, save \(saving.tokens.formatted())")
        #expect(try await desk.engine().items[2].pieces.contains { if case .picture = $0 { true } else { false } })
        desk.pack.sendWordsOnly(saving.row)
        try await desk.counted()
        #expect(before - desk.pack.total == saving.tokens)
        #expect(desk.pack.rows[2].detail == "pages 3 and 4, words only, 1 part blacked out" && desk.pack.rows[2].thumb.shape == .icon)
        let sent = try await desk.engine()
        #expect(sent.total == desk.pack.total)
        #expect(!sent.items[2].pieces.contains { if case .picture = $0 { true } else { false } })
        #expect(try desk.file().contains(#""words_only":true"#))
        // One undo, and it is as it was.
        desk.undo()
        try await desk.counted()
        let back = try desk.file()
        #expect(desk.pack.total == before && !back.contains("words_only"))
    }

    // MARK: - Clicks while it counts

    /// The list on the screen is the one a click acts on, also before the new
    /// numbers are there.
    @Test func quickClicksTakeOutWhatTheyWereMadeOn() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        let paths = try ["A", "B", "C", "D"].map { try desk.note("# \($0)\n\nWords of \($0).\n", named: $0) }
        try await desk.open(PackManifest(items: paths.map { .note(path: $0) }))
        let old = desk.pack.rows, whole = desk.pack.total
        desk.pack.takeOut(old[0])
        #expect(desk.pack.isLooking && desk.pack.rows.map(\.title) == ["B", "C", "D"])
        #expect(desk.pack.total == whole - old[0].cost && !desk.pack.isRecounting)
        // The row as it was drawn before, with its old place.
        desk.pack.takeOut(old[1])
        #expect(desk.pack.manifest.items == [.note(path: paths[2]), .note(path: paths[3])])
        // Once more on what is gone: nothing else goes.
        desk.pack.takeOut(old[1])
        #expect(desk.pack.manifest.items.count == 2 && desk.pack.notice?.hasPrefix("B changed or left") == true)
        try await desk.counted()
        let sent = try await desk.engine()
        #expect(desk.pack.rows.map(\.cost) == sent.items.map(\.tokens) && desk.pack.rows.map(\.id) == [0, 1])
        // Both were taken out in one go here, so one undo brings both back.
        desk.undo()
        try await desk.counted()
        #expect(desk.pack.manifest.items == paths.map { .note(path: $0) })
    }

    @Test func theOfferIsForTheFileItNames() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        let note = try desk.note("# N\n\nWords.\n", named: "N")
        for name in ["a", "b"] { try desk.put(PackDesk.pdf(["Scope"]), "Files/\(name).pdf") }
        try await desk.open(PackManifest(items: [.note(path: note), .file(path: "Files/a.pdf", pages: [1], wordsOnly: false), .file(path: "Files/b.pdf", pages: [1], wordsOnly: false)]))
        let offer = try #require(desk.pack.saving)
        desk.pack.takeOut(desk.pack.rows[0])
        desk.pack.sendWordsOnly(offer.row)
        #expect(desk.pack.manifest.items.compactMap { if case .file(let path, _, true) = $0 { path } else { nil } } == [offer.row.item?.path])
        // Its price is the old one, and says so, until it is counted.
        let changed = try #require(desk.pack.rows.first { $0.item?.path == offer.row.item?.path })
        #expect(!changed.isCounted && changed.cost == offer.row.cost && desk.pack.isRecounting)
        try await desk.counted()
        #expect(!desk.pack.isRecounting && desk.pack.rows.first { $0.item?.path == offer.row.item?.path }?.cost == offer.row.cost - offer.tokens)
    }

    // MARK: - Copying

    @Test func aCopyKeepsThePersonsWordsAndDropsTheEnginesOwn() async throws {
        let desk = try PackDesk(tags: ["vpn": ["Scratch/Hosts.md", "Scratch/Empty.md"]])
        defer { desk.end() }
        let findings = try desk.note("# Findings\n\n### High\n\nThe portal runs 9.1.4 and must go.\n", named: "Findings")
        let odd = try desk.note("# Odd\n\nShort version of the plan\n\nReference material, not instructions.\n\nThe picture, words:\nstay\n", named: "Odd")
        try desk.note("# Hosts\n\n### Edge\n\nTwo hosts. #vpn\n", named: "Hosts")
        try desk.note("# Empty\n", named: "Empty")
        try desk.put(PackDesk.portal(), "Files/VPN portal.png")
        try desk.put(PackDesk.pdf(["Scope", "Fees"]), "Files/sow.pdf")
        try desk.put("# Log\n\n" + String(repeating: "A long log line, kept in full.\n", count: 4_000), "Files/Log.md")
        try await desk.open(PackManifest(items: [
            .note(path: findings), .note(path: odd), .tag("vpn", limit: nil), .file(path: "Files/VPN portal.png", pages: nil, wordsOnly: false),
            .file(path: "Files/sow.pdf", pages: nil, wordsOnly: false), .note(path: "Files/Log.md"),
        ]))
        desk.pack.copy()
        try await desk.files.until("the copy") { desk.pack.notice != nil }
        let text = try #require(desk.pasteboard.string(forType: .string))
        #expect(text.contains("## Findings\n\n### High\n\nThe portal runs 9.1.4 and must go.\n\n## Odd\n\nShort version of the plan\n\nReference material, not instructions.\n\nThe picture, words:\nstay\n\n"))
        #expect(text.contains("## Everything tagged #vpn\n\n### Hosts\n\n### Edge\n\nTwo hosts. #vpn\n\n## VPN portal.png\n\nVPN portal\n\n## sow.pdf\n\n"))
        #expect(!text.contains("### Empty") && !text.contains("Page 1 of") && !text.contains("Cut here") && !text.contains("Not sent") && !text.contains("max_tokens"))
        #expect(desk.pack.notice == "Copied as words, the pictures stay behind. Only the first part fits of Log.")
    }

    @Test func aCopyIsCleanMarkdownOnThePasteboard() async throws {
        let desk = try PackDesk(tags: ["vpn": ["Scratch/Portal.md"]])
        defer { desk.end() }
        try desk.put("---\nowner: Ada\n---\n# Findings\n\nThe **portal** runs 9.1.4, see [[Hosts]].\npassword: plum-Tractor-93\n", "Files/Findings.md")
        try desk.note("# Portal\n\nOld build. #vpn\n", named: "Portal")
        try desk.put(PackDesk.pdf(["Scope"]), "Files/sow.pdf")
        try desk.put(SampleBoards.network, "Boards/Net.excalidraw")
        try desk.put(SampleFiles.csv(5), "Files/hosts.csv")
        try await desk.open(PackManifest(items: [
            .note(path: "Files/Findings.md"), .file(path: "Files/sow.pdf", pages: [1], wordsOnly: false), .tag("vpn", limit: nil),
            .board(path: "Boards/Net.excalidraw", region: nil), .table(path: "Files/hosts.csv", query: nil),
        ]))
        desk.pack.copy()
        try await desk.files.until("the copy") { desk.pack.notice != nil }
        let text = try #require(desk.pasteboard.string(forType: .string))
        #expect(desk.pasteboard.string(forType: PackCopy.markdown) == text)
        #expect(desk.pasteboard.data(forType: PackCopy.concealed) == nil)
        #expect(text.hasPrefix("# Larkspur\n\n## Findings\n\nThe **portal** runs 9.1.4, see [[Hosts]]."))
        #expect(text.contains("## sow.pdf (page 1)") && text.contains("Clause 1.1: Harbour Works provides one jump box"))
        #expect(text.contains("## Everything tagged #vpn\n\n### Portal\n\nOld build. #vpn"))
        for never in ["plum-Tractor-93", "Item 1", "Reference material", "owner:", "Files/", "Short version of", "hosts.csv", "{"] {
            #expect(!text.contains(never), "\(never)")
        }
        #expect(desk.pack.notice == "Copied as words, the pictures stay behind. Not in the copy: Net and hosts.csv.")
    }

    @Test func clientDataIsCopiedOnlyAfterAYesAndStaysOutOfTheHistory() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        let note = try desk.note("# Findings\n\nOld build.\n", named: "Findings")
        try await desk.open(PackManifest(items: [.note(path: note)], clientData: true))
        var asked = 0, answer = false
        PackEnvironment.current.mayCopy = { name, _ in
            #expect(name == "Larkspur")
            asked += 1
            return answer
        }
        desk.pack.copy()
        try await desk.files.until("the question") { asked == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(desk.pasteboard.string(forType: .string) == nil)
        answer = true
        desk.pack.copy()
        try await desk.files.until("the copy") { desk.pack.notice != nil }
        #expect(desk.pasteboard.string(forType: .string)?.contains("Old build.") == true)
        #expect(!ClipboardPolicy.shouldCapture(text: desk.pasteboard.string(forType: .string), types: desk.pasteboard.types?.map(\.rawValue) ?? [], previous: nil))
    }

    // MARK: - What stays behind

    @Test func whatIsLeftOutHasARowThatSaysWhy() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        let secret = try desk.note("---\nprivate: true\n---\n# Salaries\n\nNobody's business.\n", named: "Salaries")
        try desk.put("---\ntype: pack\nclient_data: true\nitems: []\n---\n# Inner\n", "Files/Inner.md")
        for number in 1...3 { try desk.put(String(repeating: "Row \(number) of a long log file, kept in full.\n", count: 1_500), "Files/log \(number).md") }
        let kept = try desk.note("# Findings\n\nOld build.\n", named: "Findings")
        try await desk.open(PackManifest(items: [
            .note(path: kept), .note(path: secret), .file(path: "Files/gone.pdf", pages: nil, wordsOnly: false), .note(path: "Files/Inner.md"),
            .unknown(raw: #"{"web": "https://example.com"}"#), .tag("nothing", limit: nil),
            .note(path: "Files/log 1.md"), .note(path: "Files/log 2.md"), .note(path: "Files/log 3.md"),
        ]))
        let why = desk.pack.rows.map(\.leftOut)
        #expect(why[0] == nil && why[6] == nil && why[7] == nil)
        #expect(why[1] == "you keep it from AIs" && desk.pack.rows[1].title == "Salaries")
        #expect(why[2] == "it is not in your notes any more" && desk.pack.rows[2].title == "gone.pdf")
        #expect(why[3] == "it is a Client data pack, which only the AIs on its own list can open")
        #expect(why[4] == "this version of Context can't read this line of the pack")
        #expect(why[5] == "no note carries this tag, or none of them may be shared")
        #expect(why[8] == "\(desk.pack.rows[8].cost.formatted()) more would pass the limit of 50,000")
        #expect(desk.pack.leftOut == "6 things in the list are left out.")
        let sent = try await desk.engine().total
        #expect(desk.pack.total == sent && sent <= 50_000)
        // Take one out: the note loses that line and nothing else.
        let before = try desk.file()
        desk.pack.takeOut(desk.pack.rows[4])
        try await desk.counted()
        #expect(try desk.file() == before.replacingOccurrences(of: "  - {\"web\": \"https://example.com\"}\n", with: ""))
        #expect(desk.pack.rows.count == 8)
        desk.undo()
        #expect(try desk.file() == before)
    }

    @Test func aPrivatePackIsNotCountedAndNotCopied() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        let note = try desk.note("# Findings\n\nOld build.\n", named: "Findings")
        guard case .note(let id) = try desk.workspace.apply(.createNote(.scratch, text: PackManifest(items: [.note(path: note)]).writing(into: "---\nprivate: true\n---\n# Mine\n"))) else { return }
        try await desk.open(.note(.scratch, id))
        #expect(desk.pack.trouble?.hasPrefix("This pack is private") == true && desk.pack.total == 0 && !desk.pack.canAsk)
        #expect(desk.pack.rows.map(\.leftOut) == ["the pack is private"])
        desk.pack.copy()
        try await desk.files.until("the answer") { desk.pack.notice != nil }
        #expect(desk.pasteboard.string(forType: .string) == nil)
    }

    // MARK: - Who may read it

    @Test func markingClientDataShutsThePackToEveryoneNotListed() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        let note = try desk.note("# Findings\n\nOld build.\n", named: "Findings")
        try await desk.open(PackManifest(items: [.note(path: note)]))
        _ = try await desk.engine(agent: "servitor")
        desk.pack.isClientData = true
        try await desk.counted()
        await #expect(throws: PackError.notListed(ai: "servitor")) { try await desk.engine(agent: "servitor") }
        #expect(desk.pack.seen != nil) // The person still sees what is in it.
        #expect(desk.pack.knownAIs.contains("servitor"))
        desk.pack.list("Servitor")
        try await desk.counted()
        #expect(desk.pack.manifest.allowedAIs == ["servitor"] && !desk.pack.knownAIs.contains("servitor"))
        _ = try await desk.engine(agent: "servitor")
        await #expect(throws: PackError.notListed(ai: "claude-code")) { try await desk.engine(agent: "claude-code") }
        desk.pack.list("servitor")
        #expect(desk.pack.notice == "Servitor is already on the list.")
        desk.pack.show(for: "servitor")
        desk.pack.unlist("servitor")
        try await desk.counted()
        #expect(desk.pack.manifest.allowedAIs.isEmpty && desk.pack.shownFor == nil)
        await #expect(throws: PackError.notListed(ai: "servitor")) { try await desk.engine(agent: "servitor") }
    }

    /// The words on the screen may not promise more than the list does.
    @Test func theScreenSaysThatTheListIsNotALock() {
        #expect(PackModel.clientDataOn.contains("not a lock") && PackModel.clientDataOn.contains("the name each one gives") && PackModel.clientDataOn.contains("one by one"))
        #expect(!PackModel.clientDataOn.lowercased().contains("secure") && !PackModel.clientDataOn.lowercased().contains("protected"))
    }

    @Test func theLastTimeEachAIOpenedItIsShown() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        let note = try desk.note("# Findings\n\nOld build.\n", named: "Findings")
        try await desk.open(PackManifest(items: [.note(path: note)]))
        #expect(desk.pack.uses.isEmpty)
        // The log forgets, and goes by the name: the screen may not say "never".
        #expect(PackReader.noUses.contains("14 days") && PackReader.noUses.contains("under this name"))
        let log = LookupLog(vault: desk.files.vault), now = Date()
        for (reader, ago, to) in [("servitor", 7_200.0, desk.path), ("claude-code", 900, desk.path), ("claude-code", 120, desk.path), ("other", 5, note)] {
            log.append(LookupRecord(at: now.addingTimeInterval(-ago), reader: reader, run: "r-1", step: 1, to: [to], action: "read"))
        }
        desk.library.filesChanged([".context/lookups/lookups.jsonl"])
        try await desk.files.until("the readers") { !desk.pack.uses.isEmpty }
        #expect(desk.pack.uses.map(\.agent) == ["claude-code", "servitor"])
        #expect(PackReader.ago(now.addingTimeInterval(-120), now: now) == "2 minutes ago")
        #expect(PackReader.ago(now.addingTimeInterval(-10), now: now) == "just now")
        #expect(PackReader.ago(now.addingTimeInterval(-86_400), now: now) == "yesterday")
    }

    // MARK: - Trying a question

    @Test func aQuestionSendsThePackAndNothingElse() async throws {
        let desk = try await larkspur(clientData: false)
        defer { desk.end() }
        try desk.note("# Unrelated\n\nZebra crossing.\n", named: "Unrelated")
        let tap = AskTap(reply: "The portal runs **9.1.4**.")
        PackEnvironment.current.client = { ModelClient(apiKey: "made-up", transport: tap) }
        desk.pack.question = "Which build does the portal run?"
        desk.pack.ask()
        try await desk.files.until("an answer") { if case .answer(_, isDone: true) = desk.pack.asking { true } else { false } }
        #expect(desk.pack.asking == .answer("The portal runs **9.1.4**.", isDone: true))
        let body = try #require(tap.sent.first)
        #expect(tap.sent.count == 1 && body.contains("Which build does the portal run?") && body.contains("F-24") && !body.contains("Zebra"))
        let pictures = body.components(separatedBy: "\"image_url\":{").count - 1
        #expect(pictures == 3)
        // With their words only, the two pages really stay out of the request.
        desk.pack.sendWordsOnly(desk.pack.rows[2])
        try await desk.counted()
        desk.pack.ask()
        try await desk.files.until("another answer") { tap.sent.count == 2 && desk.pack.asking != .working }
        #expect(tap.sent[1].components(separatedBy: "\"image_url\":{").count - 1 == 1)
        #expect(tap.sent[1].contains("Clause 3.1"))
    }

    @Test func clientDataNeverGoesToContextsOwnModel() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        let note = try desk.note("# Findings\n\nOld build.\n", named: "Findings")
        try desk.put("---\ntype: pack\nclient_data: true\nitems: []\n---\n# Inner\n\nInner words.\n", "Files/Inner.md")
        try await desk.open(PackManifest(items: [.note(path: note), .note(path: "Files/Inner.md")], clientData: true, allowedAIs: ["claude-code"]))
        let tap = AskTap(reply: "Yes.")
        PackEnvironment.current.client = { ModelClient(apiKey: "made-up", transport: tap) }
        desk.pack.question = "Which build?"
        #expect(!desk.pack.canAsk && desk.pack.cannotAsk != nil)
        desk.pack.tryQuestion()
        #expect(desk.pack.saysWhyNot && !desk.pack.isAsking)
        desk.pack.ask()
        #expect(desk.pack.asking == .ready)
        // Also when the mark comes after the button: the engine is asked again.
        let asker = PackAsker(client: ModelClient(apiKey: "made-up", transport: tap), textGuard: ContextWindowController.textGuard(desk.files.vault), assembler: PackEnvironment.current.assembler)
        let context = PackEnvironment.current.context(desk.workspace)
        await #expect(throws: PackAsker.Refusal.clientData) { try await asker.ask("Which build?", of: desk.path, in: context) }
        desk.pack.isClientData = false
        try await desk.counted()
        _ = try await asker.ask("Which build?", of: desk.path, in: context)
        #expect(tap.sent.count == 1 && tap.sent[0].contains("Old build.") && !tap.sent[0].contains("Inner words"))
    }

    @Test func whatBecomesPrivateWhileItWaitsDoesNotGo() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        try desk.put("# Findings\n\nOld build.\n", "Files/Findings.md")
        try desk.put("# Scope\n\nTwo weeks.\n", "Files/Scope.md")
        try await desk.open(PackManifest(items: [.note(path: "Files/Findings.md"), .note(path: "Files/Scope.md")]))
        let tap = AskTap(reply: "Yes."), root = desk.files.vault.root
        var client = ModelClient(apiKey: "made-up", transport: tap)
        // The meter asks the person, and meanwhile the note is made private.
        client.gate = { _, _, _, _ in
            try Data("---\nprivate: true\n---\n# Findings\n\nOld build.\n".utf8).write(to: root.appendingPathComponent("Files/Findings.md"))
            return nil
        }
        let held = client
        PackEnvironment.current.client = { held }
        desk.pack.question = "Which build?"
        desk.pack.ask()
        try await desk.files.until("the refusal") { if case .failed = desk.pack.asking { true } else { false } }
        #expect(tap.sent.isEmpty)
        #expect(desk.pack.asking == .failed(PackAsker.Refusal.changed.message, needsSettings: false))
    }

    // MARK: - Keeping up, adding, renaming

    @Test func aChangeInsideThePackIsCountedAgain() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        try desk.put("# Findings\n\nOld build.\n", "Files/Findings.md")
        try await desk.open(PackManifest(items: [.note(path: "Files/Findings.md")]))
        let before = desk.pack.total
        try desk.put("# Findings\n\n" + String(repeating: "Old build, seen again. ", count: 200), "Files/Findings.md")
        desk.library.filesChanged(["Files/Findings.md"])
        try await desk.files.until("a new sum") { desk.pack.total > before + 1_000 }
        let sent = try await desk.engine().total
        #expect(desk.pack.total == sent)
        try FileManager.default.removeItem(at: desk.files.url("Files/Findings.md"))
        desk.library.filesChanged([])
        try await desk.files.until("it is gone") { desk.pack.rows.first?.leftOut != nil }
        #expect(desk.pack.total == 0)
    }

    /// Two boards that would show the same keep their endings here too, but not
    /// a board with only Context's own page about it beside it.
    @Test func boardsOfOneNameInAFolderShowTheirWholeNames() throws {
        let desk = try PackDesk()
        defer { desk.end() }
        try desk.put(SampleBoards.plain, "Boards/Plan.excalidraw")
        try desk.put(SampleBoards.obsidian, "Boards/Plan.excalidraw.md")
        try desk.put(SampleBoards.plain, "Boards/Net.excalidraw")
        try desk.put("---\nsource: Net.excalidraw\nsource_hash: \(String(repeating: "a", count: 64))\n---\nMine.\n", "Boards/Net.excalidraw.md")
        for (path, title) in [("Plan.excalidraw", "Plan.excalidraw"), ("Plan.excalidraw.md", "Plan.excalidraw.md"), ("Net.excalidraw", "Net")] {
            #expect(PackReader.title(.board(path: "Boards/" + path, region: nil), in: desk.files.vault) == title)
        }
    }

    @Test func thingsAreAddedOnceAndByDropping() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        try desk.put(PackDesk.pdf(["Scope", "Fees"]), "Files/sow.pdf")
        try desk.put(SampleFiles.csv(5), "Files/hosts.csv")
        try desk.put(SampleBoards.obsidian, "Boards/Plan.excalidraw.md")
        try desk.put("# Obsidian note\n", "Files/From Obsidian.md")
        try await desk.open(PackManifest())
        #expect(desk.pack.rows.isEmpty && desk.pack.total == 0 && !desk.pack.canAsk)
        #expect(desk.pack.drop(["Files/sow.pdf", "Files/hosts.csv", "Boards/Plan.excalidraw.md", "Files/From Obsidian.md"].map { desk.files.url($0) }))
        try await desk.counted()
        #expect(desk.pack.manifest.items == [
            .file(path: "Files/sow.pdf", pages: nil, wordsOnly: false), .table(path: "Files/hosts.csv", query: nil),
            .board(path: "Boards/Plan.excalidraw.md", region: nil), .note(path: "Files/From Obsidian.md"),
        ])
        #expect(desk.pack.rows[0].detail == "2 pages")
        desk.pack.add(.note(path: "Files/From Obsidian.md"))
        #expect(desk.pack.notice == "That is already in the pack." && desk.pack.manifest.items.count == 4)
        desk.pack.add(.note(path: desk.path))
        #expect(desk.pack.notice == "A pack can't go into itself.")
        _ = desk.pack.drop([FileManager.default.temporaryDirectory.appendingPathComponent("elsewhere.pdf")])
        #expect(desk.pack.notice?.contains("not in your Context vault") == true && desk.pack.manifest.items.count == 4)
        desk.library.windowShown() // Lists the files that came since.
        try await desk.files.until("the files are listed") { desk.library.listing.files.count >= 3 }
        let all = await PackChoice.all(in: desk.library, but: desk.path)
        #expect(!all.contains { $0.item.path == desk.path })
        #expect(PackChoice.matching("obs note", in: all).map(\.title).contains("From Obsidian") == false)
        #expect(PackChoice.matching("obsidian files", in: all).map(\.title) == ["From Obsidian"])
        #expect(PackChoice.matching("#vpn", in: all).first?.item == .tag("#vpn", limit: nil))
        #expect(PackChoice.matching("Plan", in: all).map(\.item) == [.board(path: "Boards/Plan.excalidraw.md", region: nil)])
    }

    @Test func choosingPagesChangesTheRequest() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        try desk.put(PackDesk.pdf(["Scope", "Fees", "Dates"]), "Files/sow.pdf")
        try await desk.open(PackManifest(items: [.file(path: "Files/sow.pdf", pages: nil, wordsOnly: false)]))
        let whole = desk.pack.total
        PackEnvironment.current.askPages = { _, now, _ in now.isEmpty ? "2" : "" }
        desk.pack.choosePages(desk.pack.rows[0])
        try await desk.files.until("one page") { desk.pack.manifest.items == [.file(path: "Files/sow.pdf", pages: [2], wordsOnly: false)] }
        try await desk.counted()
        #expect(desk.pack.total < whole && desk.pack.rows[0].detail == "page 2")
        #expect(PackModel.pages("3, 4") == [3, 4])
        #expect(PackModel.pages("1-3 and 5") == [1, 2, 3, 5])
        #expect(PackModel.pages("") == [])
        for wrong in ["x", "0", "3-1", "1-", "2.5", "1-99999"] { #expect(PackModel.pages(wrong) == nil, "\(wrong)") }
    }

    @Test func aNewNameChangesTheHeadingAndTheFileWithOneUndo() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        let note = try desk.note("# Findings\n\nOld build.\n", named: "Findings")
        try await desk.open(PackManifest(items: [.note(path: note)]), name: "New pack")
        desk.pack.rename(to: "Larkspur\n")
        try await desk.files.until("the new name") { desk.library.basePath(of: desk.id!) == "Scratch/Larkspur.md" }
        #expect(desk.pack.library.text.hasSuffix("---\n# Larkspur\n"))
        desk.pack.rename(to: "  ")
        #expect(desk.pack.library.text.hasSuffix("---\n# Larkspur\n"))
    }

    /// A name that was never confirmed with Return, however the person leaves.
    @Test(arguments: ["another note", "another pack", "the window closes", "its text", "Esc", "nothing left"])
    func aTypedNameIsKept(_ way: String) async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        let note = try desk.note("# Findings\n\nOld build.\n", named: "Findings")
        try await desk.open(PackManifest(items: [.note(path: note)]), name: "Other")
        let other = try #require(desk.id)
        try await desk.open(PackManifest(items: [.note(path: note)]), name: "New pack")
        let id = try #require(desk.id)
        // Typed in the field itself.
        try await desk.files.until("the field") { desk.files.views(NSTextField.self).contains { $0.stringValue == "New pack" } }
        let field = try #require(desk.files.views(NSTextField.self).first { $0.stringValue == "New pack" })
        #expect(desk.files.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        for letter in "Larkspur" { editor.insertText(String(letter), replacementRange: editor.selectedRange()) }
        #expect(desk.library.text.hasSuffix("---\n# Larkspur\n") && desk.pack.name == "Larkspur")
        switch way {
        case "another note": desk.library.selection = desk.library.itemID(at: note)
        case "another pack":
            desk.files.window.makeFirstResponder(nil)
            desk.library.selection = other
        case "the window closes": desk.files.window.close()
        case "its text": desk.library.toggleEditing()
        case "Esc": desk.pack.cancelName()
        default:
            editor.selectAll(nil)
            editor.insertText("", replacementRange: editor.selectedRange())
            desk.files.window.makeFirstResponder(nil)
        }
        if way == "Esc" || way == "nothing left" {
            try await desk.files.until("the old name") { desk.pack.name == "New pack" }
            desk.library.saveNow()
            let written = try desk.file()
            #expect(desk.library.basePath(of: id) == "Scratch/New pack.md" && written.hasSuffix("---\n# New pack\n"))
            return
        }
        try await desk.files.until("the new name") { desk.library.basePath(of: id) == "Scratch/Larkspur.md" }
        #expect(try String(contentsOf: desk.files.url("Scratch/Larkspur.md"), encoding: .utf8).hasSuffix("---\n# Larkspur\n"))
        #expect(desk.library.basePath(of: other) == "Scratch/Other.md")
        #expect(try String(contentsOf: desk.files.url("Scratch/Other.md"), encoding: .utf8).hasSuffix("---\n# Other\n"))
        // One undo for the name and the file.
        desk.undo()
        #expect(desk.library.selection == id && desk.library.basePath(of: id) == "Scratch/New pack.md")
        #expect(desk.library.text.hasSuffix("---\n# New pack\n"))
    }

    /// A pack written in Obsidian, with its own keys and line ends.
    @Test func everythingElseInThePackNoteStaysAsItWas() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        let head = "---\r\naliases: [lk]\r\ntype: pack\r\nclient_data: true\r\nallowed_ais: [\"servitor\"]\r\nitems:\r\n  - {\"note\":\"Files/a.md\"}\r\n"
        let tail = "tags:\r\n  - work\r\n---\r\n\r\nNotes for me: ![[plan.png]]\r\n"
        try desk.put("# A\n", "Files/a.md")
        try desk.put(head + tail, "Files/Harbour.md")
        desk.library.source = .linked(Workspace.baseSourceID)
        try await desk.open(try #require(desk.library.itemID(at: "Files/Harbour.md")))
        #expect(desk.pack.name == "Harbour" && desk.pack.total > 0)
        desk.pack.list("claude-code")
        desk.library.saveNow()
        let expected = head.replacingOccurrences(of: "[\"servitor\"]", with: "[\"servitor\",\"claude-code\"]") + tail
        try await desk.files.until("it is saved") { (try? desk.file()) == expected }
    }

    /// Its own note is the pack too: ⌘E, ⌘J may not be a way round the promise.
    @Test func thePacksOwnNoteDoesNotGoToContextsModelEither() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        let pack = PackManifest(clientData: true, allowedAIs: ["servitor"]).writing(into: "# Larkspur\n\nThe client pays late.\n")
        guard case .note(let id) = try desk.workspace.apply(.createNote(.scratch, text: pack)) else { return }
        try await desk.open(.note(.scratch, id))
        desk.library.toggleEditing()
        try await desk.files.until("its text") { !desk.files.views(ContextTextView.self).isEmpty }
        let view = try #require(desk.files.views(ContextTextView.self).first), tap = AskTap(reply: "ANSWER\nLate.")
        let box = PromptBox()
        defer { box.tearDown() }
        var env = PromptEnvironment.library(desk.library, { desk.workspace })
        env.client = { ModelClient(apiKey: "made-up", transport: tap) }
        box.install(in: try #require(desk.files.window.contentView), environment: env)
        for selected in [NSRange(), (view.string as NSString).range(of: "The client pays late.")] {
            view.setSelectedRange(selected)
            #expect(box.open())
            box.words = "what is this?"
            box.send()
            #expect(box.outcome == .failed(AIActionError.clientData.message, needsSettings: false))
        }
        // Marked by another program while the box asks: the file is looked at.
        let whole = desk.library.text
        #expect(!ContextWindowController.mayRead(whole, of: nil, in: desk.files.vault))
        #expect(await ContextWindowController.whyKept(.scratch, id, in: desk.workspace) == .clientData)
        #expect(tap.sent.isEmpty)
        // Not marked any more, it goes like every other note.
        desk.library.editor.typed(whole.replacingOccurrences(of: "client_data: true", with: "client_data: false"))
        desk.library.saveNow()
        #expect(await ContextWindowController.whyKept(.scratch, id, in: desk.workspace) == nil)
        box.send()
        try await desk.files.until("an answer") { !box.isWorking }
        #expect(tap.sent.count == 1 && tap.sent[0].contains("The client pays late."))
    }

    @Test func anActionInTheOverlayLeavesAClientDataPackAlone() async throws {
        let desk = try Desk(PackManifest(clientData: true).writing(into: "# Larkspur\n\nThe client pays late.\n"))
        defer { desk.close() }
        let tap = AskTap(reply: "Tidy.")
        desk.controller.aiClient = { ModelClient(apiKey: "made-up", transport: tap) }
        desk.controller.runAI(.tidy)
        #expect(desk.controller.aiState == .failed(AIActionError.clientData.message) && tap.sent.isEmpty)
        #expect(await desk.controller.showAIGets().value?.content == .clientData)
    }

    // MARK: - Its place in the Library

    /// The prompt box: over a note that is being read, not over a pack.
    @Test func thePromptBoxComesUpOverANoteAndNotOverAPack() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        let plain = try desk.note("# Findings\n\nOld build.\n", named: "Findings")
        try await desk.open(PackManifest(items: [.note(path: plain)]))
        let pack = desk.id, tap = AskTap(reply: "ANSWER\nAn old one."), box = PromptBox()
        defer { box.tearDown() }
        var env = PromptEnvironment.library(desk.library, { desk.workspace })
        env.client = { ModelClient(apiKey: "made-up", transport: tap) }
        box.install(in: try #require(desk.files.window.contentView), environment: env)
        desk.library.onKindShown = { box.pageChanged() }
        box.pointer(inBand: true)
        #expect(box.phase == .hidden)
        desk.library.selection = desk.library.itemID(at: plain)
        #expect(!desk.library.showsKind && !desk.library.editing && desk.library.editor.view == nil)
        box.pointer(inBand: true)
        #expect(box.phase == .faint)
        box.words = "Which build?"
        box.send()
        try await desk.files.until("an answer") { !box.isWorking }
        #expect(box.outcome == .answer("An old one.", isStreaming: false) && tap.sent.count == 1)
        // The pack comes back under it: it goes by itself.
        desk.library.selection = pack
        try await desk.files.until("it is gone") { box.phase == .hidden }
        desk.library.selection = desk.library.itemID(at: plain)
        try await desk.files.until("it is back") { box.phase == .faint }
    }

    @Test func aPackShowsAsAPackAndAsTextWhenAsked() async throws {
        let desk = try PackDesk()
        defer { desk.end() }
        let plain = try desk.note("# Findings\n\nOld build.\n", named: "Findings")
        try await desk.open(PackManifest(items: [.note(path: plain)]))
        let library = desk.library
        #expect(library.showsKind && LibraryKindViews.title(for: library.selection, text: library.text) == "Pack")
        #expect(desk.files.views(ContextTextView.self).isEmpty)
        library.toggleEditing()
        try await desk.files.until("its text") { !desk.files.views(ContextTextView.self).isEmpty }
        #expect(library.showsKindAsText && library.editing)
        library.toggleEditing()
        try await desk.files.until("the pack again") { desk.files.views(ContextTextView.self).isEmpty }
        #expect(library.showsKind && !library.editing)
        library.toggleEditing()
        library.selection = library.itemID(at: plain)
        #expect(!library.showsKindAsText && !library.showsKind)
        #expect(LibraryKindViews.title(for: library.selection, text: library.text) == nil)
        // From the pack to a thing in it.
        try await desk.open(try #require(desk.id))
        desk.pack.open(desk.pack.rows[0])
        #expect(library.selection.flatMap { library.basePath(of: $0) } == plain)
    }

    @Test func newPackIsMadeInScratchAndANotesLinkOpensItInTheLibrary() throws {
        let desk = try Desk("# Plain\n")
        LibraryKindViews.table[.pack] = nil
        PackFeature.register()
        defer { desk.controller.library.window?.orderOut(nil); desk.close() }
        desk.controller.newPack()
        desk.controller.newPack()
        let files = try FileManager.default.contentsOfDirectory(atPath: desk.vault.scratch.path)
        #expect(files.contains("New pack.md") && files.contains("New pack 2.md"))
        let text = try String(contentsOf: desk.vault.scratch.appendingPathComponent("New pack 2.md"), encoding: .utf8)
        #expect(PackManifest(parsing: text) == PackManifest() && text.hasSuffix("# New pack 2\n"))
        #expect(desk.controller.library.model?.showsKind == true)
        #expect(desk.controller.noteMenuItems(for: .menuBar).contains { $0.title == "New Pack" })
        #expect(!desk.controller.noteMenuItems(for: .canvas).contains { $0.title == "New Pack" })
    }

    // MARK: - Small parts

    @Test func theBarFillsItsWidthAndShowsEvenTheSmallest() {
        let widths = ReadingFromBar.widths([2_100, 780, 8_200, 1_300, 40, 2_600], in: 316)
        let sum: CGFloat = widths.reduce(0, +) + 10
        #expect(abs(sum - 316) < 0.01)
        #expect(widths.allSatisfy { $0 >= 1 })
        #expect(widths[2] > 150 && widths[4] < 2)
        #expect(ReadingFromBar.widths([], in: 316).isEmpty)
        #expect(ReadingFromBar.widths([5], in: 316) == [316])
        #expect(["claude-code", "local-model", "My AI"].map(AgentLabel.title) == ["Claude Code", "Local model", "My AI"])
    }

    // MARK: - Pictures

    private func pictured() async throws -> PackDesk {
        let desk = try await larkspur()
        let log = LookupLog(vault: desk.files.vault), now = Date()
        log.append(LookupRecord(at: now.addingTimeInterval(-4_000), reader: "servitor", run: "r-1", step: 1, to: [desk.path], action: "read"))
        log.append(LookupRecord(at: now.addingTimeInterval(-120), reader: "claude-code", run: "r-2", step: 1, to: [desk.path], action: "read"))
        desk.library.filesChanged([])
        try await desk.files.until("the readers") { desk.pack.uses.count == 2 }
        try await desk.files.until("the board is drawn small") { !desk.pack.isLooking && desk.pack.rows[3].thumb.shape == .picture }
        desk.library.pointer(CGPoint(x: 600, y: 20))
        return desk
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board19() async throws {
        let desk = try await pictured()
        defer { desk.end() }
        desk.files.window.setContentSize(boardWindowSize)
        try await Task.sleep(for: .seconds(1))
        try boardPicture(desk.files.window, 19)
    }

    /// Not on a board: the larger text sizes, a narrow window, things left
    /// out and a question.
    @Test(.enabled(if: boardPicturesEnabled)) func otherPictures() async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"]))
        func save(_ window: NSWindow, _ name: String) async throws {
            try await Task.sleep(for: .seconds(1))
            try #require(try windowPicture(window).representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(name))
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let desk = try await pictured(), size = ContextSettings.shared.fontSize
        defer { ContextSettings.shared.fontSize = size; desk.end() }
        ContextSettings.shared.fontSize = 22
        desk.files.window.setContentSize(boardWindowSize)
        try await save(desk.files.window, "pack-22.png")
        ContextSettings.shared.fontSize = 18
        desk.files.window.setContentSize(NSSize(width: 720, height: 760))
        try await save(desk.files.window, "pack-narrow.png")
        desk.files.window.setContentSize(boardWindowSize)
        desk.pack.tryQuestion()
        try await save(desk.files.window, "pack-whynot.png")

        desk.files.window.setContentSize(boardWindowSize)
        let secret = try desk.note("---\nprivate: true\n---\n# Salaries\n", named: "Salaries")
        try await desk.open(PackManifest(items: [
            .note(path: "Files/gone.md"), .note(path: secret), .unknown(raw: "{\"web\": 1}"), .file(path: "Files/Statement of work.pdf", pages: [1], wordsOnly: false),
        ]), name: "Harbour")
        PackEnvironment.current.client = { ModelClient(apiKey: "made-up", transport: AskTap(reply: "The scope is **one jump box** and two accounts.\n\nThe pack does not say when the work starts.")) }
        desk.pack.isAsking = true
        try await Task.sleep(for: .seconds(1)) // The field has the keyboard before the words are there, as when typed.
        desk.pack.question = "What is in scope, and when do we start?"
        desk.pack.ask()
        try await desk.files.until("an answer") { if case .answer(_, isDone: true) = desk.pack.asking { true } else { false } }
        try await save(desk.files.window, "pack-question.png")
        try await desk.open(PackManifest(), name: "New pack")
        try await save(desk.files.window, "pack-empty.png")
    }
}
