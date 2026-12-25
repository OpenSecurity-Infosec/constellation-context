import AppKit
import ContextAI
@testable import ContextApp
import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// Review of fix/big-vaults at the app level: the Library list follows a
/// background pad scan, and a note made private outside is refused even
/// while its pad is still filling.
@MainActor
@Suite(.serialized) struct BigVaultReviewAppTests {
    /// The list shows a pad's notes as they were when it was loaded, until
    /// the background scan that picked up an outside change is reported.
    @Test func libraryListFollowsPadChanged() throws {
        let desk = try FileDesk { root in
            let scratch = root.appendingPathComponent("Scratch", isDirectory: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            try Data("# alpha\nalpha first\n".utf8).write(to: scratch.appendingPathComponent("Alpha.md"))
            try Data("# beta\nbeta second\n".utf8).write(to: scratch.appendingPathComponent("Beta.md"))
        }
        defer { desk.end() }
        let model = desk.model
        model.source = .pad(.scratch)
        model.loadItems()
        #expect(model.items.contains { $0.title == "alpha" })

        // Another program adds a note and edits one; the pad is scanned
        // away from the main thread (here: synchronously, same store).
        try Data("# gamma\ngamma third\n".utf8).write(to: desk.url("Scratch/Gamma.md"))
        try Data("# alpha\nalpha EDITED\n".utf8).write(to: desk.url("Scratch/Alpha.md"))
        _ = desk.workspace.store(for: .scratch).reloadFromDisk()
        #expect(!model.items.contains { $0.title == "gamma" }, "the list is stale until told")

        model.padChanged(.clipboard)
        #expect(!model.items.contains { $0.title == "gamma" }, "another pad's change does not reload this list")

        model.padChanged(.scratch)
        #expect(model.items.contains { $0.title == "gamma" })
        #expect(model.items.contains { $0.title == "alpha" && $0.snippet.contains("EDITED") })
    }

    /// A pad with many notes, made private outside while it fills: the AI
    /// action is refused and nothing is sent, from the file itself.
    @Test func madePrivateDuringFillSendsNothing() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ctx-bigpriv-\(UUID().uuidString)", isDirectory: true)
        let vault = BaseVault(root: root)
        try vault.ensure()
        for n in 0..<600 {
            let url = vault.scratch.appendingPathComponent("Note \(n).md")
            try Data((n == 599 ? "public words\n" : "note \(n)\n").utf8).write(to: url)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(n))], ofItemAtPath: url.path)
        }
        let workspace = Workspace(vault: vault)
        let controller = ContextWindowController(workspace: workspace, live: false)
        defer {
            controller.window.orderOut(nil)
            try? FileManager.default.removeItem(at: root)
        }
        let tap = ReviewTap(reply: "- one")
        controller.aiClient = { ModelClient(apiKey: "made-up", transport: tap) }
        // Another program marks the open (newest) note private. Nobody has
        // told the editors; the pad may still be filling in the background.
        try Data("---\nprivate: true\n---\npublic words\n".utf8)
            .write(to: vault.scratch.appendingPathComponent("Note 599.md"), options: .atomic)
        controller.runAI(.tidy)
        await until("answered") { if case .thinking = controller.aiState { false } else { true } }
        #expect(tap.sent.isEmpty)
        #expect(controller.aiState == .failed(AIActionError.privateNote.message))
    }
}

/// Answers every call with `reply`, and keeps what it was sent.
private final class ReviewTap: ModelTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [String] = []
    private let reply: String
    var sent: [String] { lock.withLock { bodies } }
    init(reply: String) { self.reply = reply }
    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        lock.withLock { bodies.append(String(decoding: body, as: UTF8.self)) }
        return (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["role": "assistant", "content": reply]]]]))
    }
}
