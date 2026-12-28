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

    @Test func theTitleIsWhereTheNoteStarts() {
        let front = "---\na: b\n---\n"
        // (the text after the front matter, its title, what of it is hidden)
        let cases: [(String, String?, String)] = [
            ("# T\n\nwords\n", "# T\n", ""), ("\n# T\nwords\n", "# T\n", "\n"), ("\n\n# T\n", "# T\n", "\n"), ("Plain title\nwords", "Plain title\n", ""),
            ("\n\nA paragraph, with the title gone.\n", nil, "\n"), ("\n![[Findings.base]]\n\nwords\n", nil, "\n"), ("```base\nviews:\n```\nwords", nil, ""), ("\n\n", nil, ""),
        ]
        for (body, title, hidden) in cases {
            let page = front + body, found = parts(page)
            #expect(text(found.title, page) == title, "\(body.debugDescription)")
            #expect(text(found.header, page) == front + hidden, "\(body.debugDescription)")
            #expect((found.untitled != nil) == body.contains("A paragraph"))
        }
        // An empty line made since the note was opened is shown.
        #expect(text(PageParts((front + "\n# T\n") as NSString, hidesBlank: false).header, front) == front)
        // The title taken away with the caret still there.
        let page = front + "\n\nA paragraph\n", blank = PageParts(page as NSString, hidesBlank: false, titleAt: (front as NSString).length)
        #expect(text(blank.title, page) == "\n" && text(blank.blankAfterTitle, page) == "\n" && blank.isTitleBlank)
    }

    /// The short way after a key says the same as reading the note again.
    @Test @MainActor func followingAnEditIsTheSameAsReadingAgain() {
        var random = SystemRandomNumberGenerator()
        let words = ["a", "\n", "\n\n", "words and more", "# ", "![[", "]]", ".base", "![[Findings.base]]", "\n![[Findings.base]]\n", "---", "x: y", "é🙂"]
        var followed = 0
        for page in [TableDesk.page + "\nmore\n\n```base\nviews:\n```\nlast ![[x.png]]\n", "# T\n![[A.base]]\n\nb\n![[B.base#x]]", TableDesk.front + "\n![[A.base]]\nwords\n", TableDesk.front, "---\nno end\nwords\n"] {
            let text = NSMutableString(string: page)
            var parts = PageParts(text)
            for step in 0..<400 {
                let before = text.length, at = Int.random(in: 0...before, using: &random), old = NSRange(location: at, length: Int.random(in: 0...min(before - at, step % 5 == 0 ? 12 : 1), using: &random))
                let new = words.randomElement(using: &random) ?? "", range = text.rangeOfComposedCharacterSequences(for: old), gone = text.substring(with: range)
                text.replaceCharacters(in: range, with: new)
                let end = min(range.location + (new as NSString).length + 1, text.length)
                let lines = text.lineRange(for: NSRange(location: range.location, length: end - range.location))
                let fresh = PageParts(text, hidesBlank: parts.hidesBlank || parts.header == nil)
                // The page has all its lines styled then.
                if !(gone + text.substring(with: lines)).contains("``"), let next = parts.followed(text, lines, lengthBefore: before) {
                    followed += 1
                    #expect(next == fresh, "\(gone.debugDescription) to \(new.debugDescription) at \(range.location) of \((text as String).debugDescription)")
                }
                parts = fresh
            }
        }
        #expect(followed > 300)
    }

    @Test func onlyWhatACellShowsWholeCanBeTypedOver() {
        func held(_ lines: String) -> NoteTableSource.Held { NoteTableSource.held(MarkdownDocument(parsing: "---\na: 1\n" + lines + "\nz: 2\n---\n"), ["k"]) }
        #expect(held("x: 1") == .none)
        #expect(held("k:") == .text("") && held("k: Low") == .text("Low") && held("k: \"a: \\\"b\\\"\"") == .text("a: \"b\"") && held("k: 'x'") == .text("x"))
        #expect(held("k: [a, \"[[B]]\"]") == .list(["a", "[[B]]"]) && held("k:\n  - Acme, Inc.\n  - b") == .list(["Acme, Inc.", "b"]) && held("k:\n- a\n- https://x.y") == .list(["a", "https://x.y"]))
        for lines in ["k: >\n  two\n  lines", "k: |-\n  text", "k:\n  city: Oslo\n  zip: 1", "k: {a: 1}", "k: [[Note]]", "k: [\"Acme, Inc.\", b]", "k:\n  - a: 1\n    b: 2", "k:\n  - a\n    - b", "k:\n  - a\n  # why\n  - b", "k: one\n  two", "k: \"a\\nb\"", "k: *other"] {
            #expect(held(lines) == .more, "\(lines.debugDescription)")
        }
        for items in [["a", "b"], ["Acme, Inc.", "b"], ["\"quoted\" one", "say \"it\""], ["\"a\\b\", c"], []] {
            #expect(NoteTableSource.items(NoteTableSource.line(items)) == items, "\(items)")
        }
        #expect(NoteTableSource.items(" a ,, b,") == ["a", "b"])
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
    @Test(arguments: ["A **strong** paragraph", "**strong** paragraph"])
    func anUntitledParagraphKeepsItsEmphasis(words: String) async throws {
        let desk = try TableDesk(TableDesk.front + "\n\n" + words + "\n")
        defer { desk.close() }
        let tv = try desk.open(), storage = try #require(tv.textStorage)
        await desk.settle()
        let index = (tv.string as NSString).range(of: "strong").location
        let font = try #require(storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont)
        #expect(font.pointSize == ContextTheme.bodyFont.pointSize && font != ContextTheme.bodyFont)
        #expect(storage.attribute(.quietMark, at: index - 1, effectiveRange: nil) != nil)
    }

    @Test func sharingOmitsCollapsedPropertiesQueriesAndLinkDestinations() async throws {
        let body = "# Report\n[Visible](https://example.invalid/hidden)\nBefore\n![[Findings.base]]\nAfter\n"
        let desk = try TableDesk(TableDesk.front + body)
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), part = try desk.part(tv)
        _ = try await desk.table(tv)
        let text = tv.string as NSString
        let all = NSRange(location: 0, length: text.length)
        let query = text.range(of: "![[Findings.base]]")
        let span = text.range(of: "Before\n![[Findings.base]]\nAfter")
        tv.setSelectedRange(span)
        await desk.settle()
        try #require(!part.now.header && part.now.tables.isEmpty)
        let result = try #require(PageRequests.shareableText(tv, visible: all))
        #expect(result.shown == "Report\nVisible\nBefore\nAfter\n")
        #expect(result.selection == "Before\nAfter")
        #expect(PageRequests.shareableText(tv, visible: query) == nil)
        tv.setSelectedRange(query)
        #expect(await desk.search.eventually { part.now.tables == [0] })
        #expect(PageRequests.shareableText(tv, visible: query)?.selection == "![[Findings.base]]")
        #expect(tv.string == TableDesk.front + body)
    }

    @Test func aCellDraftProtectsItsRowUntilSavedOrCancelled() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        let path = "Scratch/Target.md"
        try desk.search.write(path, "---\nowner: One\n---\nPublic text\n")
        try desk.search.write("Findings/Findings.base", TableDesk.base.replacingOccurrences(of: "inFolder(\"Findings\")", with: "inFolder(\"Scratch\")"))
        await desk.search.start()
        let tv = try desk.open(), model = try await desk.table(tv)
        let page = desk.controller, requests = page.pageRequests
        try #require(model.rows.contains { $0.path == path })
        guard case .offered = requests.deliver(path, from: "servitor", on: page, needsClick: true) else {
            Issue.record("Expected an offer"); return
        }
        let cell = NoteTableModel.Cell(path: path, column: "owner")
        model.edit(cell)
        try #require(model.editing == cell)
        #expect(requests.target(path, from: "servitor", on: page) == nil)
        model.draft = String(repeating: "x", count: 100_000)
        #expect(!model.finish(cell))
        requests.openOfferedPage()
        #expect(page.pad == .project("Larkspur") && model.editing == cell)
        #expect(requests.target(path, from: "servitor", on: page) == nil)
        try #require(page.window.makeFirstResponder(tv))
        #expect(requests.busy(page))
        guard case .offered = requests.deliver("Scratch/Larkspur kickoff.md", from: "servitor", on: page) else {
            Issue.record("A failed cell still needs attention"); return
        }
        requests.openOfferedPage()
        #expect(page.pad == .project("Larkspur") && model.editing == cell && model.draft.count == 100_000)
        model.cancel()
        #expect(requests.target(path, from: "servitor", on: page) != nil)
        model.isAdding = true
        model.newName = "Unfinished"
        #expect(!requests.canNavigate(page))
        model.isAdding = false
        #expect(requests.canNavigate(page))
    }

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
            // Properties and a table: an overview page.
            TableDesk.front + "\n![[Findings.base]]\n\nWords below the table\n", TableDesk.front + "![[Findings.base]]\nright after", TableDesk.front + "\n\nA paragraph without a title\n",
            TableDesk.front + "# T\nright below",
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

    /// Clicks into a cell and back into the note, with the real field.
    private func look(into cell: NoteTableModel.Cell, _ model: NoteTableModel, _ tv: ContextTextView, _ desk: TableDesk) async {
        model.edit(cell)
        func field(_ view: NSView) -> NSTextField? { view as? NSTextField ?? view.subviews.lazy.compactMap(field).first }
        let host = try? desk.part(tv).tables[0].host
        #expect(await desk.search.eventually(seconds: 40) { desk.search.desk.pump(0.02); return host.flatMap(field) != nil }, "\(cell.column) has a field")
        // The window of a test may not have the keyboard, so it is given by hand.
        if let host, let field = field(host), field.currentEditor() == nil { tv.window?.makeFirstResponder(field) }
        #expect(tv.window?.firstResponder is NSText && tv.window?.firstResponder !== tv, "\(cell.column)")
        await desk.settle()
        tv.window?.makeFirstResponder(tv)
        #expect(await desk.search.eventually(seconds: 40) { desk.search.desk.pump(0.02); return model.editing == nil }, "\(cell.column)")
        await desk.settle()
    }

    @Test func lookingIntoACellChangesNothing() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        let base = TableDesk.base.replacingOccurrences(of: "      - owner\n", with: ["owner", "tags", "summary", "address", "teams"].map { "      - \($0)\n" }.joined())
        try desk.search.write("Findings/Findings.base", base)
        let path = "Findings/Odd one.md"
        let text = "---\nnumber: 0\nseverity: 'Low'\nstatus:\ntags: [web, vpn]\nsummary: >\n  Two lines\n  of text\naddress:\n  city: Oslo\n  zip: 1234\nteams:\n  - Acme, Inc.\n  - Other\n---\n# Odd one\n\nIs #inline too.\n"
        try desk.search.write(path, text)
        await desk.search.start()
        let tv = try desk.open(), model = try await desk.table(tv), steps = tv.stepCount
        func cell(_ key: String) -> NoteTableModel.Cell { .init(path: path, column: key) }
        for key in ["owner", "tags", "teams", "status"] { await look(into: cell(key), model, tv, desk) }
        #expect(try desk.read(path) == text)
        #expect(tv.stepCount == steps)
        // What a cell can't show whole isn't opened, and not written over.
        for key in ["summary", "address"] {
            model.edit(cell(key))
            #expect(model.editing == nil && model.notice != nil, "\(key)")
            #expect(!model.set("x", cell(key)))
        }
        #expect(try desk.read(path) == text)
        // A change is to the front matter only, and keeps the comma in a name.
        model.edit(cell("tags"))
        #expect(model.draft == "web, vpn")
        model.draft = "web, vpn, new"
        #expect(model.finish(cell("tags")))
        #expect(MarkdownDocument(parsing: try desk.read(path)).list(for: "tags") == ["web", "vpn", "new"])
        #expect(model.rows.first { $0.path == path }?.values["tags"] == ["web", "vpn", "new", "inline"])
        model.edit(cell("teams"))
        model.draft += ", Third"
        // Going to another cell keeps this one first.
        model.edit(cell("owner"))
        #expect(MarkdownDocument(parsing: try desk.read(path)).list(for: "teams") == ["Acme, Inc.", "Other", "Third"])
        #expect(model.editing == cell("owner") && model.draft.isEmpty)
        tv.undo(nil)
        tv.undo(nil)
        #expect(try desk.read(path) == text)
    }

    @Test func undoEndsWithTheNote() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), model = try await desk.table(tv), path = "Findings/Verbose error on login.md"
        model.set("High", NoteTableModel.Cell(path: path, column: "severity"))
        let changed = try desk.read(path)
        #expect(changed.contains("severity: High"))
        #expect(tv.nextStep(undo: true) == "Change Severity")
        #expect(desk.controller.openNote(path: "Scratch/Rules of engagement.md"))
        await desk.settle()
        #expect(tv.string.contains("Rules of engagement"))
        #expect(tv.nextStep(undo: true) == nil)
        tv.undo(nil)
        #expect(try desk.read(path) == changed)
        #expect(desk.controller.openNote(path: TableDesk.note))
        await desk.settle()
        tv.undo(nil)
        #expect(try desk.read(path) == changed)
    }

    @Test func aTableBelowTheTitleKeepsItsSpaceWhenTheCaretMoves() async throws {
        let desk = try TableDesk(TableDesk.front + "# Title\n![[Findings.base]]\n")
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), part = try desk.part(tv)
        _ = try await desk.table(tv)
        await desk.settle()
        tv.layoutSubtreeIfNeeded()
        let frame = part.tables[0].host.frame
        try #require(part.now.hasTail)
        for position in [(TableDesk.front as NSString).length + 3, (tv.string as NSString).length] {
            tv.setSelectedRange(NSRange(location: position, length: 0))
            await desk.settle()
            tv.layoutSubtreeIfNeeded()
            #expect(abs(part.tables[0].host.frame.minY - frame.minY) <= 1)
            #expect(part.tables[0].host.frame.minY > part.properties.frame.maxY)
        }
    }

    @Test func vimSelectionRevealsTheTableBeforeReplacingIt() async throws {
        let page = "Title\nabove\n![[Findings.base]]\nbelow\n"
        let desk = try TableDesk(page)
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), part = try desk.part(tv)
        _ = try await desk.table(tv)
        tv.setVim(on: true)
        let selection = (page as NSString).range(of: "above\n![[Findings.base]]\nbelow")
        tv.setSelectedRange(selection)
        await desk.settle()
        try #require(part.now.tables.contains(0))
        tv.insertText("after", replacementRange: selection)
        #expect(tv.string == "Title\nafter\n")
        tv.undo(nil)
        #expect(tv.string == page)
    }

    @Test func aTableStandsStillWhileOneTypesBesideIt() async throws {
        for page in [TableDesk.page, TableDesk.page + "\nmore below\n", "# T\nabove\n![[Findings.base]]\n\nbelow\n"] {
            for isBelow in [true, false] {
                let desk = try TableDesk(page)
                defer { desk.close() }
                await desk.search.start()
                let tv = try desk.open(), part = try desk.part(tv)
                _ = try await desk.table(tv)
                let line = (page as NSString).range(of: "![[Findings.base]]\n")
                guard isBelow || page.contains("\n\n![[") else { continue }
                tv.setSelectedRange(NSRange(location: isBelow ? NSMaxRange(line) : line.location - 1, length: 0))
                await desk.settle()
                tv.layoutSubtreeIfNeeded()
                let top = part.tables[0].host.frame.minY
                func caretTop() -> CGFloat { tv.top(of: tv.selectedRange().location) ?? 0 }
                // The caret of an empty line is a little higher on any page.
                let empty = caretTop()
                var caret: CGFloat?
                for letter in "hello" {
                    desk.search.desk.type(String(letter), into: tv)
                    tv.layoutSubtreeIfNeeded()
                    #expect(abs(part.tables[0].host.frame.minY - top) <= 1)
                    caret = caret ?? caretTop()
                    #expect(abs(caretTop() - (caret ?? 0)) <= 1 && abs(caretTop() - empty) < 9)
                }
                await desk.settle()
                tv.layoutSubtreeIfNeeded()
                #expect(abs(part.tables[0].host.frame.minY - top) <= 1, "\(isBelow) \(page.count)")
                // Also after all of the page is styled again.
                tv.refreshStyling()
                await desk.settle()
                tv.layoutSubtreeIfNeeded()
                let after = part.tables[0].host.frame
                #expect(abs(after.minY - top) <= 1, "Below: \(isBelow), length: \(page.count)")
                #expect(abs(caretTop() - (caret ?? 0)) <= 1, "Below: \(isBelow), length: \(page.count)")
                if let blank = part.parts.blankAfterTitle {
                    let gap = try #require(tv.top(of: blank.location))
                    let body = try #require(tv.top(of: NSMaxRange(blank)))
                    #expect(body > gap)
                }
            }
        }
    }

    @Test func aLongNoteIsNotReadOrStyledAgainForAKeyOrTheCaret() async throws {
        let long = (0..<4000).map { "Paragraph \($0) with a few words in it, as notes have.\n\n" }.joined()
        let desk = try TableDesk(TableDesk.page + "\n" + long)
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), part = try desk.part(tv), text = tv.string as NSString
        _ = try await desk.table(tv)
        tv.setSelectedRange(NSRange(location: text.range(of: "Paragraph 9 ").location, length: 0))
        await desk.settle()
        let reads = part.reads, styles = part.wholeStyles
        for letter in "several words" { desk.search.desk.type(String(letter), into: tv) }
        await desk.settle()
        #expect(part.reads == reads && part.wholeStyles == styles)
        // Into the title, the front matter, the table's line and back.
        for place in [text.range(of: "Larkspur findings").location, 6, text.range(of: "![[").location + 3, text.range(of: "Two of").location] {
            tv.setSelectedRange(NSRange(location: place, length: 0))
            await desk.settle()
            #expect(part.now.title == (place == text.range(of: "Larkspur findings").location) && part.now.header == (place == 6))
        }
        #expect(part.now == .init())
        #expect(part.reads == reads && part.wholeStyles == styles)
    }

    @Test func whatLinksHereFollowsTheTableAbove() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        desk.controller.window.setContentSize(boardWindowSize)
        await desk.search.start()
        let tv = try desk.open(), part = try desk.part(tv), model = try await desk.table(tv)
        #expect(await desk.search.eventually { part.links.count == 2 })
        func gap() -> CGFloat { part.linked.frame.minY - part.tables[0].host.frame.maxY }
        for (name, act) in [("table", {}), ("board", { model.look = .board }), ("table again", { model.look = .table }),
            ("its line", { tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "![[").location + 4, length: 0)) }),
            ("the front matter", { tv.setSelectedRange(NSRange(location: 6, length: 0)) }), ("the words", { tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "Two of").location, length: 0)) })] as [(String, () -> Void)] {
            act()
            await desk.settle()
            let room: ClosedRange<CGFloat> = name == "its line" ? 38...100 : 38...45
            // The empty line below the table is where one sees it.
            let caret = (tv.top(of: (tv.string as NSString).length) ?? 0) - part.tables[0].host.frame.maxY
            #expect((5...40).contains(caret), "\(name): \(caret)")
            #expect(room.contains(gap()) && !part.linked.isHidden && part.linked.alphaValue == 1, "\(name): \(gap()) \(part.linked.frame) \(part.linked.alphaValue)")
        }
    }

    private func size(_ tv: ContextTextView, _ at: Int) -> CGFloat { (tv.textStorage?.attribute(.font, at: at, effectiveRange: nil) as? NSFont)?.pointSize ?? 0 }

    @Test func whatAnAIWouldTakeAwayIsSeen() async throws {
        let block = "```base\n" + TableDesk.base + "```\n"
        for (page, find, replace) in [(TableDesk.page, "\n![[Findings.base]]\n", "\n"), (TableDesk.front + "# T\n\n" + block, "\"Findings\"", "\"Other\"")] {
            let desk = try TableDesk(page)
            defer { desk.close() }
            await desk.search.start()
            let tv = try desk.open(), part = try desk.part(tv)
            _ = try await desk.table(tv)
            tv.setSelectedRange(NSRange(location: (page as NSString).range(of: "\n# ").location + 4, length: 0))
            await desk.settle()
            #expect(part.now.tables.isEmpty)
            try desk.search.desk.ask("t-a", in: TableDesk.note, [(find, replace)])
            await desk.search.desk.settleHeld()
            #expect(await desk.search.eventually { part.now.tables == [0] }, "\(find)")
            await desk.settle()
            let line = part.parts.tables[0].lines
            #expect(size(tv, line.location + 3) > 5)
            #expect(tv.string == page)
            #expect((part.tables[0].host.alphaValue < 1) == (replace == "\n"))
            let bottom = part.tables[0].host.frame.maxY
            #expect(tv.subviews.contains { $0 is HeldChip && !$0.isHidden && $0.frame.minY >= bottom - 1 })
        }
    }

    @Test func theTitleCanBeWrittenAnew() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), part = try desk.part(tv)
        _ = try await desk.table(tv)
        let text = tv.string as NSString, title = text.range(of: "# Larkspur findings")
        tv.setSelectedRange(title)
        await desk.settle()
        tv.layoutSubtreeIfNeeded()
        let top = part.properties.frame.minY
        tv.delete(nil)
        await desk.settle()
        tv.layoutSubtreeIfNeeded()
        #expect(!part.now.header && size(tv, 2) < 1)
        let words = (tv.string as NSString).range(of: "Two of").location
        #expect(size(tv, words) == ContextTheme.bodyFont.pointSize)
        #expect(abs(part.properties.frame.minY - top) <= 1)
        for letter in "New" { desk.search.desk.type(String(letter), into: tv) }
        await desk.settle()
        tv.layoutSubtreeIfNeeded()
        #expect(size(tv, title.location) == ContextTheme.titleFont.pointSize && size(tv, words + 3) == ContextTheme.bodyFont.pointSize)
        #expect(abs(part.properties.frame.minY - top) <= 1)
        // Left empty, the page has no title, and the paragraph isn't one.
        tv.setSelectedRange(NSRange(location: title.location, length: 3))
        tv.delete(nil)
        tv.setSelectedRange(NSRange(location: words + 4, length: 0))
        await desk.settle()
        #expect(part.parts.title == nil && size(tv, words) == ContextTheme.bodyFont.pointSize && !part.now.header)
    }

    @Test func returnAboveTheTitleMovesIt() async throws {
        for page in [TableDesk.page, TableDesk.page.replacingOccurrences(of: "---\n#", with: "---\n\n#")] {
            let desk = try TableDesk(page)
            defer { desk.close() }
            await desk.search.start()
            let tv = try desk.open(), part = try desk.part(tv)
            _ = try await desk.table(tv)
            tv.setSelectedRange(NSRange(location: (page as NSString).range(of: "# Lark").location, length: 0))
            await desk.settle()
            tv.layoutSubtreeIfNeeded()
            var top = part.properties.frame.minY
            for _ in 0..<2 {
                tv.insertNewline(nil)
                await desk.settle()
                tv.layoutSubtreeIfNeeded()
                #expect(part.properties.frame.minY > top + 15)
                top = part.properties.frame.minY
            }
            #expect(size(tv, (tv.string as NSString).range(of: "Larkspur findings").location) == ContextTheme.titleFont.pointSize)
        }
    }

    @Test func selectingAllShowsTheFrontMatterThatWouldGo() async throws {
        let desk = try TableDesk(TableDesk.page.replacingOccurrences(of: "status: draft", with: "private: true"))
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), part = try desk.part(tv)
        _ = try await desk.table(tv)
        tv.selectAll(nil)
        #expect(await desk.search.eventually { part.now.header && size(tv, 6) > 5 })
        tv.layoutSubtreeIfNeeded()
        #expect(part.properties.isHidden)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "Two of").location, length: 5))
        #expect(await desk.search.eventually { !part.now.header && size(tv, 6) < 1 })
    }

    /// A row of a new note: properties and nothing else. They are where they
    /// will be when the title is there.
    @Test func theFirstLetterOfATitleMovesNothing() async throws {
        let desk = try TableDesk(TableDesk.front)
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), part = try desk.part(tv)
        #expect(await desk.search.eventually { !part.properties.isHidden })
        await desk.settle()
        tv.layoutSubtreeIfNeeded()
        let top = part.properties.frame.minY
        desk.search.desk.type("T", into: tv)
        await desk.settle()
        tv.layoutSubtreeIfNeeded()
        #expect(abs(part.properties.frame.minY - top) <= 2, "\(top) \(part.properties.frame.minY)")
        #expect(top > 60)
    }

    @Test func aNameThatCannotBeStaysToBePutRight() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), model = try await desk.table(tv)
        model.isAdding = true
        model.newName = "Stored XSS in /login: name field"
        #expect(!model.add(model.newName))
        #expect(model.isAdding && model.newName == "Stored XSS in /login: name field" && model.notice != nil)
        model.newName = "Stored XSS in login, name field"
        #expect(model.add(model.newName))
        #expect(!model.isAdding && model.newName.isEmpty && model.notice == nil)
        #expect(desk.search.exists("Findings/Stored XSS in login, name field.md"))
    }

    @Test func aBoardCountsAllOfALongTable() async throws {
        let desk = try TableDesk()
        defer { desk.close() }
        for n in 1...60 { try desk.search.write("Findings/Row \(n).md", "---\nnumber: \(n + 10)\nstatus: \(n > 50 ? "Accepted" : "Open")\n---\n") }
        await desk.search.start()
        let tv = try desk.open(), model = try await desk.table(tv)
        #expect(model.total == 65 && model.rows.count == 50)
        model.look = .board
        defer { model.look = .table }
        #expect(await desk.search.eventually { model.stacks.map { "\($0.value) \($0.rows.count)" } == ["Open 53", "Retest 1", "Accepted 10", "Fixed 1"] })
        // Three cards of the long column wait below it.
        #expect(model.hidden == 3)
        // A column stays when its last card goes, and that card can go back.
        model.move("Findings/Verbose error on login.md", to: "Accepted")
        #expect(model.stacks.last.map { $0.value == "Fixed" && $0.rows.isEmpty } == true)
        model.move("Findings/Verbose error on login.md", to: "Fixed")
        #expect(model.stacks.last?.rows.count == 1)
        model.look = .table
        #expect(model.shown.count == 50 && model.hidden == 15)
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
        for (number, size, look) in [(3, 18, NoteTableModel.Look.table), (903, 22, .table), (913, 18, .board), (923, 18, .table), (933, 18, .table), (943, 18, .table), (953, 18, .table), (963, 18, .table), (973, 18, .table), (983, 18, .table), (993, 18, .table)] {
            ContextSettings.shared.fontSize = CGFloat(size)
            ContextSettings.shared.colorTheme = .navy
            ContextTheme.themeChanged()
            let desk = try TableDesk(number == 983 ? TableDesk.front + "\n![[Findings.base]]\n\nWords below the table\n" : number == 933 ? "![[Findings.base]]" : number == 943 ? "![[Findings.base]]\n\nWords below.\n" : number == 923 ? "# Larkspur findings\n![[Findings.base]]\nWords right below it.\n\n```base\n\(TableDesk.base)```" : TableDesk.page)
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
                model.edit(NoteTableModel.Cell(path: model.rows[2].path, column: "owner"))
            }
            if number == 963 {
                tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "![[").location + 4, length: 0))
                model.isAdding = true
            }
            // An AI would take the table away, and a title being written anew.
            if number == 973 {
                try desk.search.desk.ask("t-a", in: TableDesk.note, [("\n![[Findings.base]]\n", "\n")])
                await desk.search.desk.settleHeld()
            }
            if number == 993 {
                tv.setSelectedRange((tv.string as NSString).range(of: "# Larkspur findings"))
                tv.delete(nil)
            }
            desk.controller.chrome.pointer(CGPoint(x: 600, y: 20), height: boardWindowSize.height)
            await desk.settle()
            let url = try boardPicture(window, number)
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }
}
