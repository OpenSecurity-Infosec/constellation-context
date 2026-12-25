import AppKit
@testable import ContextApp
import ContextDomain
import ContextIndex
import Foundation
import Testing

/// A vault and an index in a temporary folder, removed at the end.
@MainActor
private final class FinderVault {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-finder-\(UUID().uuidString)", isDirectory: true)
    var root: URL { folder.appendingPathComponent("vault", isDirectory: true) }
    var database: URL { folder.appendingPathComponent("support/index.sqlite") }
    private(set) lazy var index = AppIndex(databaseURL: database, registry: DocumentRegistry.standard.adding(PagesReader()))

    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }

    func write(_ path: String, _ text: String, daysAgo: Double = 0) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-daysAgo * 86_400)], ofItemAtPath: url.path)
    }

    func start() async {
        index.start(vaultRoot: root)
        #expect(await until { try await self.index.find("", inProject: nil).notice == nil })
    }

    func until(_ condition: () async throws -> Bool) async -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(90))
        while ContinuousClock.now < end {
            if (try? await condition()) == true { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    func finish() {
        index.closeForQuit(waitingAtMost: .seconds(30))
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Stands in for the PDF reader: each form feed starts a page.
private struct PagesReader: DocumentReader {
    var formats: Set<DocumentFormat> { [.pdf] }

    func passages(of file: DocumentFile) async throws -> [Passage] {
        String(decoding: try file.data(limit: 1_000_000), as: UTF8.self).components(separatedBy: "\u{0C}").dropFirst().enumerated().flatMap { page, text in
            text.split(separator: "\n").enumerated().map { number, line in
                Passage(id: Passage.id("p", page + 1, number + 1), text: String(line), place: "Page \(page + 1)")
            }
        }
    }
}

private let offer = """
%PDF-1.4
\u{0C}Statement of work\nWhat we do\u{0C}2. Scope\nThe web app and the portal.\u{0C}3. Access
Heronry will provide one jump box in the DMZ and two standard user accounts by January 8.
Testing takes place between 8 PM and 6 AM. Payroll systems are out of scope.
The site office is the contact for access.
"""

@MainActor
@Suite(.serialized) struct AppIndexTests {
    @Test func aChangedFileIsFound() async throws {
        let vault = try FinderVault()
        defer { vault.finish() }
        try vault.write("Scratch/a.md", "# First\n")
        var changed: Set<String> = []
        vault.index.onFilesChanged = { changed.formUnion($0) }
        await vault.start()
        let began = ContinuousClock.now
        try vault.write("Scratch/b.md", "# Second\n\nkingfisher\n")
        #expect(await vault.until { try await vault.index.find("kingfisher", inProject: nil).answer.hits.map(\.path) == ["Scratch/b.md"] })
        print("finder: a changed file was found after \(ContinuousClock.now - began)")
        #expect(await finderWait { changed.contains("Scratch/b.md") })
    }

    @Test func aDeletedIndexIsMadeAgainWhileNotesAreSearched() async throws {
        let vault = try FinderVault()
        defer { vault.finish() }
        try vault.write("Scratch/a.md", "# First\n\nkingfisher\n")
        try vault.write("Papers/offer.pdf", offer)
        await vault.start()
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: vault.database.path + suffix) }
        let without = try await vault.index.find("kingfisher", inProject: nil)
        #expect(without.answer.hits.map(\.path) == ["Scratch/a.md"])
        #expect(without.notice?.hasSuffix("Only notes are searched.") == true)
        #expect(await vault.until { try await vault.index.find("jump box", inProject: nil).answer.hits.map(\.path) == ["Papers/offer.pdf"] })
        #expect(try await vault.index.find("kingfisher", inProject: nil).notice == nil)
    }

    @Test func aDamagedIndexIsReplaced() async throws {
        let vault = try FinderVault()
        defer { vault.finish() }
        try vault.write("Scratch/a.md", "# First\n\nkingfisher\n")
        await vault.start()
        vault.index.stop()
        vault.index.closeForQuit(waitingAtMost: .seconds(30))
        try Data(repeating: 7, count: 50_000).write(to: vault.database)
        vault.index.start(vaultRoot: vault.root)
        #expect(try await vault.index.find("kingfisher", inProject: nil).answer.hits.count == 1)
        #expect(await vault.until { try await vault.index.find("kingfisher", inProject: nil).notice == nil })
    }

    @Test func anotherVaultStartsAgain() async throws {
        let vault = try FinderVault()
        defer { vault.finish() }
        try vault.write("Scratch/a.md", "# First\n")
        await vault.start()
        let other = vault.folder.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("# Elsewhere\n".utf8).write(to: other.appendingPathComponent("e.md"))
        vault.index.start(vaultRoot: other)
        // Never the old vault's notes, whatever the index still holds.
        for _ in 0..<5 { #expect(try await vault.index.find("", inProject: nil).answer.hits.map(\.path) == ["e.md"]) }
        #expect(await vault.until { try await vault.index.find("", inProject: nil).notice == nil })
        #expect(try await vault.index.find("", inProject: nil).answer.hits.map(\.path) == ["e.md"])
    }

    @Test func openingIsRememberedAndQuittingCloses() async throws {
        let vault = try FinderVault()
        defer { vault.finish() }
        for name in ["a", "b", "c"] { try vault.write("\(name).md", "# \(name)\n", daysAgo: 3) }
        await vault.start()
        vault.index.markOpened("b.md")
        #expect(await vault.until { try await vault.index.find("", inProject: nil).answer.hits.first?.path == "b.md" })
        vault.index.closeForQuit(waitingAtMost: .seconds(30))
        await #expect(throws: IndexError.notBuilt) { try await vault.index.find("", inProject: nil) }
    }
}

@Suite struct FinderPreviewTests {
    private func load(_ name: String, _ text: String, _ kind: DocumentKind, terms: [String]) async throws -> FinderPreview {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
        let title = kind == .note ? "Larch" : nil
        let row = await FinderModel.rows(for: PersonAnswer(hits: [finderHit(name, title: title, kind: kind)], terms: ["x"])).compactMap(\.item)
        let item = try #require(row.first)
        return await FinderPreview.load(item, vaultRoot: folder, registry: .standard.adding(PagesReader()), terms: terms)
    }

    @Test func thePageWithTheWords() async throws {
        let preview = try await load("offer.pdf", offer, .pdf, terms: ["jump box"])
        #expect(preview.place == .init(id: "p3#2", name: "Page 3") && preview.detail.hasPrefix("Page 3"))
        guard case .passage(let page) = preview.body else { Issue.record("not a page"); return }
        #expect(page.text.hasPrefix("3. Access\nHeronry will") && page.text.hasSuffix("access.\n"))
        #expect(page.found.map { (page.text as NSString).substring(with: $0) } == ["jump box"])
        // Found by its name: from the start, and no page to open at.
        let named = try await load("offer.pdf", offer, .pdf, terms: ["offer"])
        #expect(named.place == nil && named.title == "offer.pdf")
    }

    @Test func aNoteWithoutFrontMatterAndWithoutItsTitleTwice() async throws {
        let preview = try await load("a.md", "---\nperson: [Wren, Finch]\n---\n# Larch\n\nfirst line\n\nthe jump box\n", .note, terms: ["jump box"])
        #expect(preview.title == "Larch" && preview.detail.hasSuffix("Wren, Finch"))
        #expect(preview.body == .note([.init(text: "first line\n\nthe jump box\n", found: [NSRange(location: 16, length: 8)])]))
    }

    @Test func factsForTheRest() async throws {
        #expect(try await load("a.zip", "PK", .other, terms: []).body == .facts("ZIP file, 1 KB"))
        // By what it is now, not by what the index or its name says.
        #expect(try await load("a.pdf", "not a pdf", .pdf, terms: []).body == .plain([.init(text: "not a pdf", found: [])]))
        #expect(try await load("a.pdf", "%PDF-1.4", .pdf, terms: []).body == .facts("PDF file, 1 KB"))
    }

    @Test func neverMoreThanTheLimitAndAlwaysTheWord() {
        let words = FoundWords(["needle"])
        let filler = String(repeating: "å word and another\n\n", count: 40_000)
        for text in [filler + "a needle here\n" + filler, "a needle here\n" + filler, filler, String(repeating: "å", count: 500_000) + " needle"] {
            let window = FinderPreview.window(text, words)
            #expect(window.utf8.count <= FinderPreview.mostText)
            #expect(words.ranges(in: window).isEmpty == words.ranges(in: text).isEmpty)
            let pieces = FinderPreview.pieces(of: window, words)
            #expect(pieces.map(\.text).joined() == window)
            #expect(pieces.allSatisfy { $0.text.utf8.count < 17_000 })
        }
    }

    @Test func codeInANoteIsNotCut() {
        let code = "```\n" + String(repeating: "let a = 1\n\n", count: 300) + "```\n"
        let text = "before\n\n" + code + "\nafter\n"
        let pieces = FinderPreview.pieces(of: text, FoundWords([]))
        #expect(pieces.map(\.text).joined() == text)
        #expect(pieces.contains { $0.text.contains(code) })
    }
}

@MainActor
@Suite(.serialized) struct FinderWindowTests {
    private func page() -> (NSWindow, NSTextView) {
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
        text.string = "what I was writing"
        window.contentView?.addSubview(text)
        window.orderFront(nil)
        window.makeFirstResponder(text)
        text.setSelectedRange(NSRange(location: 4, length: 2))
        return (window, text)
    }

    @Test func opensOverThePageAndLeavesItAsItWas() async throws {
        let vault = try FinderVault()
        defer { vault.finish() }
        try vault.write("Papers/offer.pdf", offer)
        try vault.write("Scratch/a.md", "# Larch\n")
        await vault.start()
        var opened: (String, String?)?
        let finder = FinderController(index: vault.index, actions: FinderActions(open: { opened = ($0.path, $1?.name) }))
        let (page, text) = page()
        defer { page.orderOut(nil) }
        finder.toggle(over: page)
        #expect(finder.isOpen && finder.panel.parent === page && finder.panel.firstResponder is NSTextView)
        #expect(await finderWait { finder.model.rows.compactMap(\.item).count == 2 })
        // ⌘K again.
        let key = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: finder.panel.windowNumber,
            context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
        #expect(finder.panel.performKeyEquivalent(with: key))
        #expect(!finder.isOpen && page.childWindows?.isEmpty != false)
        #expect(page.firstResponder === text && text.selectedRange() == NSRange(location: 4, length: 2))

        finder.show(over: page, text: "jump box")
        #expect(finder.view.field.stringValue == "jump box")
        #expect(await finderWait { finder.view.place != nil })
        #expect(finder.view.keys.stringValue.hasPrefix("↵ open at page 3"))
        #expect(finder.view.handle(#selector(NSResponder.insertNewline(_:))))
        #expect(opened?.0 == "Papers/offer.pdf" && opened?.1 == "Page 3" && !finder.isOpen)
        // Esc, from anywhere in it.
        finder.show(over: page)
        finder.panel.cancelOperation(nil)
        #expect(!finder.isOpen)
        #expect(await vault.until { try await vault.index.find("", inProject: nil).answer.hits.first?.path == "Papers/offer.pdf" })
    }

    @Test(.enabled("needs an unlocked screen: no window gets the keyboard on a locked one") { await finderCanTakeKeys() })
    func theKeyboardGoesThereAndBack() async throws {
        let vault = try FinderVault()
        defer { vault.finish() }
        try vault.write("Scratch/a.md", "# Larch\n")
        await vault.start()
        let finder = FinderController(index: vault.index, actions: FinderActions(open: { _, _ in }))
        let (page, _) = page()
        defer { page.orderOut(nil) }
        page.makeKeyAndOrderFront(nil)
        #expect(await finderWait { page.isKeyWindow })
        finder.toggle(over: page)
        #expect(await finderWait { finder.panel.isKeyWindow })
        finder.close()
        #expect(await finderWait { page.isKeyWindow })
    }

    @Test func keysHintsAndMenuFollowWhatIsConnected() async throws {
        func model() -> FinderModel {
            FinderModel(search: { _, _ in (PersonAnswer(hits: [finderHit("a.md"), finderHit("b.md")]), nil) }, load: { item, _ in
                FinderPreview(path: item.path, title: item.name, detail: "", body: .facts(""))
            })
        }
        func titles(_ view: FinderView) throws -> [String] {
            let menu = NSMenu()
            view.fill(menu, for: try #require(view.model.markedItem))
            return menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        }
        let plain = FinderView(model: model(), actions: FinderActions(open: { _, _ in }))
        plain.model.begin(project: nil)
        #expect(await finderWait { plain.model.markedItem != nil })
        #expect(plain.keys.stringValue.trimmingCharacters(in: .whitespaces) == "↵ open")
        #expect(try titles(plain) == ["Open"])
        #expect(plain.field.placeholderString == "Find")

        var did: [String] = []
        var all = FinderActions(open: { _, _ in })
        all.openBeside = { _, _ in }
        all.trash = { _ in nil }
        all.rename = { did.append("rename \($0.path)") }
        all.move = { did.append("move \($0.path)") }
        all.reveal = { did.append("reveal \($0.path)") }
        all.newNote = { did.append("new \($0)") }
        all.ask = { did.append("ask \($0)") }
        all.allows = { kind, item in kind != .move || item.path == "a.md" }
        let view = FinderView(model: model(), actions: all)
        var beside: Bool?
        view.onOpen = { beside = $1 }
        view.onAsk = { did.append("ask \($0)") }
        view.model.begin(project: nil)
        #expect(await finderWait { view.model.markedItem != nil })
        #expect(view.keys.stringValue.contains("⌥↵ open beside") && view.keys.stringValue.contains("⇥ ask"))
        #expect(try titles(view) == ["Open", "Open Beside", "Rename…", "Move…", "Show in Finder", "Move to Trash", "New Note"])
        #expect(view.handle(#selector(NSResponder.moveDown(_:))))
        #expect(try !titles(view).contains("Move…"))
        #expect(view.handle(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))) && beside == true)
        #expect(view.handle(#selector(NSResponder.insertTab(_:))) && did == ["ask "])
        let menu = NSMenu()
        view.fill(menu, for: try #require(view.model.markedItem))
        let rename = try #require(menu.item(withTitle: "Rename…"))
        _ = rename.target?.perform(rename.action, with: rename)
        #expect(did.last == "rename b.md")
        let cell = try #require(view.table.view(atColumn: 0, row: 1, makeIfNecessary: true))
        #expect(cell.accessibilityLabel()?.hasPrefix("a, Note, Today ") == true)
        plain.model.end()
        view.model.end()
    }

    /// While an input method composes, its keys are its own and its letters
    /// are not a question yet.
    @Test func composedTextIsLeftAlone() {
        let model = FinderModel(search: { _, _ in (PersonAnswer(), nil) }, load: { item, _ in
            FinderPreview(path: item.path, title: "", detail: "", body: .facts(""))
        })
        let view = FinderView(model: model, actions: FinderActions(open: { _, _ in }))
        let editor = NSTextView()
        editor.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        for key in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)), #selector(NSResponder.cancelOperation(_:))] {
            #expect(!view.control(view.field, textView: editor, doCommandBy: key))
        }
        editor.unmarkText()
        #expect(view.control(view.field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))

        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.makeFirstResponder(view.field)
        let field = view.field.currentEditor() as? NSTextView
        field?.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        #expect(field != nil && model.text.isEmpty)
        field?.insertText("か", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(model.text == "か")
        model.end()
    }

    @Test func staysOnTheScreen() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        for page in [NSRect(x: 400, y: 200, width: 640, height: 480), NSRect(x: 1300, y: -200, width: 640, height: 480), NSRect(x: -500, y: 800, width: 300, height: 300)] {
            #expect(screen.contains(FinderController.frame(over: page, on: screen)))
        }
        let small = NSRect(x: 0, y: 0, width: 800, height: 500)
        #expect(small.contains(FinderController.frame(over: small, on: small)))
    }
}

/// As in `EditMenuTests`. On a locked screen no window gets the keyboard.
@MainActor
private func finderCanTakeKeys() async -> Bool {
    let panel = FinderKeyPanel(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
    defer { panel.orderOut(nil) }
    panel.makeKeyAndOrderFront(nil)
    return await finderWait(.seconds(3)) { panel.isKeyWindow }
}

private final class FinderKeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

// MARK: - Pictures and numbers, only when asked for

@MainActor
@Suite(.serialized) struct FinderSnapshotTests {
    nonisolated static let dir = ProcessInfo.processInfo.environment["CONTEXT_FINDER_PICTURES"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    @Test(.enabled(if: dir != nil)) func pictures() async throws {
        let dir = try #require(Self.dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let vault = try FinderVault()
        defer { vault.finish() }
        try vault.write("Scratch/kickoff.md", """
        ---
        person: [Wren, Finch]
        ---
        # Heronry kickoff

        Wren and Finch on the call
        start Jan 11, two weeks
        web app + VPN portal, **not** payroll

        ## Open
        - [ ] who owns the jump box? ask Wren
        - `ssh` only after 8pm
        """, daysAgo: 1)
        try vault.write("Scratch/findings.md", "# Heronry findings\n\nTwo of these chain together. #private\n")
        try vault.write("Projects/Heronry/context.md", "# Heronry\n\nThe jump box is in the DMZ.\n", daysAgo: 2)
        try vault.write("Projects/Heronry/docs/check-hosts.ts", "export const host = \"jump box\"\n")
        try vault.write("Papers/Statement of work.pdf", offer, daysAgo: 1)
        try vault.write("Papers/portal.png", "\u{89}PNG", daysAgo: 4)
        try vault.write("Papers/hosts.csv", "name,role\nhr-01,jump box\n", daysAgo: 5)
        try vault.write("Scratch/script.md", "# Fernhill call script\n\nhello\n", daysAgo: 40)
        await vault.start()
        var actions = FinderActions(open: { _, _ in })
        actions.openBeside = { _, _ in }
        let finder = FinderController(index: vault.index, actions: actions)
        let page = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1180, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        page.isReleasedWhenClosed = false
        page.orderFront(nil)
        defer { page.orderOut(nil) }

        func snap(_ name: String, text: String = "", project: String? = nil, mark: String? = nil, ready: () -> Bool) async throws {
            for (mode, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                page.appearance = NSAppearance(named: look)
                finder.show(over: page, project: project, text: text)
                #expect(await finderWait { finder.model.shown?.text == text && finder.model.shown?.project == project })
                if let mark, let row = finder.model.rows.firstIndex(where: { $0.item?.name == mark }) { finder.model.mark(row) }
                #expect(await finderWait(.seconds(60), ready), "\(name)")
                finder.view.layoutSubtreeIfNeeded()
                let rep = try #require(finder.view.bitmapImageRepForCachingDisplay(in: finder.view.bounds))
                finder.view.cacheDisplay(in: finder.view.bounds, to: rep)
                try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name)-\(mode).png"))
                finder.close()
            }
        }
        let hasPreview = { finder.model.preview?.path == finder.model.markedItem?.path && finder.model.preview != nil }
        try await snap("1-recent", mark: "Heronry kickoff", ready: hasPreview)
        try await snap("2-results-pdf", text: "jump box", mark: "Statement of work.pdf", ready: hasPreview)
        try await snap("3-nothing", text: "status:opne") { finder.model.message != nil }
        try await snap("5-project", text: "jump", project: "Heronry", ready: hasPreview)
        // An index of a newer Context is left alone, so notes are searched.
        vault.index.closeForQuit(waitingAtMost: .seconds(30))
        try? FileManager.default.removeItem(at: vault.database)
        let blocked = vault.folder.appendingPathComponent("support/index.sqlite.lock")
        try? FileManager.default.removeItem(at: blocked)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        vault.index.start(vaultRoot: vault.root)
        try await snap("4-fallback", text: "jump box") { finder.model.notice != nil && hasPreview() }
    }

    /// Work on the main thread, by its own clock:
    ///
    ///     CONTEXT_FINDER_BENCH=10000 ./Scripts/test.sh -c release -Xswiftc -enable-testing --filter numbers
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CONTEXT_FINDER_BENCH"] != nil)) func numbers() async throws {
        let count = Int(ProcessInfo.processInfo.environment["CONTEXT_FINDER_BENCH"] ?? "") ?? 10_000
        let vault = try FinderVault()
        defer { vault.finish() }
        let parts = ["ka", "lo", "mi", "ter", "san", "pro", "ve", "ri", "con", "da", "ne", "stu", "bel", "for", "ga", "hu", "in", "jo", "qui", "ex"]
        let words = (0..<8_000).map { n in [n % 20, n / 20 % 20, n / 400].map { parts[$0] }.joined() }
        var seed: UInt64 = 1
        func word() -> String {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return words[min(Int(pow(8_000, Double(seed >> 40) / Double(1 << 24))), 7_999)]
        }
        for note in 0..<count {
            try vault.write("Scratch/\(note / 500)/n\(note).md", "# \(word()) \(word())\n\n" + (0..<300).map { _ in word() }.joined(separator: " "), daysAgo: Double(note) / 50)
        }
        vault.index.start(vaultRoot: vault.root)
        #expect(await finderWait(.seconds(600)) { FileManager.default.fileExists(atPath: vault.database.path) })
        #expect(await vault.until { try await vault.index.find("", inProject: nil).notice == nil })
        func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }
        let finder = FinderController(index: vault.index, actions: FinderActions(open: { _, _ in }))
        let page = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1180, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        page.isReleasedWhenClosed = false
        page.orderFront(nil)
        defer { page.orderOut(nil) }

        // Every change the model tells of, with its drawing, timed on its own.
        var longest: [String: [Double]] = [:]
        func timed(_ name: String, _ body: () -> Void) {
            let began = cpu()
            body()
            finder.view.layoutSubtreeIfNeeded()
            finder.view.displayIfNeeded()
            longest[name, default: []].append(cpu() - began)
        }
        let show = finder.model.onChange
        finder.model.onChange = { change in timed("\(change)") { show(change) } }
        for round in 0..<20 {
            let began = ContinuousClock.now
            timed("open") { finder.show(over: page) }
            #expect(await finderWait { finder.model.shown?.text == "" && !finder.model.rows.isEmpty })
            longest[round == 0 ? "first open to list, wall" : "open to list, wall", default: []].append((ContinuousClock.now - began) / Duration.milliseconds(1))
            let typed = String((words[round * 37] + words[round * 53 + 400]).prefix(8))
            for letters in 1...typed.count {
                timed("key") {
                    finder.view.field.stringValue = String(typed.prefix(letters))
                    finder.view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
                }
                let asked = ContinuousClock.now
                #expect(await finderWait { finder.model.shown?.text == finder.model.text })
                longest["key to list, wall", default: []].append((ContinuousClock.now - asked) / Duration.milliseconds(1))
            }
            #expect(await finderWait { finder.model.preview?.path == finder.model.markedItem?.path })
            finder.close()
        }
        // The longest note a preview shows, piece by piece.
        let long = String(repeating: "## A heading\n\nSome **bold** words, a [[Link]] and `code` about nothing much.\n- [ ] a task\n\n", count: 2_500)
        let storage = finder.view.previewText.textStorage
        for piece in FinderPreview.pieces(of: FinderPreview.window(long, FoundWords(["nothing"])), FoundWords(["nothing"])) {
            timed("piece of a 200 KB note") { storage?.append(FinderType.body(piece, .note)) }
        }
        for (name, times) in longest.sorted(by: { $0.key < $1.key }) {
            let sorted = times.sorted()
            print(String(format: "finder bench %@: %d times, p50 %.2f, p95 %.2f, max %.2f ms", name, times.count, sorted[times.count / 2], sorted[times.count * 95 / 100], sorted[times.count - 1]))
        }
    }
}
