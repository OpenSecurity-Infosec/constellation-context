import AppKit
@testable import ContextApp
import ContextAutomation
import ContextDocuments
import ContextDomain
import ContextIndex
@testable import ContextStore
@testable import ContextVault
import CryptoKit
import Foundation
import SwiftUI
import Testing

/// "What the AI reads", in the real Library on a temp vault.
@MainActor
@Suite(.serialized) struct AIReadingTests {
    private func text(_ desk: FileDesk, _ path: String) -> String? { try? String(contentsOf: desk.url(path), encoding: .utf8) }

    private func write(_ desk: FileDesk, _ text: String, _ path: String) throws { try SampleFiles.write(Data(text.utf8), path, in: desk.vault.root) }

    private func hash(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }

    private func companion(_ source: String, _ hash: String, _ marks: [String], _ extra: String = "") -> String {
        "---\nsource: \(source)\nsource_hash: \(hash)\n" + (marks.isEmpty ? "" : "leave_out:\n" + marks.map { "  - \"\($0)\"\n" }.joined()) + extra + "---\nMine.\n"
    }

    /// Opens the panel on a file and waits for its list or sentence.
    @discardableResult
    private func panel(_ desk: FileDesk, _ path: String) async throws -> AIReading {
        try await desk.open(path)
        if !desk.model.ai.isOpen { desk.model.toggleAIReading() }
        let end = ContinuousClock.now + .seconds(600)
        try await desk.until("the panel for \(path)") {
            // macOS isn't always ready to look for words in a picture.
            if desk.model.ai.mayRetry, desk.model.ai.sentence?.contains("Text recognition isn't ready") == true, ContinuousClock.now < end {
                desk.model.ai.tryAgain()
            }
            return desk.model.ai.reading?.path == path
        }
        return try #require(desk.model.ai.reading)
    }

    private func again(_ desk: FileDesk, _ what: String, _ condition: @escaping (AIReading) -> Bool) async throws {
        desk.model.ai.look()
        try await desk.until(what) { desk.model.ai.reading.map(condition) == true }
    }

    private static let list = "Alpha is public.\n\nBravo is a secret plan.\n\nCharlie is public.\n"

    // MARK: - What the tools give

    private func tools(_ desk: FileDesk) -> Automation {
        var limits = HandoverLimits()
        (limits.seconds, limits.readerSeconds) = (7_200, 7_200)
        let maker = HandoverMaker(limits: limits)
        return Automation(
            vault: desk.vault, tools: ToolRegistry([ReadFileTool(maker: maker), ReadNoteTool(maker: maker), PrintContextTool()]),
            indexURL: desk.vault.state.appendingPathComponent("absent.sqlite"))
    }

    /// Nil when the AI is told that there is no such file, or not yet.
    private func readFile(_ desk: FileDesk, _ path: String) async -> String? {
        try? await tools(desk).call("read_file", arguments: [
            "path": .string(path), "forms": .array([.string("words")]), "max_tokens": .integer(25_000),
        ]).plainText
    }

    private func squeezed(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    /// Every kept part in this order in the tool's answer, and beside them
    /// nothing but the tool's own few words.
    private func compare(_ desk: FileDesk, _ path: String) async throws {
        let reading = try #require(desk.model.ai.reading)
        let answer = await readFile(desk, path)
        guard reading.standing.isOut else { return #expect(answer == nil, "\(path)") }
        if reading.isNameOnly {
            #expect(answer?.contains("Context can't read what is in it yet") == true, "\(path)")
            let note = try? await tools(desk).call("read_note", arguments: ["path": .string(path)]).plainText
            #expect((note?.contains("VPN") == true) == reading.isNote, "\(path)")
            return #expect(AIReadingPanel.Words.summary(reading, isKept: false, leftOut: 0).contains("open this as a note") == reading.isNote)
        }
        var rest = Substring(squeezed(try #require(answer, "\(path)"))), between = ""
        for row in reading.rows where !row.isLeftOut {
            let words = squeezed(row.text)
            guard !words.isEmpty else { continue }
            let range = try #require(rest.range(of: words), "\(path) \(row.id)")
            between += rest[..<range.lowerBound] + "|"
            rest = rest[range.upperBound...]
        }
        between += rest
        for row in reading.rows where row.isLeftOut && row.text.count > 3 { #expect(!between.contains(squeezed(row.text)), "\(path) \(row.id)") }
        print("BETWEEN \(path): \(between.prefix(400))")
        #expect(between.count < 900, "\(path): \(between)")
    }

    @Test func thePanelShowsWhatTheToolsGiveForEveryKind() async throws {
        try await VisionHere.require()
        let key = "AKIA" + "IOSFODNN7" + "EXAMPLE"
        let paths = SampleFiles.everyKind + ["Work/plan.md", "Work/build.py", "Projects/Larkspur/docs/Net.excalidraw.md"]
        let desk = try FileDesk { root in
            try SampleFiles.writeEveryKind(in: root)
            try SampleFiles.write(SampleFiles.drawing(), "Work/Portal.png", in: root)
            try SampleFiles.write(Data((Self.list + "\npassword: hunter2-Larkspur\n\naws_access_key_id = \(key)\n").utf8), "Work/plan.md", in: root)
            try SampleFiles.write(Data("import os\n\ndef first():\n    return 1\n\n\ndef second():\n    return 2\n".utf8), "Work/build.py", in: root)
            try SampleFiles.write(SampleFiles.boardNote, "Projects/Larkspur/docs/Net.excalidraw.md", in: root)
        }
        defer { desk.end() }
        let before = try desk.originals(paths)
        var marked = 0
        for path in paths {
            let reading = try await panel(desk, path)
            #expect(reading.standing == .shared, "\(path)")
            try await compare(desk, path)
            // What the person wrote about it goes out with every kind of file,
            // so the panel shows it. Without one there is no empty box.
            #expect(desk.model.ai.canNote == (reading.kind == .pdf), "\(path)")
            let place = path + ".md", name = (path as NSString).lastPathComponent
            try write(desk, "---\nsource: \(name)\nsource_hash: \(reading.hash)\n---\nLarkspur pays late.\n", place)
            try await again(desk, "the note about \(path)") { $0.companion != nil }
            #expect(desk.model.ai.canNote && desk.model.ai.note == "Larkspur pays late.", "\(path)")
            #expect(await readFile(desk, path)?.contains("Larkspur pays late.") == true, "\(path)")
            // Taken out here, it is gone for the AI too.
            desk.model.ai.note = ""
            #expect(desk.model.ai.canNote)
            desk.model.ai.saveNote(isSure: true)
            await desk.model.ai.settle()
            #expect(desk.model.ai.notice == nil && desk.model.ai.note.isEmpty)
            #expect(await readFile(desk, path)?.contains("pays late") == false, "\(path)")
            if reading.canMark, let row = reading.rows.last {
                marked += 1
                desk.model.ai.toggle(row.id)
                #expect(desk.model.ai.leftOut == [row.id])
                await desk.model.ai.settle()
                #expect(desk.model.ai.notice == nil && desk.model.ai.reading?.leftOut == [row.id], "\(path)")
                try await compare(desk, path)
            } else { #expect(reading.isNameOnly || reading.rows.isEmpty, "\(path)") }
            // The whole file.
            desk.model.ai.keepFromAIs(true)
            await desk.model.ai.settle()
            #expect(desk.model.ai.isKept)
            #expect(desk.model.ai.reading?.standing == .kept)
            try await compare(desk, path)
        }
        #expect(marked >= 8)
        #expect(try desk.originals(paths) == before)
    }

    @Test func passwordsAreBlackedOutInTheListToo() async throws {
        let desk = try FileDesk { try SampleFiles.write(Data("Host is lk-dc-01.\n\npassword: hunter2-Larkspur\n".utf8), "Work/log.txt", in: $0) }
        defer { desk.end() }
        let reading = try await panel(desk, "Work/log.txt")
        #expect(reading.secrets == 1)
        #expect(!reading.rows.contains { $0.text.contains("hunter2") })
        #expect(AIReadingPanel.Words.summary(reading, isKept: false, leftOut: 0).contains("One password or key is blacked out."))
        try await compare(desk, "Work/log.txt")
    }

    /// The sentence about notes with marks says what really happens.
    @Test func aNoteWithMarksIsAFileToAIs() async throws {
        let desk = try FileDesk { _ in }
        defer { desk.end() }
        try desk.workspace.apply(.createProject(name: "Larkspur"))
        try write(desk, Self.list, "Projects/Larkspur/docs/plan.md")
        let id = LibraryItemID.doc(project: "Larkspur", fileName: "plan.md"), path = "Projects/Larkspur/docs/plan.md"
        desk.model.selection = id
        desk.model.toggleAIReading()
        try await desk.until("the panel") { desk.model.ai.reading?.path == path }
        let api = tools(desk)
        #expect((try? await api.call("read_note", arguments: ["path": .string(path)]).plainText)?.contains("Bravo") == true)
        let row = try #require(desk.model.ai.reading?.rows.first { $0.text.contains("Bravo") })
        desk.model.ai.toggle(row.id)
        await desk.model.ai.settle()
        let reading = try #require(desk.model.ai.reading)
        #expect(reading.isNote)
        #expect(AIReadingPanel.Words.summary(reading, isKept: false, leftOut: 1).contains("can’t open this as a note"))
        #expect((try? await api.call("read_note", arguments: ["path": .string(path)])) == nil)
        let file = await readFile(desk, path)
        #expect(file?.contains("Alpha") == true && file?.contains("Bravo") == false)
        let context = try await api.call("print_context", arguments: ["project": .string("Larkspur")]).plainText
        #expect(context.contains("Alpha") && !context.contains("Bravo"))
    }

    // MARK: - Undo

    @Test func eachChangeIsOneUndoStep() async throws {
        let desk = try FileDesk { try SampleFiles.write(Data(Self.list.utf8), "Work/log.txt", in: $0) }
        defer { desk.end() }
        let undo = try #require(desk.window.undoManager)
        undo.groupsByEvent = false
        func step(_ work: () -> Void) async {
            undo.beginUndoGrouping()
            work()
            undo.endUndoGrouping()
            await desk.model.ai.settle()
        }
        let reading = try await panel(desk, "Work/log.txt")
        let ai = desk.model.ai, ids = reading.rows.map(\.id), marks = "Work/log.txt.md"
        try #require(ids.count >= 2)
        await step { ai.toggle(ids[0]) }
        await step { ai.toggle(ids[1]) }
        await step { ai.keepFromAIs(true) }
        let all = text(desk, marks)
        #expect(all?.contains("private: true") == true)
        undo.undo()
        await ai.settle()
        #expect(!ai.isKept && ai.leftOut == [ids[0], ids[1]])
        undo.undo()
        await ai.settle()
        #expect(ai.leftOut == [ids[0]])
        undo.undo()
        await ai.settle()
        #expect(ai.leftOut.isEmpty && text(desk, marks) == nil)
        for _ in 0..<3 { undo.redo() }
        await ai.settle()
        #expect(text(desk, marks) == all)
        // A change of the marks from elsewhere isn't undone.
        let other = try #require(all) + "More of mine.\n"
        try write(desk, other, marks)
        undo.undo()
        await ai.settle()
        #expect(ai.notice != nil && text(desk, marks) == other)
    }

    /// Clicks faster than the disk, and on to another file at once.
    @Test func manyQuickClicksAllCount() async throws {
        let desk = try FileDesk {
            try SampleFiles.write(Data((0..<60).map { "Line number \($0)." }.joined(separator: "\n\n").utf8), "Work/log.txt", in: $0)
            try SampleFiles.write(Data("other".utf8), "Work/other.txt", in: $0)
        }
        defer { desk.end() }
        let ids = try await panel(desk, "Work/log.txt").rows.map(\.id)
        for id in ids { desk.model.ai.toggle(id) }
        if let first = ids.first { desk.model.ai.toggle(first) }
        #expect(desk.model.ai.leftOut == Set(ids.dropFirst()))
        #expect(desk.model.file.mustSettle)
        desk.model.selection = .file("Work/other.txt")
        #expect(await desk.model.settleBoard())
        let reading = try await panel(desk, "Work/log.txt")
        #expect(reading.leftOut == Set(ids.dropFirst()))
    }

    /// Another program changes the companion under the person's click.
    @Test func aClickSurvivesAnotherProgramsSave() async throws {
        let desk = try FileDesk { try SampleFiles.write(Data(Self.list.utf8), "Work/log.txt", in: $0) }
        defer { desk.end() }
        let reading = try await panel(desk, "Work/log.txt")
        let marks = reading.pages.all.map(\.mark), ids = reading.rows.map(\.id)
        try #require(ids.count >= 2)
        try write(desk, companion("log.txt", reading.hash, [marks[0]]), "Work/log.txt.md")
        desk.model.ai.toggle(ids[1])
        await desk.model.ai.settle()
        #expect(desk.model.ai.leftOut == [ids[0], ids[1]])
        #expect(text(desk, "Work/log.txt.md")?.contains("Mine.") == true)
    }

    // MARK: - Hard states

    @Test func aChangedFileSharesNothingUntilThePersonConfirms() async throws {
        let desk = try FileDesk { try SampleFiles.write(Data(Self.list.utf8), "Work/log.txt", in: $0) }
        defer { desk.end() }
        let old = try await panel(desk, "Work/log.txt")
        let first = try #require(old.pages.all.first), last = try #require(old.pages.all.last)
        try #require(first.id != last.id)
        try write(desk, companion("log.txt", old.hash, [first.mark, last.mark]), "Work/log.txt.md")
        try write(desk, Self.list.replacingOccurrences(of: "Charlie is public.", with: "Delta is public."), "Work/log.txt")
        try await again(desk, "changed") { $0.standing == .changed(lost: 1) }
        let ai = desk.model.ai
        #expect(ai.leftOut == [first.id])
        try await compare(desk, "Work/log.txt")
        let saved = text(desk, "Work/log.txt.md")
        // A click alone says nothing about the other marks.
        ai.toggle(last.id)
        await ai.settle()
        #expect(ai.leftOut == [first.id, last.id])
        #expect(text(desk, "Work/log.txt.md") == saved)
        ai.look()
        try await Task.sleep(for: .milliseconds(100))
        #expect(ai.leftOut == [first.id, last.id])
        ai.useMarks()
        await ai.settle()
        #expect(ai.reading?.standing == .shared && ai.leftOut == [first.id, last.id])
        try await compare(desk, "Work/log.txt")
    }

    /// A look that read the file before the answer was saved must never put its
    /// old reading back. The order is forced: that look is held until the save
    /// has ended. It only changes what the panel shows; what an AI gets is
    /// worked out from the files each time it asks, never from the panel, so
    /// no left-out words can go out in between.
    @Test func aLookThatReadBeforeTheAnswerNeverReplacesTheNewerReading() async throws {
        let desk = try FileDesk { try SampleFiles.write(Data(Self.list.utf8), "Work/log.txt", in: $0) }
        defer { desk.end() }
        let old = try await panel(desk, "Work/log.txt")
        let first = try #require(old.pages.all.first), last = try #require(old.pages.all.last)
        try write(desk, companion("log.txt", old.hash, [first.mark, last.mark]), "Work/log.txt.md")
        try write(desk, Self.list.replacingOccurrences(of: "Charlie is public.", with: "Delta is public."), "Work/log.txt")
        try await again(desk, "changed") { $0.standing == .changed(lost: 1) }
        let ai = desk.model.ai
        ai.toggle(last.id)
        await ai.settle()

        let held = Hold()
        await ai.desk.hold { await held.pause() }
        ai.look()
        while !(await held.isWaiting) { try await Task.sleep(for: .milliseconds(20)) }
        // The held look has read the file as it was: still "changed".
        ai.useMarks()
        await ai.desk.hold(nil)
        await held.release()
        await ai.settle()
        #expect(ai.reading?.standing == .shared && ai.leftOut == [first.id, last.id])
        try await compare(desk, "Work/log.txt")
    }

    /// ⌘Z takes back a mark on one file while another file's panel is still
    /// being read: that panel must still come.
    @Test func takingBackAMarkElsewhereNeverLeavesThePanelEmpty() async throws {
        let desk = try FileDesk { root in
            try SampleFiles.write(Data(Self.list.utf8), "Work/one.txt", in: root)
            try SampleFiles.write(Data("Something else.\n".utf8), "Work/two.txt", in: root)
        }
        defer { desk.end() }
        let ai = desk.model.ai
        ai.toggle(try #require(try await panel(desk, "Work/one.txt").pages.all.first).id)
        await ai.settle()
        let marked = text(desk, "Work/one.txt.md")

        let held = Hold()
        await ai.desk.hold { await held.pause() }
        try await desk.open("Work/two.txt")
        while !(await held.isWaiting) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(ai.reading == nil)
        try #require(desk.window.undoManager).undo()
        await held.release()
        await ai.settle()
        await ai.desk.hold(nil)
        #expect(ai.reading?.path == "Work/two.txt")
        #expect(marked != nil && text(desk, "Work/one.txt.md") != marked)
    }

    @Test(arguments: [true, false]) func marksOfARenamedFileAreAskedAboutOnce(isYes: Bool) async throws {
        let desk = try FileDesk { try SampleFiles.write(Data(Self.list.utf8), "Work/new.txt", in: $0) }
        defer { desk.end() }
        let first = try #require(try await panel(desk, "Work/new.txt").pages.all.first)
        try write(desk, companion("old.txt", hash(Self.list), [first.mark]), "Work/old.txt.md")
        try await again(desk, "the question") { if case .movedFrom(let found) = $0.standing { found.map(\.source) == ["old.txt"] } else { false } }
        #expect(await readFile(desk, "Work/new.txt") == nil)
        let ai = desk.model.ai
        guard case .movedFrom(let found)? = ai.reading?.standing, let one = found.first else { return }
        if isYes { ai.belongs(one) } else { ai.belongsToNone() }
        await ai.settle()
        #expect(ai.reading?.standing == .shared)
        #expect(ai.leftOut == (isYes ? [first.id] : []))
        try await compare(desk, "Work/new.txt")
        try await again(desk, "still answered") { $0.standing == .shared }
        // The other file's marks stay when they were not for this one.
        #expect((text(desk, "Work/old.txt.md") == nil) == isYes)
    }

    @Test func aCompanionWithTheNameOfAnotherFileCanStartOver() async throws {
        let desk = try FileDesk { try SampleFiles.write(Data(Self.list.utf8), "Work/new.txt", in: $0) }
        defer { desk.end() }
        let first = try #require(try await panel(desk, "Work/new.txt").pages.all.first)
        try write(desk, companion("old.txt", hash(Self.list), [first.mark]), "Work/new.txt.md")
        try await again(desk, "the question") { if case .movedFrom = $0.standing { true } else { false } }
        desk.model.ai.belongsToNone()
        await desk.model.ai.settle()
        #expect(desk.model.ai.reading?.standing == .shared && desk.model.ai.leftOut.isEmpty)
        #expect(text(desk, "Work/new.txt.md")?.contains("Mine.") == true)
    }

    @Test func otherStatesSayWhatHappens() async throws {
        let big = String(repeating: "x", count: 21 * 1_048_576)
        let desk = try FileDesk { root in
            for (path, text) in [
                ("Work/damaged.txt", Self.list), ("Work/damaged.txt.md", "---\nsource_hash: 12\n---\n"),
                ("Work/taken.txt", Self.list), ("Work/taken.txt.md", "My own note.\n"),
                ("Work/own.txt", "Alpha #private\n"),
                ("Work/said.txt", Self.list + "x"), ("Work/said.txt.md", "---\nprivate: true\n---\n"),
                ("Work/big.txt", big), ("Clipboard/clip.txt", "Copied"), ("Work/empty.txt", ""),
            ] { try SampleFiles.write(Data(text.utf8), path, in: root) }
        }
        defer { desk.end() }
        func summary(_ reading: AIReading) -> String { AIReadingPanel.Words.summary(reading, isKept: false, leftOut: 0) }
        for (path, isRight) in [
            ("Work/damaged.txt", { $0 == .damaged("Work/damaged.txt.md") }),
            ("Work/taken.txt", { $0 == .nameTaken("Work/taken.txt.md") }),
            ("Work/own.txt", { $0 == .saysPrivate(inNote: false) }),
            ("Work/said.txt", { $0 == .saysPrivate(inNote: true) }),
            ("Work/big.txt", { if case .problem(_, mayRetry: false) = $0 { true } else { false } }),
            ("Clipboard/clip.txt", { if case .never = $0 { true } else { false } }),
        ] as [(String, (AIReading.Standing) -> Bool)] {
            let reading = try await panel(desk, path)
            #expect(isRight(reading.standing), "\(path): \(reading.standing)")
            #expect(!reading.canMark, "\(path)")
            #expect(reading.standing.isOut == (path == "Work/taken.txt"))
            #expect(reading.standing.isOut || summary(reading).contains("AIs"), "\(path): \(summary(reading))")
            #expect((await readFile(desk, path) != nil) == reading.standing.isOut, "\(path)")
        }
        // Clicks do nothing where nothing can be saved.
        try await panel(desk, "Work/damaged.txt")
        desk.model.ai.keepFromAIs(true)
        desk.model.ai.toggle("t1#1")
        await desk.model.ai.settle()
        #expect(text(desk, "Work/damaged.txt.md") == "---\nsource_hash: 12\n---\n")
        // Repaired: the way out.
        try FileManager.default.removeItem(at: desk.url("Work/damaged.txt.md"))
        try await again(desk, "repaired") { $0.standing == .shared }
    }

    @Test func aNoteNobodyCanReadIsAskedAbout() async throws {
        let desk = try FileDesk {
            try SampleFiles.write(Data(Self.list.utf8), "Work/log.txt", in: $0)
            try SampleFiles.write(Data("x".utf8), "Work/closed.md", in: $0)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: $0.appendingPathComponent("Work/closed.md").path)
        }
        defer { desk.end() }
        #expect(try await panel(desk, "Work/log.txt").standing == .notFullyChecked)
        #expect(await readFile(desk, "Work/log.txt") == nil)
        desk.model.ai.hasNoMarks()
        await desk.model.ai.settle()
        #expect(desk.model.ai.reading?.standing == .shared)
        try await compare(desk, "Work/log.txt")
    }

    @Test func aFileThatCantBeReadSharesNothing() async throws {
        let desk = try FileDesk { try SampleFiles.write(Data("%PDF-1.4 broken".utf8), "Work/bad.pdf", in: $0) }
        defer { desk.end() }
        try await desk.open("Work/bad.pdf")
        desk.model.toggleAIReading()
        try await desk.until("the sentence") { desk.model.ai.sentence?.contains("AIs get nothing from it.") == true }
        #expect(desk.model.ai.mayRetry)
        #expect(desk.model.ai.markable.all.isEmpty)
    }

    // MARK: - Files that move

    @Test func renamingAndDeletingTakeTheMarksAlong() async throws {
        let desk = try FileDesk { _ in }
        defer { desk.end() }
        try desk.workspace.apply(.createProject(name: "Larkspur"))
        let docs = "Projects/Larkspur/docs/"
        try write(desk, Self.list, docs + "plan.md")
        let undo = try #require(desk.window.undoManager)
        undo.groupsByEvent = false
        func step(_ work: () -> Void) {
            undo.beginUndoGrouping()
            work()
            undo.endUndoGrouping()
        }
        desk.model.selection = .doc(project: "Larkspur", fileName: "plan.md")
        desk.model.toggleAIReading()
        try await desk.until("the panel") { desk.model.ai.reading?.path == docs + "plan.md" }
        let id = try #require(desk.model.ai.reading?.rows.first?.id)
        step { desk.model.ai.toggle(id) }
        await desk.model.ai.settle()
        let marks = text(desk, docs + "plan.md.md")
        #expect(marks != nil)
        step { desk.model.rename(.doc(project: "Larkspur", fileName: "plan.md"), to: "Terms.txt") }
        #expect(desk.model.selection == .doc(project: "Larkspur", fileName: "Terms.txt.md"))
        try await desk.until("its marks") { desk.model.ai.reading?.path == docs + "Terms.txt.md" && desk.model.ai.leftOut == [id] }
        #expect(text(desk, docs + "plan.md.md") == nil)
        undo.undo()
        #expect(desk.model.selection == .doc(project: "Larkspur", fileName: "plan.md"))
        #expect(text(desk, docs + "plan.md.md") == marks)
        step { desk.model.deleteNote() }
        #expect(desk.model.selection == nil && text(desk, docs + "plan.md") == nil && text(desk, docs + "plan.md.md") == nil)
        undo.undo()
        #expect(text(desk, docs + "plan.md") == Self.list && text(desk, docs + "plan.md.md") == marks)
        undo.redo()
        #expect(text(desk, docs + "plan.md") == nil)
    }

    @Test func aCompanionIsListedOnlyWithoutItsFile() async throws {
        let marks = companion("log.txt", hash(Self.list), ["t1#1"])
        let desk = try FileDesk {
            try SampleFiles.write(Data(Self.list.utf8), "Work/log.txt", in: $0)
            try SampleFiles.write(Data(marks.utf8), "Work/log.txt.md", in: $0)
            try SampleFiles.write(Data(marks.replacingOccurrences(of: "log.txt", with: "gone.txt").utf8), "Work/gone.txt.md", in: $0)
        }
        defer { desk.end() }
        try await desk.showAll()
        func isListed(_ path: String) -> Bool { desk.model.items.contains { $0.id == .linked(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: path)) } }
        try await desk.until("the orphan") { isListed("Work/gone.txt.md") }
        #expect(!isListed("Work/log.txt.md"))
    }

    // MARK: - On the page

    private func pdf(_ pages: Int, _ paragraphs: Int) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        for page in 1...pages {
            context.beginPDFPage(nil)
            for line in 0..<paragraphs {
                context.textMatrix = .identity
                context.textPosition = CGPoint(x: 60, y: 700 - CGFloat(line) * 60)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(
                    string: "Page \(page), paragraph \(line + 1), about the retest.", attributes: [.font: NSFont.systemFont(ofSize: 14)])), context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    /// Nothing is read or drawn for a closed panel, and the page and the list
    /// share what is chosen.
    @Test func thePageShowsOutlinesOnlyWithThePanel() async throws {
        let desk = try FileDesk { try SampleFiles.write(pdf(3, 4), "Work/Scope.pdf", in: $0) }
        defer { desk.end() }
        try await desk.open("Work/Scope.pdf")
        #expect(desk.model.ai.markable.all.isEmpty && desk.model.ai.reading == nil)
        #expect(await desk.model.ai.desk.opened == 0)
        let reading = try await panel(desk, "Work/Scope.pdf")
        #expect(reading.rows.count == 12 && reading.rows.first?.place == "Page 1")
        #expect(desk.model.ai.markable.byPage.keys.sorted() == [1, 2, 3])
        // The helper's long job isn't done twice.
        #expect(await desk.model.ai.desk.opened == 0)
        desk.model.toggleAIReading()
        #expect(desk.model.ai.markable.all.isEmpty && desk.model.ai.leftOut.isEmpty)
    }

    /// The longest the main thread is held while a long PDF opens and is
    /// marked. Printed, not judged: this Mac is busy.
    @Test func aLongPDFDoesntHoldTheMainThread() async throws {
        let desk = try FileDesk { try SampleFiles.write(pdf(500, 10), "Work/Long.pdf", in: $0) }
        defer { desk.end() }
        func longest(_ work: () async throws -> Void) async rethrows -> Duration {
            var most = Duration.zero
            let ticking = Task { @MainActor in
                var last = ContinuousClock.now
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(1))
                    let now = ContinuousClock.now
                    most = max(most, now - last)
                    last = now
                }
            }
            try await work()
            ticking.cancel()
            await ticking.value
            return most
        }
        let open = try await longest {
            try await desk.open("Work/Long.pdf")
            try await Task.sleep(for: .milliseconds(500))
        }
        let list = try await longest {
            try await panel(desk, "Work/Long.pdf")
            try await Task.sleep(for: .milliseconds(500))
        }
        let row = try #require(desk.model.ai.reading?.rows.last)
        let mark = try await longest {
            desk.model.ai.toggle(row.id)
            await desk.model.ai.settle()
            try await Task.sleep(for: .milliseconds(300))
        }
        #expect(desk.model.ai.leftOut == [row.id])
        #expect((desk.model.ai.reading?.rows.count ?? 0) >= 5_000)
        print("MEASURE 500 pages, main thread held: open \(open), panel \(list), mark at the end \(mark)")
    }

    // MARK: - Pictures

    @Test(.enabled(if: SnapshotTests.dir != nil)) func pictures() async throws {
        let desk = try FileDesk {
            try SampleFiles.write(pdf(4, 5), "Work/Statement of work.pdf", in: $0)
            try SampleFiles.write(SampleFiles.csv(12), "Work/hosts.csv", in: $0)
            try SampleFiles.write(Data((Self.list + "\npassword: hunter2-Larkspur\n").utf8), "Projects/Larkspur/docs/Plan.md", in: $0)
        }
        defer { desk.end() }
        let shots = SnapshotTests()
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            desk.window.appearance = NSAppearance(named: look)
            for (path, title) in [("Work/Statement of work.pdf", "pdf"), ("Work/hosts.csv", "table"), ("", "note")] {
                if path.isEmpty {
                    desk.model.selection = .doc(project: "Larkspur", fileName: "Plan.md")
                    try await desk.until("the note") { desk.model.ai.reading?.path == "Projects/Larkspur/docs/Plan.md" }
                } else { try await panel(desk, path) }
                desk.model.reveal = LibraryReveal()
                if desk.model.ai.leftOut.isEmpty, let row = desk.model.ai.reading?.rows.dropFirst().first {
                    desk.model.ai.toggle(row.id)
                    await desk.model.ai.settle()
                }
                try await Task.sleep(for: .seconds(2))
                try shots.snap(desk.window, "ai-\(title)-\(name)")
            }
        }
    }
}


/// Holds one caller until it is let go.
private actor Hold {
    private var waiting: CheckedContinuation<Void, Never>?
    private var isReleased = false
    private var isUsed = false
    var isWaiting: Bool { waiting != nil }

    func pause() async {
        guard !isUsed else { return }
        isUsed = true
        guard !isReleased else { return }
        await withCheckedContinuation { waiting = $0 }
    }

    func release() {
        isReleased = true
        waiting?.resume()
        waiting = nil
    }
}
