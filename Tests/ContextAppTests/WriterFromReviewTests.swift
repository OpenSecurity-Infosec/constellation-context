import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
import ContextIndex
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// What must not go along, when something changed after the choice: in another
/// window, in another file, or under another name. Every client is made up.
@MainActor
@Suite(.serialized) struct WriterFromReviewTests {
    private static let page = "---\nclient: Larkspur Logistics\ntags: [report]\n---\n# What we found\n\nWe spent two weeks on it. "
    private static let autumn = "Work/Autumn report.md"
    private static var vault: [String: String] {
        [
            autumn: "---\nclient: Larkspur Logistics\ntags: [report]\n---\n# Autumn\n\n" + writerProse("autumn"),
            "Work/Plain blog.md": "# On writing #blog\n\n" + writerProse("plain"),
        ]
    }

    private func systems(_ d: WriterFromDesk, after count: Int) throws -> [String] {
        try d.transport.bodies.dropFirst(count).map { try WriterFromDesk.read($0).system }
    }

    // MARK: Two windows

    @Test func whatIsTakenOutInOneWindowDoesNotGoFromAnother() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault)
        defer { d.end() }
        let library = try await d.inLibrary()
        defer { library.writer.suggester?.close() }
        #expect(library.writer.from.plan.picks.contains { $0.id == Self.autumn } && d.picked.contains("Autumn report"))
        d.from.takeOut(Self.autumn)
        #expect(!library.writer.from.plan.picks.contains { $0.id == Self.autumn }, "the other window knows at once")
        try await d.free()
        let count = d.transport.bodies.count
        library.page.keyDown(with: d.key(42, "\\", flags: .option, in: library.page))
        try await d.until("a request") { d.transport.bodies.count > count }
        #expect(try systems(d, after: count).allSatisfy { !$0.contains("autumn") && $0.contains("plain0") })
        // Back in both, and a page that is added goes along in both.
        library.writer.from.putBack(Self.autumn)
        #expect(d.picked.contains("Autumn report"))
        try SampleFiles.write(Data(("# Todo\n\n" + writerProse("todo")).utf8), "Work/Todo.md", in: d.desk.vault.root)
        d.from.add("Work/Todo.md")
        try await d.until("it in the Library") { library.writer.from.plan.picks.contains { $0.id == "Work/Todo.md" } }
    }

    // MARK: Whose it is

    @Test func aPageWhoseProjectBecameAnotherClientsDoesNotGo() async throws {
        var files = Self.vault
        files["Projects/Old/context.md"] = "# Old\n"
        files["Projects/Old/docs/Summer.md"] = "---\ntags: [report]\n---\n" + writerProse("summer")
        let d = try await WriterFromDesk(Self.page, files)
        defer { d.end() }
        #expect(try await d.ask().system.contains("summer0"))
        try await d.free()
        let count = d.transport.bodies.count
        try d.desk.saveOutside("---\nclient: Halden Shipping\n---\n# Old\n", to: d.desk.vault.url(forRelativePath: "Projects/Old/context.md"))
        d.tv.keyDown(with: d.key(42, "\\", flags: .option))
        try await d.until("a request") { d.transport.bodies.count > count }
        #expect(try systems(d, after: count).allSatisfy { !$0.contains("summer") })
        #expect(d.leftOut["Summer"] == "it’s about Halden Shipping", "\(d.leftOut)")
    }

    @Test func aClientThatIsNewInTheVaultIsKnownBeforeTheNextRequest() async throws {
        var files = Self.vault
        files["Work/Spring report.md"] = "# Spring #report\n\n" + writerProse("spring") + " Halden had it worse.\n"
        let d = try await WriterFromDesk(Self.page, files)
        defer { d.end() }
        #expect(try await d.ask().system.contains("spring0"))
        try await d.free()
        // The index alone starts nothing here: the request has to wait for it.
        d.from.pause = .seconds(100_000)
        let count = d.transport.bodies.count
        try SampleFiles.write(Data("---\nclient: Halden Shipping\n---\n# Halden\n".utf8), "Halden.md", in: d.desk.vault.root)
        try await d.untilIndexed("Halden.md", ("client", "Halden Shipping"))
        d.desk.pump(0.1)
        // As the app does on the index's own word.
        d.from.indexChanged()
        d.tv.keyDown(with: d.key(42, "\\", flags: .option))
        try await d.until("a request") { d.transport.bodies.count > count }
        #expect(try systems(d, after: count).allSatisfy { !$0.contains("spring") })
        try await d.until("the choice") { d.leftOut["Spring report"] == "it’s about Halden Shipping" }
        #expect(try await !d.ask().system.contains("spring"))
    }

    @Test func theListFollowsANewClientByItself() async throws {
        var files = Self.vault
        files["Work/Spring report.md"] = "# Spring #report\n\n" + writerProse("spring") + " Halden had it worse.\n"
        let d = try await WriterFromDesk(Self.page, files)
        defer { d.end() }
        #expect(d.picked.contains("Spring report"))
        try SampleFiles.write(Data("---\nclient: Halden Shipping\n---\n# Halden\n".utf8), "Halden.md", in: d.desk.vault.root)
        try await d.until("a new choice") { d.leftOut["Spring report"] == "it’s about Halden Shipping" }
        // Any other note changes nothing.
        let rounds = d.from.rounds
        try SampleFiles.write(Data("# Else\n".utf8), "Else.md", in: d.desk.vault.root)
        try await d.untilIndexed("Else.md")
        d.desk.pump(0.2)
        try await d.ask()
        #expect(d.from.rounds == rounds)
    }

    @Test func withoutTheIndexNothingThatWasAddedGoes() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault)
        defer { d.end() }
        let places = WriterPlaces(vault: d.desk.vault, path: "Scratch/Now.md", reader: nil)
        let found = await WriterSources.find(places, text: Self.page, learnFrom: ["report"], added: [Self.autumn], ledger: d.ledger)
        #expect(found.sources.isEmpty && !found.sawIndex)
    }

    // MARK: Tables

    @Test func aPasswordIsCoveredUnderAnyColumnName() async throws {
        let d = try await WriterFromDesk(Self.page + "\n\n![[Findings.base]]\n\nIt held. ", [
            "Rows/Reset link.md": "---\nkind: finding\npassword: Tr0ub4dor7xQ\nseverity: high\n---\nThe link never ends.\n",
            "Findings.base": "filters:\n  and:\n    - kind == \"finding\"\nproperties:\n  password:\n    displayName: Login\n  note.severity:\n    displayName: How bad\nviews:\n  - type: table\n    name: All\n    order: [file.name, password, severity]\n",
        ])
        defer { d.end() }
        let sent = try await d.ask()
        #expect(sent.system.contains("Login: [blacked out]") && sent.system.contains("How bad: high"), "\(sent.system)")
        #expect(!sent.body.contains("Tr0ub4dor7xQ"))
    }

    @Test func aTableNoAIMaySeeGivesNotEvenItsColumns() async throws {
        let table = "filters:\n  and:\n    - kind == \"finding\"\nproperties:\n  severity:\n    displayName: Layoff round\nviews:\n  - type: table\n    name: All\n    order: [file.name, severity]\n"
        let settings = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-hidden-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: settings) }
        try Data("Secret/".utf8).write(to: settings)
        let list = HiddenList(settingsURL: settings) { String(decoding: $0, as: UTF8.self).components(separatedBy: "\n") }
        let d = try await WriterFromDesk(Self.page + "\n\n![[Secret/Findings.base]]\n\nIt held. ", [
            "Rows/Reset link.md": "---\nkind: finding\nseverity: high\n---\nThe link never ends.\n", "Secret/Findings.base": table,
        ], hiddenList: list)
        defer { d.end() }
        let sent = try await d.ask()
        #expect(!sent.system.contains("Layoff") && !sent.system.contains("Reset link"))
        #expect(d.leftOut["Findings"] == "no AI may see it", "\(d.leftOut)")
    }

    // MARK: The page's own file

    @Test func aPageWhoseFileJustBecamePrivateDoesNotGo() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault, models: ["a", "b", "c"]) { $0.settings.value.writing.askOthers = .everyTime }
        defer { d.end() }
        try await d.ask()
        try await d.free()
        d.desk.controller.flushNow()
        let count = d.transport.bodies.count, text = try d.desk.file()
        try d.desk.saveOutside(text.replacingOccurrences(of: "tags: [report]", with: "tags: [report, private]"))
        d.tv.keyDown(with: d.key(42, "\\", flags: .option))
        try await d.free()
        d.desk.pump(0.2)
        #expect(d.transport.bodies.count == count && !d.tv.string.contains("private"), "the page doesn't say so yet")
    }

    /// The names of the clients can take long in a big vault.
    @Test func aPageThatBecomesPrivateWhileTheNamesAreReadDoesNotGo() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault)
        defer { d.end() }
        try await d.ask()
        try await d.free()
        d.desk.controller.flushNow()
        d.from.pause = .seconds(100_000)
        d.from.indexChanged()
        let count = d.transport.bodies.count, text = try d.desk.file(), private_ = text.replacingOccurrences(of: "tags: [report]", with: "tags: [report, private]")
        #expect(private_ != text)
        var saves = 0
        d.from.whileNaming = {
            // The page's file may be read before this, if it is not read last.
            try? await Task.sleep(for: .milliseconds(200))
            if (try? d.desk.saveOutside(private_)) != nil { saves += 1 }
        }
        d.tv.keyDown(with: d.key(42, "\\", flags: .option))
        try await d.until("the names") { saves > 0 }
        try await d.free()
        d.desk.pump(0.2)
        #expect(d.transport.bodies.count == count)
    }

    /// A sync writes file after file: the index is never at rest.
    @Test func aRequestLeavesWhileTheIndexKeepsChanging() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault)
        defer { d.end() }
        try await d.ask()
        try await d.free()
        d.from.pause = .seconds(100_000)
        let count = d.transport.bodies.count
        var looks = 0, isOver = false
        // Longer than from one change to the next.
        d.from.whileNaming = {
            looks += 1
            try? await Task.sleep(for: .milliseconds(100))
        }
        d.from.indexChanged()
        let changing = Task {
            while !isOver {
                d.from.indexChanged()
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        defer { isOver = true; changing.cancel() }
        d.tv.keyDown(with: d.key(42, "\\", flags: .option))
        try await d.until("a request") { d.transport.bodies.count > count }
        #expect((1...2).contains(looks), "only what had changed when it was asked: \(looks)")
    }

    // MARK: Another name

    @Test func aPageTakenOutStaysOutWhenItsFileIsRenamed() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault)
        defer { d.end() }
        d.from.takeOut(Self.autumn)
        // Saved since, as every editor does: another file under the same name.
        let vault = d.desk.vault, url = vault.url(forRelativePath: Self.autumn)
        try d.desk.saveOutside(String(contentsOf: url, encoding: .utf8) + "\nAnd more.\n", to: url)
        await d.choices.followFiles(in: vault)
        try FileManager.default.moveItem(at: url, to: vault.url(forRelativePath: "Work/Fall report.md"))
        try await d.untilIndexed("Work/Fall report.md")
        let rounds = d.from.rounds
        d.from.look()
        try await d.until("a new choice") { d.from.rounds > rounds && !d.from.isLooking }
        #expect(d.leftOut["Fall report"] == "you took it out", "\(d.leftOut) \(d.picked)")
        #expect(try await !d.ask().system.contains("autumn"))
        d.from.putBack("Work/Fall report.md")
        #expect(d.picked.contains("Fall report"))
    }

    @Test func whatWasTakenOutOnAPageStaysOutWhenThePageIsRenamed() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault)
        defer { d.end() }
        d.from.takeOut(Self.autumn)
        try d.desk.workspace.apply(.renameNote(.scratch, id: d.desk.note, name: "Report"))
        d.desk.type("More. ", into: d.tv)
        try await d.until("the page by its new name") { d.from.places?.path == "Scratch/Report.md" && !d.from.isLooking }
        #expect(!d.picked.contains("Autumn report") && d.picked.contains("Plain blog"))
        #expect(try await !d.ask().system.contains("autumn"))
    }

    /// In the Library a rename may come right after a save, before the index
    /// has seen either.
    @Test func aRenameInTheLibraryTakesTheChoiceAlong() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault)
        defer { d.end() }
        guard case .note(let id) = try d.desk.workspace.apply(.createNote(.scratch, text: "# Other #report\n\n" + writerProse("other"))) else { return }
        try d.desk.workspace.apply(.renameNote(.scratch, id: id, name: "Other"))
        d.from.takeOut("Scratch/Other.md")
        try d.desk.workspace.apply(.setText(.scratch, id: id, text: "# Other #report\n\n" + writerProse("another")))
        d.desk.makeModel().rename(.note(.scratch, id), to: "Else")
        #expect(d.choices[WriterChoices.key(try #require(d.from.places))].takenOut == ["Scratch/Else.md"])
    }

    @MainActor private struct Folder {
        let vault = BaseVault(root: FileManager.default.temporaryDirectory.appendingPathComponent("ctx-choices-\(UUID().uuidString)", isDirectory: true))
        var file: URL { vault.root.appendingPathComponent(".support/pages.json") }
        func end() { try? FileManager.default.removeItem(at: vault.root) }
        func write(_ text: String, _ path: String) throws { try SampleFiles.write(Data(text.utf8), path, in: vault.root) }
        func move(_ old: String, _ new: String) throws { try FileManager.default.moveItem(at: vault.url(forRelativePath: old), to: vault.url(forRelativePath: new)) }
        func places(_ path: String) -> WriterPlaces { WriterPlaces(vault: vault, path: path) }
        func takeOut(_ path: String, on page: String, _ choices: WriterChoices) async {
            choices.change(places(page), marks: [:]) { $0.takenOut.append(path) }
            await choices.followFiles(in: vault)
        }
    }

    @Test func aPageRenamedWhileTheAppWasClosedIsKnownAgain() async throws {
        let f = Folder()
        defer { f.end() }
        try f.write("now", "Now.md")
        try f.write("autumn", "Autumn.md")
        await f.takeOut("Autumn.md", on: "Now.md", WriterChoices(file: f.file))
        try f.move("Now.md", "Then.md")
        try f.move("Autumn.md", "Fall.md")
        let later = WriterChoices(file: f.file)
        await later.followFiles(in: f.vault, opened: "Then.md")
        #expect(later[WriterChoices.key(f.places("Then.md"))].takenOut == ["Fall.md"])
        // Only its letters are other ones now.
        try f.move("Fall.md", "fall.md")
        await later.followFiles(in: f.vault)
        #expect(later[WriterChoices.key(f.places("Then.md"))].takenOut == ["fall.md"])
        // The page that hasn't heard of it still leaves the old name out.
        #expect(later.takenOut(f.places("Now.md")).isSuperset(of: ["Autumn.md", "Fall.md", "fall.md"]))
        later.putBack("Autumn.md", on: f.places("Then.md"))
        #expect(later.takenOut(f.places("Then.md")).isEmpty)
    }

    @Test func aSyncThatMakesANewFileOfItIsSeenByTheWords() async throws {
        let f = Folder()
        defer { f.end() }
        try f.write("now", "Now.md")
        try f.write("autumn", "Autumn.md")
        let choices = WriterChoices(file: nil)
        await f.takeOut("Autumn.md", on: "Now.md", choices)
        for (old, new, text) in [("Now.md", "Then.md", "now"), ("Autumn.md", "Fall.md", "autumn")] {
            try FileManager.default.removeItem(at: f.vault.url(forRelativePath: old))
            try f.write(text, new)
        }
        await choices.followFiles(in: f.vault, opened: "Then.md")
        choices.match(["Fall.md": try #require(WriterMark(of: f.vault.url(forRelativePath: "Fall.md")))], in: f.vault)
        #expect(choices[WriterChoices.key(f.places("Then.md"))].takenOut == ["Fall.md"])
    }

    @Test func aNewNoteUnderTheOldNameChangesNothingForTheRenamedOne() async throws {
        let f = Folder()
        defer { f.end() }
        try f.write("now", "Now.md")
        try f.write("autumn", "Autumn.md")
        let choices = WriterChoices(file: nil)
        await f.takeOut("Autumn.md", on: "Now.md", choices)
        try f.move("Autumn.md", "Fall.md")
        try f.write("another", "Autumn.md")
        await choices.followFiles(in: f.vault)
        #expect(Set(choices[WriterChoices.key(f.places("Now.md"))].takenOut) == ["Autumn.md", "Fall.md"])
        // In the trash it goes by no other name.
        try FileManager.default.createDirectory(at: f.vault.root.appendingPathComponent(".trash"), withIntermediateDirectories: true)
        try f.move("Fall.md", ".trash/Fall.md")
        await choices.followFiles(in: f.vault)
        #expect(choices[WriterChoices.key(f.places("Now.md"))].takenOut.contains("Fall.md"))
    }

    /// Many times: in which order they are looked at is left to chance.
    @Test func notesThatHandOnTheirNamesKeepWhatWasChosen() async throws {
        for _ in 0..<25 {
            let f = Folder()
            defer { f.end() }
            for name in ["Now", "One", "Two", "Report", "Report new", "Left", "Right", "Other"] { try f.write(name, name + ".md") }
            let choices = WriterChoices(file: f.file)
            for path in ["Report.md", "Report new.md", "Left.md"] { await f.takeOut(path, on: "Now.md", choices) }
            await f.takeOut("Other.md", on: "One.md", choices)
            await f.takeOut("Now.md", on: "Two.md", choices)
            await f.takeOut("Right.md", on: "Two.md", choices)
            await f.takeOut("Left.md", on: "Report.md", choices)
            await f.takeOut("Right.md", on: "Report new.md", choices)
            // A chain, and two pairs that swap.
            try f.move("Report.md", "Report old.md")
            try f.move("Report new.md", "Report.md")
            for (a, b) in [("Left.md", "Right.md"), ("One.md", "Two.md")] {
                try f.move(a, "Between.md")
                try f.move(b, a)
                try f.move("Between.md", b)
            }
            let later = WriterChoices(file: f.file)
            await later.followFiles(in: f.vault)
            func out(_ page: String) -> Set<String> { Set(later[WriterChoices.key(f.places(page))].takenOut) }
            #expect(out("Now.md") == ["Report old.md", "Report.md", "Right.md"])
            #expect(out("Two.md") == ["Other.md"] && out("One.md") == ["Now.md", "Left.md"], "the pages that swapped")
            #expect(out("Report old.md") == ["Right.md"] && out("Report.md") == ["Left.md"], "the pages of the chain")
            // Their marks went along: they are known by the next name too.
            try f.move("Report old.md", "Last.md")
            await later.followFiles(in: f.vault)
            #expect(out("Now.md") == ["Last.md", "Report.md", "Right.md"])
        }
    }

    /// Each round every note takes the name the one after it just gave up,
    /// while the files are being looked at.
    @Test func namesHandedOnWhileTheFilesAreLookedAtLoseNothing() async throws {
        let f = Folder()
        defer { f.end() }
        let choices = WriterChoices(file: nil), vault = f.vault, count = 12, rounds = 150
        try f.write("now", "Now.md")
        for n in 0..<count {
            try f.write("note \(n)", "\(n).md")
            choices.change(f.places("Now.md"), marks: [:]) { $0.takenOut.append("\(n).md") }
        }
        await choices.followFiles(in: vault)
        for round in 0..<rounds {
            let moving = Task.detached {
                for n in (0..<count).reversed() { try FileManager.default.moveItem(at: vault.url(forRelativePath: "\(round + n).md"), to: vault.url(forRelativePath: "\(round + n + 1).md")) }
            }
            await choices.followFiles(in: vault)
            try await moving.value
            await choices.followFiles(in: vault)
            let out = choices[WriterChoices.key(f.places("Now.md"))].takenOut
            let lost = (1...count).map { "\(round + $0).md" }.filter { !out.contains($0) }
            guard lost.isEmpty else {
                Issue.record("round \(round): \(lost) are no longer left out")
                return
            }
        }
    }

    @Test func aNewNoteUnderAnOldNameIsNotTheRenamedOne() async throws {
        let f = Folder()
        defer { f.end() }
        for name in ["Now", "Other", "Third"] { try f.write(name, name + ".md") }
        let choices = WriterChoices(file: nil)
        func rename(_ old: String, _ new: String) throws {
            try f.move(old, new)
            WriterChoices.renamed(f.vault.url(forRelativePath: old), to: f.vault.url(forRelativePath: new))
        }
        await f.takeOut("Other.md", on: "Now.md", choices)
        try rename("Other.md", "Else.md")
        #expect(choices.takenOut(f.places("Now.md")) == ["Other.md", "Else.md"], "a list from before still has the old name")
        try f.write("new", "Other.md")
        #expect(choices.takenOut(f.places("Now.md")) == ["Else.md"])
        choices.putBack("Other.md", on: f.places("Now.md"))
        #expect(choices.takenOut(f.places("Now.md")) == ["Else.md"], "the renamed one stays out")

        try rename("Now.md", "Then.md")
        #expect(choices[WriterChoices.key(f.places("Now.md"))].takenOut == ["Else.md"], "a page that hasn't heard of it")
        try f.write("new", "Now.md")
        #expect(choices[WriterChoices.key(f.places("Now.md"))].isEmpty)
        await f.takeOut("Third.md", on: "Now.md", choices)
        choices.putBack("Third.md", on: f.places("Now.md"))
        #expect(choices.takenOut(f.places("Now.md")).isEmpty, "put back, and not Then's")
        #expect(choices.takenOut(f.places("Then.md")) == ["Else.md"])

        // A window that hears of the rename only now takes nothing from the new page.
        await f.takeOut("Third.md", on: "Now.md", choices)
        choices.pageMoved(f.places("Now.md"), to: f.places("Then.md"))
        #expect(choices.takenOut(f.places("Now.md")) == ["Third.md"] && choices.takenOut(f.places("Then.md")) == ["Else.md"])
    }

    /// The look at the files sees the page before it is renamed, and is over
    /// when a new page has its name and choices of its own.
    @Test func aRenameWhileTheFilesAreLookedAtMixesUpNoPages() async throws {
        let f = Folder()
        defer { f.end() }
        for name in ["Now", "Other", "Third"] { try f.write(name, name + ".md") }
        let choices = WriterChoices(file: nil)
        var isDone = false
        choices.whileFollowing = {
            guard !isDone else { return }
            isDone = true
            try f.move("Now.md", "Then.md")
            WriterChoices.renamed(f.vault.url(forRelativePath: "Now.md"), to: f.vault.url(forRelativePath: "Then.md"))
            try f.write("new", "Now.md")
            choices.change(f.places("Now.md"), marks: [:]) { $0.takenOut.append("Third.md") }
        }
        // The page has no mark yet, so nothing else says that it changed.
        await f.takeOut("Other.md", on: "Now.md", choices)
        await choices.followFiles(in: f.vault)
        #expect(isDone && choices.takenOut(f.places("Now.md")) == ["Third.md"])
        #expect(choices.takenOut(f.places("Then.md")) == ["Other.md"])
    }

    @Test func aPageThatHasNotHeardOfItsNewNameCanPutEverythingBack() async throws {
        let f = Folder()
        defer { f.end() }
        for name in ["Now", "Other"] { try f.write(name, name + ".md") }
        let choices = WriterChoices(file: nil)
        await f.takeOut("Other.md", on: "Now.md", choices)
        try f.move("Now.md", "Then.md")
        await choices.followFiles(in: f.vault)
        choices.putBack("Other.md", on: f.places("Now.md"))
        #expect(choices.takenOut(f.places("Now.md")).isEmpty && choices.takenOut(f.places("Then.md")).isEmpty)
    }
}
