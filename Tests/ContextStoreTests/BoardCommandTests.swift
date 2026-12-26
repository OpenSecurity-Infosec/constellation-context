@testable import ContextStore
import ContextVault
import Foundation
import Testing

struct BoardCommandTests {
    private func workspace() throws -> (Workspace, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-boards-\(UUID().uuidString)", isDirectory: true)
        let workspace = Workspace(vault: BaseVault(root: root))
        let url = workspace.vault.url(forRelativePath: "Work/Plan.excalidraw.md")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("one".utf8).write(to: url)
        return (workspace, url)
    }
    private let path = "Work/Plan.excalidraw.md"
    private func version(_ text: String) -> String { Workspace.boardVersion(Data(text.utf8)) }

    @Test func onlyTheKnownVersionIsReplaced() throws {
        let (workspace, url) = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace.vault.root) }
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
        let saved = try workspace.apply(.write(path: path, data: Data("two".utf8), version: version("one")))
        #expect(saved.path == path && saved.version == version("two"))
        #expect(saved.identity != nil && saved.identity == FileIdentity(of: url), "the new file, not the one it replaced")
        #expect(try Data(contentsOf: url) == Data("two".utf8))
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o640)
        #expect(throws: WorkspaceError.changedSince) { try workspace.apply(.write(path: path, data: Data("three".utf8), version: version("one"))) }
        #expect(try Data(contentsOf: url) == Data("two".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path).count == 1)
    }

    /// Another program saves between the look and the swap.
    @Test func aSaveInTheSameMomentStays() throws {
        let (workspace, url) = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace.vault.root) }
        workspace.swap = { draft, file in
            if (try? Data(contentsOf: file)) == Data("one".utf8) { try? Data("theirs".utf8).write(to: file, options: .atomic) }
            return VaultFile.swap(draft, file)
        }
        #expect(throws: WorkspaceError.changedSince) { try workspace.apply(.write(path: path, data: Data("mine".utf8), version: version("one"))) }
        #expect(try Data(contentsOf: url) == Data("theirs".utf8))
        workspace.swap = { _, _ in EIO }
        #expect(throws: CocoaError.self) { try workspace.apply(.write(path: path, data: Data("mine".utf8), version: version("theirs"))) }
        #expect(try Data(contentsOf: url) == Data("theirs".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path).count == 1)
    }

    @Test func copiesNeverReplaceAFileAndPlacesAreChecked() throws {
        let (workspace, url) = try workspace()
        defer { try? FileManager.default.removeItem(at: workspace.vault.root) }
        #expect(try workspace.apply(.writeCopy(path: path, data: Data("a".utf8))).path == "Work/Plan (copy).excalidraw.md")
        #expect(try workspace.apply(.writeCopy(path: path, data: Data("b".utf8))).path == "Work/Plan (copy) 2.excalidraw.md")
        #expect(try workspace.apply(.writeCopy(path: "Top.excalidraw", data: Data("c".utf8))).path == "Top (copy).excalidraw")
        // A file with no ending (a script, a Makefile) gets a copy with no ending.
        #expect(try workspace.apply(.writeCopy(path: "Work/deploy", data: Data("d".utf8))).path == "Work/deploy (copy)")
        #expect(try workspace.apply(.writeCopy(path: "Work/deploy", data: Data("e".utf8))).path == "Work/deploy (copy) 2")
        for bad in ["../x.excalidraw", ".trash/x.excalidraw", "Work/.x.excalidraw", "", "/etc/x", "Work//x"] {
            #expect(throws: WorkspaceError.noSuchDocument) { try workspace.apply(.write(path: bad, data: Data(), version: "")) }
            #expect(throws: WorkspaceError.noSuchDocument) { try workspace.apply(.writeCopy(path: bad, data: Data())) }
        }
        #expect(throws: WorkspaceError.noSuchDocument) { try workspace.apply(.write(path: "Work/gone.excalidraw", data: Data(), version: "")) }
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        #expect(throws: WorkspaceError.notWritable) { try workspace.apply(.write(path: path, data: Data("x".utf8), version: version("one"))) }
        #expect(try Data(contentsOf: url) == Data("one".utf8))
    }
}
