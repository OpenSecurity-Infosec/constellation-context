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
        controller.pageRequests.close()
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

    @Test func pageRequestLeavesTheEditorAloneAndExpiresOnNavigation() throws {
        let (ws, vault) = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        _ = try scratchNote(ws, named: "Other", text: "Elsewhere")
        _ = try scratchNote(ws, named: "Here", text: "Example text")
        let controller = makeController(ws)
        defer { putAway(controller) }
        #expect(controller.showNote(path: "Scratch/Here.md"))
        pump()
        let view = try textView(controller)
        let selection = NSRange(location: 1, length: 3)
        view.setSelectedRange(selection)
        let responder = controller.window.firstResponder
        let request = DisplayEnvelope(agent: "servitor", kind: "look", payload: Data())
        let exchange = DisplayExchange(vault)
        let lease = try exchange.waitForAnswer(request.id)
        defer { try? lease.close(); exchange.discard(request.id) }
        #expect(controller.pageRequests.receive(request, on: controller))
        #expect(exchange.take(request.id, reply: true) == nil)
        #expect(controller.window.firstResponder === responder)
        #expect(view.selectedRange() == selection)
        let other = DisplayEnvelope(agent: "servitor", kind: "look", payload: Data())
        let second = try exchange.waitForAnswer(other.id)
        defer { try? second.close(); exchange.discard(other.id) }
        #expect(controller.pageRequests.receive(other, on: controller))
        #expect(exchange.take(other.id, reply: true)?.payload.isEmpty == true)
        #expect(controller.showNote(path: "Scratch/Other.md"))
        #expect(exchange.take(request.id, reply: true)?.payload.isEmpty == true)
    }

    private let pack = "---\ntype: pack\nclient_data: true\nallowed_ais: [servitor]\n---\n"

    private func deliver(_ path: String, to controller: ContextWindowController) throws -> Data? {
        let exchange = DisplayExchange(controller.workspace.vault)
        let request = DisplayEnvelope(agent: "servitor", kind: "show_note", payload: Data(path.utf8))
        let lease = try exchange.waitForAnswer(request.id)
        defer { try? lease.close(); exchange.discard(request.id) }
        #expect(controller.pageRequests.receive(request, on: controller))
        return exchange.take(request.id, reply: true)?.payload
    }

    @Test func editingWithoutAKeyHoldsDeliveryAndOpenRechecksTheClientList() throws {
        let (ws, vault) = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let path = "Scratch/Target.md"
        _ = try scratchNote(ws, named: "Target", text: pack)
        let here = try scratchNote(ws, named: "Here", text: "Example text")
        let controller = makeController(ws)
        defer { putAway(controller) }
        #expect(controller.showNote(path: "Scratch/Here.md"))
        pump()
        let view = try textView(controller)
        view.insertText(" today", replacementRange: view.selectedRange())
        let caret = view.selectedRange(), responder = controller.window.firstResponder
        #expect(try deliver(path, to: controller) == Data("waiting".utf8))
        #expect(controller.noteID == here && controller.window.firstResponder === responder)
        #expect(view.selectedRange() == caret)
        let denied = pack.replacingOccurrences(of: "[servitor]", with: "[other]")
        try Data(denied.utf8).write(to: vault.url(forRelativePath: path), options: .atomic)
        controller.pageRequests.openOfferedPage()
        #expect(controller.noteID == here && controller.window.firstResponder === responder)
        #expect(view.selectedRange() == caret && view.string.hasSuffix(" today"))
        #expect(try deliver(path, to: controller) == Data())
        #expect(controller.pageRequests.panel == nil)
    }

    @Test func startingACircleAfterAnOfferProtectsBothTheBoardAndThePage() async throws {
        let desk = try AskCircleTests().desk()
        defer { desk.end() }
        let ws = desk.workspace
        let here = try scratchNote(ws, named: "Here", text: "Example text")
        _ = try scratchNote(ws, named: "Other", text: "Other text")
        let page = makeController(ws)
        defer { putAway(page) }
        let path = "Scratch/Here.md"
        #expect(page.showNote(path: path))
        _ = try await desk.openBoard(AskCircleTests.path)
        #expect(PageRequests.readable(page, path, agent: "servitor") != nil)
        guard case .offered = page.pageRequests.deliver("Scratch/Other.md", from: "servitor", on: page, needsClick: true) else {
            Issue.record("Expected Open"); return
        }
        page.startCircle(on: try #require(desk.board))
        let circle = try #require(page.circleAsk)
        defer { circle.close() }
        #expect(!page.pageRequests.canNavigate(page))
        #expect(PageRequests.readable(page, path, agent: "servitor") == nil)
        page.pageRequests.openOfferedPage()
        #expect(circle.isOpen && page.noteID == here)
        circle.close()
        #expect(PageRequests.readable(page, path, agent: "servitor") != nil)
    }

    @Test func aPackUsesTheActualLibrarySelectionAndProtectsItsFieldEditor() throws {
        let (ws, vault) = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let id = try scratchNote(ws, named: "Target", text: pack)
        _ = try scratchNote(ws, named: "Other", text: "A different page")
        let controller = makeController(ws)
        defer { putAway(controller) }
        controller.libraryRegistry = LinkedVaultRegistry(fileURL: vault.state.appendingPathComponent("vaults.json"))
        let previous = controller.pageRequests.generation
        let destination = try #require(controller.openDestination(path: "Scratch/Target.md", openedBy: "Servitor"))
        #expect(previous != controller.pageRequests.generation)
        guard case .library(let item) = destination else { Issue.record("Expected the Library"); return }
        pump()
        let window = try #require(controller.library.window)
        #expect(item == .note(.scratch, id) && controller.library.model?.selection == item)
        #expect(PageRequests.presented(destination, on: controller) == (NSApp.isActive && window.isKeyWindow))
        #expect(!PageRequests.presented(.library(.note(.scratch, UUID())), on: controller))
        let library = try #require(controller.library.model)
        library.editor.show(nil) // Selection can precede a board save.
        #expect(!PageRequests.presented(destination, on: controller))
        library.editor.show(item)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 28))
        window.contentView?.addSubview(field)
        try #require(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setMarkedText("Draft", selectedRange: NSRange(location: 3, length: 0), replacementRange: editor.selectedRange())
        #expect(controller.pageRequests.busy(controller))
        #expect(controller.pageRequests.target("Scratch/Target.md", from: "servitor", on: controller) == nil)
        #expect(try deliver("Scratch/Other.md", to: controller) == Data("waiting".utf8))
        #expect(window.firstResponder === editor && editor.hasMarkedText())
        #expect(controller.library.model?.selection == item && !controller.window.isVisible)
        controller.pageRequests.openOfferedPage()
        #expect(window.firstResponder === editor && editor.hasMarkedText())
        #expect(controller.library.model?.selection == item && !controller.window.isVisible)
    }

    @Test(arguments: [false, true]) func openCannotReplaceAnUnfinishedPackQuestion(leaveFirst: Bool) throws {
        let (ws, vault) = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let first = try scratchNote(ws, named: "First", text: pack)
        let ordinary = try scratchNote(ws, named: "Middle", text: "Another note")
        _ = try scratchNote(ws, named: "Second", text: pack)
        let page = makeController(ws)
        defer { putAway(page) }
        page.libraryRegistry = LinkedVaultRegistry(fileURL: vault.state.appendingPathComponent("vaults.json"))
        page.library.show(selecting: .note(.scratch, first))
        pump()
        let model = try #require(page.library.model), window = try #require(page.library.window)
        let question = PackModel.of(model)
        question.show(.note(.scratch, first), text: pack)
        if leaveFirst {
            question.isAsking = true
            question.question = "Where does the first example come from?"
            model.selection = .note(.scratch, ordinary)
            pump()
        }
        try #require(window.makeFirstResponder(nil))
        guard case .offered = page.pageRequests.deliver("Scratch/Second.md", from: "servitor", on: page, needsClick: true) else {
            Issue.record("Expected Open"); return
        }
        if !leaveFirst {
            question.isAsking = true
            question.question = "Where does the first example come from?"
        }
        #expect(!page.pageRequests.canNavigate(page))
        page.pageRequests.openOfferedPage()
        pump()
        #expect(model.selection == .note(.scratch, leaveFirst ? ordinary : first))
        #expect(question.question == "Where does the first example come from?")
        question.closeQuestion()
        try #require(window.makeFirstResponder(nil))
        #expect(page.pageRequests.canNavigate(page))
    }

    @Test func aPackPopoverProtectsTheSamePageInBothWindows() throws {
        let desk = try Desk(pack, named: "Pack")
        defer { desk.close(); desk.controller.library.window?.orderOut(nil) }
        let page = desk.controller, path = "Scratch/Pack.md"
        page.show()
        page.library.show(selecting: .note(.scratch, desk.note))
        pump()
        let library = try #require(page.library.window)
        // AppKit can focus a pack field when the window first appears.
        // Begin with no active field, then compose in the child window.
        try #require(library.makeFirstResponder(nil))
        try #require(PageRequests.readable(page, path, agent: "servitor") != nil)
        guard case .offered = page.pageRequests.deliver(path, from: "servitor", on: page, needsClick: true) else {
            Issue.record("Expected Open"); return
        }
        let child = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 44), styleMask: [.titled], backing: .buffered, defer: false)
        let field = NSTextField(frame: NSRect(x: 10, y: 6, width: 240, height: 28))
        child.contentView?.addSubview(field)
        library.addChildWindow(child, ordered: .above)
        defer { library.removeChildWindow(child); child.orderOut(nil) }
        child.makeKeyAndOrderFront(nil)
        try #require(child.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setMarkedText("#private", selectedRange: NSRange(location: 3, length: 0), replacementRange: editor.selectedRange())
        #expect(page.pageRequests.busy(page))
        #expect(PageRequests.readable(page, path, agent: "servitor") == nil)
        #expect(page.pageRequests.target(path, from: "servitor", on: page) == nil)
        page.pageRequests.openOfferedPage()
        #expect(child.firstResponder === editor && editor.hasMarkedText())
        #expect(try desk.file() == pack)
    }

    @Test(arguments: [false, true])
    func openingTheCurrentNoteLeavesAnUncommittedRestrictionAlone(composing: Bool) throws {
        let (ws, vault) = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let path = "Scratch/Target.md"
        let id = try scratchNote(ws, named: "Target", text: pack)
        let controller = makeController(ws)
        defer { putAway(controller) }
        // The hotkey opens the current Scratch note as editable Markdown.
        // A link to this same pack would route to its own Library screen.
        controller.show()
        pump()
        let view = try textView(controller)
        // Leave a fresh input timestamp but no pending change when the offer arrives.
        view.insertText("Body", replacementRange: view.selectedRange())
        controller.flushNow()
        #expect(try deliver(path, to: controller) == Data("waiting".utf8))
        let url = vault.url(forRelativePath: path)
        let saved = try Data(contentsOf: url)
        let range = (view.string as NSString).range(of: "servitor")
        try #require(range.location != NSNotFound)
        if composing {
            view.setMarkedText("other", selectedRange: NSRange(location: 2, length: 0), replacementRange: range)
        } else {
            view.insertText("other", replacementRange: range)
            view.setSelectedRange(NSRange(location: range.location, length: 5))
        }
        let selection = view.selectedRange(), responder = controller.window.firstResponder
        #expect(view.string.contains("[other]"))
        controller.pageRequests.openOfferedPage()
        #expect(controller.pageRequests.panel == nil && controller.opener == nil)
        #expect(controller.pageRequests.target(path, from: "servitor", on: controller) == nil)
        #expect(try deliver(path, to: controller) == Data())
        #expect(controller.noteID == id && controller.window.firstResponder === responder)
        #expect(view.selectedRange() == selection && view.string.contains("[other]"))
        #expect(view.hasMarkedText() == composing)
        #expect(try Data(contentsOf: url) == saved)
    }

    @Test func aPendingPrivacyDecisionSurvivesLibraryNavigation() async throws {
        let desk = try Desk("Shared text")
        let page = desk.controller, path = "Scratch/Sample.md"
        defer { putAway(page); desk.close() }
        page.show()
        page.library.show(selecting: .note(.scratch, desk.note))
        let model = try #require(page.library.model)
        model.toggleAIReading()
        let end = ContinuousClock.now + .seconds(60)
        while model.ai.reading == nil && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        try #require(model.ai.reading?.canKeep == true)
        try #require(page.library.window?.makeFirstResponder(nil) == true)
        try #require(page.pageRequests.target(path, from: "servitor", on: page) != nil)
        model.ai.keepFromAIs(true)
        model.selection = nil
        #expect(model.ai.unsaved > 0)
        #expect(page.pageRequests.hasPendingEdits(at: desk.url, on: page))
        #expect(page.pageRequests.target(path, from: "servitor", on: page) == nil)
        #expect(PageRequests.readable(page, path, agent: "servitor") == nil)
        await model.ai.settle()
        #expect(page.pageRequests.target(path, from: "servitor", on: page) == nil)
    }

    @Test func aLibraryEditBlocksDeliveryBeforeItCanBeFlushed() throws {
        let (ws, vault) = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        _ = try ws.apply(.createProject(name: "Apollo"))
        let path = "Projects/Apollo/docs/Guide.md", url = vault.url(forRelativePath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(pack.utf8).write(to: url)
        let controller = makeController(ws)
        defer { putAway(controller) }
        controller.libraryRegistry = LinkedVaultRegistry(fileURL: vault.state.appendingPathComponent("vaults.json"))
        #expect(controller.showNote(path: path))
        pump()
        let editor = try #require(controller.library.model?.editor)
        try #require(controller.library.window?.makeFirstResponder(nil) == true)
        #expect(controller.pageRequests.target(path, from: "servitor", on: controller) != nil)
        let denied = pack.replacingOccurrences(of: "[servitor]", with: "[other]")
        editor.typed(denied)
        #expect(controller.pageRequests.busy(controller))
        #expect(try deliver(path, to: controller) == Data())
        #expect(controller.pageRequests.panel == nil && editor.text == denied)
        #expect(try Data(contentsOf: url) == Data(pack.utf8))
    }

    @Test func anUnsavedPrivateCompanionBlocksTheOfferedNote() throws {
        let (ws, vault) = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let path = "Scratch/Target.md"
        _ = try scratchNote(ws, named: "Target", text: "Public text")
        let companion = vault.url(forRelativePath: path + ".md")
        try Data("Details".utf8).write(to: companion)
        let controller = makeController(ws)
        defer { putAway(controller) }
        try #require(controller.showNote(path: path + ".md"))
        pump()
        let view = try textView(controller)
        guard case .offered = controller.pageRequests.deliver(path, from: "servitor", on: controller, needsClick: true) else {
            Issue.record("No Open offer"); return
        }
        view.insertText(" #private", replacementRange: view.selectedRange())
        let range = view.selectedRange(), responder = controller.window.firstResponder
        controller.pageRequests.openOfferedPage()
        #expect(try deliver(path, to: controller) == Data())
        #expect(controller.opener == nil && controller.pageRequests.panel == nil)
        #expect(view.string == "Details #private" && view.selectedRange() == range)
        #expect(controller.window.firstResponder === responder)
        #expect(try Data(contentsOf: companion) == Data("Details".utf8))
    }

    @Test func aFailedSaveStillBlocksDeliveryAfterLeavingTheNote() throws {
        let (ws, vault) = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let path = "Scratch/Target.md", url = vault.url(forRelativePath: path)
        let other = try scratchNote(ws, named: "Other", text: "Elsewhere")
        let target = try scratchNote(ws, named: "Target", text: pack)
        let controller = makeController(ws)
        defer { putAway(controller) }
        controller.show()
        try #require(controller.noteID == target)
        pump()
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        let denied = pack.replacingOccurrences(of: "[servitor]", with: "[other]")
        controller.editor.typed(denied)
        #expect(controller.showNote(path: "Scratch/Other.md"))
        try #require(ws.store(for: .scratch).isUnsaved(id: target))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        #expect(try deliver(path, to: controller) == Data())
        #expect(controller.noteID == other && controller.pageRequests.panel == nil)
        #expect(ws.store(for: .scratch).note(id: target)?.text == denied)
        #expect(try Data(contentsOf: url) == Data(pack.utf8))
    }

    @Test func aProjectFolderCannotOfferClipboardFiles() throws {
        let (ws, vault) = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        let project = vault.projects.appendingPathComponent("Apollo")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("docs"), withDestinationURL: vault.clipboard)
        try Data("Clipboard sample".utf8).write(to: vault.clipboard.appendingPathComponent("Clip.md"))
        let controller = makeController(ws)
        defer { putAway(controller) }
        let path = "Projects/Apollo/docs/Clip.md"
        #expect(controller.pageRequests.target(path, from: "servitor", on: controller) == nil)
        #expect(try deliver(path, to: controller) == Data())
        #expect(controller.library.window == nil && controller.pageRequests.panel == nil)
    }

    @Test func libraryPromptKeepsItsKeyboardWhenANoteArrives() throws {
        let (ws, vault) = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        _ = try scratchNote(ws, named: "Target", text: "Other")
        let here = try scratchNote(ws, named: "Here", text: "Example text")
        let controller = makeController(ws)
        defer { putAway(controller) }
        controller.libraryRegistry = LinkedVaultRegistry(fileURL: vault.state.appendingPathComponent("vaults.json"))
        controller.library.show(selecting: .note(.scratch, here))
        controller.library.model?.editing = true
        pump()
        try #require(controller.library.prompt.open())
        let window = try #require(controller.library.window)
        let responder = window.firstResponder
        #expect(try deliver("Scratch/Target.md", to: controller) == Data("waiting".utf8))
        #expect(controller.library.prompt.phase == .solid && window.firstResponder === responder)
        #expect(!controller.window.isVisible)
    }

    @Test func promptKeepsItsKeyboardWhenANoteArrives() throws {
        let (ws, vault) = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: vault.root) }
        _ = try scratchNote(ws, named: "Target", text: "Other")
        let here = try scratchNote(ws, named: "Here", text: "Example text")
        let controller = makeController(ws)
        defer { putAway(controller) }
        #expect(controller.showNote(path: "Scratch/Here.md"))
        pump()
        #expect(controller.prompt.open())
        let request = DisplayEnvelope(agent: "servitor", kind: "show_note", payload: Data("Scratch/Target.md".utf8))
        let exchange = DisplayExchange(vault)
        let lease = try exchange.waitForAnswer(request.id)
        defer { try? lease.close(); exchange.discard(request.id) }
        let responder = controller.window.firstResponder
        #expect(controller.pageRequests.receive(request, on: controller))
        #expect(exchange.take(request.id, reply: true)?.payload == Data("waiting".utf8))
        #expect(controller.noteID == here && controller.window.firstResponder === responder)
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
