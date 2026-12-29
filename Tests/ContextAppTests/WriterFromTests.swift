import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
import ContextIndex
@testable import ContextMeter
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// What the writer writes from, on a real page in a real vault. Every client
/// here is made up.
@MainActor
@Suite(.serialized) struct WriterFromTests {
    private static let page = "---\nclient: Larkspur Logistics\ntags: [report]\n---\n# What we found\n\nWe spent two weeks on it, and most of it held up. See [[Larkspur facts]] and [[Halden facts]].\n\n![[Findings.base]]\n\nTwo things did not. "

    private static var vault: [String: String] {
        [
            "Work/Autumn report.md": "---\nclient: Larkspur Logistics\ntags: [report]\n---\n# Autumn\n\n" + writerProse("autumn"),
            "Work/Winter report.md": "---\nclient: Halden Shipping\ntags: [report]\n---\n# Winter\n\n" + writerProse("winter"),
            "Work/Spring report.md": "# Spring #report\n\n" + writerProse("spring") + " Halden had it worse.\n",
            "Work/Plain blog.md": "# On writing #blog\n\n" + writerProse("plain"),
            "Work/Todo.md": "# Todo\n\n" + writerProse("todo"),
            "Work/Larkspur facts.md": "# Facts\n\nThe Larkspur portal runs 9.1.4.\n",
            "Work/Halden facts.md": "# Facts\n\nThe Halden portal runs 4.2.\n",
            "Rows/Old build.md": "---\nkind: finding\nclient: Larkspur Logistics\nseverity: high\n---\nThe portal says which build it runs.\n",
            "Rows/Reset link.md": "---\nkind: finding\nclient: Larkspur Logistics\nseverity: high\n---\nThe link never ends.\n",
            "Rows/Open door.md": "---\nkind: finding\nclient: Halden Shipping\nseverity: low\n---\nTheirs.\n",
            "Rows/Quiet one.md": "---\nkind: finding\nprivate: true\nseverity: low\n---\nNobody may know the quiet one.\n",
            "Findings.base": "filters:\n  and:\n    - kind == \"finding\"\nviews:\n  - type: table\n    name: All\n    order: [file.name, severity]\n",
            "How I write.md": "---\ntype: voice\n---\n# How I write\n\n- short sentences, plain words\n- no throat-clearing\n",
            "Skills/client-report/SKILL.md": "---\nname: client-report\ndescription: How we write these.\nmetadata:\n  context-tags: \"report\"\n---\nLead with what held up.\n",
            "Skills/halden-only/SKILL.md": "---\nname: halden-only\ndescription: Theirs.\nmetadata:\n  context-tags: \"report\"\n---\nHalden wants tables.\n",
        ]
    }

    @Test func twoClientsNeverMeetInARequest() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault)
        defer { d.end() }
        #expect(d.picked == ["How I write", "client-report", "Larkspur facts", "Findings", "Autumn report", "Plain blog"], "\(d.picked) \(d.leftOut)")
        let sent = try await d.ask()
        for word in ["Lead with what held up.", "short sentences, plain words", "runs 9.1.4", "Old build", "Reset link", "severity: high", "The autumn0", "The plain0"] {
            #expect(sent.system.contains(word), "\(word)")
        }
        let start = sent.system.lowercased()
        for word in ["halden", "winter", "spring", "todo0", "quiet one", "open door", "4.2"] { #expect(!start.contains(word), "\(word)") }
        // The only place it is named is the page itself, by its own writer.
        #expect(sent.page.contains("[[Halden facts]]"))
        #expect(d.leftOut["Winter report"] == "it’s about Halden Shipping" && d.leftOut["Spring report"] == "it’s about Halden Shipping"
            && d.leftOut["halden-only"] == "it’s about Halden Shipping" && d.leftOut["Halden facts"] == "it’s about Halden Shipping", "\(d.leftOut)")
    }

    /// One page that goes along names it. Another one and this page only use it.
    @Test func aPasswordThatOneSourceNamesGoesInNoneOfThem() async throws {
        var files = Self.vault
        files["Work/Larkspur facts.md"] = "# Facts\n\nThe Larkspur portal password is sunflower.\n"
        files["Work/Plain blog.md"] = "# On writing #blog\n\nI typed Sunflower first. " + writerProse("plain")
        files["Rows/Old build.md"] = "---\nkind: finding\nclient: Larkspur Logistics\nseverity: high\n---\nAnyone gets in with sunflower.\n"
        let page = Self.page + "We tried sunflower. ", d = try await WriterFromDesk(page, files)
        defer { d.end() }
        #expect(d.picked.contains("Larkspur facts") && d.picked.contains("Plain blog") && d.picked.contains("Findings"), "\(d.picked) \(d.leftOut)")
        let next = try #require(d.writer.request), sent = try await d.ask()
        for text in ["portal password is [blacked out]", "I typed [blacked out] first.", "Anyone gets in with [blacked out]."] { #expect(sent.system.contains(text), "\(text)") }
        #expect(sent.page.hasSuffix("We tried [blacked out]. ") && !sent.body.lowercased().contains("sunflower"))
        // What the list says goes is what went.
        #expect(next.system == sent.system && next.page == sent.page)
        #expect(d.tv.string == page)
    }

    @Test func theListIsTheRequestWordForWordAndAddsUp() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault)
        defer { d.end() }
        let next = try #require(d.writer.request)
        #expect(next.model == nil)
        let sent = try await d.ask()
        let shown = try #require(d.writer.request)
        #expect(shown.system == sent.system && shown.page == sent.page && shown.model == "muse-ember-1.1")
        #expect(next.system == sent.system && next.page == sent.page, "what it says goes next is what went")
        #expect(shown.tokens == (sent.system.count + sent.page.count + 3) / 4)
        let bar = WriterFromView.bar(d.from.plan, total: shown.tokens, room: 4_000)
        #expect(bar.reduce(0) { $0 + $1.cost } == 4_000 && bar.dropLast().reduce(0) { $0 + $1.cost } == shown.tokens)
        for pick in d.from.plan.picks { #expect(sent.system.contains(pick.text), "\(pick.title)") }
        #expect(sent.page.hasSuffix("Two things did not. "))
    }

    @Test func takingAPageOutChangesTheNextRequestAndNothingElse() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault)
        defer { d.end() }
        let first = try await d.ask()
        try await d.until("words") { d.shown != nil }
        let (file, text, words, count, steps) = (try d.desk.file(), d.tv.string, d.shown, d.transport.bodies.count, d.tv.stepCount)
        d.writer.openPanel()
        d.from.takeOut("Work/Autumn report.md")
        #expect(!d.picked.contains("Autumn report") && d.leftOut["Autumn report"] == "you took it out")
        d.desk.pump(0.1)
        #expect(d.transport.bodies.count == count && d.shown == words && d.tv.string == text && d.tv.stepCount == steps)
        #expect(try d.desk.file() == file)
        #expect(d.writer.request?.model == nil, "the last one that left is not what goes now")
        let second = try await d.ask()
        #expect(first.system.contains("The autumn0") && !second.system.contains("autumn"))
        #expect(second.page == first.page && second.system.contains("The plain0"))
        // On this page only, and it stays so.
        #expect(d.choices[WriterChoices.key(try #require(d.from.places))].takenOut == ["Work/Autumn report.md"])
        d.from.putBack("Work/Autumn report.md")
        #expect(d.from.plan.parts.systemText == first.system)
    }

    @Test func aPageAddedByHandGoesUnlessARuleSaysNo() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault)
        defer { d.end() }
        let found = await d.from.pages(named: "tod")
        #expect(found.map(\.title) == ["Todo"])
        #expect(await d.from.pages(named: "").contains { $0.title == "Winter report" })
        d.from.add("Work/Todo.md")
        try await d.until("the page") { d.picked.contains("Todo") }
        #expect(d.from.plan.picks.first { $0.title == "Todo" }?.why.hasPrefix("you added it, ") == true)
        #expect(try await d.ask().system.contains("The todo0"))
        let rounds = d.from.rounds
        d.from.add("Work/Halden facts.md")
        try await d.until("another choice") { d.from.rounds > rounds }
        #expect(d.leftOut["Halden facts"] == "it’s about Halden Shipping")
        #expect(try await !d.ask().system.contains("Halden"))
    }

    @Test func whatNoAIMaySeeStaysOutWithTheReason() async throws {
        let report = "---\ntags: [report]\n---\n"
        let d = try await WriterFromDesk("# Now #report\n\nIt held. ", [
            "Call.md": "# Call #report #private\n\n" + writerProse("call"),
            "Flag.md": "---\ntags: [report]\nprivate: true\n---\n" + writerProse("flag"),
            "Diary/Day.md": report + writerProse("day"),
            "Draft.md": "# Draft #report #draft\n\n" + writerProse("draft"),
            "Made.md": "---\ntags: [report]\nopened_by: Servitor\n---\n" + writerProse("made"),
            "Pack.md": "---\ntags: [report]\ntype: pack\n---\n" + writerProse("pack"),
            "Prompt.md": "---\ntags: [report]\ntype: prompt\n---\n" + writerProse("prompt"),
            "Clipboard/Clip.md": report + writerProse("clip"),
            "Keys.md": report + "password: hunter2hunter2 " + writerProse("keys"),
        ]) { early in
            early.settings.value.writing.neverFrom = ["#private", "#draft"]
        }
        defer { d.end() }
        let sent = try await d.ask()
        for word in ["call0", "flag0", "draft0", "made0", "pack0", "prompt0", "clip0", "hunter2"] { #expect(!sent.body.contains(word), "\(word)") }
        #expect(d.leftOut == ["Call": "it’s tagged #private", "Flag": "no AI may see it", "Draft": "it’s tagged #draft", "Made": "an AI made it"], "\(d.leftOut)")
        #expect(d.picked.contains("Day"))
    }

    @Test func aPageTurnedPrivateAfterTheChoiceIsNotSent() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault)
        defer { d.end() }
        try await d.ask()
        let url = d.desk.vault.url(forRelativePath: "Work/Autumn report.md")
        let text = try String(contentsOf: url, encoding: .utf8), count = d.transport.bodies.count
        try d.desk.saveOutside(text.replacingOccurrences(of: "tags: [report]", with: "tags: [report, private]"), to: url)
        try await d.free()
        let rounds = d.from.rounds
        d.tv.keyDown(with: d.key(42, "\\", flags: .option))
        try await d.until("a new choice") { d.from.rounds > rounds && !d.from.isLooking }
        try await d.until("the question, asked again") { d.transport.bodies.count > count }
        #expect(d.transport.bodies.dropFirst(count).allSatisfy { !$0.contains("autumn") }, "nothing left with it")
        #expect(d.leftOut["Autumn report"] == "it’s tagged #private")
        #expect(try await !d.ask().system.contains("autumn"))
    }

    /// Each request is checked for what it holds itself, not for what is
    /// chosen by then.
    @Test func noModelGetsAPageThatTurnedPrivate() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault, models: ["a", "b", "c"]) { $0.settings.value.writing.askOthers = .everyTime }
        defer { d.end() }
        try await d.ask()
        try await d.free()
        #expect(d.transport.bodies.suffix(3).allSatisfy { $0.contains("autumn") })
        let count = d.transport.bodies.count, url = d.desk.vault.url(forRelativePath: "Work/Autumn report.md")
        try d.desk.saveOutside(String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "tags: [report]", with: "tags: [report, private]"), to: url)
        d.tv.keyDown(with: d.key(42, "\\", flags: .option))
        try await d.until("all three again") { d.transport.bodies.count >= count + 3 }
        let after = d.transport.bodies.dropFirst(count)
        #expect(after.allSatisfy { !$0.contains("autumn") } && d.leftOut["Autumn report"] == "it’s tagged #private")
        let models = try after.map { try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])["model"] as? String }
        #expect(Set(models) == ["a", "b", "c"], "each is asked once more, without it: \(models)")
    }

    @Test func whatWasTakenOutDoesNotGoToTheNextModelEither() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault, models: ["a", "b"])
        defer { d.end() }
        #expect(try await d.ask().system.contains("autumn"))
        try await d.until("words") { d.shown != nil }
        d.writer.openPanel()
        d.from.takeOut("Work/Autumn report.md")
        let promised = try #require(d.writer.request)
        d.escape()
        #expect(!d.writer.panel.isOpen && d.shown != nil)
        let count = d.transport.bodies.count
        d.tv.keyDown(with: d.key(48, "\t", flags: .control))
        try await d.until("the second model") { d.transport.bodies.count > count }
        let sent = try WriterFromDesk.read(#require(d.transport.bodies.last))
        #expect(!sent.system.contains("autumn") && sent.system == promised.system && sent.page == promised.page, "what the panel said goes next")
    }

    /// The page is a row of its own table, and each save changes its file.
    @Test func aPageInItsOwnTableStillGetsSuggestions() async throws {
        let d = try await WriterFromDesk(Self.page.replacingOccurrences(of: "client: L", with: "kind: finding\nclient: L"), Self.vault)
        defer { d.end() }
        #expect(d.picked.contains("Findings"))
        for word in ["One", "Two", "Three"] {
            d.desk.type("\(word) more held. ", into: d.tv)
            d.desk.controller.flushNow()
            let rounds = d.from.rounds
            #expect(try await d.ask().page.contains("\(word) more held."))
            #expect(d.from.rounds == rounds, "the choice stands")
        }
        // A row that is refused may change too.
        let theirs = d.desk.vault.url(forRelativePath: "Rows/Open door.md")
        try d.desk.saveOutside(String(contentsOf: theirs, encoding: .utf8) + "More.\n", to: theirs)
        let rounds = d.from.rounds
        try await d.ask()
        #expect(d.from.rounds == rounds && d.leftOut["Open door"] == "it’s about Halden Shipping" && d.leftOut["Quiet one"] == "no AI may see it", "\(d.leftOut)")
    }

    /// It turned into the other client's page a moment ago.
    @Test func aPageThatBecomesAnotherClientsTakesNothingAlong() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault)
        defer { d.end() }
        #expect(try await d.ask().system.contains("autumn"))
        d.from.pause = .seconds(100_000)
        let range = (d.tv.string as NSString).range(of: "Larkspur Logistics")
        d.tv.insertText("Halden Shipping", replacementRange: range)
        d.tv.setSelectedRange(NSRange(location: (d.tv.string as NSString).length, length: 0))
        let count = d.transport.bodies.count
        try await d.ask()
        try await d.until("another choice") { d.from.plan.parts.systemText.contains("winter0") }
        #expect(try await d.ask().system.contains("winter0"))
        for body in d.transport.bodies.dropFirst(count) {
            let system = try WriterFromDesk.read(body).system
            #expect(!system.lowercased().contains("larkspur") && !system.contains("autumn"))
        }
    }

    /// Too many notes for one look, and a client named only at the top.
    @Test func aClientNamedOnlyAtTheTopOfABigVaultIsKnown() async throws {
        var files = ["Halden.md": "---\nclient: Halden Shipping\n---\n# Halden\n", "Tagged.md": "# Tagged #client/orvik-marine\n"]
        for n in 0..<8 { files["Work/\(n).md"] = "# \(n)\n" }
        let d = try await WriterFromDesk("# Now\n\nIt held. ", files) { early in
            for name in ["Halden.md", "Tagged.md"] {
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: early.vault.root.appendingPathComponent(name).path)
            }
        }
        defer { d.end() }
        let reader = try #require(d.index.reader)
        let (names, isWhole) = await WriterSources.names(of: reader, d.desk.vault, scan: 9)
        #expect(names == ["Halden Shipping", "orvik marine"] && isWhole, "\(names ?? [])")
        #expect(await !WriterSources.names(of: reader, d.desk.vault, scan: 3).1, "a folder with too many is not whole")
        #expect(!WriterSources.looseNames(in: d.desk.vault, most: 1).isWhole)
    }

    @Test func aWordTheWriterWroteIsNeverLearnedFrom() async throws {
        let own = writerProse("own"), robot = (0..<30).map { "Our robot\($0) parts keep their shape for a whole year." }.joined(separator: " ")
        let d = try await WriterFromDesk("# Now #report\n\nIt held. ", [
            "Mine.md": "# Mine #report\n\n" + own, "Theirs.md": "# Theirs #report\n\n" + robot + "\n\n" + writerProse("bit", 60),
        ]) { early in
            early.ledger.wrote(robot, in: "Theirs.md")
            early.transport.reply = { _, _ in " and that is what the team will fix." }
        }
        defer { d.end() }
        #expect(d.picked == ["Mine"] && d.leftOut == ["Theirs": "an AI wrote most of it"])
        // What is taken on this page is remembered, whole or word by word.
        try await d.until("words") { d.shown != nil }
        for _ in 0..<5 {
            try await d.until("the next word") { d.shown != nil }
            d.tv.keyDown(with: d.key(124, "\u{F703}", flags: [.option, .numericPad, .function]))
        }
        let marks = try #require(await d.ledger.marks(d.desk.vault))
        #expect(AIWords.share(of: "and that is what the", writtenByAI: marks) == 1)
        #expect(d.tv.string.hasSuffix("and that is what the") || d.tv.string.hasSuffix("and that is what the "))
        d.desk.controller.flushNow()
        #expect(d.ledger.kept(since: .distantPast, in: d.desk.vault) == 1)
    }

    @Test func theLedgerIsReadBackAndADamagedOneLetsNothingPass() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-ledger-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a/writer-ai.jsonl"), vault = BaseVault(root: folder.appendingPathComponent("vault"))
        let first = WriterLedger(file: file)
        first.wrote("one two three four five", replacing: "", in: "A.md", isSuggestion: true)
        first.wrote("six seven eight nine, one two three four", replacing: "one two three four", in: nil)
        first.finishWriting()
        let again = try #require(await WriterLedger(file: file).marks(vault))
        #expect(again == AIWords.marks(of: "one two three four five").union(AIWords.marks(of: "six seven eight nine, one two three four")))
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("seven"), "it keeps no words")
        try Data([0xFF, 0x00, 0x12]).write(to: file)
        #expect(await WriterLedger(file: file).marks(vault) == nil)
    }

    @Test func itChoosesAgainForATagAndForManyWordsButNotForEachKey() async throws {
        let d = try await WriterFromDesk("# Now\n\nIt held. ", Self.vault)
        defer { d.end() }
        #expect(!d.picked.contains("client-report") && d.from.rounds == 1)
        d.desk.type("And so on it went. ", into: d.tv)
        await d.from.check()
        #expect(d.from.rounds == 1 && !d.from.isLooking)
        d.desk.type("#report ", into: d.tv)
        try await d.until("the tag") { d.from.rounds == 2 && !d.from.isLooking }
        #expect(d.picked.contains("client-report"))
        d.tv.insertText(writerProse("more", 520), replacementRange: d.tv.selectedRange())
        try await d.until("the words") { d.from.rounds == 3 && !d.from.isLooking }
        let system = d.from.plan.parts.systemText
        d.desk.type(" Then", into: d.tv)
        await d.from.check()
        #expect(d.from.rounds == 3 && d.from.plan.parts.systemText == system, "the start stays the same")
    }

    @Test func aTagPutInNeverFromCountsAtOnce() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault)
        defer { d.end() }
        #expect(d.picked.contains("Plain blog"))
        d.settings.value.writing.neverFrom.append("#blog")
        NotificationCenter.default.post(name: WriterExtension.settingsChanged, object: nil)
        #expect(!d.picked.contains("Plain blog") && d.leftOut["Plain blog"] == "it’s tagged #blog")
        d.settings.value.writing.roomTokens = 1_000
        NotificationCenter.default.post(name: WriterExtension.settingsChanged, object: nil)
        #expect(try #require(d.writer.request).tokens <= 1_000)
    }

    @Test func thePanelMovesThePageAsideAndGoesWithEscOrAKey() async throws {
        let d = try await WriterFromDesk(Self.page, Self.vault, size: NSSize(width: 1_180, height: 760))
        defer { d.end() }
        try await d.ask()
        try await d.until("words") { d.shown != nil }
        d.desk.pump(0.1)
        let (text, left) = (d.tv.string, d.tv.textContainerOrigin.x)
        let middle = d.writer.ghost.convert(NSPoint(x: d.writer.ghost.bounds.midX, y: d.writer.ghost.bounds.midY), to: nil)
        #expect(d.writer.isOverWords(middle) && !d.writer.isOverWords(NSPoint(x: middle.x, y: middle.y + 300)))
        #expect(d.writer.openPanel() == nil)
        d.desk.pump(0.1)
        let host = try #require(d.writer.panel.host), window = try #require(d.tv.window)
        #expect(host.frame.width == 500 && host.frame.maxX == (host.superview?.bounds.width ?? 0) - 40)
        #expect(d.tv.textContainerOrigin.x < left)
        let column = d.tv.convert(NSRect(x: d.tv.textContainerOrigin.x, y: 0, width: d.tv.textContainer?.size.width ?? 0, height: 10), to: nil)
        #expect(column.maxX <= host.convert(host.bounds, to: nil).minX, "the words and the panel don't overlap")
        #expect(d.shown != nil && !d.writer.ghost.isHidden && window.firstResponder === d.tv)
        d.escape()
        #expect(!d.writer.panel.isOpen && d.shown != nil, "Esc takes the panel first")
        #expect(abs(d.tv.textContainerOrigin.x - left) < 0.01)
        d.writer.openPanel()
        d.desk.type("x", into: d.tv)
        #expect(!d.writer.panel.isOpen && d.tv.string == text + "x")
        d.tv.insertText(" #private", replacementRange: d.tv.selectedRange())
        #expect(d.writer.openPanel() != nil && !d.writer.panel.isOpen)
    }

    /// What another extension draws on the page moves with its words, at once.
    @Test func thePropertiesAndTheTableMoveWithThePage() async throws {
        let table = NoteTableExtension()
        let d = try await WriterFromDesk(Self.page, Self.vault, size: NSSize(width: 1_180, height: 760), after: [table])
        defer { d.end() }
        // With the caret in the front matter that is shown as it is.
        d.tv.setSelectedRange(NSRange(location: (d.tv.string as NSString).length, length: 0))
        func isInPlace() -> Bool {
            let left = d.tv.textContainerOrigin.x
            return !table.properties.isHidden && abs(table.properties.frame.minX - left) <= 1
                && table.tables.count == 1 && !table.tables[0].host.isHidden && table.tables[0].host.frame.minX <= left && table.tables[0].host.frame.minX > left - 40
        }
        try await d.until("the table") { isInPlace() }
        let left = d.tv.textContainerOrigin.x
        d.writer.openPanel()
        #expect(d.tv.textContainerOrigin.x < left && isInPlace(), "\(table.properties.frame) \(table.tables.map(\.host.frame)) \(d.tv.textContainerOrigin)")
        d.desk.pump(0.2)
        let width = d.tv.textContainer?.size.width ?? 0
        #expect(isInPlace() && abs(table.properties.frame.width - width) <= 1, "\(table.properties.frame) \(width)")
        d.writer.panel.close()
        d.desk.pump(0.2)
        #expect(abs(d.tv.textContainerOrigin.x - left) < 0.01 && isInPlace())
    }

    @Test func everyLineThatShowedIsTakenOrPassed() async throws {
        let d = try await WriterFromDesk("# Now\n\nIt held.", [:], models: ["a", "b"]) { early in
            early.transport.reply = { model, _ in model == "a" ? " First words here." : " Second words here." }
        }
        defer { d.end() }
        try await d.until("the first") { d.shown == " First words here." }
        d.tv.keyDown(with: d.key(48, "\t", flags: .control))
        try await d.until("the second") { d.shown == " Second words here." }
        #expect(d.outcomes.items.isEmpty)
        d.tv.keyDown(with: d.key(48, "\t"))
        #expect(d.tv.string.hasSuffix("Second words here."))
        #expect(Set(d.outcomes.items.map(\.1)) == [.taken, .passed] && d.outcomes.items.count == 2)
        let systems = try d.transport.bodies.prefix(2).map { try WriterFromDesk.read($0) }
        #expect(systems[0].system == systems[1].system && systems[0].page == systems[1].page, "each model is asked the same")
    }

    /// Fifteen hundred notes: the right ones are found and few are read.
    @Test func itFindsThePagesInABigVault() async throws {
        var files = Self.vault
        for n in 0..<1_500 { files["Notes/\(n / 100)/Note \(n).md"] = "# Note \(n)\n\nA line about \(n).\n" }
        for n in 0..<60 { files["Reports/Report \(n).md"] = "---\nclient: \(n % 2 == 0 ? "Halden Shipping" : "Larkspur Logistics")\ntags: [report]\n---\n" + writerProse("r\(n)x") }
        let d = try await WriterFromDesk(Self.page, files)
        defer { d.end() }
        #expect(d.from.plan.picks.count { $0.kind == .page } >= 2)
        #expect(!d.from.plan.parts.systemText.contains("Halden"))
        #expect(d.from.plan.leftOut.count <= WriterSources.mostPages + 5)
    }

    // MARK: The last thirty days

    private func row(_ model: String, _ outcome: String?, job: String = "suggest") -> UsageRow {
        UsageRow(
            id: 1, callID: UUID(), at: "", day: "", job: nil, jobRaw: job, background: false, model: model, noteID: nil, tokensIn: 1, tokensCached: 0,
            tokensOut: 1, tokensThinking: 0, costMicros: nil, estimated: false, outcome: outcome)
    }

    @Test func theRecordCountsWhatWasTakenAndOffersTheBestOnce() {
        func rows(_ model: String, _ taken: Int, of shown: Int) -> [UsageRow] { (0..<shown).map { row(model, $0 < taken ? "taken" : "passed") } }
        let (muse, opus) = ("muse-ember-1.1", "claude-opus-5-6")
        let record = WriterRecord(rows: rows(muse, 10, of: 50) + rows(opus, 20, of: 50) + [row(muse, nil), row(muse, "taken", job: "ask")], kept: 0.8)
        #expect(record.line == "You took 30% of suggestions and kept most of the words.")
        #expect(record.byModel == "Opus 40%, Muse 20%")
        #expect(record.better(than: [muse, opus], offered: []) == opus)
        #expect(record.better(than: [muse, opus], offered: [opus]) == nil, "asked once")
        #expect(record.better(than: [opus, muse], offered: []) == nil, "it is first already")
        #expect(record.better(than: [muse, opus, "gpt-6.1-terra"], offered: []) == nil, "one was not seen often enough")
        #expect(WriterRecord(rows: rows(muse, 10, of: 50) + rows(opus, 49, of: 49)).better(than: [muse, opus], offered: []) == nil)
        #expect(WriterRecord().line == "No suggestion has shown yet." && WriterRecord().byModel.isEmpty)
        #expect(WriterRecord(rows: rows(muse, 1, of: 4)).line == "You took 25% of suggestions.")
    }
}
