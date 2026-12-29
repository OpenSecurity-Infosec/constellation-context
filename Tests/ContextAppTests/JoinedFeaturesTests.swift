import AppKit
@testable import ContextAI
@testable import ContextApp
@testable import ContextAutomation
import ContextDomain
import ContextIndex
@testable import ContextStore
@testable import ContextVault
import Foundation
import Testing

/// The writer's sources, the PDF page and the live map on one vault, with a
/// PDF the person has kept from AIs, or part of it, and the notes about it.
/// Made-up words only.
@MainActor
@Suite(.serialized) struct JoinedFeaturesTests {
    nonisolated static let pdf = "Work/Statement of work.pdf"
    nonisolated static let note = "Midnight heron"

    /// What a companion says, by what the person did.
    enum Mark: CaseIterable, Sendable {
        case wholeFile, someParts, onlyANote
        func text(hash: String) -> String {
            let head = "---\nsource: Statement of work.pdf\nsource_hash: \(hash)\n"
            switch self {
            case .wholeFile: return head + "private: true\n---\n\(JoinedFeaturesTests.note) one.\n"
            case .someParts: return head + "leave_out:\n  - \"p3#1\"\n---\n\(JoinedFeaturesTests.note) two.\n"
            case .onlyANote: return head + "---\n\(JoinedFeaturesTests.note) three.\n"
            }
        }
    }

    private func put(_ mark: Mark, in vault: BaseVault) throws -> Data {
        let data = try SamplePDF.statement()
        try SampleFiles.write(data, Self.pdf, in: vault.root)
        try SampleFiles.write(Data(mark.text(hash: WriterSources.hash(data)).utf8), Self.pdf + ".md", in: vault.root)
        return data
    }

    /// The writer's one rule on the PDF and on the note about it.
    @Test(arguments: Mark.allCases) func theWriterNeverTakesAKeptPDFOrTheNoteAboutIt(mark: Mark) async throws {
        let d = try await WriterFromDesk("# Now #report\n\nSee [[Statement of work.pdf]]. It held. ", [
            "Work/Autumn report.md": "# Autumn #report\n\n" + writerProse("autumn"),
        ])
        defer { d.end() }
        let data = try put(mark, in: d.desk.vault)
        let gate = try #require(WriterSources.Gate(d.desk.vault))
        let pdfURL = d.desk.vault.url(forRelativePath: Self.pdf), noteURL = d.desk.vault.url(forRelativePath: Self.pdf + ".md")
        if mark != .onlyANote { #expect(gate.refusal(pdfURL, data) != nil, "\(mark): the PDF itself") }
        // The note about a file never goes as a page of the writer.
        #expect(gate.refusal(noteURL, try Data(contentsOf: noteURL)) != nil, "\(mark): the note")
        d.from.add(Self.pdf)
        d.from.add(Self.pdf + ".md")
        try await d.until("another choice") { d.from.rounds > 1 && !d.from.isLooking }
        let sent = try await d.ask()
        #expect(!sent.body.contains(Self.note) && !sent.body.contains("jump box") && !sent.body.contains("Larkspur will provide"), "\(mark)")
        #expect(!d.picked.contains("Statement of work") && !d.picked.contains("Statement of work.pdf"), "\(mark) \(d.picked)")
    }

    /// The map shows a file by name only when an AI could be given it.
    @Test func theMapLeavesOutAKeptPDFAndTheNotesAboutFiles() async throws {
        let desk = try MapDesk([("Scratch/Open.md", "# Open\n\n#marsh\n")])
        defer { desk.end() }
        let root = desk.vault.root
        for (name, mark) in [("Kept whole", Mark.wholeFile), ("Some parts", .someParts), ("Just a note", .onlyANote)] {
            let data = try SamplePDF.statement()
            try SampleFiles.write(data, "Work/\(name).pdf", in: root)
            let text = mark.text(hash: WriterSources.hash(data)).replacingOccurrences(of: "Statement of work.pdf", with: "\(name).pdf")
            try SampleFiles.write(Data(text.utf8), "Work/\(name).pdf.md", in: root)
        }
        await desk.search.start()
        await desk.open()
        await desk.until("the notes") { desk.model.scene.graph.note("Scratch/Open.md") != nil }
        let all = (desk.names + desk.view.lines + desk.model.scene.graph.nodes.map(\.key)).joined(separator: "\n").lowercased()
        #expect(!all.contains("kept whole"), "a file kept from AIs has no dot")
        #expect(!all.contains("heron"), "the person's note is no dot and has no words on the map")
        #expect(!all.contains(".pdf.md"))
    }
}

/// A page with a table of findings that an AI may edit, a photo to drop on it
/// and a lens to hold over it, all at once. Fake models and temp files only.
@MainActor
final class JoinedPage {
    let drop: DropDesk
    let lens: LensExtension
    let asked = WriterTransport()
    var tv: ContextTextView { drop.tv }
    var desk: Desk { drop.table.search.desk }
    let model: NoteTableModel
    let target: DropTarget
    static let vpn = CoworkTableDesk.vpn

    init(size: NSSize = NSSize(width: 1180, height: 900), more: [String: String] = [:]) async throws {
        drop = try await DropDesk(CoworkTableDesk.page, size: size) { table in
            for (index, finding) in TableDesk.findings.dropLast().enumerated() {
                try table.search.write("\(CoworkTableDesk.findings)/\(finding.0).md", "---\nnumber: \(index + 1)\nseverity: \(finding.1)\nstatus: \(finding.2)\n---\n# \(finding.0)\n\nSteps\n")
            }
            for (name, text) in more { try table.search.write("\(CoworkTableDesk.findings)/\(name).md", text) }
            try table.search.write("Findings/Findings.base", TableDesk.base.replacingOccurrences(of: "inFolder(\"Findings\")", with: "inFolder(\"\(CoworkTableDesk.findings)\")").replacingOccurrences(of: "      - owner\n", with: ""))
        }
        asked.reply = { _, page in lensAnswer(page) }
        let asked = asked
        lens = LensExtension(LensEnvironment(
            hasKey: { true },
            client: { ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "m"), apiKey: "k", transport: asked) },
            model: { "m" }, maxTokens: { nil }, privacy: { WriterExtension.privacy(for: $0) }, cache: LensCache(), rest: 0.05))
        // In the place of the live one, so Esc and the keys go round as in the app.
        let lens = lens
        drop.tv.install(drop.tv.extensions.map { $0 is LensExtension ? lens : $0 }, scroll: try #require(drop.tv.enclosingScrollView))
        (model, target) = try await drop.ready()
        await drop.table.settle()
    }

    func close() { lens.close(); drop.close() }

    var part: NoteTableExtension { get throws { try drop.table.part(tv) } }
    var host: PageHost { get throws { try #require(part.tables.first?.host) } }
    var metrics: NoteTableMetrics { get throws { try #require(host.key as? NoteTableMetrics) } }

    /// An AI changes a finding, and the page has heard of it.
    @discardableResult
    func suggest(_ ai: ToolAI, _ path: String = vpn, _ find: String = "severity: Medium", _ replace: String = "severity: High", why: String? = nil, turn: String? = nil, more: Bool? = nil) async throws -> String? {
        let answer = try await ai.edit(path, find, replace, why: why, turn: turn, more: more)
        #expect(!answer.failed, "\(answer.text)")
        await desk.hear(answer.turn ?? turn)
        await drop.table.settle()
        return answer.turn ?? turn
    }

    func holdPhoto() async -> FakeDrag {
        let drag = FakeDrag(file: drop.photo)
        #expect(target.draggingEntered(drag) == .copy)
        #expect(await drop.until { drop.ext.work?.stage == .ready })
        return drag
    }

    func letGo(_ drag: FakeDrag) {
        #expect(target.prepareForDragOperation(drag) && target.performDragOperation(drag))
        target.concludeDragOperation(drag)
        target.draggingEnded(drag)
        drag.end()
    }

    /// Let go before anybody saw the rows: they wait for a yes.
    func dropUnseen() async {
        let drag = FakeDrag(file: drop.photo)
        _ = target.draggingEntered(drag)
        letGo(drag)
        #expect(await drop.until { drop.ext.work?.stage == .ready })
    }

    func settleLens() async { #expect(await drop.until { lens.isResting && lens.ground?.isFull == true && !lens.isAsking }, "the lens lies still") }

    func hold(_ which: Lens, atRow row: Int = 0) async throws {
        if !lens.isOpen { #expect(lens.open() == nil) }
        lens.choose(which)
        let overlay = try #require(lens.overlay), host = try host, metrics = try metrics
        let place = overlay.convert(NSPoint(x: 0, y: host.frame.minY + metrics.top + CGFloat(row) * metrics.row), from: tv)
        lens.move(to: NSPoint(x: overlay.glass.frame.minX, y: place.y))
        await settleLens()
    }

    func row(_ name: String) throws -> NoteRow { try #require(model.rows.first { $0.name == name }, "\(name)") }
    func column(_ key: String) throws -> NoteTableModel.Column { try #require(model.columns.first { $0.key == key }) }
    func shown(_ name: String, _ key: String = "severity") throws -> String { model.shownText(try row(name), try column(key)) }
    func cell(_ name: String, _ key: String = "severity") throws -> NoteTableModel.Cell { .init(path: try row(name).path, column: key) }

    /// What the page keeps of its places is what measuring now gives. The page
    /// makes room a turn after the rows changed, and the index may be late with
    /// them, so that is waited for.
    func placesAreTrue(_ why: String) async throws {
        let metrics = try metrics, kept = model.places(metrics), now = NoteTablePlaces(model, metrics)
        #expect(kept.widths == now.widths && kept.rows == now.rows && kept.tops == now.tops && kept.reasonsHeight == now.reasonsHeight, "\(why)")
        let hasRoom = await waitInTurns("room for the table", pump: { desk.pump(0.002) }) {
            guard let host = try? self.host, let metrics = try? self.metrics else { return false }
            return abs(host.frame.height - metrics.height(model)) <= 1
        }
        #expect(hasRoom, "\(why): the table has the room it needs")
    }

    func press(_ code: UInt16, _ characters: String, flags: NSEvent.ModifierFlags = []) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: tv.window?.windowNumber ?? 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        (tv.window?.firstResponder ?? tv).keyDown(with: event)
    }
}

/// An AI at work in the page, the lens, and a photo dropped on a table: three
/// features on the same table, at the same time.
@MainActor
@Suite(.serialized) struct JoinedTableTests {
    static let door = "Door code on a sticky note", shared = "Shared password on the lab printer"

    // MARK: - The places of rows and columns

    @Test(arguments: [1180.0, 700]) func thePlacesFollowGuessesNewRowsAndHeldChanges(width: Double) async throws {
        let p = try await JoinedPage(size: NSSize(width: width, height: 900)), ai = try await ToolAI(p.desk.vault.root)
        defer { p.close() }
        try await p.placesAreTrue("at first")
        p.letGo(await p.holdPhoto())
        await p.drop.table.settle()
        #expect(try p.shown(Self.door) == "High?" && p.model.total == 7)
        try await p.placesAreTrue("new rows")
        let path = try p.row(Self.door).path
        try await p.suggest(ai, path, "severity: High\nstatus: Open", "severity: Critical\nstatus: Open", why: "Anybody who walks by can read it, and it opens the server room.")
        #expect(try p.model.held[p.cell(Self.door)]?.new == ["Critical"])
        try await p.placesAreTrue("a held change on a guess")
        p.model.keepGuesses(of: path)
        await p.drop.table.settle()
        #expect(try p.shown(Self.door) == "High" && p.model.held.count == 1)
        try await p.placesAreTrue("a guess kept under a held change")
        p.model.decide?(try #require(p.model.held.values.first?.key), true)
        await p.desk.settleHeld()
        await p.drop.table.settle()
        #expect(try p.shown(Self.door) == "Critical")
        try await p.placesAreTrue("the change kept")
    }

    // MARK: - A held change on a guess, and ⌘Z

    @Test func undoGoesBackInTheOrderItWasDone() async throws {
        let p = try await JoinedPage(), ai = try await ToolAI(p.desk.vault.root)
        defer { p.close() }
        let files = { Set((try? FileManager.default.contentsOfDirectory(atPath: p.desk.vault.root.appendingPathComponent(CoworkTableDesk.findings).path)) ?? []) }, before = files(), page = p.tv.string
        p.letGo(await p.holdPhoto())
        let door = "\(CoworkTableDesk.findings)/\(Self.door).md", dropped = try p.drop.table.read(door)
        p.tv.setSelectedRange(NSRange(location: (page as NSString).length, length: 0))
        p.desk.type("mine", into: p.tv)
        try await p.suggest(ai, door, "severity: High\nstatus: Open", "severity: Low\nstatus: Open")
        // Nothing is kept yet: the guess is still one.
        #expect(try p.shown(Self.door) == "High?" && p.drop.table.read(door) == dropped)
        p.model.decide?(try #require(p.model.held.values.first?.key), true)
        await p.desk.settleHeld()
        #expect(await p.drop.until { (try? p.shown(Self.door)) == "Low" })
        #expect(try p.shown(Self.door, "status") == "Open?")
        p.model.keepGuesses(of: door)
        #expect(try p.shown(Self.door, "status") == "Open")
        await p.drop.table.settle()

        p.tv.undo(nil)
        #expect(await p.drop.until { (try? p.shown(Self.door)) == "Low" && (try? p.shown(Self.door, "status")) == "Open?" }, "\(p.model.notice ?? "no notice")")
        p.tv.undo(nil)
        await p.desk.settleHeld()
        #expect(await p.drop.until { (try? p.shown(Self.door)) == "High?" })
        #expect(try p.drop.table.read(door) == dropped, "the note is as the drop made it")
        #expect(await p.drop.until { p.model.held.count == 1 })
        #expect(p.tv.string == page + "mine")
        p.tv.undo(nil)
        #expect(p.tv.string == page && p.model.total == 7)
        p.tv.undo(nil)
        #expect(await p.drop.until { p.model.total == 4 })
        #expect(files() == before && p.model.notice == nil)
        // What the AI had waiting there is on no page any more.
        await p.desk.hear(nil)
        #expect(await p.drop.until { p.tv.heldPage?.rows == 0 }, "\(String(describing: p.tv.heldPage?.waiting))")
    }

    /// Without an AI: every guess kept, and that taken back. Then the next ⌘Z
    /// takes back the drop, for nothing in its notes is different.
    @Test(arguments: ["all at once", "cell by cell"]) func aDropIsTakenBackAlsoAfterItsGuessesWereKept(how: String) async throws {
        let p = try await JoinedPage()
        defer { p.close() }
        p.letGo(await p.holdPhoto())
        let door = "\(CoworkTableDesk.findings)/\(Self.door).md", dropped = try p.drop.table.read(door)
        var steps = 1
        if how == "all at once" { p.model.keepGuesses(of: door) } else {
            #expect(try p.model.set("Low", p.cell(Self.door)) && p.model.set("Fixed", p.cell(Self.door, "status")))
            steps = 2
        }
        #expect(try !p.model.hasGuess(p.row(Self.door)))
        for _ in 0..<steps { p.tv.undo(nil) }
        #expect(try p.shown(Self.door) == "High?" && p.shown(Self.door, "status") == "Open?" && p.model.notice == nil)
        #expect(try p.drop.table.read(door) == dropped, "the note is as the drop made it")
        p.tv.undo(nil)
        await p.drop.table.settle()
        #expect(p.model.total == 4 && p.model.notice == nil, "\(p.model.notice ?? "")")
    }

    /// The index may have read a note a moment ago that is changed again now.
    @Test(arguments: ["dropped", "two changes"]) func aKeptCellDoesNotJumpBack(row: String) async throws {
        let p = try await JoinedPage(), ai = try await ToolAI(p.desk.vault.root)
        defer { p.close() }
        var name = "VPN portal shows its version", key = "status", expected = "Retest"
        if row == "dropped" {
            p.letGo(await p.holdPhoto())
            (name, key, expected) = (Self.door, "severity", "Low")
            try await p.suggest(ai, "\(CoworkTableDesk.findings)/\(name).md", "severity: High\nstatus: Open", "severity: Low\nstatus: Open")
        } else {
            let turn = try await p.suggest(ai, more: true)
            try await p.suggest(ai, JoinedPage.vpn, "status: Open", "status: Retest", turn: turn)
            p.model.decide?(try #require(p.model.held[p.cell(name)]?.key), true)
        }
        p.model.decide?(try #require(p.model.held[p.cell(name, key)]?.key), true)
        var seen: [String] = []
        let end = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < end {
            let now = try p.shown(name, key)
            if seen.last != now { seen.append(now) }
            p.desk.pump(0.005)
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(seen == [expected])
    }

    /// The same without waiting for luck: the table asks the index before that
    /// has heard of the change, about a note written just before it.
    @Test func aKeptCellStaysWhenTheIndexIsBehind() async throws {
        let p = try await JoinedPage()
        defer { p.close() }
        let name = "VPN portal shows its version", cell = try p.cell(name), url = p.desk.vault.url(forRelativePath: cell.path)
        func write(_ word: String) throws { try Data("---\nnumber: 3\nseverity: \(word)\nstatus: Open\n---\n# \(name)\n".utf8).write(to: url) }
        // On a busy machine the index may be too slow for it: then once more.
        for (word, next) in [("One", "Two"), ("Three", "Four"), ("Five", "Six"), ("Seven", "Eight")] {
            try write(word)
            #expect(await p.drop.until { (try? p.shown(name)) == word })
            let age = try Date().timeIntervalSince(p.row(name).modified)
            try write(next)
            p.model.kept(cell, [next])
            p.model.load()
            #expect(await p.drop.until { !p.model.isLoading })
            #expect(try p.shown(name) == next, "the note was \(age) seconds old")
            if age < 1.5 { return }
        }
    }

    /// The same for a row that was dropped a moment ago, and that the index
    /// hasn't heard of at all when the table asks again.
    @Test(arguments: ["kept", "typed", "guesses kept"]) func aNewRowStaysAsItIsWhenTheIndexIsBehind(how: String) async throws {
        // On a busy machine the index may be there first: then once more.
        for _ in 0..<4 {
            let p = try await JoinedPage()
            defer { p.close() }
            p.letGo(await p.holdPhoto())
            let cell = try p.cell(Self.door), status = try p.shown(Self.door, "status")
            #expect(try p.shown(Self.door) == "High?" && status == "Open?")
            switch how {
            case "kept":
                try Data(p.drop.table.read(cell.path).replacingOccurrences(of: "severity: High", with: "severity: Low").utf8).write(to: p.desk.vault.url(forRelativePath: cell.path))
                p.model.kept(cell, ["Low"])
            case "typed": #expect(p.model.set("Low", cell))
            default: p.model.keepGuesses(of: cell.path)
            }
            let expected = how == "guesses kept" ? "High" : "Low"
            #expect(try p.shown(Self.door) == expected)
            p.model.load()
            #expect(await p.drop.until { !p.model.isLoading })
            #expect(try p.shown(Self.door) == expected)
            if p.model.isWaitingForIndex(cell.path) { return }
        }
        Issue.record("the index was always there first, so this proves nothing")
    }

    /// And for a word typed in a cell that was empty in the new row.
    @Test func anEmptyCellOfANewRowKeepsWhatIsTyped() async throws {
        for turn in 1...4 {
            let p = try await JoinedPage()
            defer { p.close() }
            #expect(p.model.add("Guest network"))
            let cell = try p.cell("Guest network")
            #expect(try p.shown("Guest network").isEmpty && p.model.set("Low", cell), "\(turn)")
            p.model.load()
            #expect(await p.drop.until { !p.model.isLoading })
            #expect(try p.shown("Guest network") == "Low")
            if p.model.isWaitingForIndex(cell.path) { return }
        }
        Issue.record("the index was always there first, so this proves nothing")
    }

    /// A trusted AI wrote in a dropped row: ⌘Z must not take its words away.
    @Test func aRowAnAIHasSavedInIsNotTakenBack() async throws {
        let p = try await JoinedPage(), ai = try await ToolAI(p.desk.vault.root, may: "writes")
        defer { p.close() }
        p.letGo(await p.holdPhoto())
        let door = "\(CoworkTableDesk.findings)/\(Self.door).md"
        try await p.suggest(ai, door, "severity: High\nstatus: Open", "severity: Low\nstatus: Open")
        let since = try p.drop.table.read(door)
        #expect(since.contains("severity: Low"))
        #expect(await p.drop.until { (try? p.shown(Self.door)) == "Low" })
        p.tv.undo(nil)
        await p.drop.table.settle()
        #expect(try p.drop.table.read(door) == since && p.model.total == 7 && p.model.notice != nil)
    }

    // MARK: - A drop while an AI writes in the table

    @Test(arguments: [1180.0, 700]) func aDropWhileAnAIWritesInTheTable(width: Double) async throws {
        let p = try await JoinedPage(size: NSSize(width: width, height: 900)), ai = try await ToolAI(p.desk.vault.root)
        defer { p.close() }
        let turn = try await p.suggest(ai, why: "That build has a known hole now, so this moves up.", more: true)
        let drag = await p.holdPhoto()
        func ghostIsBelowTheRows(_ why: String) throws {
            let end = try p.host.frame.minY + p.metrics.height(p.model) - p.metrics.footTop - p.metrics.foot
            #expect(!p.drop.ext.ghost.isHidden && abs(p.drop.ext.ghost.frame.minY - end) <= 1, "\(why): \(p.drop.ext.ghost.frame.minY), rows end at \(end)")
        }
        try ghostIsBelowTheRows("held")
        // The next change comes in while the photo is held.
        try await p.suggest(ai, "\(CoworkTableDesk.findings)/Session survives sign-out.md", "status: Open", "status: Retest", why: "Fixed in the last build, they say. Worth another look.", turn: turn, more: true)
        #expect(p.model.held.count == 2 && p.target.isTaken)
        #expect(p.target.draggingUpdated(drag) == .copy)
        try ghostIsBelowTheRows("another change")
        p.letGo(drag)
        await p.drop.table.settle()
        #expect(p.model.total == 7 && p.model.held.count == 2 && p.drop.ext.ghost.isHidden)
        #expect(p.tv.heldPage?.waiting.map(HeldRow.count) == "2 changes, still writing")
        try await p.placesAreTrue("let go")
        p.tv.undo(nil)
        #expect(await p.drop.until { p.model.total == 4 })
        #expect(p.model.held.count == 2)
    }

    // MARK: - The lens over them

    /// Where the page has no margin an AI's reason has a line below its row,
    /// and the rows after it stand lower. The lens must stand with them: else
    /// it shows one row in another's place, and the last ones as they are.
    @Test(arguments: [1180.0, 700]) func theLensStandsWithTheRowsBelowAReason(width: Double) async throws {
        let secret = "---\nnumber: 9\nseverity: High\nstatus: Open\nprivate: true\n---\n# Tom sold the logins\n"
        let p = try await JoinedPage(size: NSSize(width: width, height: 900), more: ["Tom sold the logins": secret]), ai = try await ToolAI(p.desk.vault.root)
        defer { p.close() }
        var turn: String?
        for (name, find) in [("Password reset link never expires", "severity: High"), ("VPN portal shows its version", "severity: Medium"), ("Session survives sign-out", "severity: Medium")] {
            turn = try await p.suggest(ai, "\(CoworkTableDesk.findings)/\(name).md", find, "severity: Low", why: "Nobody has made use of it so far, and it takes a good deal of luck to do that.", turn: turn, more: true)
        }
        #expect(try p.metrics.hasReasons == (width == 700) && p.model.held.count == 3)
        let host = try p.host, metrics = try p.metrics, first = host.frame.minY + metrics.top
        let foot = first + CGFloat(p.model.shown.count) * metrics.row + p.model.places(metrics).reasonsHeight
        try await p.hold(.client)
        for at in p.model.shown.indices {
            try await p.hold(.client, atRow: at)
            for spot in p.lens.spots() {
                // What an AI says of a row may have its words.
                if spot.sight == .through { #expect(spot.frame.maxY <= first + 0.5 || spot.frame.minY >= foot - 0.5, "a reason shows through the lens") }
                for row in p.model.shown {
                    let cell = try #require(metrics.frame(of: .init(path: row.path, column: "file.name"), in: p.model)).offsetBy(dx: host.frame.minX, dy: host.frame.minY)
                    if spot.row?.path == row.path { #expect(abs(spot.frame.minY - cell.minY) < 1, "\(row.name) stands at \(cell.minY), the lens has it at \(spot.frame.minY)") }
                    // What shows through is the page itself, with the words of a private note.
                    if spot.sight == .through { #expect(spot.frame.intersection(cell.insetBy(dx: 0, dy: 2)).height < 1, "\(row.name) shows through the lens") }
                }
            }
        }
    }

    /// The columns of the table get wider for a change or a guess while the
    /// lens is held: its cells stay under their columns.
    @Test func theLensFollowsTheColumns() async throws {
        let p = try await JoinedPage(), ai = try await ToolAI(p.desk.vault.root)
        defer { p.close() }
        /// How far each cell under the lens is from its column in the table.
        func off() throws -> CGFloat {
            let metrics = try p.metrics, widths = p.model.places(metrics).widths, row = try #require(p.lens.spots().lazy.compactMap(\.row).first)
            var x = metrics.inset, most: CGFloat = 0
            for (index, width) in widths.enumerated() {
                most = max(most, abs(row.columns[index * 2] - x))
                x += width
            }
            return most
        }
        try await p.hold(.client)
        #expect(try off() < 1)
        let before = p.model.places(try p.metrics).widths
        try await p.suggest(ai, more: true)
        #expect(p.model.places(try p.metrics).widths != before)
        await p.settleLens()
        await p.drop.table.settle()
        let now = try off()
        #expect(now < 1, "a cell under the lens is \(now) from its column")
    }

    /// A guess is one also for whoever looks through a lens.
    @Test func aGuessKeepsItsQuestionMarkUnderTheLens() async throws {
        let p = try await JoinedPage()
        defer { p.close() }
        p.letGo(await p.holdPhoto())
        await p.drop.table.settle()
        for lens in [Lens.client, .changed, .risky] {
            try await p.hold(lens, atRow: 3)
            #expect(p.lens.spoken.contains(Self.door) && p.lens.spoken.contains("High?"), "\(lens.name): \(p.lens.spoken)")
        }
    }

    // MARK: - What lies at the foot of the page

    private func bar(_ p: JoinedPage) throws -> NSRect {
        let overlay = try #require(p.lens.overlay)
        overlay.layoutSubtreeIfNeeded()
        // In the window, the row alone: without its line of words and its shadow.
        let foot = overlay.bar.frame.maxY - LensBar.bleed
        return overlay.convert(NSRect(x: overlay.bar.frame.minX + LensBar.bleed, y: foot - CtxMetrics.pillHeight, width: overlay.bar.frame.width - 2 * LensBar.bleed, height: CtxMetrics.pillHeight), to: nil)
    }

    @Test func theLensMakesWayForAPillThatComesLater() async throws {
        let p = try await JoinedPage(), ai = try await ToolAI(p.desk.vault.root)
        defer { p.close() }
        try await p.hold(.source)
        let before = try bar(p), foot = try #require(p.lens.overlay).convert(NSPoint(x: 0, y: p.lens.overlay?.bounds.maxY ?? 0), to: nil).y
        #expect(before.minY - foot >= 30)
        try await p.suggest(ai, more: true)
        #expect(p.tv.heldPage?.rows == 1)
        await p.drop.table.settle()
        // By itself, before `bar` has the lenses laid out.
        #expect(p.lens.overlay?.needsLayout == false)
        let after = try bar(p).minY - foot
        #expect(after >= HeldRow.room(1), "the lenses end \(after) above the page's end, the pill needs \(HeldRow.room(1))")
        p.tv.heldPage?.undoTurn()
        p.tv.heldPage?.stop()
        await p.desk.settleHeld()
        await p.drop.table.settle()
        #expect(p.tv.heldPage?.rows == 0)
        #expect(abs(try bar(p).minY - before.minY) < 1, "and is back when it is gone")
    }

    /// The way of the pointer to the lenses goes through the band that wakes
    /// the prompt box.
    @Test func thePromptBoxDoesNotCoverTheLenses() async throws {
        let p = try await JoinedPage()
        defer { p.close() }
        try await p.hold(.source)
        let bar = try bar(p), content = try #require(p.tv.window?.contentView), prompt = p.drop.controller.prompt
        let place = NSPoint(x: bar.minX + 40, y: bar.midY), at = content.superview?.convert(place, from: nil) ?? place
        let before = try #require(content.hitTest(at)), overlay = try #require(p.lens.overlay)
        #expect(before.isDescendant(of: overlay), "\(before)")
        let band = try #require(content.subviews.lazy.compactMap { $0 as? PromptBand }.first)
        band.mouseMoved(with: try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: p.tv.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
        prompt.overlay?.layoutSubtreeIfNeeded()
        p.desk.pump(0.3)
        let hit = try #require(content.hitTest(at))
        #expect(hit.isDescendant(of: overlay), "a click on a lens goes to \(type(of: hit)), the box is \(prompt.phase)")
        prompt.pointer(inBand: false)
    }

    @Test func askingAndTheLensAreNotBothAtTheFoot() async throws {
        let p = try await JoinedPage()
        defer { p.close() }
        try await p.hold(.source)
        #expect(p.drop.controller.prompt.open())
        p.desk.pump(0.3)
        let overlay = try #require(p.drop.controller.prompt.overlay), hosting = try #require(overlay.hosting)
        overlay.layoutSubtreeIfNeeded()
        let box = overlay.convert(hosting.frame.insetBy(dx: PromptBox.bleed, dy: PromptBox.bleed), to: nil)
        if p.lens.isOpen {
            let bar = try bar(p)
            #expect(!box.intersects(bar), "the box \(box) lies on the lenses \(bar)")
        }
        // The words that were typed are there again after the lens.
        let prompt = p.drop.controller.prompt
        prompt.words = "Is it"
        #expect(p.lens.open() == nil)
        #expect(!prompt.isOpen && p.lens.overlay?.glass === p.tv.window?.firstResponder)
        // Esc in the page is for the lens, not for a box nobody sees.
        p.tv.window?.makeFirstResponder(p.tv)
        prompt.dismissOutcome()
        #expect(!prompt.isOpen)
        try p.press(53, "\u{1b}")
        #expect(!p.lens.isOpen && prompt.isOpen && prompt.words == "Is it")
        #expect(prompt.open() && p.tv.window?.firstResponder === prompt.field)
        prompt.close()
        #expect(!prompt.isOpen && p.tv.window?.firstResponder === p.tv)
    }

    /// The buttons of rows that wait for a yes, above an AI's pill.
    @Test func theButtonsOfADropAreNotUnderThePill() async throws {
        let more = Dictionary(uniqueKeysWithValues: (0..<30).map { ("Finding \($0)", "---\nnumber: \($0 + 10)\nseverity: Low\nstatus: Open\n---\n") })
        let p = try await JoinedPage(size: NSSize(width: 760, height: 600), more: more), ai = try await ToolAI(p.desk.vault.root)
        defer { p.close() }
        try await p.suggest(ai, more: true)
        await p.dropUnseen()
        let room = HeldRow.room(p.tv.heldPage?.rows ?? 0), seen = p.tv.visibleRect, ghost = p.drop.ext.ghost.frame
        #expect(room > 0 && ghost.height > 100)
        #expect(ghost.maxY <= seen.maxY - room + 1, "the rows end at \(ghost.maxY), the pill starts at \(seen.maxY - room)")
    }

    /// The list of what can be dropped takes the margin that the reasons are in.
    @Test func theDropListAndTheReasonsAreNotOnTopOfEachOther() async throws {
        let p = try await JoinedPage(), ai = try await ToolAI(p.desk.vault.root)
        defer { p.close() }
        try await p.suggest(ai, why: "That build has a known hole now, so this moves up.", more: true)
        func cards() -> [HeldCard] { p.tv.subviews.compactMap { $0 as? HeldCard }.filter { !$0.isHidden } }
        #expect(cards().count == 1)
        let drag = await p.holdPhoto()
        defer { drag.end() }
        await p.drop.table.settle()
        if let list = p.drop.ext.list {
            for card in cards() { #expect(!list.convert(list.bounds, to: nil).intersects(card.convert(card.bounds, to: nil)), "\(card.convert(card.bounds, to: nil)) under \(list.convert(list.bounds, to: nil))") }
        }
        p.target.draggingExited(drag)
        await p.drop.table.settle()
        #expect(cards().count == 1 && p.tv.sideRoom == 0)
    }

    // MARK: - Keys

    /// Each Esc closes one thing, and what lies on top first.
    @Test(arguments: [false, true]) func escClosesOneThingAtATime(vim: Bool) async throws {
        VimSwitch.isOn = vim
        defer { VimSwitch.isOn = false }
        let p = try await JoinedPage(), ai = try await ToolAI(p.desk.vault.root)
        defer { p.close() }
        try await p.suggest(ai, TableDesk.note, "a second account.", "a third account.", more: true)
        p.tv.window?.makeFirstResponder(p.tv)
        await p.dropUnseen()
        p.tv.heldPage?.choose(by: 1)
        let page = p.tv.string, waiting = p.tv.heldPage?.waiting, chosen = p.tv.heldPage?.chosen
        #expect(chosen != nil && p.drop.ext.work?.isLetGo == true)
        // The lens puts away what waits, so that one thing lies over the page.
        #expect(p.lens.open() == nil && p.drop.ext.work == nil && p.drop.ext.ghost.isHidden)
        await p.settleLens()
        // A photo let go while the lens is held: the lens goes first.
        try (DropSample.photo() + [1]).write(to: p.drop.photo)
        await p.dropUnseen()
        #expect(p.lens.isOpen && !p.drop.ext.ghost.isHidden)
        try p.press(53, "\u{1b}")
        #expect(!p.lens.isOpen && p.drop.ext.work?.isLetGo == true && p.tv.window?.firstResponder === p.tv)
        try p.press(53, "\u{1b}")
        #expect(p.drop.ext.work == nil && p.drop.ext.ghost.isHidden)
        #expect(p.tv.window?.isVisible == true && p.tv.string == page && p.model.total == 4)
        // What an AI has waiting is not gone by any of that.
        #expect(p.tv.heldPage?.waiting == waiting)
    }

    /// The button says ↩, so ↩ it is, also in Vim's normal mode.
    @Test(arguments: [false, true]) func returnAddsTheRowsThatWait(vim: Bool) async throws {
        VimSwitch.isOn = vim
        defer { VimSwitch.isOn = false }
        let p = try await JoinedPage()
        defer { p.close() }
        p.tv.window?.makeFirstResponder(p.tv)
        if !vim { p.tv.setSelectedRange(NSRange(location: (p.tv.string as NSString).range(of: "Two of").location, length: 0)) }
        // Out of insert mode.
        if vim { try p.press(53, "\u{1b}") }
        #expect((p.tv.vim != nil) == vim)
        await p.dropUnseen()
        let page = p.tv.string
        #expect(p.drop.ext.work?.addsWithReturn == true)
        try p.press(36, "\r")
        #expect(p.model.total == 7 && p.tv.string == page && p.drop.ext.work == nil, "\(vim ? "vim" : "plain"): \(p.model.total ?? 0) rows")
    }

    /// In the middle of a command Return is Vim's own.
    @Test func returnEndsAVimSearchFirst() async throws {
        VimSwitch.isOn = true
        defer { VimSwitch.isOn = false }
        let p = try await JoinedPage()
        defer { p.close() }
        p.tv.window?.makeFirstResponder(p.tv)
        try p.press(53, "\u{1b}")
        await p.dropUnseen()
        for (code, key) in [(UInt16(44), "/"), (7, "x"), (7, "x")] { try p.press(code, key) }
        #expect(p.tv.vim?.engine.prompt != nil && p.drop.ext.work?.addsWithReturn == true)
        try p.press(36, "\r")
        #expect(p.tv.vim?.engine.prompt == nil && p.model.total == 4 && p.drop.ext.work?.isLetGo == true)
    }

    @Test func noKeyOfAMenuIsUsedTwice() {
        var seen: [String: String] = [:]
        let edit = EditMenu.make().items.filter { !$0.keyEquivalent.isEmpty }.map { ($0.title, $0.keyEquivalent, $0.keyEquivalentModifierMask) }
        let window = FeatureRegistry.makeHost().windowMenuItems.filter { !$0.key.isEmpty }.map { ($0.title, $0.key, $0.modifiers) }
        // Those of the other menus (`ContextAppMain`) with ⌥⌘.
        let others: [(String, String, NSEvent.ModifierFlags)] = [("New Note from Template…", "n", [.command, .option]), ("The Void", "v", [.command, .option]), ("What the AI Gets", "i", [.command, .option]), ("Library", "l", [.command, .shift])]
        for (title, key, modifiers) in edit + window + others {
            let name = "\(modifiers.rawValue)|\(key)"
            #expect(seen[name] == nil, "\(title) and \(seen[name] ?? "")")
            seen[name] = title
        }
    }
}
