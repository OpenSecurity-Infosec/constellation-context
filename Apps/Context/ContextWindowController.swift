import AppKit
import ContextAI
import ContextDomain
import ContextExport
import ContextMath
import ContextStore
import ContextVault
import SwiftUI
import Vision

/// Main scratchpad window: borderless floating panel with swipe navigation,
/// explicit text commands, OCR drop, and export.
@MainActor
final class ContextWindowController {
    let window: ContextPanel
    /// Editors and prompts can outlive the window controller. Share one
    /// reference so they don't retain a departed vault and its edit locks.
    @MainActor private final class CurrentVault {
        var workspace: Workspace
        init(_ workspace: Workspace) { self.workspace = workspace }
    }
    private let current: CurrentVault
    var workspace: Workspace { current.workspace }
    var currentWorkspace: () -> Workspace { { [current] in current.workspace } }
    private(set) var pad: Pad = .scratch
    /// The current pad's notes. Reads go here; every change goes through
    /// `workspace.apply` (one mutation path).
    var store: NoteStore { workspace.store(for: pad) }
    private let clipboard = ClipboardWatcher()
    let projects = ProjectContextService()
    /// Cached `ProjectInfo` for the current pad; renders run 4× a second.
    var projectInfoCache: (pad: Pad, info: ProjectInfo?)?
    var aiState: AIState = .idle { didSet { editor.hasCard = aiState != .idle } }
    var aiTask: Task<Void, Never>?
    var handoffNotice: String?
    var handoffExpiry: Task<Void, Never>?
    /// Where AI actions are sent. Tests have a fake.
    var aiClient: () -> ModelClient = { AIConfig.client }
    var jobClient: (ModelJob) -> ModelClient = { AIConfig.client(for: $0) }
    /// The search index. Only the app says where its file is; without one
    /// there is no finder. See `FinderWiring.swift`.
    let index: AppIndex?
    var finder: FinderController?
    /// The window the finder was opened over, which is where it opens things.
    weak var finderPage: NSWindow?
    /// Shows a file in the Mac's Finder. Tests have their own.
    var reveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    var hasAIHistory = false
    /// Files of the open vault changed, relative to it; an empty list stands
    /// for any of them. For what runs beside the windows.
    var onFilesChanged: ([String]) -> Void = { _ in }
    /// Opens the Mac's share picker. Tests have their own.
    var sharePresenter: (String, NSView, NSRect) -> Void = { text, view, rect in
        NSSharingServicePicker(items: [text]).show(relativeTo: rect, of: view, preferredEdge: .minY)
    }
    private(set) lazy var notices = makeNotices()
    private(set) var noteID: UUID
    /// The app that opened the note on the page, until another note is there.
    private(set) var opener: NoteOpener?
    private var placedOpener: NoteOpener?
    private var commandTimers: [UUID: Date] = [:]
    private var hosting: NSHostingView<ContextEditorRoot>?
    /// Every open editor, here and in the Library, kept in step with the files.
    private(set) lazy var openNotes = OpenNotes(workspace: currentWorkspace)
    lazy var editor = OpenEditor(notes: openNotes)
    /// The prompt box, ⌘J. See `Prompt/PromptWiring.swift`.
    let prompt = PromptBox()
    let pageRequests = PageRequests()
    /// The open note was moved out of the pads by another program. It stays
    /// open here until the person goes to another one.
    private var movedAway: (from: LibraryItemID, to: LibraryItemID)?
    private var openID: LibraryItemID {
        let id = LibraryItemID.note(pad, noteID)
        return movedAway?.from == id ? movedAway?.to ?? id : id
    }
    /// The open note's text as the page has it, with LF.
    var openText: String { editor.note == openID ? editor.text : LineEndings.plain(note.text) }
    /// Takes back AI changes accepted here to notes that aren't on the page.
    let undoElsewhere: UndoManager = {
        let manager = UndoManager()
        manager.groupsByEvent = false
        return manager
    }()
    /// Hover chrome for the zen canvas.
    let chrome = ZenChrome()
    /// What features added to this window: menu items, header tiles, editor extensions.
    let features = FeatureRegistry.makeHost()
    /// Where the more panel's switches live. Tests use their own.
    var moreSwitches = MoreSwitches.live
    /// Whether the settings panel is open on the right.
    private(set) var inspectorOpen = false

    /// Where the window's size and place are saved.
    static let frameName = "ContextMainWindow2"

    /// Tests pass a temporary workspace, and `live` false: the window's size is
    /// neither read from the last run nor saved for the next.
    init(workspace: Workspace? = nil, live: Bool = true, index: AppIndex? = nil) {
        current = CurrentVault(workspace ?? Self.openWorkspace())
        self.index = index
        for p in [Pad.scratch, .clipboard] { current.workspace.store(for: p).collectGarbage() }
        let scratch = current.workspace.store(for: .scratch)
        let first = scratch.newestNote ?? scratch.create()
        noteID = first.id
        window = ContextPanel(
            contentRect: NSRect(origin: .zero, size: WindowPlacement.fittedSize(in: WindowPlacement.primaryVisible)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Context"
        // Zen canvas: no visible title bar. The traffic lights always show;
        // hiding them makes the window look broken.
        // the header when the pointer reaches the top edge.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isFloatingPanel = true
        window.level = .floating
        // A new autosave name: frames saved before the page was redrawn are small.
        WindowPlacement.place(window, autosaveName: live ? Self.frameName : nil)
        window.isMovableByWindowBackground = false
        window.onSwipe = { [weak self] direction in self?.applySwipe(direction) }
        ContextTheme.themeChanged()
        editor.window = window
        editor.onTyped = { [weak self] in
            self?.clearHandoffNotice()
            self?.chrome.typing()
            self?.render(preservingFocus: true)
        }
        editor.onMoved = { [weak self] id in
            guard let self else { return }
            guard case .note(let pad, let note) = id else {
                movedAway = (.note(self.pad, noteID), id)
                return
            }
            if let opener, (opener.pad, opener.note) == (self.pad, noteID) {
                self.opener = NoteOpener(pad: pad, note: note, name: opener.name)
            }
            self.pad = pad
            noteID = note
        }
        editor.onLocked = { [weak self] locked in
            guard let self else { return }
            let message = AIState.failed(OpenNotes.lockedMessage)
            if locked { clearHandoffNotice() }
            guard aiState == (locked ? .idle : message) else { return }
            aiState = locked ? message : .idle
            render(preservingFocus: true)
        }
        openNotes.beforeLeaving = { [weak self] window in
            guard let self, window == nil || window === self.window else { return }
            walkthrough?.model.clearReferences()
        }
        openNotes.onSaved = { [weak self] in
            self?.refreshProjectFile()
            if self?.index != nil { self?.notices.remember() }
        }
        openNotes.held.showHistory = { [weak self] in self?.showAIHistory(turn: $0) }
        openNotes.onPadChanged = { [weak self] pad in
            guard let self else { return }
            if pad == self.pad { self.render(preservingFocus: true) }
            self.library.model?.padChanged(pad)
        }
        projects.registry = { [weak self] in self?.libraryRegistry }
        render()
        installPrompt()
        applyLook()
        updatePin()
    }

    /// The base vault from Settings (default `~/Context`), after a one-time
    /// move of legacy `notes.json` content into it.
    static func openWorkspace(at root: URL? = nil) -> Workspace {
        let vault = BaseVault(root: root ?? ContextSettings.shared.baseVaultPath.map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? BaseVault.defaultRoot)
        if let legacy = NotesJSONMigration.legacyFile {
            _ = try? NotesJSONMigration.run(from: legacy, into: vault)
        }
        return Workspace(vault: vault)
    }

    /// Switches to another base-vault folder. Files in the old folder stay
    /// where they are.
    func switchVault(to url: URL) {
        guard !mustSettle else {
            Task { if await settle() { goTo(vault: url) } }
            return
        }
        goTo(vault: url)
    }

    private func goTo(vault url: URL) {
        guard use(Self.openWorkspace(at: url)) else {
            alert("Context couldn’t save a copy of your edits or pause work on a plan. The current vault is still open. Check that you can write to its folder and try again. To resume a paused plan, hand it over again.")
            return
        }
        ContextSettings.shared.baseVaultPath = url.path
        ContextSettings.shared.save()
        VaultRelayer.panel?.refreshVaultPath()
    }

    /// Everything on screen, and the index, is of this vault from now on.
    @discardableResult
    func use(_ next: Workspace) -> Bool {
        endWalkthrough()
        pageRequests.close()
        guard openNotes.finishEditingVault() else { return false }
        let previous = workspace
        current.workspace = next
        if previous !== next { previous.releaseClosedPads() }
        notices.forget()
        openNotes.forgetAll()
        undoElsewhere.removeAllActions()
        movedAway = nil
        opener = nil
        library.model?.vaultSwitched()
        commandTimers.removeAll()
        pad = .scratch
        noteID = store.newestNote?.id ?? store.create().id
        afterNavigate()
        startIndex()
        return true
    }

    /// A board in the Library has to be saved before Context goes on, and what
    /// was typed in notes of linked vaults.
    var boardMustSettle: Bool { library.model?.file.mustSettle == true }
    private var mustSettle: Bool { boardMustSettle || library.model?.linkedMustSettle == true }
    func settleBoard() async -> Bool { await library.model?.settleBoard() ?? true }

    private func settle(toQuit: Bool = false) async -> Bool {
        guard let library = library.model else { return true }
        guard await library.settleBoard(toQuit: toQuit) else { return false }
        await library.settleLinked()
        return true
    }

    private var isAskedToQuit = false

    /// A failed pause at willTerminate would be too late to keep the
    /// editor open. Let the person decide while the typing is still here.
    var quitDespiteUnsavedNotes: () -> Bool = {
        let alert = NSAlert()
        alert.messageText = "Context couldn’t finish saving your notes."
        alert.informativeText = "If you quit, you may lose edits and an AI may see an older version of a plan. Even if you keep Context open, you’ll need to hand over any paused plans again."
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func canLeaveNotes() -> Bool {
        openNotes.beforeLeaving?(nil)
        return openNotes.finishEditingVault() || quitDespiteUnsavedNotes()
    }

    /// The one way out. A board or a linked note that is being saved comes
    /// first: `.terminateLater`, and `reply` says whether to quit then. Then
    /// the notes of this vault, with what was typed meanwhile. A second ⌘Q
    /// changes nothing.
    func shouldQuit(_ reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply {
        guard !isAskedToQuit else { return .terminateCancel }
        library.model?.editor.commitComposition()
        isAskedToQuit = true
        guard mustSettle else {
            defer { isAskedToQuit = false }
            return canLeaveNotes() ? .terminateNow : .terminateCancel
        }
        Task {
            let finished = await settle(toQuit: true) && canLeaveNotes()
            isAskedToQuit = false
            reply(finished)
        }
        return .terminateLater
    }

    /// The last save, and then the index is closed.
    func quit() {
        endWalkthrough()
        pageRequests.close()
        hideFinder()
        flushNow()
        openNotes.save(certain: true)
        index?.closeForQuit()
    }

    // MARK: - Pads and commands

    /// Applies one command through the workspace. Failures (a note
    /// deleted under us) are dropped; the next render shows the truth.
    @discardableResult
    func apply(_ command: ContextCommand) -> CommandResult? {
        let result = try? workspace.apply(command)
        openNotes.followAll(asStep: false)
        return result
    }

    private func setText(_ text: String) {
        editor.typed(text)
        openNotes.save()
    }

    var pads: [Pad] { workspace.pads }

    func switchPad(_ next: Pad) {
        flushNow()
        pad = next
        noteID = store.newestNote?.id ?? store.create().id
        afterNavigate()
        refreshProjectFile()
        show()
    }

    func switchPad(number: Int) {
        let all = pads
        guard number >= 1, number <= all.count else { return }
        switchPad(all[number - 1])
    }

    func promptNewProject() {
        let alert = NSAlert()
        alert.messageText = "New Project"
        alert.informativeText = "A project keeps the live context you want your AI tools to see."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Project name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard case .project(let name)? = apply(.createProject(name: field.stringValue)) else {
            self.alert("Use a name with letters or numbers.")
            return
        }
        switchPad(.project(name))
    }

    /// Clipboard history: every copy becomes an editable note in the
    /// Clipboard pad, except secrets password managers mark as concealed.
    func startClipboardHistory() {
        guard ContextSettings.shared.clipboardHistory else {
            clipboard.stop()
            return
        }
        clipboard.start { [weak self] text in
            guard let self else { return }
            guard case .note? = self.apply(.captureClip(text: text)) else { return }
            if self.pad == .clipboard, !self.window.isKeyWindow {
                self.noteID = self.store.liveNotes.first?.id ?? self.noteID
                self.render()
            }
        }
    }

    /// A note deleted outside is still the one on the page.
    var note: ContextNote { store.note(id: noteID) ?? ContextNote(id: noteID, text: editor.text) }

    func show() {
        flushNow()
        projectInfoCache = nil
        refreshProjectFile()
        openNotes.checkFiles()
        if openNotes.text(of: openID) == nil {
            noteID = store.newestNote?.id ?? store.create().id
        }
        render(preservingFocus: true)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Opens or closes the settings panel. The window grows to the right to
    /// make room, so the text doesn't move, and gives the room back after.
    func toggleInspector() {
        inspectorOpen.toggle()
        var frame = window.frame
        frame.size.width += inspectorOpen ? NoteInspector.width : -NoteInspector.width
        if let screen = window.screen?.visibleFrame, frame.maxX > screen.maxX {
            frame.origin.x = max(screen.minX, screen.maxX - frame.width)
        }
        window.setFrame(frame, display: true, animate: true)
        render(preservingFocus: true)
    }

    func toggle() {
        guard window.isVisible else {
            resetPointerFromMouseLocation()
            show()
            return
        }
        endWalkthrough()
        pageRequests.close()
        hideFinder()
        flushNow()
        window.orderOut(nil)
    }

    /// Recomputes the hover bands from where the pointer really is, so
    /// reopening the overlay never resurrects a header left up before.
    func resetPointerFromMouseLocation() {
        guard let content = window.contentView else {
            chrome.pointer(nil, height: window.frame.height)
            return
        }
        let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let point = content.convert(inWindow, from: nil)
        guard content.bounds.contains(point) else {
            chrome.pointer(nil, height: content.bounds.height)
            return
        }
        let fromTop = content.isFlipped ? point.y : content.bounds.height - point.y
        chrome.pointer(CGPoint(x: point.x, y: fromTop), height: content.bounds.height)
    }

    /// Commits text an input method is still composing into the current
    /// note. Marked text is provisional and never reaches the store on
    /// its own; leaving the note would lose it.
    func commitMarkedText() {
        editor.commitComposition()
    }

    /// Puts the keyboard back in the text and drops any header pin a
    /// focused header control held.
    func focusTextView() {
        chrome.setKeyboardPinned(false)
        let focus = { [weak self] in
            guard let self, walkthrough == nil, let tv = ContextTextView.active, tv.window === window else { return }
            window.makeFirstResponder(tv)
        }
        focus()
        DispatchQueue.main.async(execute: focus)
    }

    func updatePin() {
        window.level = ContextSettings.shared.pinOnTop ? .screenSaver : .floating
    }

    func applyLook() {
        render(preservingFocus: true)
        ContextTheme.themeChanged()
    }

    // MARK: - Note ops

    func openDailyNote() {
        flushNow()
        do {
            let result = try workspace.apply(.openDailyNote(date: Date(), timeZone: .current))
            switchPad(.scratch)
            if case .note(let id) = result { noteID = id }
            render()
            show()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't open the daily note."
            alert.runModal()
        }
    }

    func newNoteFromTemplate() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.text]
        picker.allowsMultipleSelection = false
        picker.message = "Choose a Markdown or text template. {{date}} expands to today's date."
        guard picker.runModal() == .OK, let url = picker.url else { return }
        do {
            let template = try String(contentsOf: url, encoding: .utf8)
            flushNow()
            let result = try workspace.apply(.createFromTemplate(template, date: Date(), timeZone: .current))
            switchPad(.scratch)
            if case .note(let id) = result { noteID = id }
            render()
            show()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't create a note from this template."
            alert.runModal()
        }
    }

    func newNote() {
        endWalkthrough()
        pageRequests.close()
        commitMarkedText()
        flushNow()
        // An empty current note is reused, not stacked: double-clicking
        // plus (or pressing ⌘N twice) makes at most one new note.
        if !pad.isProject, note.text.isEmpty {
            render()
            show()
            focusTextView()
            return
        }
        if pad.isProject { pad = .scratch }
        guard case .note(let id)? = apply(.createNote(pad, text: "")) else { return }
        noteID = id
        render()
        show()
        focusTextView()
    }

    func nextNote() {
        let live = store.liveNotes
        guard let idx = live.firstIndex(where: { $0.id == noteID }) else {
            if live.isEmpty { newNote() }
            return
        }
        if idx + 1 < live.count {
            noteID = live[idx + 1].id
            afterNavigate()
        } else if !pad.isProject {
            newNote()
        }
    }

    func prevNote() {
        let live = store.liveNotes
        guard let idx = live.firstIndex(where: { $0.id == noteID }), idx > 0 else { return }
        noteID = live[idx - 1].id
        afterNavigate()
    }

    private func afterNavigate() {
        endWalkthrough()
        pageRequests.close()
        flushNow()
        render()
        chrome.flashPosition()
    }

    func trashCurrent() {
        commitMarkedText()
        flushNow()
        trash(pad, id: noteID)
    }

    /// The overlay goes on to another note if this one is on its page.
    func trash(_ pad: Pad, id: UUID) {
        apply(.trash(pad, id: id))
        if pad == self.pad, id == noteID { noteID = store.newestNote?.id ?? store.create().id }
        render()
    }

    /// Back in its pad, and on the page if `reopening`.
    func restore(_ pad: Pad, id: UUID, reopening: Bool) {
        flushNow()
        apply(.restore(pad, id: id))
        if reopening { (self.pad, noteID) = (pad, id) }
        render()
    }

    func onTextChange(_ text: String) {
        editor.typed(text)
    }

    // MARK: - Coalesced persistence

    /// Immediate flush for navigate/new/terminate paths. Commits any
    /// text still being composed first, so no path that leaves the note
    /// through here can lose it.
    func flushNow() {
        commitMarkedText()
        openNotes.save()
    }

    // MARK: - Extensions

    var jsExtensions: [JSExtension.Script] { [] }

    // MARK: - Slash commands

    /// Explicit text commands share the Workspace mutation path and native undo.
    func runSlashCommand(name: String, tokenRange: NSRange, now: Date = Date()) {
        if let tv = ContextTextView.active, tv.window === window, tv.hasMarkedText() { return }
        // What the page leaves out is no part of the text a command works on.
        let head = (openText as NSString).substring(to: NoteOrigin.hiddenLength(in: openText as NSString))
        let fullText = (openText as NSString).substring(from: (head as NSString).length)
        guard tokenRange.location >= (head as NSString).length else { return }
        let tokenRange = NSRange(location: tokenRange.location - (head as NSString).length, length: tokenRange.length)
        // The text may have changed under an open `::` list.
        guard NSMaxRange(tokenRange) <= (fullText as NSString).length,
              (fullText as NSString).substring(with: tokenRange).hasPrefix("::") else { return }
        let chars = Array(fullText)
        let intRange = Range(tokenRange, in: fullText).map {
            fullText.distance(from: fullText.startIndex, to: $0.lowerBound)..<fullText.distance(from: fullText.startIndex, to: $0.upperBound)
        }
        guard let range = intRange else { return }
        let input = String(chars[..<range.lowerBound]) + String(chars[range.upperBound...])
        let edit: SlashCommand.Edit
        if let result = TextCalculation.run(name: name, text: input) {
            edit = SlashCommand.Edit(tokenRange: range, replacement: result, fullText: nil)
        } else if name == "timer" {
            let started = commandTimers[noteID] ?? now
            commandTimers[noteID] = started
            edit = SlashCommand.Edit(tokenRange: range, replacement: NoteTimer.format(now.timeIntervalSince(started)), fullText: nil)
        } else if let result = SlashCommand.run(name: name, tokenRange: range, fullText: fullText, selection: nil) {
            edit = result
        } else { return }
        if let transformed = edit.fullText {
            applyCommandText(head + transformed, name: name)
        } else if let range = edit.tokenRange {
            var updated = fullText
            let start = updated.index(updated.startIndex, offsetBy: range.lowerBound)
            let end = updated.index(updated.startIndex, offsetBy: range.upperBound)
            updated.replaceSubrange(start..<end, with: edit.replacement)
            applyCommandText(head + updated, name: name)
        }
        render(preservingFocus: true)
    }


    private func applyCommandText(_ text: String, name: String) {
        if let tv = ContextTextView.active, tv.window === window, tv.string == openText, !tv.hasMarkedText() {
            let all = NSRange(location: 0, length: (tv.string as NSString).length)
            if tv.shouldChangeText(in: all, replacementString: text) {
                tv.replaceCharacters(in: all, with: text)
                tv.didChangeText() // stageText through Workspace, including native undo/redo
                tv.undoManager?.setActionName(name)
            }
        } else {
            setText(text)
        }
    }

    // MARK: - OCR

    func handleImageDrop(_ image: NSImage) {
        Task { @MainActor in
            guard let text = await recognize(image) else { return }
            appendRecognizedText(text)
        }
    }

    /// Appends OCR text to the current note via the sanitize path.
    func appendRecognizedText(_ text: String) {
        let clean = PlainText.sanitize(text)
        guard !clean.isEmpty else { return }
        let base = openText
        let next = base.isEmpty ? clean : base + "\n" + clean
        setText(next)
        render(preservingFocus: true)
    }

    /// Screenshot region → text: hides the overlay so it is not in the
    /// shot, runs the system crosshair picker, OCRs the capture into the
    /// current note, then reshows. Esc in the picker cancels cleanly.
    func captureScreenshotToText() {
        endWalkthrough()
        pageRequests.close()
        hideFinder()
        flushNow()
        window.orderOut(nil)
        // Small delay so the panel is gone before the picker arms.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                await self.runCapture()
                self.show()
            }
        }
    }

    private func runCapture() async {
        let output = ScreenshotCapture.tempFileURL()
        defer { ScreenshotCapture.cleanup(at: output) }
        let ok = await withCheckedContinuation { cont in
            // No time limit: it waits for the person to choose a region.
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = ScreenshotCapture.arguments(outputPath: output.path)
            proc.terminationHandler = { cont.resume(returning: $0.terminationStatus == 0) }
            do { try proc.run() } catch { cont.resume(returning: false) }
        }
        guard ok, ScreenshotCapture.isUsableCapture(at: output),
              let image = NSImage(contentsOf: output),
              let text = await recognize(image), !text.isEmpty
        else { return }
        appendRecognizedText(text)
    }

    private func recognize(_ image: NSImage) async -> String? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return await withCheckedContinuation { cont in
            let req = VNRecognizeTextRequest { req, _ in
                let s = req.results?.compactMap({ $0 as? VNRecognizedTextObservation })
                    .compactMap({ $0.topCandidates(1).first?.string }).joined(separator: "\n")
                cont.resume(returning: s)
            }
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            DispatchQueue.global(qos: .userInitiated).async {
                try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
            }
        }
    }

    // MARK: - Export

    func export(kind: NoteExport.ExportKind) {
        let panel = NSSavePanel()
        switch kind {
        case .txt: panel.nameFieldStringValue = "note.txt"
        case .markdown: panel.nameFieldStringValue = "note.md"
        case .pdf: panel.nameFieldStringValue = "note.pdf"
        }
        if let last = ContextSettings.shared.lastExportDirectory {
            panel.directoryURL = URL(fileURLWithPath: last, isDirectory: true)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        ContextSettings.shared.lastExportDirectory = url.deletingLastPathComponent().path
        ContextSettings.shared.save()
        do {
            try NoteExport.writeFile(note, kind: kind, to: url)
        } catch {
            alert("Could not write that export. Check the folder and try again.")
        }
    }

    /// One-click export: writes straight to the last folder (else
    /// Downloads) with a title-slug name, reveals in Finder. No panel.
    func quickExport(kind: NoteExport.ExportKind) {
        let dir = NoteExport.defaultFolder(lastUsed: ContextSettings.shared.lastExportDirectory)
        let dest = NoteExport.quickDestination(for: note, kind: kind, in: dir)
        do {
            try NoteExport.writeFile(note, kind: kind, to: dest)
            ContextSettings.shared.lastExportDirectory = dir.path
            ContextSettings.shared.save()
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        } catch {
            alert("Could not write \(dest.lastPathComponent) to \(dir.path). Check the folder and try again.")
        }
    }

    func copyNote() { NoteExport.copyToClipboard(note) }

    func sendToAppleNotes() {
        Task {
            do {
                try await NoteExport.sendToAppleNotes(note)
            } catch let e as NoteExport.ExportError {
                alert(e.message)
            } catch {
                alert(Handoff.UnavailableReason.notesScriptFailed.message)
            }
        }
    }

    func sendToObsidian() {
        let env = Handoff.Environment.live()
        let path = LinkedVaultRegistry.standard?.obsidianFolder?.path
        let reason = Handoff.checkVault(path: path, env: env)
        switch reason {
        case nil:
            do {
                try NoteExport.sendToObsidian(note, vault: URL(fileURLWithPath: path!))
            } catch let e as NoteExport.ExportError {
                alert(e.message)
            } catch {
                alert("Could not write to the Obsidian vault folder.")
            }
        case .vaultUnset, .vaultMissing:
            // No usable vault: offer the picker once, then send.
            pickVaultAndSend()
        case .some(let r):
            alert(r.message)
        }
    }

    private func pickVaultAndSend() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = "Choose your Obsidian vault folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? LinkedVaultRegistry.standard?.linkObsidian(folder: url)
        do {
            try NoteExport.sendToObsidian(note, vault: url, createIfMissing: true)
        } catch let e as NoteExport.ExportError {
            alert(e.message)
        } catch {
            alert("Could not write to the Obsidian vault folder.")
        }
    }

    func sendToBear() {
        do {
            try NoteExport.sendToBear(note)
        } catch let e as NoteExport.ExportError {
            alert(e.message)
        } catch {
            alert(Handoff.UnavailableReason.bearMissing.message)
        }
    }

    func alert(_ message: String) {
        let a = NSAlert()
        a.messageText = "Context"
        a.informativeText = message
        a.runModal()
    }

    func openVoid() {
        let vc = VoidWindowController(workspace: workspace, pad: pad) { [weak self] id in
            self?.noteID = id
            self?.afterNavigate()
            self?.show()
        }
        vc.show()
    }

    func openSettings() { SettingsWindowController.shared.show() }

    /// Tests pass a temp registry so the Library never reads the real one.
    var libraryRegistry: LinkedVaultRegistry? = .standard
    private(set) lazy var library: LibraryWindowController = {
        let library = LibraryWindowController(workspace: currentWorkspace, registry: libraryRegistry, notes: openNotes)
        library.fitPrompt = { [weak self] in self?.fitPrompt(&$0) }
        return library
    }()

    func openLibrary() {
        flushNow()
        library.show()
    }

    // MARK: - URL scheme actions

    func newNoteWithText(_ text: String?) {
        pad = .scratch
        if case .note(let id)? = apply(.createNote(.scratch, text: text ?? "")) { noteID = id }
        render()
        show()
    }

    /// Tests replace the modal alert so a missing note can be asserted
    /// without a dialog.
    var missingNoteAlert: ((String) -> Void)?

    /// Shows one existing note another app named (D11: Context comes
    /// forward, cursor in the note). Pads open here, project documents
    /// in the Library. Typing in the current note is saved first; a
    /// missing note leaves it exactly as it was. Returns true when a
    /// note was shown. `openedBy` is the app that asked, if it said so; its
    /// name stays at the bottom of the page until another note is there.
    @discardableResult
    func showNote(path: String, openedBy: String? = nil) -> Bool {
        if openNote(path: path, openedBy: openedBy) { return true }
        sayMissing("That note isn't in Context anymore.")
        return false
    }

    func sayMissing(_ message: String) {
        if let missingNoteAlert { missingNoteAlert(message) } else { alert(message) }
    }

    /// The same without a word when the note is missing.
    func openNote(path: String, openedBy: String? = nil) -> Bool {
        openDestination(path: path, openedBy: openedBy) != nil
    }

    enum Destination {
        case editor(Pad, UUID)
        case library(LibraryItemID)
    }

    /// Remember which window actually received this request. The other one
    /// can have the same note open already.
    func openDestination(path: String, openedBy: String?, expecting: NoteLocation? = nil) -> Destination? {
        if expecting != nil, !pageRequests.canNavigate(self) { return nil }
        pageRequests.invalidateOriginal()
        endWalkthrough()
        flushNow()
        guard let found = workspace.locate(relativePath: path), expecting == nil || found == expecting else { return nil }
        switch found {
        case .note(let target, let id):
            // One with a screen of its own, such as a pack, shows it.
            if LibraryKindViews.has(.note(target, id), text: workspace.store(for: target).note(id: id)?.text ?? "") {
                library.show(selecting: .note(target, id))
                return .library(.note(target, id))
            }
            pad = target
            noteID = id
            let name = openedBy.map { CleanText.line($0, limit: 60) } ?? ""
            opener = name.isEmpty ? nil : NoteOpener(pad: target, note: id, name: name)
            render() // target rendered before the window fronts (no flash)
            show()
            return .editor(target, id)
        case .document(let project, let fileName):
            library.show(selecting: .doc(project: project, fileName: fileName))
            return .library(.doc(project: project, fileName: fileName))
        }
    }

    func appendToCurrent(_ text: String) {
        let base = openText
        let next = base.isEmpty ? text : base + "\n" + text
        setText(next)
        render(preservingFocus: true)
        show()
    }

    // MARK: - Swipe

    private func applySwipe(_ direction: SwipeNavigation.Direction) {
        switch direction {
        case .next: nextNote()
        case .previous: prevNote()
        }
    }

    // MARK: - Render

    func render(preservingFocus: Bool = false) {
        if editor.note != openID { endWalkthrough(); pageRequests.close(); clearHandoffNotice() }
        if let opener, (opener.pad, opener.note) != (pad, noteID) { self.opener = nil }
        editor.show(openID)
        let origin = NoteOrigin(editor.text as NSString)
        let place = store.place(of: noteID)
        let view = ContextEditorRoot(
            controller: self,
            chrome: chrome,
            editor: editor,
            pad: pad,
            pads: pads,
            project: cachedProjectInfo,
            inspectorOpen: inspectorOpen,
            aiState: aiState,
            handoffNotice: handoffNotice,
            liveCount: place?.count ?? 1,
            noteIndex: place?.index ?? 0,
            maker: origin?.maker,
            request: origin?.request,
            opener: shownOpener?.name
        )
        if placedOpener != shownOpener {
            placedOpener = shownOpener
            prompt.place()
        }
        if let hosting {
            hosting.rootView = view
        } else {
            let h = NSHostingView(rootView: view)
            h.translatesAutoresizingMaskIntoConstraints = false
            let container = ZenContainerView(frame: window.contentLayoutRect)
            container.onPointer = { [weak self] point, height in self?.chrome.pointer(point, height: height) }
            container.addSubview(h)
            NSLayoutConstraint.activate([
                h.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                h.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                h.topAnchor.constraint(equalTo: container.topAnchor),
                h.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            window.contentView = container
            hosting = h
        }
        _ = preservingFocus
    }
}

/// Status-bar extra. Click toggles the overlay; menu offers show/new/quit.
/// Lives in the same file as the window controller so actions stay wired.
@MainActor
final class ContextStatusItem: NSObject {
    private var item: NSStatusItem?
    private var onToggle: (() -> Void)?
    private var onNewNote: (() -> Void)?

    func install(toggle: @escaping () -> Void, newNote: @escaping () -> Void) {
        guard ContextSettings.shared.showMenuBarExtra else { return }
        remove()
        onToggle = toggle
        onNewNote = newNote
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        ContextMark.apply(to: item.button)
        item.button?.action = #selector(handle(_:))
        item.button?.target = self
        let menu = NSMenu()
        let show = NSMenuItem(title: "Show Context", action: #selector(showAction(_:)), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        let fresh = NSMenuItem(title: "New Note", action: #selector(newAction(_:)), keyEquivalent: "")
        fresh.target = self
        menu.addItem(fresh)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        self.item = item
    }

    /// Live add/remove when Settings toggles the icon. No restart needed.
    func refresh(toggle: @escaping () -> Void, newNote: @escaping () -> Void) {
        if ContextSettings.shared.showMenuBarExtra {
            install(toggle: toggle, newNote: newNote)
        } else {
            remove()
        }
    }

    func remove() {
        if let item {
            NSStatusBar.system.removeStatusItem(item)
        }
        item = nil
        onToggle = nil
        onNewNote = nil
    }

    @objc private func handle(_ sender: Any?) { onToggle?() }
    @objc private func showAction(_ sender: Any?) { onToggle?() }
    @objc private func newAction(_ sender: Any?) { onNewNote?() }
}
