import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

@Suite struct DropCommandTests {
    private let photo = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
    private let spot = PhotoSpot(x: 1, y: 2, width: 30, height: 4)

    private func bench() throws -> (Workspace, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-drop-\(UUID().uuidString)", isDirectory: true)
        let workspace = Workspace(vault: BaseVault(root: root))
        try FileManager.default.createDirectory(at: workspace.vault.root.appendingPathComponent("Findings"), withIntermediateDirectories: true)
        return (workspace, root)
    }

    private func row(_ name: String, words: String = "") -> DroppedRow {
        DroppedRow(name: name, properties: [.init(key: "severity", value: .text("Medium")), .init(key: "guessed", value: .list(["severity: Medium"]))], spot: spot, words: words)
    }

    private func add(_ rows: [DroppedRow], to workspace: Workspace, folder: String = "Findings", photo: DroppedPhoto? = nil) throws -> DroppedRows {
        guard case .rows(let made) = try workspace.apply(.drop(.addRows(rows, folder: folder, photo: photo ?? .new(name: "notes.png", data: self.photo)))) else { throw WorkspaceError.notWritable }
        return made
    }

    private func files(_ workspace: Workspace, _ folder: String = "Findings") -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: workspace.vault.root.appendingPathComponent(folder).path)) ?? []).sorted()
    }

    private func text(_ workspace: Workspace, _ path: String) throws -> String { try String(contentsOf: workspace.vault.url(forRelativePath: path), encoding: .utf8) }

    @Test func rowsAreNotesWithThePhotoBesideThem() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        let made = try add([row("Door code"), row("Shared password", words: "2. shared password")], to: workspace)
        #expect(made.rows.map(\.path) == ["Findings/Door code.md", "Findings/Shared password.md"] && made.photo == "Findings/notes.png")
        #expect(try Data(contentsOf: workspace.vault.url(forRelativePath: made.photo)) == photo)
        let note = MarkdownDocument(parsing: try text(workspace, made.rows[1].path))
        #expect(note.value(for: "severity") == "Medium" && note.list(for: "guessed") == ["severity: Medium"])
        #expect(note.value(for: "source") == "notes.png#1,2,30,4")
        #expect(note.body.contains("2. shared password"))
    }

    @Test func undoTakesAllOfItBack() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        let made = try add([row("A"), row("B")], to: workspace)
        #expect(files(workspace) == ["A.md", "B.md", "notes.png"])
        try workspace.apply(.drop(.takeBack(made)))
        #expect(files(workspace).isEmpty)
        // The photo is in the trash of the vault, not gone.
        #expect(FileManager.default.fileExists(atPath: workspace.vault.trash.appendingPathComponent("Findings/notes.png").path))
    }

    @Test func undoLeavesEverythingWhenOneRowWasChanged() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        let made = try add([row("A"), row("B")], to: workspace), url = workspace.vault.url(forRelativePath: "Findings/B.md")
        try Data((try text(workspace, "Findings/B.md") + "more\n").utf8).write(to: url)
        #expect(throws: WorkspaceError.changedSince) { try workspace.apply(.drop(.takeBack(made))) }
        #expect(files(workspace) == ["A.md", "B.md", "notes.png"])
    }

    @Test func aRowThatCannotBeMadeMakesNone() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: (any Error).self) { try add([row("A"), row("")], to: workspace) }
        #expect(throws: (any Error).self) { try add([], to: workspace) }
        #expect(throws: (any Error).self) { try add(Array(repeating: row("A"), count: 51), to: workspace) }
        #expect(throws: (any Error).self) { try add([row("A")], to: workspace, folder: "../out") }
        #expect(throws: (any Error).self) { try add([row("A")], to: workspace, folder: ".context") }
        #expect(throws: (any Error).self) { try add([row("A")], to: workspace, photo: .new(name: "notes.sh", data: photo)) }
        #expect(files(workspace).isEmpty)
    }

    @Test func aPhotoThatIsThereIsNotCopied() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try add([row("A")], to: workspace)
        // The same one from outside.
        let again = try add([row("B")], to: workspace)
        #expect(again.photo == "Findings/notes.png" && files(workspace) == ["A.md", "B.md", "notes.png"])
        // Undoing that leaves the photo of the first.
        try workspace.apply(.drop(.takeBack(again)))
        #expect(files(workspace) == ["A.md", "notes.png"])
        // Another photo with that name gets another.
        let other = try add([row("C")], to: workspace, photo: .new(name: "notes.png", data: photo + [9]))
        let source = MarkdownDocument(parsing: try text(workspace, "Findings/C.md")).value(for: "source") ?? ""
        #expect(other.photo != "Findings/notes.png" && PhotoSource(source)?.photo == (other.photo as NSString).lastPathComponent)
        // One elsewhere in the vault stays there and goes by its path.
        try FileManager.default.createDirectory(at: workspace.vault.root.appendingPathComponent("Photos"), withIntermediateDirectories: true)
        try photo.write(to: workspace.vault.root.appendingPathComponent("Photos/wall.jpg"))
        let made = try add([row("D")], to: workspace, photo: .inVault(path: "Photos/wall.jpg"))
        #expect(MarkdownDocument(parsing: try text(workspace, "Findings/D.md")).value(for: "source") == "Photos/wall.jpg#1,2,30,4")
        try workspace.apply(.drop(.takeBack(made)))
        #expect(files(workspace, "Photos") == ["wall.jpg"])
        #expect(throws: (any Error).self) { try add([row("E")], to: workspace, photo: .inVault(path: "Photos/none.jpg")) }
    }

    /// The first drop put the photo there, and the rows of the second need it.
    @Test func undoLeavesThePhotoOfALaterDrop() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try add([row("A")], to: workspace), second = try add([row("B")], to: workspace)
        try workspace.apply(.drop(.takeBack(first)))
        #expect(files(workspace) == ["B.md", "notes.png"])
        try workspace.apply(.drop(.takeBack(second)))
        #expect(files(workspace) == ["notes.png"])
    }

    /// Keeping the guesses takes their key out, and an undo puts it back.
    @Test func aRowIsTheSameOnceItsGuessesWereKeptAndThatWasUndone() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        let made = try add([row("A")], to: workspace), path = made.rows[0].path, before = try text(workspace, path)
        guard case .changed(_, let key, let was) = try workspace.apply(.property(.set(path: path, key: "guessed", value: .remove))) else { throw WorkspaceError.notWritable }
        try workspace.apply(.property(.set(path: path, key: key, value: was)))
        #expect(try text(workspace, path) == before)
        try workspace.apply(.drop(.takeBack(made)))
        #expect(files(workspace).isEmpty)
    }

    @Test func nothingGoesIntoALinkedVault() throws {
        let (workspace, root) = try bench()
        defer { try? FileManager.default.removeItem(at: root) }
        workspace.linkedFolders = [workspace.vault.root.appendingPathComponent("Findings")]
        #expect(throws: (any Error).self) { try add([row("A")], to: workspace) }
        #expect(files(workspace).isEmpty)
    }
}
