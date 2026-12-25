import AppKit
@testable import ContextApp
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Testing

/// `context://show?path=…` against a temp workspace. The window starts
/// hidden, as it is when a cold-start link is drained, so these also
/// cover the part of cold start that can be tested without launching
/// the installed app (the `open …` itself is a by-hand check).
@MainActor
@Suite(.serialized) struct ShowNoteTests {
    func makeWorkspace() -> (Workspace, BaseVault) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ctx-shownote-\(UUID().uuidString)", isDirectory: true)
        let vault = BaseVault(root: root)
        return (Workspace(vault: vault), vault)
    }

    func makeController(_ workspace: Workspace) -> ContextWindowController {
        ContextWindowController(workspace: workspace, live: false)
    }

    func putAway(_ controller: ContextWindowController) {
        controller.library.window?.orderOut(nil)
        controller.window.orderOut(nil)
    }

    func pump(_ seconds: TimeInterval = 0.2) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    func textView(_ controller: ContextWindowController) throws -> ContextTextView {
        func find(_ view: NSView) -> ContextTextView? {
            if let tv = view as? ContextTextView { return tv }
            for sub in view.subviews { if let tv = find(sub) { return tv } }
            return nil
        }
        return try #require(controller.window.contentView.flatMap(find))
    }

    /// Creates a Scratch note with a known file name; returns its id.
    func scratchNote(_ ws: Workspace, named stem: String, text: String) throws -> UUID {
        guard case .note(let id) = try ws.apply(.createNote(.scratch, text: text)) else {
            Issue.record("expected a created note"); return UUID()
        }
        try ws.apply(.renameNote(.scratch, id: id, name: stem))
        return id
    }

    @Test func showNoteSwitchesRendersAndPresentsTheTarget() throws {
        let (ws, vault) = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let current = try scratchNote(ws, named: "Current Note", text: "current body")
        let controller = makeController(ws)
        defer { putAway(controller) }
        #expect(controller.noteID == current)
        let target = try scratchNote(ws, named: "Target Note", text: "target body")
        // Typing that has not flushed yet (the keystroke path stages it).
        try ws.apply(.stageText(.scratch, id: current, text: "typed, not yet saved"))
        #expect(try String(contentsOf: try #require(ws.store(for: .scratch).fileURL(id: current)), encoding: .utf8) == "current body")
        #expect(!controller.window.isVisible, "window hidden before the link lands, as at cold start")

        #expect(controller.showNote(path: "Scratch/Target Note.md"))

        #expect(controller.pad == .scratch)
        #expect(controller.noteID == target)
        #expect(controller.note.text == "target body")
        // The staged typing was saved before the switch.
        let currentURL = try #require(ws.store(for: .scratch).fileURL(id: current))
        #expect(try String(contentsOf: currentURL, encoding: .utf8) == "typed, not yet saved")
        // Brought forward with the cursor in the note (D11): the editor
        // shows the target text with the caret at its end.
        #expect(controller.window.isVisible)
        pump()
        let tv = try textView(controller)
        #expect(tv.string == "target body")
        #expect(tv.selectedRange().location == ("target body" as NSString).length)
    }

    @Test func showNoteForProjectContextSwitchesPad() throws {
        let (ws, vault) = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        #expect(try ws.apply(.createProject(name: "Apollo")) == .project("Apollo"))
        let controller = makeController(ws)
        defer { putAway(controller) }

        #expect(controller.showNote(path: "Projects/Apollo/context.md"))

        #expect(controller.pad == .project("Apollo"))
        #expect(controller.note.text == "# Apollo\n\n")
        #expect(controller.window.isVisible)
    }

    @Test func showNoteForDocumentOpensLibraryOnIt() throws {
        let (ws, vault) = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        #expect(try ws.apply(.createProject(name: "Apollo")) == .project("Apollo"))
        let docs = ws.project("Apollo").docs
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try "# Guide\n\nbody\n".write(to: docs.appendingPathComponent("Guide.md"), atomically: true, encoding: .utf8)
        let controller = makeController(ws)
        defer { putAway(controller) }
        controller.libraryRegistry = LinkedVaultRegistry(fileURL: vault.state.appendingPathComponent("vaults.json"))

        #expect(controller.showNote(path: "Projects/Apollo/docs/Guide.md"))

        pump()
        let model = try #require(controller.library.model)
        #expect(model.selection == .doc(project: "Apollo", fileName: "Guide.md"))
        #expect(model.text == "# Guide\n\nbody\n")
        #expect(NSApp.windows.contains { $0.title == "Library" && $0.isVisible })
    }

    @Test func missingNoteLeavesCurrentNoteAloneAndSavesTyping() throws {
        let (ws, vault) = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let current = try scratchNote(ws, named: "Current Note", text: "current body")
        let controller = makeController(ws)
        defer { putAway(controller) }
        #expect(controller.noteID == current)
        try ws.apply(.stageText(.scratch, id: current, text: "typed, not yet saved"))
        var message: String?
        controller.missingNoteAlert = { message = $0 }

        #expect(!controller.showNote(path: "Scratch/Gone Note.md"))

        #expect(controller.noteID == current, "the current note is left alone")
        #expect(controller.pad == .scratch)
        let url = try #require(ws.store(for: .scratch).fileURL(id: current))
        #expect(try String(contentsOf: url, encoding: .utf8) == "typed, not yet saved")
        // Plain words, and never the path that was asked for.
        #expect(message == "That note isn't in Context anymore.")
        #expect(message?.contains("Gone Note") == false)
        #expect(message?.contains("/") == false)
    }

    @Test func clipboardPathIsRefusedByShowNote() throws {
        let (ws, vault) = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        guard case .note(let clipID) = try ws.apply(.captureClip(text: "copied")) else {
            Issue.record("expected a clipboard note"); return
        }
        let file = try #require(ws.store(for: .clipboard).fileURL(id: clipID)).lastPathComponent
        let controller = makeController(ws)
        defer { putAway(controller) }
        let before = controller.noteID
        var message: String?
        controller.missingNoteAlert = { message = $0 }

        #expect(!controller.showNote(path: "Clipboard/" + file))
        #expect(controller.noteID == before)
        #expect(message == "That note isn't in Context anymore.")
    }

    @Test func urlsArrivingBeforeTheWindowAreQueuedNotDropped() throws {
        // The cold-start queue: no window exists yet, so delivery must
        // hold the URL for applicationDidFinishLaunching rather than
        // handling it against a nil controller (the old openURLs path).
        let delegate = ContextAppDelegate()
        let show = try #require(NotePath.showURL("Scratch/Target Note.md"))
        delegate.application(NSApp, open: [show])
        #expect(delegate.pendingURLs == [show])

        // Unparseable and foreign URLs are never queued.
        delegate.application(NSApp, open: [URL(string: "context://bogus")!, URL(string: "https://example.com")!])
        #expect(delegate.pendingURLs == [show])
    }
}
