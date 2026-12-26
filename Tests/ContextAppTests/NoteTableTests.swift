import AppKit
@testable import ContextApp
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import Foundation
import SwiftUI
import Testing

/// A desk with a project whose note has a table of findings in it, as the app
/// and Obsidian write them.
@MainActor
final class TableDesk {
    let search: SearchDesk
    var controller: ContextWindowController { search.controller }
    static let note = "Projects/Larkspur/context.md"
    static let base = """
    filters:
      and:
        - file.inFolder("Findings")
    views:
      - type: table
        name: Findings
        order:
          - file.name
          - severity
          - status
          - owner
        sort:
          - property: number
            direction: ASC

    """
    static let findings = [
        ("Password reset link never expires", "High", "Open", "Matt"),
        ("VPN portal shows its version", "Medium", "Open", "Matt"),
        ("Admin page reachable from guest Wi-Fi", "High", "Retest", "Ada"),
        ("Session survives sign-out", "Medium", "Open", "Ada"),
        ("Verbose error on login", "Low", "Fixed", "Matt"),
    ]
    static let words = "Two of these chain together: the old VPN build leaks its version, and the reset link never expires. Lead the report with that."
    static let front = "---\nclient: Larkspur\nowner: Priya Nair\ndue: \(Calendar.current.component(.year, from: Date()))-01-22\nstatus: draft\n---\n"
    static let page = front + "# Larkspur findings\n\n" + words + "\n\n![[Findings.base]]\n"

    init(_ text: String = page) throws {
        search = try SearchDesk("Scratch words\n")
        try controller.workspace.apply(.createProject(name: "Larkspur"))
        try search.write(Self.note, text)
        try search.write("Findings/Findings.base", Self.base)
        for (index, finding) in Self.findings.enumerated() {
            try search.write("Findings/\(finding.0).md", "---\nnumber: \(index + 1)\nseverity: \(finding.1)\nstatus: \(finding.2)\nowner: \(finding.3)\n---\n# \(finding.0)\n\nSteps\n")
        }
        try search.write("Scratch/Larkspur kickoff.md", "# Larkspur kickoff\n\nFor [[Projects/Larkspur/context|Larkspur]].\n")
        try search.write("Scratch/Rules of engagement.md", "# Rules of engagement\n\nSee [[Projects/Larkspur/context]].\n")
    }

    func open(_ path: String = note) throws -> ContextTextView {
        #expect(controller.openNote(path: path))
        return try search.desk.overlayView()
    }

    func part(_ tv: ContextTextView) throws -> NoteTableExtension {
        try #require(tv.extensions.lazy.compactMap { $0 as? NoteTableExtension }.first)
    }

    /// The first table with its rows, on the page.
    func table(_ tv: ContextTextView) async throws -> NoteTableModel {
        let part = try part(tv)
        #expect(await search.eventually { part.tables.first?.model.total != nil && part.tables.first?.host.isHidden == false }, "the table is there")
        return try #require(part.tables.first?.model)
    }

    func settle() async { for _ in 0..<5 { try? await Task.sleep(for: .milliseconds(30)); search.desk.pump(0.01) } }

    func read(_ path: String = note) throws -> String { try search.read(path) }
    func close() { search.close() }
}

@Suite struct PagePartsTests {
    private func parts(_ text: String) -> PageParts { PageParts(text as NSString) }
    private func text(_ range: NSRange?, _ text: String) -> String? { range.map { (text as NSString).substring(with: $0) } }

    @Test func findsWhatThePageShowsOtherwise() {
        let page = "---\nclient: Larkspur\nowner: \"[[People/Priya Nair|Priya]]\"\ndue: 2031-01-22\ntags:\n  - web\n  - vpn\nprivate: true\nshared: false\ncost: 12\ncssclasses: [wide]\nempty:\n---\n\n# Title\n\nWords\n\n![[Findings.base#Open]]\nafter\n"
        let found = parts(page)
        #expect(text(found.title, page) == "# Title\n")
        #expect(text(found.blankAfterTitle, page) == "\n")
        #expect(found.properties.map(\.text) == ["Larkspur", "Priya", "due Jan 22, 2031", "#web #vpn", "private", "cost 12"])
        #expect(found.tables.map(\.source) == [.file(target: "Findings.base", view: "Open")])
        #expect(text(found.tables.first?.lines, page) == "![[Findings.base#Open]]\n")
        let client = found.properties[0]
        #expect((page as NSString).substring(to: client.place).hasSuffix("client: Larkspur"))
    }

    @Test func leavesOrdinaryPagesAlone() {
        for page in ["", "# Title\n\nWords", "---\n", "---\nonly a line\n---\nwords\n", "---\nclient: x\nno end\n", "words ![[Findings.base]] in a line", "```\n![[Findings.base]]\n```\n", "![[picture.png]]\n", "```base\nviews:\n  - type: table\nno end"] {
            #expect(parts(page).isEmpty, "\(page.debugDescription)")
        }
    }

    @Test func aFenceNamedBaseIsATable() {
        let page = "# T\n\n```base\nviews:\n  - type: table\n```\nafter"
        let found = parts(page)
        #expect(found.tables.map(\.source) == [.written("views:\n  - type: table\n")])
        #expect(text(found.tables.first?.lines, page) == "```base\nviews:\n  - type: table\n```\n")
    }

    @Test func aNoteWithOnlyPropertiesHasNoTitleYet() {
        let page = "---\nstatus: Open\n---\n\n"
        let found = parts(page)
        #expect(found.title == nil)
        #expect(text(found.header, page) == "---\nstatus: Open\n---\n")
    }

    @Test func wordsForCells() {
        #expect(CellText.shown("2026-01-22", year: 2026) == "Jan 22")
        #expect(CellText.shown("2026-01-22", year: 2027) == "Jan 22, 2026")
        #expect(CellText.shown("[[People/Ada]] and [[Bo|B]]") == "Ada and B")
        #expect(CellText.shown("2026-13-22") == "2026-13-22")
        #expect(CellText.rank("HIGH") == .high)
        #expect(CellText.rank("Open") == nil)
    }

    @Test @MainActor func aNewRowIsNamedAfterTheTable() {
        let names = ["Findings": "finding", "Open findings": "open finding", "Entries": "entry", "Boxes": "box", "Status": "statu", "Notes": "note", "Bus": "note", "Hosts and URLs": "hosts and URL"]
        for (title, noun) in names where title != "Status" { #expect(NoteTableModel.noun(title) == noun, "\(title)") }
    }

    @Test func aBaseFileIsFoundByNameAndNeverOutsideTheVault() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-base-\(UUID().uuidString)", isDirectory: true)
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-out-\(UUID().uuidString)", isDirectory: true)
        defer { for url in [root, outside] { try? FileManager.default.removeItem(at: url) } }
        for folder in ["A/B", "C", ".hidden"] { try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try "deep".write(to: root.appendingPathComponent("A/B/One.base"), atomically: true, encoding: .utf8)
        try "near".write(to: root.appendingPathComponent("C/One.base"), atomically: true, encoding: .utf8)
        try "no".write(to: root.appendingPathComponent(".hidden/Two.base"), atomically: true, encoding: .utf8)
        try "no".write(to: outside.appendingPathComponent("Three.base"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Three.base"), withDestinationURL: outside.appendingPathComponent("Three.base"))
        #expect(NoteTableSource.find("One.base", from: "x.md", in: root)?.path == "C/One.base")
        #expect(NoteTableSource.find("one.base", from: "A/B/x.md", in: root)?.text == "deep")
        #expect(NoteTableSource.find("A/B/One.base", from: "x.md", in: root)?.text == "deep")
        for name in ["Two.base", ".hidden/Two.base", "Three.base", "../\(outside.lastPathComponent)/Three.base", "None.base", ""] {
            #expect(NoteTableSource.find(name, from: "x.md", in: root) == nil, "\(name)")
        }
    }
}

@MainActor
@Suite(.serialized) struct NoteTableTests {
    @Test func aNoteShowsItsTableAndTheFileStaysAsItIs() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), model = try await desk.table(tv), part = try desk.part(tv)
        #expect(model.title == "Findings")
        #expect(model.noun == "finding")
        #expect(model.columns.map(\.title) == ["Name", "Severity", "Status", "Owner"])
        #expect(model.rows.map(\.name) == TableDesk.findings.map(\.0))
        #expect(model.isRanked(model.columns[1]) && !model.isRanked(model.columns[2]))
        #expect(await desk.search.eventually { part.links == ["Scratch/Larkspur kickoff.md", "Scratch/Rules of engagement.md"] })
        #expect(part.parts.properties.map(\.text) == ["Larkspur", "Priya Nair", "due Jan 22", "draft"])
        #expect(!part.properties.isHidden)
        // Nothing of the table is in the text: not to copy, not for an AI.
        #expect(tv.string == TableDesk.page)
        #expect(!tv.string.contains("guest Wi-Fi"))
        desk.controller.flushNow()
        #expect(try desk.read() == TableDesk.page)
    }

    @Test func nothingIsOnTopOfSomethingElse() async throws {
        let size = ContextSettings.shared.fontSize
        defer { ContextSettings.shared.fontSize = size; ContextTheme.themeChanged() }
        let pages = [
            TableDesk.page, TableDesk.page.trimmingCharacters(in: .newlines), "![[Findings.base]]", "# T\n![[Findings.base]]\nright after\n",
            TableDesk.front + "Words\n\n```base\n" + TableDesk.base + "```\n\nmore\n\n![[Findings.base]]\n\nlast", TableDesk.front, TableDesk.front + "# T",
        ]
        for points in [18, 22] {
            ContextSettings.shared.fontSize = CGFloat(points)
            ContextTheme.themeChanged()
            for (number, page) in pages.enumerated() {
                let desk = try TableDesk(page)
                defer { desk.close() }
                await desk.search.start()
                let tv = try desk.open(), part = try desk.part(tv)
                if !part.parts.tables.isEmpty { _ = try await desk.table(tv) }
                #expect(await desk.search.eventually { part.links.count == 2 })
                // The caret in the words, and not in what is shown otherwise.
                tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
                await desk.settle()
                tv.layoutSubtreeIfNeeded()
                let label = "page \(number) at \(points)"
                var boxes: [(String, NSRect)] = part.tables.enumerated().map { ("table \($0.offset)", $0.element.host.frame) }
                if !part.properties.isHidden { boxes.append(("properties", part.properties.frame)) }
                boxes.append(("links", part.linked.frame))
                let text = tv.string as NSString
                var at = 0
                while at < text.length {
                    let line = text.lineRange(for: NSRange(location: at, length: 0))
                    at = NSMaxRange(line)
                    let isHidden = part.parts.header.map { NSIntersectionRange($0, line).length > 0 } == true || part.parts.tables.contains { NSIntersectionRange($0.lines, line).length > 0 }
                    guard !isHidden, !PageParts.isBlank(text, line), let box = tv.rect(forCharacterRange: line) else { continue }
                    boxes.append((text.substring(with: line).trimmingCharacters(in: .newlines), box))
                }
                for (i, a) in boxes.enumerated() {
                    #expect(a.1.height > 0 && a.1.minY >= 0, "\(label): \(a.0) \(a.1)")
                    for b in boxes[(i + 1)...] {
                        #expect(a.1.insetBy(dx: 0, dy: 1).intersection(b.1.insetBy(dx: 0, dy: 1)).height <= 0, "\(label): \(a.0) \(a.1) and \(b.0) \(b.1)")
                    }
                }
                let hasRoom = await desk.search.eventually(seconds: 5) { tv.layoutSubtreeIfNeeded(); return part.linked.frame.maxY <= tv.bounds.height }
                #expect(hasRoom, "\(label): there is room for all")
                #expect(tv.string == page, "\(label)")
            }
        }
    }

    @Test func aCellChangesOneLineAndOneUndoTakesItBack() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), model = try await desk.table(tv), part = try desk.part(tv)
        let path = "Findings/VPN portal shows its version.md", before = try desk.read(path)
        let cell = NoteTableModel.Cell(path: path, column: model.columns[2].key)
        let menu = part.choices(for: cell, in: model)
        #expect(menu.items.map(\.title) == ["Open", "Retest", "Fixed", "", "Another Word…", "Clear"])
        #expect(menu.items.first { $0.state == .on }?.title == "Open")
        let typed = tv.string
        menu.performActionForItem(at: 1)
        #expect(try desk.read(path) == before.replacingOccurrences(of: "status: Open", with: "status: Retest"))
        #expect(model.text(model.rows[1], model.columns[2]) == "Retest")
        #expect(tv.string == typed)
        // The index hears of it, and it is still so.
        #expect(await desk.search.eventually { try await desk.search.index.reader?.rows(NoteRowQuery(base: BaseFile(parsing: TableDesk.base), view: 0), includePrivate: true).rows[1].values["status"] == ["Retest"] })
        await desk.settle()
        #expect(model.text(model.rows[1], model.columns[2]) == "Retest")
        tv.undo(nil)
        #expect(try desk.read(path) == before)
        #expect(model.text(model.rows[1], model.columns[2]) == "Open")
        #expect(tv.string == typed)
    }

    @Test func undoGoesBackInTheOrderThingsWereDone() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), model = try await desk.table(tv)
        let path = "Findings/Verbose error on login.md", before = try desk.read(path)
        desk.search.desk.type("one", into: tv)
        model.set("High", NoteTableModel.Cell(path: path, column: model.columns[1].key))
        desk.search.desk.type("two", into: tv)
        #expect(tv.string == TableDesk.page + "onetwo")
        tv.undo(nil)
        #expect(tv.string == TableDesk.page + "one")
        #expect(try desk.read(path) != before)
        tv.undo(nil)
        #expect(try desk.read(path) == before)
        #expect(tv.string == TableDesk.page + "one")
        tv.undo(nil)
        #expect(tv.string == TableDesk.page)
    }

    @Test func undoLeavesWhatSomebodyElseWroteSince() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), model = try await desk.table(tv)
        let path = "Findings/Verbose error on login.md"
        model.set("High", NoteTableModel.Cell(path: path, column: model.columns[1].key))
        let theirs = try desk.read(path).replacingOccurrences(of: "severity: High", with: "severity: Critical")
        try desk.search.write(path, theirs)
        tv.undo(nil)
        #expect(try desk.read(path) == theirs)
        #expect(model.notice != nil)
    }

    @Test func aNewRowIsANoteLikeTheOthers() async throws {
        let desk = try TableDesk(TableDesk.page.replacingOccurrences(of: "![[Findings.base]]\n", with: "```base\nfilters:\n  and:\n    - file.inFolder(\"Findings\")\n    - status == \"Open\"\nviews:\n  - type: table\n    name: Findings\n    order: [file.name, status]\n```\n"))
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), model = try await desk.table(tv)
        #expect(model.rows.count == 3)
        model.add("Weak lockout")
        #expect(try desk.read("Findings/Weak lockout.md") == "---\nstatus: Open\n---\n")
        #expect(model.rows.last?.name == "Weak lockout")
        #expect(model.total == 4)
        model.add("  ")
        #expect(model.total == 4)
        model.add("no/slash")
        #expect(model.notice != nil)
        tv.undo(nil)
        #expect(!desk.search.exists("Findings/Weak lockout.md"))
        #expect(model.rows.map(\.name).contains("Weak lockout") == false)
    }

    @Test func aBoardHasAColumnForEachStatusAndACardCanMove() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), model = try await desk.table(tv), part = try desk.part(tv)
        let tableHeight = part.tables[0].host.frame.height
        model.look = .board
        defer { model.look = .table }
        #expect(model.stacks.map(\.value) == ["Open", "Retest", "Fixed"])
        #expect(model.stacks.map(\.rows.count) == [3, 1, 1])
        #expect(await desk.search.eventually { part.tables[0].host.frame.height != tableHeight })
        #expect(NoteTableView.stack(from: model.stacks[0], by: 190, in: model.stacks, step: 200) == "Retest")
        #expect(NoteTableView.stack(from: model.stacks[0], by: -190, in: model.stacks, step: 200) == nil)
        let path = "Findings/Session survives sign-out.md"
        model.move(path, to: "Fixed")
        #expect(try desk.read(path).contains("status: Fixed\n"))
        #expect(model.stacks.map(\.rows.count) == [2, 1, 2])
        tv.undo(nil)
        #expect(try desk.read(path).contains("status: Open\n"))
        #expect(try desk.read("Findings/Findings.base") == TableDesk.base)
        #expect(tv.string == TableDesk.page)
    }

    @Test func theCaretBringsBackTheTextOfWhatIsShownOtherwise() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), part = try desk.part(tv)
        _ = try await desk.table(tv)
        let text = tv.string as NSString
        func size(_ at: Int) -> CGFloat { (tv.textStorage?.attribute(.font, at: at, effectiveRange: nil) as? NSFont)?.pointSize ?? 0 }
        let line = text.range(of: "![[Findings").location
        #expect(size(2) < 1 && size(line + 2) < 1)
        tv.setSelectedRange(NSRange(location: 6, length: 0))
        #expect(await desk.search.eventually { size(6) > 5 })
        #expect(size(line + 2) < 1)
        tv.setSelectedRange(NSRange(location: line + 3, length: 0))
        #expect(await desk.search.eventually { size(line + 2) > 5 && size(6) < 1 })
        tv.setSelectedRange(NSRange(location: text.range(of: "Two of").location, length: 0))
        #expect(await desk.search.eventually { size(line + 2) < 1 })
        #expect(tv.string == TableDesk.page)
    }

    @Test func typingBehindTheLastTableStartsALineOfItsOwn() async throws {
        let page = "# T\n\n![[Findings.base]]"
        let desk = try TableDesk(page)
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open()
        _ = try await desk.table(tv)
        desk.search.desk.type("next", into: tv)
        #expect(tv.string == page + "\nnext")
        // And what is typed there looks like text.
        let font = tv.textStorage?.attribute(.font, at: (tv.string as NSString).length - 1, effectiveRange: nil) as? NSFont
        #expect(font?.pointSize == ContextTheme.bodyFont.pointSize)
    }

    @Test func aTableTypedByHandAppearsAndGoes() async throws {
        let desk = try TableDesk("# T\n\nwords\n")
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), part = try desk.part(tv)
        tv.insertText("![[Findings.base]]\n", replacementRange: tv.selectedRange())
        _ = try await desk.table(tv)
        tv.insertText("x", replacementRange: NSRange(location: (tv.string as NSString).range(of: "![[").location, length: 0))
        #expect(await desk.search.eventually { part.tables.isEmpty })
        let at = (tv.string as NSString).range(of: "[[").location
        #expect(await desk.search.eventually { (tv.textStorage?.attribute(.font, at: at, effectiveRange: nil) as? NSFont)?.pointSize ?? 0 > 5 })
    }

    @Test func aMissingTableSaysSo() async throws {
        let desk = try TableDesk("# T\n\n![[Nowhere.base]]\n\n![[Findings.base#Closed]]\n")
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), part = try desk.part(tv)
        #expect(await desk.search.eventually { part.tables.count == 2 && part.tables.allSatisfy { $0.model.problem != nil } })
        #expect(part.tables[0].model.problem?.contains("Nowhere.base") == true)
        #expect(part.tables[1].model.problem?.contains("Closed") == true)
    }

    @Test func aRowOfAHiddenNoteIsOnlyOnThePage() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        try desk.search.write("Findings/Quiet one.md", "---\nprivate: true\nseverity: High\nstatus: Open\n---\n# Quiet one\n")
        await desk.search.start()
        let tv = try desk.open(), model = try await desk.table(tv)
        #expect(model.rows.contains { $0.name == "Quiet one" })
        #expect(!tv.string.contains("Quiet one"))
        let forAI = try await desk.search.index.reader?.rows(NoteRowQuery(base: BaseFile(parsing: TableDesk.base), view: 0), includePrivate: false)
        #expect(forAI?.rows.contains { $0.name == "Quiet one" } == false)
    }

    @Test func aLongTableIsShownInParts() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        for n in 1...120 { try desk.search.write("Findings/Row \(n).md", "---\nnumber: \(n + 10)\nstatus: Open\n---\n") }
        await desk.search.start()
        let tv = try desk.open(), model = try await desk.table(tv)
        #expect(model.rows.count == NoteTableModel.firstRows)
        #expect(model.total == 125)
        model.showMore()
        #expect(await desk.search.eventually { model.rows.count == 125 })
        #expect(model.hidden == 0)
        model.sort(by: model.columns[0])
        #expect(await desk.search.eventually { model.rows.first?.name == "Admin page reachable from guest Wi-Fi" })
    }

    @Test func theLibraryShowsItTooAndUndoWorksThere() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        await desk.search.start()
        guard case .note(let pad, let id)? = desk.controller.workspace.locate(relativePath: TableDesk.note) else { return #expect(Bool(false)) }
        let tv = try desk.search.desk.libraryView(.note(pad, id)), model = try await desk.table(tv)
        let path = "Findings/Verbose error on login.md", before = try desk.read(path)
        model.set("Open", NoteTableModel.Cell(path: path, column: model.columns[2].key))
        #expect(try desk.read(path) != before)
        tv.undo(nil)
        #expect(try desk.read(path) == before)
        #expect(tv.string == TableDesk.page)
    }

    @Test func thePropertiesStepAsideWhileWriting() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), part = try desk.part(tv)
        _ = try await desk.table(tv)
        #expect(!part.isWriting)
        desk.search.desk.type("w", into: tv)
        #expect(part.isWriting)
        let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        for area in tv.trackingAreas { (area.owner as? NSResponder).flatMap { $0 === tv ? nil : $0 }?.mouseMoved(with: event) }
        #expect(!part.isWriting)
    }

    /// Board 3. See `BoardPictures.swift`. Once more at text size 22, and as a board.
    @Test(.enabled(if: boardPicturesEnabled)) func board03NoteTable() async throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer {
            (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = saved
            ContextTheme.themeChanged()
        }
        for (number, size, look) in [(3, 18, NoteTableModel.Look.table), (903, 22, .table), (913, 18, .board), (923, 18, .table), (933, 18, .table), (943, 18, .table), (953, 18, .table), (963, 18, .table)] {
            ContextSettings.shared.fontSize = CGFloat(size)
            ContextSettings.shared.colorTheme = .navy
            ContextTheme.themeChanged()
            let desk = try TableDesk(number == 933 ? "![[Findings.base]]" : number == 943 ? "![[Findings.base]]\n\nWords below.\n" : number == 923 ? "# Larkspur findings\n![[Findings.base]]\nWords right below it.\n\n```base\n\(TableDesk.base)```" : TableDesk.page)
            defer { desk.close() }
            let window = desk.controller.window
            window.appearance = NSAppearance(named: .darkAqua)
            defer { window.appearance = nil }
            window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: boardWindowSize), display: true)
            await desk.search.start()
            let tv = try desk.open(), part = try desk.part(tv), model = try await desk.table(tv)
            #expect(await desk.search.eventually { part.links.count == 2 })
            tv.setSelectedRange(NSRange(location: max(0, (tv.string as NSString).range(of: "Two of").location == NSNotFound ? (tv.string as NSString).length : (tv.string as NSString).range(of: "Two of").location), length: 0))
            model.look = look
            defer { model.look = .table }
            model.pointed = model.rows[1].path
            // While it is being changed: the front matter, a cell, the table's
            // own line, and a new row.
            if number == 953 {
                tv.setSelectedRange(NSRange(location: 8, length: 0))
                model.editing = NoteTableModel.Cell(path: model.rows[2].path, column: "owner")
            }
            if number == 963 {
                tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "![[").location + 4, length: 0))
                model.isAdding = true
            }
            desk.controller.chrome.pointer(CGPoint(x: 600, y: 20), height: boardWindowSize.height)
            await desk.settle()
            let url = try boardPicture(window, number)
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }
}
