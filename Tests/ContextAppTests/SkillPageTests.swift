import AppKit
@testable import ContextApp
import ContextDocuments
import ContextDomain
import ContextHarness
import ContextIndex
@testable import ContextStore
import ContextVault
import Foundation
import SwiftUI
import Testing

/// A temp vault with skills, a stand-in for the other app's folder, and the
/// real index and Library.
@MainActor
final class SkillBench {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-skills-\(UUID().uuidString)", isDirectory: true)
    let desk: FileDesk
    let index: AppIndex
    let shelf: SkillShelf
    var root: URL { desk.vault.root }
    var claude: URL { folder.appendingPathComponent("claude/skills", isDirectory: true) }

    init(_ prepare: (URL) throws -> Void) async throws {
        SkillFeature.install(FeatureHost())
        desk = try FileDesk(prepare)
        let places = SkillPlaces(index: folder.appendingPathComponent("support/index.sqlite"), claude: folder.appendingPathComponent("claude/skills", isDirectory: true), registry: .standard)
        index = AppIndex(databaseURL: places.index, registry: .standard)
        shelf = SkillShelves.open(desk.vault.root, places)
        index.start(vaultRoot: desk.vault.root)
        try await until("the index") { (try? await self.index.find("", inProject: nil).notice) == .some(nil) }
    }

    func end() {
        SkillShelves.close(root)
        index.closeForQuit(waitingAtMost: .seconds(30))
        desk.end()
        try? FileManager.default.removeItem(at: folder)
    }

    func until(_ what: String, _ condition: () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(300)
        while ContinuousClock.now < end {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Waited too long: \(what)")
        throw CancellationError()
    }

    func write(_ path: String, _ text: String, in base: URL? = nil) throws {
        try SampleFiles.write(Data(text.utf8), path, in: base ?? root)
    }

    func text(_ path: String, in base: URL? = nil) -> String? {
        try? String(contentsOf: (base ?? root).appendingPathComponent(path), encoding: .utf8)
    }

    func used(_ skill: String, _ note: String?, by reader: String, daysAgo: Int) throws {
        let ledger = try SkillLedger(path: SkillLedger.url(besideIndex: folder.appendingPathComponent("support/index.sqlite")).path)
        defer { ledger.close() }
        try ledger.record(SkillUse(skill: skill, note: note, reader: reader, at: Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date(), tokens: 440))
    }

    /// Opens the skill in the Library, as a click on it does.
    func open(_ skill: String) async throws -> SkillPageModel {
        let path = "Skills/\(skill)/SKILL.md"
        desk.model.selection = SkillPageModel.itemID(path, in: desk.model)
        try await until("the skill's text") { !self.desk.model.text.isEmpty }
        let page = SkillPageModel(path: path, library: desk.model)
        await page.look()
        return page
    }

    /// The words of a skill as the boards have it, made up.
    static let report = """
        ---
        name: client-report
        description: "Write a client report the way we do it. Use for reports, retests and summaries."
        license: MIT # kept
        metadata:
          author: example
          context-tags: "report retest"
          context-folders: "Clients/"
        ---
        # client-report

        ## Lead with what it means

        Say in two sentences what someone could do to the client and how hard it would be. Tools and methods come later.

        ## Then the findings

        Worst first. Use [[severity-words]] for the ratings. If two of them chain together, say so before you list them.

        ## Always check

        - [ ] Names, dates and scope against the statement of work
        - [ ] Every finding has evidence, or says it\u{2019}s missing

        """
    static let words = "---\nname: severity-words\ndescription: one meaning for each rating.\nmetadata:\n  context-tags: \"retest\"\n---\nCritical, high, medium.\n"
}

private extension SkillPageModel {
    var claude: SkillCopyLine? { card?.copies.first { $0.id == "claude-code" } }
}

@MainActor
@Suite(.serialized) struct SkillPageTests {
    private func bench(_ more: (URL) throws -> Void = { _ in }) async throws -> SkillBench {
        try await SkillBench { root in
            try SampleFiles.write(Data(SkillBench.report.utf8), "Skills/client-report/SKILL.md", in: root)
            try SampleFiles.write(Data(SkillBench.words.utf8), "Skills/severity-words/SKILL.md", in: root)
            try more(root)
        }
    }

    // MARK: - Copies

    @Test func theSwitchPutsACopyThereAndTakesItAwayAgain() async throws {
        let bench = try await bench()
        defer { bench.end() }
        let page = try await bench.open("client-report")
        let off = try #require(page.claude)
        #expect(page.card?.copies.map(\.name) == ["Claude Code"], "only an app Context can really reach")
        #expect(off.words == "not there" && off.isOn(canGo: true) == false)
        #expect(!FileManager.default.fileExists(atPath: bench.claude.path), "looking makes nothing over there")
        await page.put(in: off)
        #expect(bench.text("client-report/SKILL.md", in: bench.claude) == SkillBench.report)
        #expect(bench.text("severity-words/SKILL.md", in: bench.claude) == nil, "one skill, not all of them")
        let on = try #require(page.claude)
        #expect(on.words == "same as here" && on.isOn(canGo: true) == true && page.problem == nil)
        await page.takeAway(from: on)
        #expect(bench.text("client-report/SKILL.md", in: bench.claude) == nil && page.claude?.words == "not there")
    }

    @Test func anEditHereMakesTheCopyOneBehindUntilUpdate() async throws {
        let bench = try await bench()
        defer { bench.end() }
        let page = try await bench.open("client-report")
        await page.put(in: try #require(page.claude))
        #expect(page.add("#summary"))
        // The page looks by itself after a change.
        try await bench.until("one edit behind") { page.claude?.words == "one edit behind" }
        let behind = try #require(page.claude)
        #expect(behind.isOn(canGo: true) == true)
        #expect(bench.text("client-report/SKILL.md", in: bench.claude) == SkillBench.report, "nothing goes there by itself")
        await page.put(in: behind)
        #expect(page.claude?.words == "same as here")
        #expect(bench.text("client-report/SKILL.md", in: bench.claude) == bench.text("Skills/client-report/SKILL.md"))
    }

    // Proof line of the card.
    @Test func anEditOverThereSaysSoAndIsNeverOverwritten() async throws {
        let bench = try await bench()
        defer { bench.end() }
        let page = try await bench.open("client-report")
        await page.put(in: try #require(page.claude))
        let theirs = SkillBench.report.replacingOccurrences(of: "Worst first.", with: "Worst first, always.")
        try bench.write("client-report/SKILL.md", theirs, in: bench.claude)
        await page.look()
        let edited = try #require(page.claude)
        #expect(edited.words == "edited over there" && edited.look == .live)
        #expect(edited.isOn(canGo: true) == nil && edited.canCompare, "no switch that would do nothing")
        // Whoever presses anyway gets a sentence, and the edit stays.
        await page.put(in: edited)
        #expect(page.problem != nil && bench.text("client-report/SKILL.md", in: bench.claude) == theirs)
        await page.takeAway(from: edited)
        #expect(page.problem?.contains("stays there") == true && bench.text("client-report/SKILL.md", in: bench.claude) == theirs)
        #expect(page.add("#summary"))
        try await bench.until("edited in both") { page.claude?.words == "edited in both" }

        // Show me: this side is chosen until the person says otherwise, and
        // looking changes nothing.
        await page.showMe(try #require(page.claude))
        var choice = try #require(page.choice)
        #expect(choice.differing.count == 2 && choice.text == bench.text("Skills/client-report/SKILL.md"))
        #expect(bench.text("client-report/SKILL.md", in: bench.claude) == theirs)
        // Their words for the findings, and the new tag from here.
        let findings = try #require(choice.differing.first { if case .differ(_, _, let there) = $0 { there.joined().contains("always") } else { false } })
        choice.theirs = [findings.id]
        await page.use(choice)
        #expect(page.problem == nil && page.choice == nil)
        let both = try #require(bench.text("Skills/client-report/SKILL.md"))
        #expect(both.contains("Worst first, always.") && both.contains("summary\""))
        #expect(bench.text("client-report/SKILL.md", in: bench.claude) == both && page.claude?.words == "same as here")
        // What was over there is kept.
        let kept = FileManager.default.enumerator(at: bench.folder.appendingPathComponent("claude"), includingPropertiesForKeys: nil)?
            .compactMap { ($0 as? URL).flatMap { try? String(contentsOf: $0, encoding: .utf8) } } ?? []
        #expect(kept.contains(theirs))
    }

    @Test func aCopyEditedWhileTheTwoAreOnScreenIsLeftAlone() async throws {
        let bench = try await bench()
        defer { bench.end() }
        let page = try await bench.open("client-report")
        await page.put(in: try #require(page.claude))
        try bench.write("client-report/SKILL.md", SkillBench.report + "one\n", in: bench.claude)
        await page.look()
        await page.showMe(try #require(page.claude))
        let choice = try #require(page.choice)
        try bench.write("client-report/SKILL.md", SkillBench.report + "one and two\n", in: bench.claude)
        await page.use(choice)
        #expect(page.problem != nil)
        #expect(bench.text("client-report/SKILL.md", in: bench.claude) == SkillBench.report + "one and two\n")
    }

    @Test func aSkillThatWasThereFirstIsNotContextsToChange() async throws {
        let bench = try await bench()
        defer { bench.end() }
        try bench.write("client-report/SKILL.md", "---\nname: client-report\ndescription: Another one.\n---\nMine.\n", in: bench.claude)
        let page = try await bench.open("client-report")
        let copy = try #require(page.claude)
        #expect(copy.words == "a different one is there" && copy.isOn(canGo: true) == nil && copy.canCompare)
        // The very same file, put there by somebody else: no switch either.
        try bench.write("client-report/SKILL.md", SkillBench.report, in: bench.claude)
        await page.look()
        #expect(page.claude?.words == "same as here" && page.claude?.isOn(canGo: true) == nil)
    }

    @Test func aSkillThatIsALinkOverThereSaysSo() async throws {
        let bench = try await bench()
        defer { bench.end() }
        let elsewhere = bench.folder.appendingPathComponent("elsewhere", isDirectory: true)
        try SampleFiles.write(Data("---\nname: client-report\ndescription: Another.\n---\n".utf8), "SKILL.md", in: elsewhere)
        try FileManager.default.createDirectory(at: bench.claude, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: bench.claude.appendingPathComponent("client-report"), withDestinationURL: elsewhere)
        let page = try await bench.open("client-report")
        let linked = try #require(page.claude)
        #expect(linked.words == "a link is there" && !linked.canCompare && linked.isOn(canGo: true) == nil, "nothing to press that can't work")
        // Whoever presses anyway is told about the right place.
        await page.showMe(linked)
        #expect(page.choice == nil && page.problem?.contains("over there") == true)
        try FileManager.default.removeItem(at: bench.claude.appendingPathComponent("client-report"))
        try bench.write("client-report/SKILL.md", SkillBench.report, in: bench.claude)
        try FileManager.default.createSymbolicLink(at: bench.claude.appendingPathComponent("client-report/more.md"), withDestinationURL: elsewhere)
        await page.look()
        #expect(page.claude?.words == "has a link in it" && page.claude?.canCompare == false)
    }

    @Test func theSameEditOnBothSidesCanStillBeSwitchedOff() async throws {
        let bench = try await bench()
        defer { bench.end() }
        let page = try await bench.open("client-report")
        await page.put(in: try #require(page.claude))
        let edited = SkillBench.report.replacingOccurrences(of: "Worst first.", with: "Worst first, always.")
        try bench.write("client-report/SKILL.md", edited, in: bench.claude)
        try bench.write("Skills/client-report/SKILL.md", edited)
        await page.look()
        let same = try #require(page.claude)
        #expect(same.words == "same as here" && same.isOn(canGo: true) == true)
        await page.takeAway(from: same)
        #expect(page.problem == nil && page.claude?.words == "not there")
        #expect(bench.text("client-report/SKILL.md", in: bench.claude) == nil)
    }

    /// The person's list names a folder inside the skill's own.
    @Test func aWordFileInAFolderKeptFromAIsIsNotCopied() async throws {
        let settings = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-hidden-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: settings) }
        try Data("[\"Skills/client-report/Halden/\"]".utf8).write(to: settings)
        let bench = try await bench {
            try SampleFiles.write(Data(), "Skills/client-report/Halden/secret.docx", in: $0)
            try SampleFiles.word("Skills/client-report/Halden/secret.docx", in: $0)
        }
        defer { bench.end() }
        let claude = bench.folder.appendingPathComponent("claude2/skills")
        var places = SkillPlaces(index: bench.folder.appendingPathComponent("support2/index.sqlite"), claude: claude, registry: .standard)
        places.hiddenList = HiddenList(settingsURL: settings) { try JSONDecoder().decode([String].self, from: $0) }
        let shelf = SkillShelf(root: bench.root, places: places)
        defer { shelf.close() }
        await #expect(throws: SkillCopyError.hiddenFromAIs) { try await shelf.put("client-report", in: "claude-code") }
        #expect(!FileManager.default.fileExists(atPath: claude.appendingPathComponent("client-report").path))
    }

    @Test func scriptsGoOnlyAfterAYes() async throws {
        let bench = try await bench { try SampleFiles.write(Data("#!/bin/sh\necho hello\n".utf8), "Skills/client-report/scripts/count.sh", in: $0) }
        defer { bench.end() }
        let page = try await bench.open("client-report")
        #expect(page.card?.files == ["scripts/count.sh"])
        var asked: [[String]] = [], answer = false
        page.askAboutScripts = { names, _ in asked.append(names); return answer }
        await page.put(in: try #require(page.claude))
        #expect(asked == [["scripts/count.sh"]] && page.claude?.words == "not there" && page.problem == nil)
        answer = true
        await page.put(in: try #require(page.claude))
        #expect(asked.count == 2 && page.claude?.words == "same as here")
    }

    @Test func aPrivateOrBrokenSkillGoesNowhere() async throws {
        let bench = try await bench { root in
            try SampleFiles.write(Data("---\nname: secret-words\ndescription: x\nprivate: true\n---\nx\n".utf8), "Skills/secret-words/SKILL.md", in: root)
            try SampleFiles.write(Data("# no front matter\n".utf8), "Skills/broken/SKILL.md", in: root)
        }
        defer { bench.end() }
        let hidden = try await bench.open("secret-words")
        #expect(hidden.card?.isHidden == true)
        await hidden.put(in: try #require(hidden.claude))
        #expect(hidden.problem?.contains("kept from AIs") == true && bench.text("secret-words/SKILL.md", in: bench.claude) == nil)
        let broken = try await bench.open("broken")
        #expect(SkillPageModel.warning(SkillFile(parsing: bench.desk.model.text), folder: "broken") != nil)
        await broken.put(in: try #require(broken.claude))
        #expect(broken.problem != nil && bench.text("broken/SKILL.md", in: bench.claude) == nil)
    }

    /// The page's model goes when another note is opened. Its steps stay.
    @Test func undoWorksAfterThePageIsGone() async throws {
        let bench = try await bench { try SampleFiles.write(Data("# Halden report\n".utf8), "Clients/Halden report.md", in: $0) }
        defer { bench.end() }
        let undo = try #require(bench.desk.window.undoManager)
        undo.removeAllActions()
        undo.groupsByEvent = false
        weak var gone: SkillPageModel?
        func change() async throws {
            let page = try await bench.open("client-report")
            gone = page
            undo.beginUndoGrouping()
            page.remove(tag: "report")
            undo.endUndoGrouping()
        }
        try await change()
        #expect(bench.text("Skills/client-report/SKILL.md")?.contains("\"retest\"") == true)
        let library = bench.desk.model
        library.selection = SkillPageModel.itemID("Clients/Halden report.md", in: library)
        try await bench.until("the note") { library.text == "# Halden report\n" }
        library.selection = SkillPageModel.itemID("Skills/severity-words/SKILL.md", in: library)
        try await bench.until("the other skill") { library.text == SkillBench.words }
        try await bench.until("the page's model to go") { gone == nil }
        #expect(undo.canUndo && undo.undoActionName == "Remove from Skill")
        undo.undo()
        #expect(bench.text("Skills/client-report/SKILL.md") == SkillBench.report, "byte for byte")
        #expect(library.text == SkillBench.words, "the open skill is left alone")
        undo.redo()
        #expect(bench.text("Skills/client-report/SKILL.md")?.contains("\"retest\"") == true)
    }

    /// The step after Show me too, and it is not a step to go back to again.
    @Test func undoAfterShowMeWorksOnceThePageIsGone() async throws {
        let bench = try await bench()
        defer { bench.end() }
        let undo = try #require(bench.desk.window.undoManager)
        weak var gone: SkillPageModel?
        func change() async throws {
            let page = try await bench.open("client-report")
            gone = page
            await page.put(in: try #require(page.claude))
            try bench.write("client-report/SKILL.md", SkillBench.report.replacingOccurrences(of: "Worst first.", with: "Worst first, always."), in: bench.claude)
            await page.look()
            undo.removeAllActions()
            await page.showMe(try #require(page.claude))
            var choice = try #require(page.choice)
            choice.theirs = Set(choice.differing.map(\.id))
            await page.use(choice)
            #expect(page.problem == nil)
        }
        try await change()
        #expect(bench.text("Skills/client-report/SKILL.md")?.contains("always") == true)
        bench.desk.model.selection = SkillPageModel.itemID("Skills/severity-words/SKILL.md", in: bench.desk.model)
        try await bench.until("the other skill") { bench.desk.model.text == SkillBench.words }
        try await bench.until("the page's model to go") { gone == nil }
        #expect(undo.canUndo)
        undo.undo()
        try await bench.until("the text from before") { bench.text("Skills/client-report/SKILL.md") == SkillBench.report }
        #expect(!undo.canUndo)
    }

    // MARK: - What it comes with

    @Test func tagsAndFoldersChangeOneLineAndComeBackWithOneUndo() async throws {
        let bench = try await bench()
        defer { bench.end() }
        let page = try await bench.open("client-report")
        let undo = try #require(bench.desk.window.undoManager)
        undo.removeAllActions()
        undo.groupsByEvent = false
        func step(_ body: () -> Void) { undo.beginUndoGrouping(); body(); undo.endUndoGrouping() }
        step { #expect(page.add("#summary")) }
        #expect(bench.text("Skills/client-report/SKILL.md") == SkillBench.report.replacingOccurrences(of: "\"report retest\"", with: "\"report retest summary\""))
        #expect(bench.desk.model.text.contains("retest summary"), "the page shows it")
        undo.undo()
        #expect(bench.text("Skills/client-report/SKILL.md") == SkillBench.report, "byte for byte")
        step { #expect(page.add("Client Work/")) }
        let file = SkillFile(parsing: bench.text("Skills/client-report/SKILL.md") ?? "")
        #expect(file?.contextFolders == ["Clients", "Client Work"] && file?.isValid(folder: "client-report") == true)
        step { page.remove(folder: "Clients") }
        #expect(SkillFile(parsing: bench.text("Skills/client-report/SKILL.md") ?? "")?.contextFolders == ["Client Work"])
        #expect(!page.add("two words") && page.problem != nil)
        #expect(!page.add("../up/"))
    }

    @Test func theLastTagTakesItsLineWithIt() {
        func made(_ text: String, _ tags: [String], _ folders: [String]) -> PropertyValue? { SkillMetadata.value(tags: tags, folders: folders, in: text) }
        let head = "---\nname: a\ndescription: b\n"
        #expect(made(head + "---\n", ["x"], []) == .asWritten(["metadata:", "  context-tags: \"x\""]))
        #expect(made(head + "metadata:\n    context-tags: \"x\"\n---\n", [], []) == .remove)
        #expect(made(head + "metadata:\n  author: me # who\n  context-tags: x\n---\n", [], ["A"]) == .asWritten(["metadata:", "  author: me # who", "  context-folders: \"A/\""]))
        #expect(made(head + "metadata: {author: me}\n---\n", ["x"], []) == nil, "left alone")
        #expect(made("no front matter\n", ["x"], []) == nil)
        #expect(SkillMetadata.addition("Report") == .tag("report") && SkillMetadata.addition("#q3/report") == .tag("q3/report"))
        #expect(SkillMetadata.addition("/Clients/") == .folder("Clients"))
        for bad in ["", "#", "#1", "a b", "a\"b", ".git/", "x\ny/"] { #expect(SkillMetadata.addition(bad) == nil, "\(bad)") }
    }

    // MARK: - The page

    @Test func theTextIsSplitAsItIsWritten() {
        let blocks = SkillBlock.blocks("## One\nfirst\nsecond\n\n- a\n  - b\n- [x] done\n1. n\n> q\n\n```sh\n# not a heading\n- [ ] no\n```\n---\n![[p.png]]\n```\nopen")
        #expect(blocks == [
            .heading(2, "One"), .paragraph("first\nsecond"), .item(mark: "\u{2022}", "a", depth: 0), .item(mark: "\u{2022}", "b", depth: 1),
            .check("done", done: true, depth: 0), .item(mark: "1.", "n", depth: 0), .quote("q"), .code("# not a heading\n- [ ] no"), .rule,
            .image("![[p.png]]"), .code("open"),
        ])
        #expect(SkillBlock.blocks("").isEmpty && SkillBlock.blocks("#tag here") == [.paragraph("#tag here")])
        let file = SkillFile(parsing: SkillBench.report)
        #expect(SkillPage.subtitle(file, isRight: true) == "Skill \u{00B7} comes with #report, #retest and Clients/")
        #expect(!SkillPage.body(file, SkillBench.report).contains("# client-report\n"), "the name is the title already")
    }

    @Test func onlyASkillFileOfTheBaseVaultHasThePage() {
        SkillFeature.install(FeatureHost())
        func kind(_ vault: String, _ path: String) -> Bool {
            LibraryKindViews.title(for: .linked(VaultNoteRef(vaultID: vault, noteID: path)), text: "x") == "Skills"
        }
        #expect(kind(Workspace.baseSourceID, "Skills/a/SKILL.md"))
        #expect(!kind("other", "Skills/a/SKILL.md") && !kind(Workspace.baseSourceID, "Skills/a/note.md") && !kind(Workspace.baseSourceID, "Skills/SKILL.md"))
        #expect(!kind(Workspace.baseSourceID, "Work/Skills/a/SKILL.md"))
    }

    @Test func latelySaysWhoAndWhenAndALinkOpensTheNote() async throws {
        let bench = try await bench { try SampleFiles.write(Data("# Halden report\n".utf8), "Clients/Halden report.md", in: $0) }
        defer { bench.end() }
        try bench.used("client-report", "Clients/Halden report.md", by: "claude-code", daysAgo: 1)
        try bench.used("client-report", "Clients/Gone.md", by: "servitor", daysAgo: 0)
        let page = try await bench.open("client-report")
        #expect(page.card?.uses.map(\.note) == ["Clients/Gone.md", "Clients/Halden report.md"])
        #expect(page.card?.notesThere == ["Clients/Halden report.md"], "a note that is gone is not a link")
        #expect(SkillPlacesColumn.reader("claude-code") == "Claude Code" && SkillPlacesColumn.day(Date()) == "Today")
        page.open("Clients/Halden report.md")
        try await bench.until("the note") { bench.desk.model.text == "# Halden report\n" }
        page.follow("severity-words")
        try await bench.until("the other skill") { bench.desk.model.text == SkillBench.words }
    }

    /// Drawn in the Library, at both text sizes, wide and narrow, to be read
    /// and to be edited, a long one and one with nothing in it.
    @Test(arguments: [18.0, 22.0]) func thePageIsDrawn(size: Double) async throws {
        let was = ContextSettings.shared.fontSize
        defer { ContextSettings.shared.fontSize = was; ContextTheme.themeChanged() }
        ContextSettings.shared.fontSize = size
        ContextTheme.themeChanged()
        let bench = try await bench { root in
            let long = "---\nname: long-one\ndescription: Long.\n---\n" + (0..<600).map { "## Part \($0)\n\nWords and **more** words with `code`.\n" }.joined()
            try SampleFiles.write(Data(long.utf8), "Skills/long-one/SKILL.md", in: root)
            try SampleFiles.write(Data("---\nname: bare\n---\n".utf8), "Skills/bare/SKILL.md", in: root)
        }
        defer { bench.end() }
        for skill in ["client-report", "long-one", "bare"] {
            _ = try await bench.open(skill)
            for width in [1180.0, 700.0] {
                bench.desk.window.setContentSize(NSSize(width: width, height: 700))
                try await bench.until("the page of \(skill)") { bench.desk.views(NSScrollView.self).count >= (width > 860 ? 2 : 1) }
                // ⌘E turns the page itself to its text, not to the plain editor.
                bench.desk.model.toggleEditing()
                #expect(bench.desk.model.editing && !bench.desk.model.showsKindAsText && !bench.desk.model.showsKind)
                try await bench.until("the editor") { bench.desk.model.editor.view?.window != nil }
                bench.desk.model.toggleEditing()
                try await bench.until("reading again") { bench.desk.model.editor.view == nil }
            }
        }
    }
}
