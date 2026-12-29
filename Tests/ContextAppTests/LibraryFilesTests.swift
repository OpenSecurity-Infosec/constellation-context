import AppKit
@testable import ContextApp
import ContextDocuments
import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import QuickLookUI
import SwiftUI
import Testing

/// The real Library on a temp vault with files in it, in a window outside the
/// screen.
@MainActor
final class FileDesk {
    let vault: BaseVault
    let workspace: Workspace
    let model: LibraryModel
    let window: NSWindow
    var revealed: [URL] = []
    var openedInApp: [URL] = []
    /// What the person says about a board that can't be saved.
    var answer: () -> BoardAnswer = { .discard }

    /// `prepare` fills the vault before the Library looks at it.
    init(own: OwnDatabases = OwnDatabases(files: []), _ prepare: (URL) throws -> Void = { _ in }) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-files-\(UUID().uuidString)", isDirectory: true)
        vault = BaseVault(root: root)
        workspace = Workspace(vault: vault)
        try prepare(vault.root)
        let registry = LinkedVaultRegistry(fileURL: vault.state.appendingPathComponent("vaults.json"))
        model = LibraryModel(workspace: { [workspace] in workspace }, registry: registry, own: own)
        window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 1100, height: 680),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: LibraryView(model: model))
        model.editor.window = window
        window.orderBack(nil)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("library-files-\(UUID().uuidString)"))
        model.file.pasteboard = { pasteboard }
        model.askAboutBoard = { [weak self] _ in self?.answer() ?? .discard }
        model.file.reveal = { [weak self] in self?.revealed.append($0) }
        model.file.openInApp = { [weak self] file, _ in self?.openedInApp.append(file) }
    }

    func end() {
        model.windowClosed()
        window.orderOut(nil)
        window.contentView = nil
        try? FileManager.default.removeItem(at: vault.root)
    }

    func url(_ path: String) -> URL { vault.url(forRelativePath: path) }

    func until(_ what: String, _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(600)
        while ContinuousClock.now < end {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Waited too long: \(what)")
        throw CancellationError()
    }

    func showAll() async throws {
        model.source = .linked(Workspace.baseSourceID)
        model.reveal.showAll()
        try await until("the list") { !model.listing.files.isEmpty && model.items.contains { $0.kind != nil } }
    }

    /// What the header shows for the open file, and what VoiceOver says.
    var title: (shown: String, spoken: String) {
        LibraryHeader.name(ofFile: model.file.name, kind: model.file.kind, listed: model.listedFile)
    }

    func item(_ path: String) -> ContextApp.LibraryItem? { model.items.first { $0.id.filePath == path } }

    /// Opens it and waits for its pane or sentence.
    func open(_ path: String) async throws {
        model.selection = .file(path)
        try await until(path) { model.file.pane != nil || model.file.message != nil }
    }

    func views<V: NSView>(_ type: V.Type) -> [V] {
        func all(_ view: NSView) -> [V] { ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        return window.contentView.map(all) ?? []
    }

    /// The table pane's grid. The Library's own lists have one column.
    var grid: NSTableView? { views(NSTableView.self).first { $0.allowsMultipleSelection } }

    /// Open handles on files in this vault.
    var handles: Int {
        (0..<getdtablesize()).count { descriptor in
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(descriptor, F_GETPATH, &path) == 0 else { return false }
            let text = path.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } ?? "" }
            return text.contains(vault.root.lastPathComponent + "/")
        }
    }

    /// Bytes, dates and permissions of every file outside `.context`.
    func originals(_ paths: [String]) throws -> [String: String] {
        try Dictionary(uniqueKeysWithValues: paths.map { path in
            var info = stat()
            #expect(lstat(url(path).path, &info) == 0)
            let hash = try Data(contentsOf: url(path)).hashValue
            return (path, "\(hash) \(info.st_size) \(info.st_mtimespec) \(info.st_mode) \(info.st_ino)")
        })
    }
}

/// Made-up files.
enum SampleFiles {
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==") ?? Data()
    static let board = Data(#"{"type":"excalidraw","version":2,"elements":[],"appState":{},"files":{}}"#.utf8)
    static let boardNote = Data("---\nexcalidraw-plugin: parsed\n---\n# Text Elements\nVPN\n".utf8)
    static func csv(_ rows: Int) -> Data {
        Data(("name,address,open ports\n" + (0..<rows).map { "lk-\($0),10.9.0.\($0 % 250),\($0 % 20)" }.joined(separator: "\n") + "\n").utf8)
    }

    static func write(_ data: Data, _ path: String, in root: URL) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    static func run(_ program: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        done.wait()
        #expect(process.terminationStatus == 0)
    }

    static func database(_ path: String, in root: URL, _ sql: String = "CREATE TABLE hosts(name TEXT, ports INTEGER); INSERT INTO hosts VALUES('lk-dc-01',18),('lk-print-01',4);") throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try run("/usr/bin/sqlite3", ["-batch", "-init", "/dev/null", url.path, sql])
    }

    /// A Word file made by the Mac's own converter.
    static func word(_ path: String, in root: URL) throws {
        let page = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-word-\(UUID().uuidString).html")
        defer { try? FileManager.default.removeItem(at: page) }
        try Data("<h1>Statement of work</h1><p>Larkspur will provide one jump box and two standard user accounts.</p><h2>Hours</h2><p>Testing takes place between 8 PM and 6 AM.</p>".utf8).write(to: page)
        try run("/usr/bin/textutil", ["-convert", "docx", "-output", root.appendingPathComponent(path).path, page.path])
    }

    static func pdf() -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        context.beginPDFPage(nil)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: 40, y: 330)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Statement of work", attributes: [.font: NSFont.systemFont(ofSize: 20)])), context)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    static func drawing() -> Data {
        let image = NSImage(size: NSSize(width: 640, height: 400), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            ("Connect through the jump host" as NSString).draw(at: NSPoint(x: 60, y: 200), withAttributes: [.font: NSFont.systemFont(ofSize: 32), .foregroundColor: NSColor.black])
            return true
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return png }
        return bitmap.representation(using: .png, properties: [:]) ?? png
    }

    static let everyKind = [
        "Work/hosts.csv", "Work/hosts.sqlite", "Work/Statement.docx", "Work/Scope.pdf", "Work/Portal.png",
        "Work/Network.excalidraw", "Work/Plan.excalidraw.md", "Work/notes.bin", "Work/run.command", "Work/log.txt",
    ]

    static func writeEveryKind(in root: URL) throws {
        try write(csv(40), "Work/hosts.csv", in: root)
        try database("Work/hosts.sqlite", in: root)
        try word("Work/Statement.docx", in: root)
        try write(pdf(), "Work/Scope.pdf", in: root)
        try write(png, "Work/Portal.png", in: root)
        try write(board, "Work/Network.excalidraw", in: root)
        try write(boardNote, "Work/Plan.excalidraw.md", in: root)
        try write(Data([0, 1, 2, 3, 255]), "Work/notes.bin", in: root)
        try write(Data("#!/bin/sh\necho hi\n".utf8), "Work/run.command", in: root)
        try write(Data("just text\n".utf8), "Work/log.txt", in: root)
    }
}

@MainActor
@Suite(.serialized) struct LibraryFilesTests {
    func pumpRunLoop(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    // MARK: - The title

    @Test func theTitleOfABoardHasNoEndingAndTheOthersKeepTheirs() {
        #expect(LibraryHeader.name(ofFile: "Larkspur network.excalidraw", kind: .board) == ("Larkspur network", "Board Larkspur network"))
        #expect(LibraryHeader.name(ofFile: "Plan.excalidraw.md", kind: .board) == ("Plan", "Board Plan"))
        for file in ["Statement of work.pdf", "check-hosts.ts", "hosts.sqlite", "hosts.csv", "VPN portal.png"] {
            #expect(LibraryHeader.name(ofFile: file, kind: .other) == (file, "File \(file)"))
        }
        // The rest of the name is still shown for what it is.
        #expect(LibraryHeader.name(ofFile: "a\nb.excalidraw", kind: .board).shown == "a b")
    }

    /// What the file is counts, not what it is called, in the header as in the list.
    @Test func aFileThatIsOnlyCalledABoardKeepsItsEnding() async throws {
        let desk = try FileDesk { root in
            try SampleFiles.write(Data([0, 1, 2, 3, 255]), "Work/x.excalidraw", in: root)
            try SampleFiles.write(SampleFiles.board, "Work/y.excalidraw", in: root)
        }
        defer { desk.end() }
        try await desk.showAll()
        for (path, title, spoken) in [("Work/x.excalidraw", "x.excalidraw", "File x.excalidraw"), ("Work/y.excalidraw", "y", "Board y")] {
            #expect(desk.item(path)?.title == title)
            desk.model.selection = .file(path)
            try await desk.until(path) { desk.model.file.kind != nil || desk.model.file.message != nil }
            #expect(desk.title == (title, spoken))
        }
        // The header by itself, before the list is there.
        #expect(LibraryHeader.name(ofFile: "x.excalidraw", kind: .other) == ("x.excalidraw", "File x.excalidraw"))
        #expect(LibraryHeader.name(ofFile: "y.excalidraw", kind: nil) == ("y", "Board y"))
    }

    /// A drawing kept in both of Obsidian's forms: nobody could tell the two
    /// apart without their endings.
    @Test func twoBoardsOfOneNameInAFolderShowTheirWholeNames() async throws {
        let desk = try FileDesk { root in
            for path in ["Work/Plan.excalidraw", "Work/Net.excalidraw", "Other/Plan.excalidraw", "Plan.excalidraw"] {
                try SampleFiles.write(SampleFiles.board, path, in: root)
            }
            try SampleFiles.write(SampleFiles.boardNote, "Work/Plan.excalidraw.md", in: root)
            // What Context keeps about a board is no other board.
            try SampleFiles.write(Data("---\nsource: Net.excalidraw\nsource_hash: \(String(repeating: "a", count: 64))\n---\nMine.\n".utf8), "Work/Net.excalidraw.md", in: root)
        }
        defer { desk.end() }
        try await desk.showAll()
        for (path, title) in [
            ("Work/Plan.excalidraw", "Plan.excalidraw"), ("Work/Plan.excalidraw.md", "Plan.excalidraw.md"),
            ("Work/Net.excalidraw", "Net"), ("Other/Plan.excalidraw", "Plan"), ("Plan.excalidraw", "Plan"),
        ] {
            #expect(desk.item(path)?.title == title, "\(path)")
            #expect(desk.item(path)?.spokenFile?.hasPrefix(title + ", Board, ") == true, "\(path)")
            try await desk.open(path)
            #expect(desk.title == (title, "Board " + title), "\(path)")
        }
        // With one of them gone the other is alone, and its name short again.
        desk.model.selection = nil
        try FileManager.default.removeItem(at: desk.url("Work/Plan.excalidraw.md"))
        desk.model.reloadSources()
        try await desk.until("the new list") { desk.item("Work/Plan.excalidraw.md") == nil }
        #expect(desk.item("Work/Plan.excalidraw")?.title == "Plan")
    }

    // MARK: - The list

    @Test func listsFilesThatAreNotNotes() async throws {
        let desk = try FileDesk { root in
            try SampleFiles.writeEveryKind(in: root)
            let companion = "---\nsource: Scope.pdf\nsource_hash: \(String(repeating: "a", count: 64))\nleave_out:\n  - \"p1#1\"\n---\nMine.\n"
            for (path, text) in [
                ("Work/A note.md", "A note\nhello"), ("Work/Scope.pdf.md", companion),
                (".obsidian/app.json", "{}"), (".trash/old.csv", "a,b"), (".context/x.csv", "a,b"), ("Work/.hidden.csv", "a,b"),
                ("Work/hosts.sqlite-wal", ""), ("Projects/Larkspur/project.json", "{}"), ("Projects/Larkspur/docs/spec.yaml", "a: 1"),
                ("Projects/Larkspur/docs/brief.md", "Brief\nx"), ("Tool.app/Contents/Info.plist", "x"),
            ] { try SampleFiles.write(Data(text.utf8), path, in: root) }
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Work/link.csv"), withDestinationURL: root.appendingPathComponent("Work/hosts.csv"))
        }
        defer { desk.end() }
        try await desk.showAll()
        try await desk.until("notes") { desk.model.items.contains { $0.title == "A note" } }
        #expect(Set(desk.model.items.compactMap(\.id.filePath)) == Set(SampleFiles.everyKind))
        let kinds = Dictionary(uniqueKeysWithValues: desk.model.items.compactMap { item in item.id.filePath.map { ($0, item.kind) } })
        #expect(kinds["Work/hosts.csv"] == .table && kinds["Work/hosts.sqlite"] == .table && kinds["Work/Statement.docx"] == .word)
        #expect(kinds["Work/Scope.pdf"] == .pdf && kinds["Work/Portal.png"] == .image && kinds["Work/notes.bin"] == .other)
        #expect(kinds["Work/Network.excalidraw"] == .board && kinds["Work/Plan.excalidraw.md"] == .board)
        #expect(kinds["Work/run.command"] == .code && kinds["Work/log.txt"] == .text)
        // Each thing once, the companion never.
        #expect(!desk.model.items.contains { $0.title.contains("Scope.pdf.") || $0.id == .linked(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: "Work/Scope.pdf.md")) })
        #expect(Set(desk.model.items.map(\.id)).count == desk.model.items.count)
        #expect(desk.model.folders[Workspace.baseSourceID]?.contains("Work") == true)
        #expect(desk.item("Work/hosts.csv")?.spokenFile?.hasPrefix("hosts.csv, Table, ") == true)
        // A board goes without its ending; the others keep theirs.
        #expect(desk.item("Work/Network.excalidraw")?.title == "Network" && desk.item("Work/Plan.excalidraw.md")?.title == "Plan")
        #expect(desk.item("Work/Network.excalidraw")?.spokenFile?.hasPrefix("Network, Board, ") == true)
        #expect(desk.item("Work/Scope.pdf")?.title == "Scope.pdf" && desk.item("Work/hosts.sqlite")?.title == "hosts.sqlite")

        // A project's text files still open as its documents.
        desk.model.source = .pad(.project("Larkspur"))
        #expect(Set(desk.model.items.map(\.id)) == [.doc(project: "Larkspur", fileName: "spec.yaml"), .doc(project: "Larkspur", fileName: "brief.md")])
        desk.model.source = .linkedFolder(Workspace.baseSourceID, "Projects")
        #expect(desk.model.items.allSatisfy { $0.id.filePath == nil })
        desk.model.query = "HOSTS"
        try await desk.until("search") { desk.model.items.compactMap(\.id.filePath).count == 2 }
    }

    @Test func daysReadAsOnTheScreens() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 12)))
        func day(_ days: Int) -> String { VaultFileItem.day(now.addingTimeInterval(-86_400 * Double(days)), now: now, calendar: calendar) }
        #expect(day(1) == "Yesterday")
        #expect(day(3) == now.addingTimeInterval(-86_400 * 3).formatted(.dateTime.weekday(.wide)))
        #expect(day(0).contains("12") && !day(400).isEmpty && day(20) != day(400))
    }

    @Test func aSecondLookOpensOnlyWhatChanged() async throws {
        let desk = try FileDesk { root in for n in 0..<20 { try SampleFiles.write(SampleFiles.csv(2), "f\(n).csv", in: root) } }
        defer { desk.end() }
        let lister = VaultFileLister(own: OwnDatabases(files: []))
        #expect(try await lister.list(desk.vault.root)?.files.count == 20)
        let first = await lister.opened
        #expect(try await lister.list(desk.vault.root)?.files.count == 20)
        #expect(await lister.opened == first)
        try SampleFiles.write(SampleFiles.png, "f3.csv", in: desk.vault.root)
        #expect(try await lister.list(desk.vault.root)?.file("f3.csv")?.kind == .image)
        #expect(await lister.opened == first + 1)
        #expect(try await lister.list(desk.vault.root.appendingPathComponent("gone")) == nil)
    }

    /// Closing any handle would drop SQLite's locks, so they aren't opened.
    @Test func contextsOwnDatabasesAreNeverOpened() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-own-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try SampleFiles.database("index.sqlite", in: root)
        let own = OwnDatabases(files: [root.appendingPathComponent("index.sqlite")])
        // Under another name, too.
        let desk = try FileDesk(own: own) { vault in
            try SampleFiles.write(SampleFiles.csv(1), "a.csv", in: vault)
            try FileManager.default.linkItem(at: root.appendingPathComponent("index.sqlite"), to: vault.appendingPathComponent("copy.db"))
        }
        defer { desk.end() }
        try await desk.showAll()
        #expect(desk.model.items.compactMap(\.id.filePath) == ["a.csv"])
        try await desk.open("copy.db")
        #expect(desk.model.file.pane == nil && desk.model.file.message?.contains("own databases") == true)
        #expect(try await VaultFileLister(own: own).list(root)?.files.isEmpty == true)
    }

    // MARK: - Opening

    @Test func everyKindOpensAndNoOriginalChanges() async throws {
        let desk = try FileDesk(SampleFiles.writeEveryKind)
        defer { desk.end() }
        let before = try desk.originals(SampleFiles.everyKind)
        try await desk.showAll()
        for path in SampleFiles.everyKind {
            try await desk.open(path)
            #expect(desk.model.file.message == nil, "\(path)")
            switch desk.item(path)?.kind {
            case .table: try await desk.until("rows of \(path)") { desk.grid.map { $0.numberOfRows > 0 && $0.numberOfColumns > 1 } ?? false }
            case .word: try await desk.until(path) { desk.views(QLPreviewView.self).contains { ($0.previewItem as? NSURL)?.lastPathComponent == desk.url(path).lastPathComponent } }
            default: break
            }
        }
        // Reveal and rename never offer to change a file.
        #expect(!desk.model.canRename && !desk.model.canDelete)
        #expect(desk.model.selectedFile == desk.url(SampleFiles.everyKind.last ?? ""))
        desk.model.addToProject("Larkspur")
        desk.model.selection = nil
        #expect(try desk.originals(SampleFiles.everyKind) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: desk.url("Work").path).count == SampleFiles.everyKind.count)
    }

    /// A script would run in the app that opens it.
    @Test func onlyFilesThatAreShownOpenInAnApp() async throws {
        let finder = FileFinder(own: OwnDatabases(files: []))
        let desk = try FileDesk { root in
            try SampleFiles.writeEveryKind(in: root)
            for name in ["a.html", "a.webloc", "a.terminal", "a.inetloc", "a.sh", "a.jar", "a.pkg", "a"] {
                try SampleFiles.write(Data("x".utf8), "Work/" + name, in: root)
            }
            // A web page under a picture's bytes, and a script under a picture's name.
            try SampleFiles.write(SampleFiles.png, "Work/b.html", in: root)
            try SampleFiles.write(Data("#!/bin/sh\n".utf8), "Work/b.png", in: root)
            // Text under a playable or office name, and a program under one:
            // the extension says "shown", the bytes say otherwise.
            for name in ["c.mp3", "c.mp4", "c.mov", "c.xlsx", "c.xlsm", "c.pptm", "c.docm"] {
                try SampleFiles.write(Data("not media, not a workbook\n".utf8), "Work/" + name, in: root)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("Work/" + name).path)
            }
            let program = try Data(contentsOf: URL(fileURLWithPath: "/bin/ls"))
            for name in ["d.mp4", "d.mov", "d.mp3"] {
                try SampleFiles.write(program, "Work/" + name, in: root)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("Work/" + name).path)
            }
        }
        defer { desk.end() }
        for name in ["run.command", "a.html", "a.webloc", "a.terminal", "a.inetloc", "a.sh", "a.jar", "a.pkg", "a", "b.png", "notes.bin",
                     "c.mp3", "c.mp4", "c.mov", "c.xlsx", "c.xlsm", "c.pptm", "c.docm", "d.mp4", "d.mov", "d.mp3"] {
            let found = try await finder.find(desk.url("Work/" + name)) {}
            #expect(found.app == nil && found.outsideTitle == "Reveal in Finder", "\(name)")
        }
        // The helper goes by the bytes, so that picture is shown, but no app gets it.
        let page = try await finder.find(desk.url("Work/b.html")) {}
        #expect(page.format == .png && page.app == nil)
        guard case .pdf(_, let sizes) = try await finder.find(desk.url("Work/Scope.pdf"), onChange: {}).content else {
            Issue.record("no pages")
            return
        }
        #expect(sizes == [CGSize(width: 300, height: 400)])
    }

    @Test func aDamagedDatabaseSaysSo() async throws {
        let desk = try FileDesk { root in
            try SampleFiles.write(Data("SQLite format 3\0".utf8) + Data(repeating: 0xA5, count: 9000), "bad.sqlite", in: root)
        }
        defer { desk.end() }
        try await desk.open("bad.sqlite")
        #expect(desk.model.file.pane != nil)
        try await desk.until("closed again") { desk.handles <= 1 } // the watch
        desk.model.selection = nil
        try await desk.until("no handle") { desk.handles == 0 }
    }

    // MARK: - Switching

    @Test func fiftyFilesInARowLeaveNothingOpen() async throws {
        let desk = try FileDesk { root in
            for n in 0..<50 {
                switch n % 4 {
                case 0: try SampleFiles.write(SampleFiles.csv(500), "f\(n).csv", in: root)
                case 1: try SampleFiles.database("f\(n).sqlite", in: root)
                case 2: try SampleFiles.write(SampleFiles.pdf(), "f\(n).pdf", in: root)
                default: try SampleFiles.write(Data([0, 1, 2]), "f\(n).bin", in: root)
                }
            }
        }
        defer { desk.end() }
        try await desk.showAll()
        let paths = desk.model.listing.files.map(\.path)
        #expect(paths.count == 50)
        for round in 0..<3 {
            for path in paths {
                desk.model.selection = .file(path)
                // At once, a moment later, and once it is shown.
                if round == 1 { try await Task.sleep(for: .milliseconds(15)) }
                if round == 2 { try await desk.until(path) { desk.model.file.pane != nil } }
            }
        }
        #expect(desk.model.file.name == (paths.last ?? ""))
        desk.model.selection = nil
        try await desk.until("no handle") { desk.handles == 0 }
        #expect(desk.model.file.pane == nil)
    }

    @Test func typingSurvivesTheSwitchToAFile() async throws {
        let desk = try FileDesk { try SampleFiles.write(SampleFiles.csv(5), "a.csv", in: $0) }
        defer { desk.end() }
        guard case .note(let id) = try desk.workspace.apply(.createNote(.scratch, text: "One")) else { return }
        desk.model.selection = .note(.scratch, id)
        desk.model.textChanged("One and more")
        try await desk.open("a.csv")
        let url = try #require(desk.workspace.store(for: .scratch).fileURL(id: id))
        #expect(try String(contentsOf: url, encoding: .utf8) == "One and more")
        desk.model.selection = .note(.scratch, id)
        #expect(desk.model.text == "One and more")
        #expect(!desk.model.file.isOpen)
        try await desk.until("no handle") { desk.handles == 0 }

        try await desk.open("a.csv")
        desk.model.windowClosed()
        try await desk.until("no handle") { desk.handles == 0 }
        desk.model.windowShown()
        try await desk.until("open again") { desk.model.file.pane != nil }
        desk.model.vaultSwitched()
        #expect(!desk.model.file.isOpen && desk.model.selection == nil)
    }

    // MARK: - Changes from outside

    @Test func aRenamedFileIsFollowed() async throws {
        let desk = try FileDesk { try SampleFiles.write(SampleFiles.csv(5), "Work/a.csv", in: $0) }
        defer { desk.end() }
        try await desk.showAll()
        try await desk.open("Work/a.csv")
        try FileManager.default.createDirectory(at: desk.url("Other"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: desk.url("Work/a.csv"), to: desk.url("Other/b.csv"))
        try await desk.until("followed") { desk.model.selection == .file("Other/b.csv") && desk.model.file.pane != nil }
        try await desk.until("listed") { desk.item("Other/b.csv") != nil && desk.item("Work/a.csv") == nil }
        #expect(desk.model.file.name == "b.csv")
    }

    /// A board is never opened as text, and a file with a note's name is one.
    @Test func boardsAndNotesAreToldApart() async throws {
        let desk = try FileDesk { root in
            try SampleFiles.write(SampleFiles.boardNote, "Scratch/Plan.excalidraw.md", in: root)
            try SampleFiles.write(Data("Hello\nthere".utf8), "Work/a.txt", in: root)
        }
        defer { desk.end() }
        // Opened before the files are known.
        desk.model.selection = .linked(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: "Scratch/Plan.excalidraw.md"))
        desk.model.editing = true
        try await desk.until("a board") { desk.model.selection == .file("Scratch/Plan.excalidraw.md") && desk.model.file.pane != nil }
        #expect(desk.model.editor.note == nil && desk.views(ContextTextView.self).isEmpty)
        #expect(desk.model.items.map(\.id) == [.file("Scratch/Plan.excalidraw.md")])
        #expect(try Data(contentsOf: desk.url("Scratch/Plan.excalidraw.md")) == SampleFiles.boardNote)

        try await desk.open("Work/a.txt")
        try FileManager.default.moveItem(at: desk.url("Work/a.txt"), to: desk.url("Work/a.md"))
        try await desk.until("a note") { desk.model.selection == .linked(VaultNoteRef(vaultID: Workspace.baseSourceID, noteID: "Work/a.md")) }
        #expect(desk.model.text == "Hello\nthere" && !desk.model.file.isOpen)
    }

    @Test func aDeletedFileSaysSoAndComesBack() async throws {
        let desk = try FileDesk { try SampleFiles.write(SampleFiles.csv(5), "a.csv", in: $0) }
        defer { desk.end() }
        try await desk.showAll()
        try await desk.open("a.csv")
        // As the Finder does it: into a trash outside what the vault shows.
        try FileManager.default.moveItem(at: desk.url("a.csv"), to: desk.url(".trash/a.csv"))
        try await desk.until("said") { desk.model.file.message == "This file was deleted or moved out of your vault." }
        #expect(desk.model.file.pane == nil)
        try await desk.until("not listed") { desk.item("a.csv") == nil }
        try await desk.until("no handle") { desk.handles == 0 }
        try FileManager.default.moveItem(at: desk.url(".trash/a.csv"), to: desk.url("a.csv"))
        desk.model.cameForward()
        try await desk.until("back") { desk.model.file.pane != nil && desk.item("a.csv") != nil }
    }

    @Test(arguments: [true, false]) func aChangedTableIsReadAgain(inPlace: Bool) async throws {
        let desk = try FileDesk { try SampleFiles.write(SampleFiles.csv(5), "a.csv", in: $0) }
        defer { desk.end() }
        try await desk.open("a.csv")
        try await desk.until("five rows") { desk.grid?.numberOfRows == 5 }
        let pane = desk.model.file.shown
        if inPlace {
            let handle = try FileHandle(forWritingTo: desk.url("a.csv"))
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("lk-new,10.9.9.9,3\nlk-newer,10.9.9.8,4\n".utf8))
            try handle.close()
        } else {
            try SampleFiles.csv(7).write(to: desk.url("a.csv"), options: .atomic)
        }
        try await desk.until("seven rows") { desk.grid?.numberOfRows == 7 }
        #expect(desk.model.file.shown == pane)
        // Now something else under the same name.
        try Data([0, 1, 2, 3]).write(to: desk.url("a.csv"), options: .atomic)
        try await desk.until("another pane") { desk.model.file.shown > pane && desk.grid == nil }
    }

    /// Another program writes to the log first, not to the database.
    @Test func aDatabaseInUseIsReadAgain() async throws {
        let desk = try FileDesk { root in
            try SampleFiles.database("a.sqlite", in: root, "PRAGMA journal_mode=WAL; CREATE TABLE t(a,b); INSERT INTO t VALUES(1,2);")
        }
        defer { desk.end() }
        let other = Process()
        let input = Pipe()
        other.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        other.arguments = ["-batch", "-init", "/dev/null", desk.url("a.sqlite").path]
        other.standardInput = input
        other.standardOutput = FileHandle.nullDevice
        try other.run()
        defer { try? input.fileHandleForWriting.close() }
        input.fileHandleForWriting.write(Data("PRAGMA wal_autocheckpoint=0; INSERT INTO t VALUES(3,4);\n".utf8))
        try await desk.until("a log") { FileVersion(at: desk.url("a.sqlite-wal").path).map { $0.size > 0 } ?? false }
        try await desk.open("a.sqlite")
        try await desk.until("two rows") { desk.grid?.numberOfRows == 2 }
        input.fileHandleForWriting.write(Data("INSERT INTO t VALUES(5,6);\n".utf8))
        try await desk.until("three rows") { desk.grid?.numberOfRows == 3 }
    }

    // MARK: - Keys

    @Test func theListAndTheGridWorkFromTheKeyboard() async throws {
        let desk = try FileDesk { root in
            for n in 0..<9 { try SampleFiles.write(SampleFiles.csv(5), "f\(n).csv", in: root) }
        }
        defer { desk.end() }
        try await desk.showAll()
        let first = try #require(desk.model.items.first?.id)
        desk.model.selection = first
        try await desk.until("the grid") { desk.grid?.numberOfRows == 5 }
        let list = try #require(desk.views(NSTableView.self).first { $0.numberOfRows == desk.model.items.count && $0 !== desk.grid })
        #expect(desk.window.makeFirstResponder(list))
        func press(_ code: UInt16, _ character: Int) throws {
            let text = String(UnicodeScalar(UInt32(character)).map(Character.init) ?? " ")
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0, windowNumber: desk.window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            desk.window.sendEvent(event)
        }
        try #require(desk.model.items.count > 2)
        try press(125, NSDownArrowFunctionKey)
        try await desk.until("the next file") { desk.model.selection == desk.model.items.dropFirst().first?.id }
        // The list keeps the keyboard, so another press goes on.
        #expect(desk.window.firstResponder === list)
        try press(125, NSDownArrowFunctionKey)
        try await desk.until("the one after") { desk.model.selection == desk.model.items.dropFirst(2).first?.id }
        try await desk.until("its rows") { desk.grid?.numberOfRows == 5 }
        let grid = try #require(desk.grid)
        #expect(grid.acceptsFirstResponder && desk.window.makeFirstResponder(grid))
        try press(125, NSDownArrowFunctionKey)
        #expect(grid.selectedRow >= 0)
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            #expect(desk.window.standardWindowButton(button)?.isHidden == false)
        }
    }

    /// The PDF pane takes the keyboard when it appears.
    @Test func aPDFLeavesTheKeysToTheList() async throws {
        let desk = try FileDesk { root in for n in 0..<9 { try SampleFiles.write(SampleFiles.pdf(), "f\(n).pdf", in: root) } }
        defer { desk.end() }
        desk.window.makeKey()
        try await desk.showAll()
        try await desk.until("the list") { desk.views(NSTableView.self).contains { $0.numberOfRows == 9 } }
        let list = try #require(desk.views(NSTableView.self).first { $0.numberOfRows == 9 })
        #expect(desk.window.makeFirstResponder(list))
        for index in 0..<3 {
            desk.model.selection = desk.model.items[index].id
            try await desk.until("a page") { desk.model.file.pane != nil }
            // The pane takes them for a moment and the list gets them back.
            try await Task.sleep(for: .seconds(1))
            try await desk.until("the list has the keys") { desk.window.firstResponder === list }
        }
    }

    /// However late the pane takes the keyboard, and only when it wasn't the person.
    @Test func theListGetsTheKeysBackWhateverTime() async throws {
        // An empty table refuses the keyboard.
        final class List: NSTableView { override var acceptsFirstResponder: Bool { true } }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let list = List(frame: NSRect(x: 0, y: 0, width: 100, height: 200)), field = NSTextView(frame: NSRect(x: 100, y: 0, width: 100, height: 200))
        let scroll = NSScrollView(frame: list.frame)
        scroll.documentView = list
        for view in [scroll, field] { window.contentView?.addSubview(view) }
        window.makeFirstResponder(field)
        #expect(KeyKeeper(window: window) == nil)
        window.makeFirstResponder(list)
        let keeper = try #require(KeyKeeper(window: window))
        try await Task.sleep(for: .milliseconds(1_500))
        window.makeFirstResponder(field)
        for _ in 0..<3_000 where window.firstResponder !== list { try await Task.sleep(for: .milliseconds(10)) }
        #expect(window.firstResponder === list)
        // Once only.
        window.makeFirstResponder(field)
        try await Task.sleep(for: .milliseconds(100))
        #expect(window.firstResponder === field)

        let now = ProcessInfo.processInfo.systemUptime
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], at time: TimeInterval = now) -> NSEvent? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: time, windowNumber: window.windowNumber,
                             context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: code)
        }
        func click(_ x: Double) -> NSEvent? {
            NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: x, y: 50), modifierFlags: [], timestamp: now, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        #expect(keeper.isByHand(key(48), list) && keeper.isByHand(key(3, .command), list))
        #expect(!keeper.isByHand(key(125), list) && !keeper.isByHand(key(48, at: 0), list) && !keeper.isByHand(nil, list))
        #expect(keeper.isByHand(click(150), list) && !keeper.isByHand(click(50), list))
        window.close()
    }

    @Test func aDamagedPDFSaysWhy() async throws {
        let desk = try FileDesk { try SampleFiles.write(Data("%PDF-1.7\nnothing more".utf8), "bad.pdf", in: $0) }
        defer { desk.end() }
        let found = try await FileFinder(own: OwnDatabases(files: [])).find(desk.url("bad.pdf")) {}
        #expect(found.problem == VisualDocumentError.damaged.message)
        let without = try await FileFinder(own: OwnDatabases(files: []), helper: ReaderHelper(executable: nil)).find(desk.url("bad.pdf")) {}
        #expect(without.problem == VisualDocumentError.helperMissing.message)
    }

    /// "Not ready" has an error of its own, so this one is about the file.
    @Test func aPictureThatStopsTheReaderSaysSo() async throws {
        let desk = try FileDesk { try SampleFiles.write(SampleFiles.png, "a.png", in: $0) }
        defer { desk.end() }
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("reader-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: script) }
        try Data("#!/bin/sh\necho '{\"problem\":{\"_0\":\"helperFailed\"}}'\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let found = try await FileFinder(own: OwnDatabases(files: []), helper: ReaderHelper(executable: script)).find(desk.url("a.png")) {}
        #expect(found.problem == VisualDocumentError.helperFailed.message)
    }

    /// The first picture after an update can wait for minutes, and that isn't
    /// because of the file.
    @Test func whileItGetsReadyThePersonIsTold() async throws {
        let desk = try FileDesk { try SampleFiles.write(SampleFiles.png, "a.png", in: $0) }
        defer { desk.end() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("helper")
        try Data("""
            #!/bin/sh
            case "$1" in
              prepare) while [ -e "$0" ] && [ ! -e '\(folder.path)/go' ]; do sleep 0.1; done ;;
            esac
            echo '{"problem":{"_0":"visionNotReady"}}'
            """.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let host = FileHost(own: OwnDatabases(files: []), helper: ReaderHelper(executable: script))
        defer { host.close() }
        host.open("a.png", in: desk.workspace)
        try await desk.until("it says so") { host.isSlow && host.isGettingReady }
        #expect(host.slowSentence == "Context is getting ready to read pictures on this Mac. This can take a few minutes.")

        try Data().write(to: folder.appendingPathComponent("go"))
        try await desk.until("an answer") { host.pane != nil }
        #expect(!host.isSlow)
        #expect(VisualDocumentError.visionNotReady.message == "Context is still getting ready to read pictures on this Mac. Try again in a few minutes.")
    }

    @Test func theWarmUpRunsOnceOffTheMainThreadAndCanBeCancelled() async {
        let (calls, call) = AsyncStream.makeStream(of: (isMain: Bool, priority: TaskPriority).self)
        let task = ReaderWarmUp.start(after: .milliseconds(1)) {
            call.yield((pthread_main_np() != 0, Task.currentPriority))
            call.finish()
            throw VisualDocumentError.visionNotReady
        }
        var seen: [(isMain: Bool, priority: TaskPriority)] = []
        for await one in calls { seen.append(one) }
        #expect(seen.count == 1 && seen[0].isMain == false && seen[0].priority <= .utility)
        await task.value

        let stopped = ReaderWarmUp.start(after: .seconds(3_600)) { Issue.record("it was cancelled") }
        stopped.cancel()
        await stopped.value
    }

    /// A file that cannot be read offers a way to try again, in the
    /// accessibility tree with the other outside button.
    @Test func aFileThatCannotBeReadOffersTryAgain() async throws {
        let desk = try FileDesk { try SampleFiles.write(Data("%PDF-1.7\nnothing more".utf8), "bad.pdf", in: $0) }
        defer { desk.end() }
        try await desk.open("bad.pdf")
        _ = NSApp.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer { _ = NSApp.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false)) }
        desk.window.setFrame(NSRect(x: 80, y: 80, width: 900, height: 600), display: true)
        desk.window.makeKeyAndOrderFront(nil)
        for _ in 0..<10 { pumpRunLoop(0.1); await Task.yield() }
        var ids: [String] = []
        var seen = Set<ObjectIdentifier>()
        func axString(_ object: Any, _ name: String) -> String? {
            guard let obj = object as? NSObject else { return nil }
            let sel = NSSelectorFromString(name)
            guard obj.responds(to: sel), let result = obj.perform(sel)?.takeUnretainedValue() else { return nil }
            return result as? String
        }
        func axChildren(_ object: Any) -> [Any] {
            guard let obj = object as? NSObject else { return [] }
            let sel = NSSelectorFromString("accessibilityChildren")
            guard obj.responds(to: sel), let result = obj.perform(sel)?.takeUnretainedValue() else { return [] }
            return (result as? [Any]) ?? []
        }
        func collect(_ object: Any, depth: Int) {
            guard depth < 24, seen.insert(ObjectIdentifier(object as AnyObject)).inserted else { return }
            if let id = axString(object, "accessibilityIdentifier"), !id.isEmpty { ids.append(id) }
            for child in axChildren(object) { collect(child, depth: depth + 1) }
            if let view = object as? NSView { for sub in view.subviews { collect(sub, depth: depth + 1) } }
        }
        if let content = desk.window.contentView { collect(content, depth: 0) }
        #expect(ids.contains("library.file.retry"), "ids: \(ids)")
        #expect(ids.contains("library.file.outside"), "ids: \(ids)")
    }

    // MARK: - Size

    /// The longest the main thread was away while `body` ran.
    func longestPause(_ body: () async throws -> Void) async throws -> Duration {
        var longest = Duration.zero
        var last = ContinuousClock.now
        let timer = Timer(timeInterval: 0.002, repeats: true) { _ in
            MainActor.assumeIsolated {
                let now = ContinuousClock.now
                longest = max(longest, now - last)
                last = now
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        try await body()
        return max(longest, .now - last)
    }

    @Test func tenThousandFiles() async throws {
        let start = ContinuousClock.now
        var ready = start
        let desk = try FileDesk { root in
            for folder in 0..<100 {
                try FileManager.default.createDirectory(at: root.appendingPathComponent("d\(folder)"), withIntermediateDirectories: true)
                for n in 0..<100 { try Data("a,b\n1,2\n".utf8).write(to: root.appendingPathComponent("d\(folder)/f\(n).csv")) }
            }
            ready = .now
        }
        defer { desk.end() }
        let shown = ContinuousClock.now - ready
        var listed = Duration.zero
        let pause = try await longestPause {
            try await desk.until("all listed") { desk.model.listing.files.count == 10_000 }
            listed = .now - ready
        }
        var set = Duration.zero
        let all = try await longestPause {
            let start = ContinuousClock.now
            desk.model.source = .linked(Workspace.baseSourceID)
            set = .now - start
            try await desk.showAll()
            try await Task.sleep(for: .milliseconds(500))
        }
        #expect(desk.model.items.count == 10_000)
        print("10,000 files: Library made in \(shown), listed in \(listed), longest pause \(pause); base vault put together in \(set), shown, longest pause \(all)")
        #expect(shown < .seconds(30) && pause < .seconds(30) && all < .seconds(30))
    }

    @Test func aHundredMegabytes() async throws {
        let desk = try FileDesk { root in
            let line = Data((String(repeating: "lk-host,10.20.4.8,Windows Server 2019,18\n", count: 25_000)).utf8)
            let url = root.appendingPathComponent("big.csv")
            try Data("name,address,system,ports\n".utf8).write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            for _ in 0..<100 { try handle.write(contentsOf: line) }
            try handle.close()
        }
        defer { desk.end() }
        let start = ContinuousClock.now
        var time = Duration.zero
        let pause = try await longestPause {
            desk.model.selection = .file("big.csv")
            try await desk.until("rows") { desk.grid.map { $0.numberOfRows > 0 } ?? false }
            time = .now - start
        }
        print("100 MB CSV: first rows after \(time), longest pause \(pause)")
        #expect(pause < .seconds(30))
        desk.model.selection = nil
        try await desk.until("no handle") { desk.handles == 0 }
    }

    // MARK: - Pictures

    /// See `SnapshotTests`: only with CONTEXT_SNAPSHOT_DIR.
    @Test(.enabled(if: SnapshotTests.dir != nil)) func pictures() async throws {
        let hosts = """
            CREATE TABLE hosts(name TEXT, address TEXT, system TEXT, "open ports" INTEGER, "last seen" TEXT);
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<214)
            INSERT INTO hosts SELECT 'lk-desk-'||printf('%03d',i),'10.20.6.'||i,CASE i%3 WHEN 0 THEN 'Windows 11' WHEN 1 THEN 'Windows Server 2019' ELSE 'Ubuntu 24.04' END,18-i%17,'Dec '||(1+i%24) FROM n;
            CREATE TABLE ports(host TEXT, port INTEGER); INSERT INTO ports SELECT name, 443 FROM hosts;
            CREATE TABLE scans(day TEXT); INSERT INTO scans VALUES('Dec 24');
            """
        let desk = try FileDesk { root in
            try SampleFiles.database("Work/hosts.sqlite", in: root, hosts)
            try SampleFiles.word("Work/Statement of work.docx", in: root)
            let more: [(String, Data)] = [
                ("Work/Larkspur findings.md", Data("Larkspur findings\nTwo of these chain together.".utf8)), ("Work/check-hosts.ts", Data("const a = 1".utf8)),
                ("Work/Larkspur network.excalidraw", SampleFiles.board), ("Work/Scope.pdf", SampleFiles.pdf()), ("Work/VPN portal.png", SampleFiles.drawing()),
                ("Work/capture.bin", Data(repeating: 0, count: 48_000)), ("Work/A very long file name that does not fit in the list at all.csv", SampleFiles.csv(3)),
            ]
            for (index, (path, data)) in more.enumerated() {
                try SampleFiles.write(data, path, in: root)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -50_000 * Double(index * index))], ofItemAtPath: root.appendingPathComponent(path).path)
            }
        }
        defer { desk.end() }
        try await desk.showAll()
        for (look, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            desk.window.appearance = NSAppearance(named: name)
            for (shot, path) in [("table", "Work/hosts.sqlite"), ("word", "Work/Statement of work.docx"), ("unknown", "Work/capture.bin"), ("board", "Work/Larkspur network.excalidraw"), ("pdf", "Work/Scope.pdf"), ("picture", "Work/VPN portal.png")] {
                try await desk.open(path)
                desk.model.reveal.showAll()
                if shot != "table" { desk.model.reveal.openedNote() }
                try await Task.sleep(for: .seconds(3))
                try SnapshotTests().snap(desk.window, "files-\(shot)-\(look)")
            }
        }
    }
}
