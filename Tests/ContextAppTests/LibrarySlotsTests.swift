import AppKit
@testable import ContextApp
import ContextDocuments
import ContextDomain
import ContextIndex
@testable import ContextStore
import ContextVault
import Foundation
import SwiftUI
import Testing

/// The Library's three slots, its header, and its way back after a missed
/// notice. Temp vaults and fakes only.
@MainActor
@Suite(.serialized) struct LibrarySlotsTests {
    private func desk(_ more: (URL) throws -> Void = { _ in }) throws -> FileDesk {
        try FileDesk { root in
            try SampleFiles.write(SampleFiles.csv(5), "Work/a.csv", in: root)
            try more(root)
        }
    }

    // MARK: - Slots

    /// Not with code files: the app's own code feature registers those, and any
    /// test that installs the features puts its maker in this same table.
    @Test func aMakerForAKindIsAskedFirst() async throws {
        let desk = try desk { try SampleFiles.write(Data(repeating: 0xA5, count: 900), "Work/thing.zzz", in: $0) }
        defer { desk.end(); FilePaneMakers.table[.other] = nil }
        try await desk.open("Work/thing.zzz")
        #expect(desk.model.file.pane?.takesKeys == false) // the plain facts first
        desk.model.selection = nil
        // Or `open` below finds the old pane still there and does not wait for the new one.
        try await desk.until("the plain facts are gone") { desk.model.file.pane == nil }

        var asked: [String] = []
        FilePaneMakers.table[.other] = { file, _ in
            asked.append(file.name)
            return FilePane(view: AnyView(Text("fake")), takesKeys: true)
        }
        try await desk.open("Work/thing.zzz")
        #expect(asked == ["thing.zzz"] && desk.model.file.pane?.takesKeys == true)
        // A kind without a maker is made as before.
        try await desk.open("Work/a.csv")
        #expect(asked == ["thing.zzz"] && desk.model.file.pane?.takesKeys == false)
    }

    @Test func aMakerThatSaysNilLeavesTheKindAlone() async throws {
        let desk = try desk()
        defer { desk.end(); FilePaneMakers.table[.table] = nil }
        FilePaneMakers.table[.table] = { _, _ in nil }
        try await desk.open("Work/a.csv")
        #expect(desk.model.file.pane != nil && desk.model.file.message == nil)
    }

    @Test func aKindViewReplacesThePageOnlyForItsKind() throws {
        let desk = try desk()
        defer { desk.end(); LibraryKindViews.table = [:]; LibraryKindViews.kindOf = { _, _ in nil } }
        let id = LibraryItemID.file("Work/a.csv")
        #expect(LibraryKindViews.view(for: id, text: "x", model: desk.model) == nil)
        LibraryKindViews.kindOf = { _, text in text.hasPrefix("pack:") ? .pack : nil }
        LibraryKindViews.table[.pack] = { _ in AnyView(Text("pack")) }
        #expect(LibraryKindViews.view(for: id, text: "pack: Larkspur", model: desk.model) != nil)
        #expect(LibraryKindViews.view(for: id, text: "plain", model: desk.model) == nil)
    }

    @Test func theAIReadingPanelIsTheFirstAccessory() throws {
        let desk = try desk()
        defer { desk.end(); LibraryAccessories.all = [.aiReading] }
        #expect(LibraryAccessories.all.first?.id == "ai.reading" && LibraryAccessories.all.first?.icon == .eye)
        #expect(LibraryAccessories.open(desk.model) == nil)
        desk.model.toggleAIReading()
        #expect(LibraryAccessories.open(desk.model)?.id == "ai.reading")
        desk.model.toggleAIReading()
        #expect(LibraryAccessories.open(desk.model) == nil)
    }

    @Test func anotherAccessoryOpensBesideTheCanvas() throws {
        let desk = try desk()
        defer { desk.end(); LibraryAccessories.all = [.aiReading] }
        var isOpen = false
        LibraryAccessories.all.append(LibraryAccessory(
            id: "fake", icon: .more, label: "Fake", help: "", identifier: "library.fake",
            isOpen: { _ in isOpen }, toggle: { _ in isOpen.toggle() }, width: { _ in 200 }, view: { _ in AnyView(Text("fake")) }))
        #expect(LibraryAccessories.open(desk.model) == nil)
        LibraryAccessories.all.last?.toggle(desk.model)
        #expect(LibraryAccessories.open(desk.model)?.id == "fake")
    }

    @Test func anOverlayIsDrawnAboveThePane() async throws {
        let desk = try desk()
        defer { desk.end(); LibraryOverlays.all = [] }
        final class Mark: NSView {}
        struct Marker: NSViewRepresentable {
            func makeNSView(context: Context) -> NSView { Mark() }
            func updateNSView(_ view: NSView, context: Context) {}
        }
        LibraryOverlays.all = [{ _ in AnyView(Marker()) }]
        desk.window.contentView = NSHostingView(rootView: LibraryView(model: desk.model))
        try await desk.until("the overlay") { !desk.views(Mark.self).isEmpty }
    }

    // MARK: - The header

    @Test func shareHandsOnTheFileOrTheNoteAndNothingEmpty() async throws {
        let desk = try desk()
        defer { desk.end() }
        var shared: [[Any]] = []
        desk.model.sharePresenter = { items, _, _ in shared.append(items) }
        let anchor = NSView()

        try await desk.open("Work/a.csv")
        #expect((desk.model.shareItems.first as? URL)?.lastPathComponent == "a.csv")
        desk.model.share(from: anchor, in: anchor.bounds)
        #expect(shared.count == 1)

        guard case .note(let note) = try desk.workspace.apply(.createNote(.scratch, text: "Larkspur kickoff")) else { return }
        desk.model.selection = .note(.scratch, note)
        try await desk.until("the note") { desk.model.text == "Larkspur kickoff" }
        #expect(desk.model.shareItems as? [String] == ["Larkspur kickoff"])

        guard case .note(let empty) = try desk.workspace.apply(.createNote(.scratch, text: "")) else { return }
        desk.model.selection = .note(.scratch, empty)
        try await desk.until("the empty note") { desk.model.text.isEmpty && desk.model.selection == .note(.scratch, empty) }
        #expect(desk.model.shareItems.isEmpty)
    }

    // MARK: - After a missed notice

    @Test func aFileAddedWithoutAnyNoticeIsFoundWhenTheWindowComesForward() async throws {
        let desk = try desk()
        defer { desk.end() }
        try await desk.showAll()
        #expect(desk.item("Work/later.csv") == nil)
        try SampleFiles.write(SampleFiles.csv(2), "Work/later.csv", in: desk.vault.root)
        // No watcher is running here: this is the only thing that tells it.
        desk.model.cameForward()
        try await desk.until("listed") { desk.item("Work/later.csv") != nil }
    }

    @Test func aFileAddedWhileTheWindowWasClosedIsFoundWhenItIsShownAgain() async throws {
        let desk = try desk()
        defer { desk.end() }
        try await desk.showAll()
        desk.model.windowClosed()
        try SampleFiles.write(SampleFiles.csv(2), "Work/while-closed.csv", in: desk.vault.root)
        desk.model.filesChanged(["Work/while-closed.csv"]) // dropped: the window is closed
        #expect(desk.item("Work/while-closed.csv") == nil)
        desk.model.windowShown()
        try await desk.until("listed") { desk.item("Work/while-closed.csv") != nil }
    }

    @Test func aNoticeForSomewhereElseStillLooksAtTheOpenFile() async throws {
        let desk = try desk()
        defer { desk.end() }
        try await desk.showAll()
        try await desk.open("Work/a.csv")
        try await desk.until("listening") { desk.model.file.isListening }
        // Moved with no notice that names it: only a look can find it.
        try FileManager.default.createDirectory(at: desk.url("Moved"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: desk.url("Work/a.csv"), to: desk.url("Moved/a.csv"))
        desk.model.filesChanged(["Unrelated/x.txt"])
        try await desk.until("followed") { desk.model.selection == .file("Moved/a.csv") }
    }

    @Test func aNoticeThatNamesNothingFollowsTwoMovesInARow() async throws {
        // A dropped or merged notice reaches the Library as no paths at all.
        // Moved, the open file is looked for again at the next notice even
        // when the person's choice stays where it is.
        let desk = try desk()
        defer { desk.end() }
        try await desk.showAll()
        try await desk.open("Work/a.csv")
        var moves: [String] = []
        desk.model.file.onMoved = { moves.append($0) }
        try FileManager.default.createDirectory(at: desk.url("Moved"), withIntermediateDirectories: true)
        // No wait for the watch: no notice will come for a move before it.
        try FileManager.default.moveItem(at: desk.url("Work/a.csv"), to: desk.url("Moved/a.csv"))
        desk.model.filesChanged([])
        try await desk.until("the first move") { moves == ["Moved/a.csv"] }
        try FileManager.default.moveItem(at: desk.url("Moved/a.csv"), to: desk.url("Moved/b.csv"))
        desk.model.filesChanged([])
        try await desk.until("the second move") { moves == ["Moved/a.csv", "Moved/b.csv"] }
    }

    // MARK: - The sources

    @Test func theSourcesAreAListTheArrowKeysAndVoiceOverCanUse() async throws {
        let desk = try desk()
        defer { desk.end() }
        try await desk.showAll()
        try await desk.until("the list") { !desk.views(NSTableView.self).isEmpty }
        let tables = desk.views(NSTableView.self)
        let sources = try #require(tables.first { $0.accessibilityIdentifier() == "library.sources" || $0.enclosingScrollView?.superview?.accessibilityIdentifier() == "library.sources" } ?? tables.first)
        #expect(sources.numberOfRows >= 4)
        var chosen: Set<LibrarySource> = []
        // SwiftUI hears of a choice a moment later, on a busy Mac much later:
        // go through the rows again until both have been.
        let end = ContinuousClock.now + .seconds(300)
        repeat {
            for row in 0..<sources.numberOfRows {
                sources.selectRowIndexes([row], byExtendingSelection: false)
                try await Task.sleep(for: .milliseconds(500))
                if let source = desk.model.source { chosen.insert(source) }
            }
        } while !chosen.isSuperset(of: [.pad(.scratch), .pad(.clipboard)]) && ContinuousClock.now < end
        #expect(chosen.contains(.pad(.scratch)) && chosen.contains(.pad(.clipboard)))
    }

    // MARK: - Board 10, SQLite

    /// The Library showing a database, as board 10 draws it: the name in the
    /// title row and the three tiles.
    @Test(.enabled(if: boardPicturesEnabled)) func board10Sqlite() async throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer { ContextSettings.shared.fontSize = saved.0; ContextSettings.shared.colorTheme = saved.1; ContextTheme.themeChanged() }
        ContextSettings.shared.fontSize = 18
        ContextSettings.shared.colorTheme = .navy
        ContextTheme.themeChanged()
        let sql = """
        CREATE TABLE hosts(name TEXT, address TEXT, system TEXT, open_ports INTEGER, last_seen TEXT);
        INSERT INTO hosts VALUES('lk-dc-01','10.20.0.10','Windows Server 2019',18,'Dec 24'),('lk-files-02','10.20.0.31','Windows Server 2016',14,'Dec 24'),('lk-print-01','10.20.4.8','Windows 10',9,'Dec 23');
        CREATE TABLE ports(host TEXT, port INTEGER); CREATE TABLE scans(at TEXT);
        """
        let desk = try FileDesk { root in try SampleFiles.database("hosts.sqlite", in: root, sql) }
        defer { desk.end() }
        var frame = desk.window.frame
        frame.origin = NSPoint(x: 80, y: 80)
        desk.window.setFrame(frame, display: true)
        try await desk.open("hosts.sqlite")
        desk.model.pointer(CGPoint(x: 600, y: 10))
        try await Task.sleep(for: .seconds(1))
        let url = try boardPicture(desk.window, 10)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    /// For looking at: the sources and the list beside a file.
    @Test(.enabled(if: boardPicturesEnabled)) func librarySourcesLook() async throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer { ContextSettings.shared.fontSize = saved.0; ContextSettings.shared.colorTheme = saved.1; ContextTheme.themeChanged() }
        ContextSettings.shared.fontSize = 18
        ContextSettings.shared.colorTheme = .navy
        ContextTheme.themeChanged()
        let desk = try FileDesk { root in
            try SampleFiles.write(SampleFiles.csv(5), "Work/hosts.csv", in: root)
            try SampleFiles.write(SampleFiles.pdf(), "Work/Scope.pdf", in: root)
            try SampleFiles.write(Data("Larkspur kickoff".utf8), "Work/Kickoff.md", in: root)
        }
        defer { desk.end() }
        var frame = desk.window.frame
        frame.origin = NSPoint(x: 80, y: 80)
        desk.window.setFrame(frame, display: true)
        try await desk.showAll()
        try await desk.open("Work/Scope.pdf")
        desk.model.reveal.showAll()
        try await Task.sleep(for: .seconds(1))
        try boardPicture(desk.window, 98)
    }
}
