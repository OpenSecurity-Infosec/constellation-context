import AppKit
@testable import ContextApp
import ContextDomain
import ContextIndex
import ContextVault
import Darwin
import Foundation
import Testing

/// A vault and an index in a temporary folder, removed at the end.
@MainActor
final class FinderVault {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-finder-\(UUID().uuidString)", isDirectory: true)
    var root: URL { folder.appendingPathComponent("vault", isDirectory: true) }
    var database: URL { folder.appendingPathComponent("support/index.sqlite") }
    private(set) lazy var index = AppIndex(databaseURL: database, registry: registry ?? DocumentRegistry.standard.adding(PagesReader()))
    private let registry: DocumentRegistry?

    /// `registry` is for tests that need the app's own readers (real PDFs).
    init(registry: DocumentRegistry? = nil) throws {
        self.registry = registry
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }

    func write(_ path: String, _ text: String, daysAgo: Double = 0) throws { try write(path, pdf: Data(text.utf8), daysAgo: daysAgo) }

    func write(_ path: String, pdf data: Data, daysAgo: Double = 0) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-daysAgo * 86_400)], ofItemAtPath: url.path)
    }

    func start() async {
        index.start(vaultRoot: root)
        #expect(await until { try await self.index.find("", inProject: nil).notice == nil })
    }

    func until(_ condition: () async throws -> Bool) async -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(300))
        var looks = 0
        while ContinuousClock.now < end || looks < 100 {
            if (try? await condition()) == true { return true }
            looks += 1
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    func finish() {
        index.closeForQuit(waitingAtMost: .seconds(30))
        try? FileManager.default.removeItem(at: folder)
    }
}

extension FinderController {
    /// Another test's window may take the keyboard, and then it would close.
    func staysOpen() { panel.delegate = nil }
}

/// Stands in for the PDF reader: each form feed starts a page.
struct PagesReader: DocumentReader {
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

/// Two of them, no index, no vault, and what may be said about it.
@MainActor
@Suite(.serialized) struct AppIndexTroubleTests {
    @Test func twoOnOneIndexFile() async throws {
        let vault = try FinderVault()
        defer { vault.finish() }
        try vault.write("Scratch/a.md", "# First\n\nkingfisher\n")
        let second = AppIndex(databaseURL: vault.database)
        defer { second.closeForQuit(waitingAtMost: .seconds(30)) }
        second.start(vaultRoot: vault.root)
        await vault.start()
        for number in 0..<20 { try vault.write("Scratch/n\(number).md", "# N\(number)\n\nbittern\n") }
        for index in [vault.index, second] {
            #expect(await vault.until {
                let found = try await index.find("bittern", inProject: nil)
                return found.notice == nil && found.answer.hits.count == 20
            })
        }
        // One stops, the other goes on.
        second.closeForQuit(waitingAtMost: .seconds(30))
        try vault.write("Scratch/b.md", "# Second\n\navocet\n")
        #expect(await vault.until { try await vault.index.find("avocet", inProject: nil).answer.hits.count == 1 })
    }

    /// They take the file from each other, but neither ever shows a note of
    /// the other's vault.
    @Test func twoVaultsOnOneIndexFile() async throws {
        let (one, two) = (try FinderVault(), try FinderVault())
        defer { one.finish(); two.finish() }
        try one.write("one.md", "# One\n\nbittern\n")
        try two.write("two.md", "# Two\n\nbittern\n")
        let other = AppIndex(databaseURL: one.database)
        defer { other.closeForQuit(waitingAtMost: .seconds(30)) }
        one.index.start(vaultRoot: one.root)
        other.start(vaultRoot: two.root)
        for _ in 0..<40 {
            #expect(try await one.index.find("bittern", inProject: nil).answer.hits.map(\.path) == ["one.md"])
            #expect(try await other.find("bittern", inProject: nil).answer.hits.map(\.path) == ["two.md"])
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    @Test func aFolderThatCannotBeWritten() async throws {
        let vault = try FinderVault()
        let support = vault.database.deletingLastPathComponent()
        defer {
            chmod(support.path, 0o700)
            vault.finish()
        }
        try vault.write("Scratch/a.md", "# First\n\nkingfisher\n")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        chmod(support.path, 0o500)
        vault.index.start(vaultRoot: vault.root)
        #expect(await vault.until {
            let found = try await vault.index.find("kingfisher", inProject: nil)
            return found.answer.hits.map(\.path) == ["Scratch/a.md"] && found.notice?.hasPrefix(IndexError.notWritable.message) == true
        })
        // Nothing of the notes is kept once the finder closes.
        weak var files = vault.index.files
        #expect(files != nil)
        vault.index.finderClosed()
        #expect(await finderWait { files == nil })
        _ = try await vault.index.find("kingfisher", inProject: nil)
        files = vault.index.files
        vault.index.stop()
        #expect(await finderWait { files == nil })
        // An index that was made before can still be read there.
        chmod(support.path, 0o700)
        await vault.start()
        vault.index.closeForQuit(waitingAtMost: .seconds(30))
        chmod(support.path, 0o500)
        vault.index.start(vaultRoot: vault.root)
        #expect(try await vault.index.find("kingfisher", inProject: nil).answer.hits.map(\.path) == ["Scratch/a.md"])
    }

    @Test func aVaultThatIsNotThere() async throws {
        let vault = try FinderVault()
        defer { vault.finish() }
        try FileManager.default.removeItem(at: vault.root)
        let finder = FinderController(index: vault.index, actions: FinderActions(open: { _, _ in }))
        vault.index.start(vaultRoot: vault.root)
        finder.model.begin(project: nil)
        #expect(await finderWait { finder.model.message == IndexError.vaultUnavailable.message })
        #expect(!FileManager.default.fileExists(atPath: vault.root.path), "never made by the finder")
        // The drive is back.
        try vault.write("Scratch/a.md", "# First\n\nkingfisher\n")
        #expect(await vault.until { try await vault.index.find("kingfisher", inProject: nil).notice == nil })
        #expect(vault.index.isThere("Scratch/a.md") && !vault.index.isThere("Scratch/b.md"))
        finder.model.end()
    }

    /// Everything the finder says when something is wrong. One line quotes
    /// what was typed, on the screen only: a filter that nothing has.
    @Test func whatIsSaidHoldsNoNoteQueryOrPath() async throws {
        let vault = try FinderVault()
        defer { vault.finish() }
        try vault.write("Scratch/secretname.md", "# Secrettitle\n\nsecretbody\n")
        var said: [String] = []
        let finder = FinderController(index: vault.index, actions: FinderActions(open: { _, _ in }))
        func collect() {
            said += [finder.model.message, finder.model.notice, finder.model.warning].compactMap { $0 } + [finder.panel.title]
        }
        func ask(_ text: String) async {
            finder.model.begin(text: text, project: nil)
            #expect(await finderWait { finder.model.isCurrent })
            collect()
        }
        await ask("secretquery") // nothing started
        vault.index.start(vaultRoot: vault.root)
        await ask("secretbody")
        await vault.start()
        await ask("secretquery")
        await ask("secretbody")
        try FileManager.default.removeItem(at: vault.root.appendingPathComponent("Scratch/secretname.md"))
        if finder.model.markedItem != nil { _ = finder.view.handle(#selector(NSResponder.insertNewline(_:))) }
        collect()
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: vault.database.path + suffix) }
        await ask("secretquery")
        let gone = AppIndex(databaseURL: vault.database)
        gone.start(vaultRoot: vault.folder.appendingPathComponent("secretfolder"))
        do {
            _ = try await gone.find("secretquery", inProject: nil)
            Issue.record("found something")
        } catch { said += ["\(error)", String(reflecting: error), error.localizedDescription] }
        gone.closeForQuit(waitingAtMost: .seconds(30))
        for error in [IndexError.noIndex, .notBuilt, .otherVault, .newerVersion, .damaged, .busy, .notWritable, .vaultUnavailable, .closed] {
            said += [error.message, error.localizedDescription]
        }
        #expect(said.contains("Nothing found.") && said.contains("That file was moved, renamed or deleted."))
        #expect(said.contains { $0.hasSuffix("Only notes are searched.") })
        for line in said {
            #expect(!line.lowercased().contains("secret") && !line.contains("/") && !line.contains(vault.folder.lastPathComponent), "\(line)")
        }
        finder.model.end()
    }

    /// Notes of the project that only have "the" are not in the way.
    @Test func whatIsOnlyElsewhereIsOneKeyAway() async throws {
        let vault = try FinderVault()
        defer { vault.finish() }
        for number in 1...12 { try vault.write("Projects/Marsh/docs/g\(number).md", "# Garden \(number)\n\nThis is about the garden and other plants.\n") }
        try vault.write("Scratch/z.md", "# Sky\n\nThe zeppelin\n")
        await vault.start()
        let model = FinderModel(search: { try await vault.index.find($0, inProject: $1, forMyAIs: $2) }, load: { item, _ in FinderPreview(path: item.path, title: "", detail: "", body: .facts("")) })
        let view = FinderView(model: model, actions: FinderActions(open: { _, _ in }))
        model.begin(text: "the zeppelin", project: "Marsh")
        view.reset()
        #expect(await finderWait { model.message == "Nothing in Marsh." })
        #expect(view.handle(#selector(NSResponder.insertNewline(_:))))
        #expect(await finderWait { model.rows.compactMap(\.item?.path) == ["Scratch/z.md"] })
        model.end()
    }

    /// The code that sees notes and queries has no way to write a log.
    @Test func nothingHereWritesALog() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var files = [root.appendingPathComponent("Apps/Context/AppIndex.swift")]
        for folder in ["Apps/Context/Finder", "Sources/ContextIndex"] {
            files += try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        }
        #expect(files.count > 10)
        let log = try Regex(#"\b(print|debugPrint|dump|NSLog|os_log|Logger|OSLog|fputs|syslog)\s*\("#)
        for file in files { #expect(try String(contentsOf: file, encoding: .utf8).firstMatch(of: log) == nil, "\(file.lastPathComponent)") }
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
        #expect(try await load("a.zip", "PK\u{0}\u{3}", .other, terms: []).body == .facts("ZIP file, 1 KB"))
        // By what it is now, not by what the index or its name says.
        #expect(try await load("a.pdf", "not a pdf", .pdf, terms: []).body == .plain([.init(text: "not a pdf", found: [])]))
        #expect(try await load("a.pdf", "%PDF-1.4", .pdf, terms: []).body == .facts("PDF file, 1 KB"))
    }

    /// The file goes on for 90 MB of nothing, which would make it "not text".
    @Test func readsNoFurtherThanTheLimit() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-start-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("long.md")
        // An odd start, so the limit falls in the middle of an "å".
        let text = "# Long\n" + String(repeating: "å word and another\n\n", count: 12_000)
        try Data(text.utf8).write(to: url)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: 90 * 1_048_576)
        try file.close()
        let start = try FinderPreview.start(of: url)
        #expect(start.utf8.count <= FinderPreview.mostText && start.utf8.count > FinderPreview.mostText - 4 && text.hasPrefix(start))
        #expect(try FinderPreview.start(of: url, most: 8) == "# Long\n")
        let pieces = try FinderPreview.pieces(of: start, FoundWords(["word"]))
        #expect(pieces.map(\.text).joined() == start && pieces.allSatisfy { $0.text.utf8.count < 17_000 })
        let endless = String(repeating: "å", count: 100_000)
        #expect(try FinderPreview.pieces(of: endless, FoundWords([])).map(\.text).joined() == endless)

        // Cancelled, none of the loops goes on.
        let passages = [Passage(id: "p1#1", text: "word", place: "Page 1")]
        let stopped = Task {
            while !Task.isCancelled { await Task.yield() }
            return [
                (try? FinderPreview.start(of: url)) == nil,
                (try? FinderPreview.pieces(of: start, FoundWords([]))) == nil,
                (try? FinderPreview.passages(passages, FoundWords(["word"]))) == nil,
            ]
        }
        stopped.cancel()
        #expect(await stopped.value == [true, true, true])
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.md"), withDestinationURL: url)
        #expect(throws: DocumentError.unreadable) { try FinderPreview.start(of: folder.appendingPathComponent("link.md")) }
    }

    @Test func codeInANoteIsNotCut() throws {
        let code = "```\n" + String(repeating: "let a = 1\n\n", count: 300) + "```\n"
        let text = "before\n\n" + code + "\nafter\n"
        let pieces = try FinderPreview.pieces(of: text, FoundWords([]))
        #expect(pieces.map(\.text).joined() == text)
        #expect(pieces.contains { $0.text.contains(code) })
    }
}

@MainActor
@Suite(.serialized) struct FinderWindowTests {
    private func page() -> (NSWindow, NSTextView) {
        // Like the app's own: it takes the keyboard without the app in front.
        let window = NSPanel(contentRect: NSRect(x: 200, y: 200, width: 700, height: 500), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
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
        finder.staysOpen()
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
        // Other suites' windows take the keyboard too, and then the finder
        // rightly closes. Such a round says nothing, so it is done again.
        var stolen = false
        let watch = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) { note in
            let window = (note.object as? NSWindow).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                if window != ObjectIdentifier(page), window != ObjectIdentifier(finder.panel) { stolen = true }
            }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        /// What went wrong first, if anything.
        func round() async -> String? {
            func comes(_ condition: () -> Bool) async -> Bool { await finderWait { stolen || condition() } && condition() }
            page.makeKeyAndOrderFront(nil)
            guard await comes({ page.isKeyWindow }) else { return "the page has no keyboard" }
            finder.toggle(over: page)
            guard await comes({ finder.panel.isKeyWindow }) else { return "the finder has no keyboard" }
            finder.close()
            guard await comes({ page.isKeyWindow }) else { return "the page did not get it back" }
            // Opened and closed many times in one go, it stays.
            for _ in 0..<20 {
                finder.toggle(over: page)
                finder.close()
            }
            finder.toggle(over: page)
            guard finder.panel.isKeyWindow else { return "reopened without the keyboard" }
            // As if the news of an earlier closing came late.
            finder.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: finder.panel))
            for _ in 0..<50 { await Task.yield() }
            guard finder.isOpen else { return "closed by itself" }
            // A click on the page closes it.
            page.makeKey()
            return await comes({ !finder.isOpen }) ? nil : "still open after a click on the page"
        }
        let end = ContinuousClock.now.advanced(by: .seconds(300))
        var (rounds, wrong) = (0, String?.none)
        repeat {
            rounds += 1
            finder.close()
            stolen = false
            wrong = await round()
            if stolen { try await Task.sleep(for: .milliseconds(100)) }
        } while stolen && (ContinuousClock.now < end || rounds < 50)
        #expect(!stolen, "another window took the keyboard in every round")
        #expect(wrong == nil)
    }

    @Test func keysHintsAndMenuFollowWhatIsConnected() async throws {
        func model() -> FinderModel {
            FinderModel(search: { _, _, _ in (PersonAnswer(hits: [finderHit("a.md"), finderHit("b.md")]), nil) }, load: { item, _ in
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
        #expect(plain.keys.stringValue.contains("↵ open") && !plain.keys.stringValue.contains("⌥⌘A"))
        #expect(try titles(plain) == ["Open"])
        #expect(plain.field.placeholderAttributedString?.string == "Find")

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
        let model = FinderModel(search: { _, _, _ in (PersonAnswer(), nil) }, load: { item, _ in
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

    /// ⌘⌫ as a key press, the way the system hands it to the window.
    @Test func commandDeleteClearsTextFirst() async throws {
        let vault = try FinderVault()
        defer { vault.finish() }
        try vault.write("Scratch/a.md", "# Larch\n")
        try vault.write("Scratch/b.md", "# Larch\n")
        await vault.start()
        var trashed: [String] = []
        var actions = FinderActions(open: { _, _ in })
        actions.trash = { item in
            trashed.append(item.path)
            return {}
        }
        let finder = FinderController(index: vault.index, actions: actions)
        finder.staysOpen()
        let (page, _) = page()
        defer { page.orderOut(nil) }
        func press(isRepeat: Bool = false) throws {
            let key = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: finder.panel.windowNumber,
                context: nil, characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}", isARepeat: isRepeat, keyCode: 51))
            #expect(finder.panel.performKeyEquivalent(with: key), "never on to the menu, where it is for the page's note")
        }
        var hasHint: Bool { finder.view.keys.stringValue.contains("⌘⌫") }
        let field = finder.view.field
        finder.show(over: page, text: "larch")
        #expect(await finderWait { finder.model.isCurrent && finder.model.markedItem != nil })
        let editor = try #require(field.currentEditor())

        #expect(!hasHint)
        editor.selectedRange = NSRange(location: 2, length: 0)
        try press()
        #expect(field.stringValue == "rch" && trashed.isEmpty, "to the start of the line")
        #expect(finder.model.text == "rch")
        field.stringValue = "larch"
        editor.selectedRange = NSRange(location: 0, length: 5)
        try press()
        #expect(field.stringValue.isEmpty && trashed.isEmpty, "the selection")
        #expect(await finderWait { finder.model.isCurrent && finder.model.markedItem != nil })
        #expect(hasHint)
        // Still held down.
        for _ in 0..<5 { try press(isRepeat: true) }
        #expect(trashed.isEmpty)
        try press()
        #expect(trashed.count == 1)
        for _ in 0..<5 { try press(isRepeat: true) }
        #expect(trashed.count == 1)
        // The cursor before the text: nothing before it to delete.
        editor.insertText("larch")
        #expect(!hasHint)
        #expect(await finderWait { finder.model.isCurrent && finder.model.markedItem != nil })
        editor.selectedRange = NSRange(location: 0, length: 0)
        #expect(hasHint)
        // Clicked into the preview: there is no cursor in the field.
        finder.panel.makeFirstResponder(finder.view.previewText)
        try press()
        #expect(trashed.count == 1)
        finder.close()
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
        finder.staysOpen()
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
                #expect(await finderWait(.seconds(300), ready), "\(name)")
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

    @Test(.enabled(if: dir != nil)) func aiFilterPictures() async throws {
        let dir = try #require(Self.dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let vault = try FinderVault()
        defer { vault.finish() }
        try vault.write("Skills/client-report/SKILL.md", "---\nname: client-report\ndescription: Write quokka reports for clients.\n---\n# Client report\n\nLead with what it means. Quokka evidence first.\n", daysAgo: 1)
        try vault.write("Notes/ask-evidence.md", "---\ntype: prompt\n---\n# Ask for the missing evidence\n\nquokka evidence words\n", daysAgo: 0)
        try vault.write("Notes/how-i-write.md", "---\ntype: voice\n---\n# How I write\n\nquokka voice words\n", daysAgo: 2)
        try vault.write("Notes/larkspur-pack.md", "---\ntype: pack\n---\n# Larkspur\n\nquokka pack words\n", daysAgo: 3)
        try vault.write("AGENTS.md", "# Rules for this repo\n\nquokka rules words\n", daysAgo: 4)
        try vault.write("plain.md", "# Quokka plain\n\nquokka words here\n", daysAgo: 0)
        try vault.write("Projects/HeronAtelier/brief.md", "---\ntype: prompt\n---\n# HeronAtelier brief\n\nquokka project prompt words\n", daysAgo: 0.5)
        try vault.write("Projects/HeronAtelier/plain.md", "# HeronAtelier plain\n\nquokka project words\n", daysAgo: 0.4)
        await vault.start()
        var actions = FinderActions(open: { _, _ in })
        actions.openBeside = { _, _ in }
        let finder = FinderController(index: vault.index, actions: actions)
        finder.staysOpen()
        let page = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1180, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        page.isReleasedWhenClosed = false
        page.orderFront(nil)
        defer { page.orderOut(nil) }

        func snap(_ name: String, text: String, project: String? = nil, on: Bool = true, narrow: Bool = false) async throws {
            for (mode, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                page.appearance = NSAppearance(named: look)
                finder.show(over: page, project: project, text: text)
                if on { finder.model.setForMyAIs(true) }
                #expect(await finderWait { finder.model.shown?.forMyAIs == on && finder.model.shown?.text == text && finder.model.shown?.project == project })
                if let row = finder.model.rows.firstIndex(where: { $0.item?.aiKind == .skill }) { finder.model.mark(row) }
                #expect(await finderWait { finder.model.preview?.path == finder.model.markedItem?.path && finder.model.preview != nil })
                if narrow {
                    let frame = finder.panel.frame
                    finder.panel.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 400, height: frame.height), display: true)
                }
                finder.view.layoutSubtreeIfNeeded()
                let rep = try #require(finder.view.bitmapImageRepForCachingDisplay(in: finder.view.bounds))
                finder.view.cacheDisplay(in: finder.view.bounds, to: rep)
                try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name)-\(mode).png"))
                finder.close()
            }
        }
        try await snap("6-ai-filter", text: "")
        try await snap("7-ai-filter-search", text: "quokka")
        try await snap("8-ai-filter-off", text: "quokka", on: false)
        try await snap("9-ai-filter-project", text: "quokka", project: "HeronAtelier")
        try await snap("10-ai-filter-narrow", text: "quokka", project: "HeronAtelier", narrow: true)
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
        // CONTEXT_FINDER_LINKED=2000: with a linked vault of so many notes.
        let linkedCount = Int(ProcessInfo.processInfo.environment["CONTEXT_FINDER_LINKED"] ?? "") ?? 0
        let main = vault.folder.appendingPathComponent("Main", isDirectory: true)
        try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
        for note in 0..<linkedCount { try Data((0..<300).map { _ in word() }.joined(separator: " ").utf8).write(to: main.appendingPathComponent("m\(note).md")) }
        vault.index.start(vaultRoot: vault.root)
        #expect(await finderWait(.seconds(600)) { FileManager.default.fileExists(atPath: vault.database.path) })
        // Many times longer than it takes alone.
        for _ in 0..<10 where await !vault.until({ try await vault.index.find("", inProject: nil).notice == nil }) {}
        func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }
        let registry = LinkedVaultRegistry(fileURL: vault.folder.appendingPathComponent("vaults.json")), base = BaseVault(root: vault.root)
        if linkedCount > 0 { try registry.linkObsidian(folder: main) }
        let linked = LinkedSources(registry: { registry }, base: { base }, connect: { Connectors.make($0, secrets: MemorySecretStore()) })
        let finder = FinderController(index: vault.index, actions: FinderActions(open: { _, _ in }), linked: linked)
        finder.staysOpen()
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
            if linkedCount > 0 {
                let asked = ContinuousClock.now
                #expect(await finderWait { !finder.model.rows.contains { if case .waiting = $0 { true } else { false } } })
                longest[round == 0 ? "last key to the linked vault, first time, wall" : "last key to the linked vault, wall", default: []].append((ContinuousClock.now - asked) / Duration.milliseconds(1))
            }
            finder.close()
        }
        // No words to look up, so every text is read.
        for sign in ["🐦", "❤️", "🦉"] {
            let asked = ContinuousClock.now
            #expect(try await vault.index.find(sign, inProject: nil).answer.hits.isEmpty)
            longest["an emoji nobody has, wall", default: []].append((ContinuousClock.now - asked) / Duration.milliseconds(1))
        }
        // The longest note a preview shows, piece by piece.
        let long = String(repeating: "## A heading\n\nSome **bold** words, a [[Link]] and `code` about nothing much.\n- [ ] a task\n\n", count: 2_500)
        let storage = finder.view.previewText.textStorage
        for piece in try FinderPreview.pieces(of: String(long.prefix(FinderPreview.mostText)), FoundWords(["nothing"])) {
            timed("piece of a 200 KB note") { storage?.append(FinderType.body(piece, .note)) }
        }
        for (name, times) in longest.sorted(by: { $0.key < $1.key }) {
            let sorted = times.sorted()
            print(String(format: "finder bench %@: %d times, p50 %.2f, p95 %.2f, max %.2f ms", name, times.count, sorted[times.count / 2], sorted[times.count * 95 / 100], sorted[times.count - 1]))
        }
    }
}
