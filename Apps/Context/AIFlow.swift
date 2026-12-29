import AppKit
import ContextAI
import ContextDomain
import ContextStore
import ContextVault

/// Where an accepted proposal lands.
struct AITarget: Equatable {
    var pad: Pad
    var noteID: UUID
    var label: String
}

enum AIState: Equatable {
    case idle
    case thinking(String)
    case ready(Proposal, AITarget)
    case failed(String)
}

extension ContextWindowController {
    /// AI actions that make sense on the current pad.
    var aiActions: [AIAction] {
        if pad.isProject { return [.summarize, .tidy, .compact] }
        return [.summarize, .tidy] + workspace.projects.map { AIAction.extract(project: $0) }
    }

    /// What an AI may never see, as everywhere else in Context.
    static func textGuard(_ vault: BaseVault) -> TextGuard {
        TextGuard(
            isPrivate: { !mayRead($0, of: nil, in: vault) },
            cover: { BlackOut.cover($0).text },
            holdsMark: { BlackOut.holdsMark($0) },
            coverAll: { BlackOut.cover($0).map(\.text) },
            coverShapes: { BlackOut.coverShapes($0).text },
            coverTogether: { BlackOut.coverTogether($0, $1, hiding: $2) },
            speaksOfSecret: { BlackOut.speaksOfSecret($0) })
    }

    /// Whether Context's own model may get this text of a note, right now: by its
    /// words, by the folder its file is in, and by what the person listed under
    /// "No AI ever sees". A pack marked Client data is only for the AIs on its
    /// list, and this model has no name to be there under. Quick enough for the main thread. What a companion says
    /// needs the file read, and `isPrivateNow` asks that as well.
    nonisolated static func mayRead(_ text: String, of file: URL?, in vault: BaseVault) -> Bool {
        guard let hidden = try? vault.hiddenFromAIs() else { return false }
        return mayRead(text, of: file, hidden: hidden)
    }

    /// The same question with the list already read, for a caller that asks
    /// on every key and keeps the list for a moment.
    nonisolated static func mayRead(_ text: String, of file: URL?, hidden: HiddenFromAIs) -> Bool {
        guard !hidden.hides(text: text), PackManifest.mayOpen(text, ai: nil) else { return false }
        return file.map { !hidden.hides(at: $0) } ?? true
    }

    func runAI(_ action: AIAction) {
        // Another program may have made the note private a moment ago.
        commitMarkedText()
        openNotes.beforeChange()
        aiTask?.cancel()
        let text = note.text
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            aiState = .failed("This note is empty.")
            render(preservingFocus: true)
            return
        }
        guard PackManifest.mayOpen(text, ai: nil) else {
            aiState = .failed(AIActionError.clientData.message)
            render(preservingFocus: true)
            return
        }
        do { _ = try workspace.vault.hiddenFromAIs() } catch {
            aiState = .failed(HiddenListError.messageForPerson)
            render(preservingFocus: true)
            return
        }
        var target = AITarget(pad: pad, noteID: noteID, label: "this note")
        var projectContext: String?
        if case .extract(let project) = action {
            let store = workspace.store(for: .project(project))
            store.reloadFromDisk()
            let contextNote = store.liveNotes.first ?? store.create()
            target = AITarget(pad: .project(project), noteID: contextNote.id, label: "\(project)'s context")
            projectContext = contextNote.text
        }
        aiState = .thinking("\(action.title) with \(AIConfig.model.model)…")
        render(preservingFocus: true)
        let actions = AIActions(client: aiClient(), textGuard: Self.textGuard(workspace.vault))
        let sent = (pad: pad, id: noteID), other = target, workspace = workspace
        let refusal: @Sendable () async -> AIActionError? = {
            if let why = await Self.whyKept(sent.pad, sent.id, in: workspace) { return why }
            guard other.noteID != sent.id || other.pad != sent.pad else { return nil }
            return await Self.isPrivateNow(other.pad, other.noteID, in: workspace) ? .privateProject : nil
        }
        // A job over the ask-before limit is asked at this action's
        // own window, carried by this task only.
        let askWindow = LargeJobWindowBox(window)
        let sourceNoteID = noteID
        aiTask = Task { @MainActor [weak self] in
            await LargeJobWindow.$current.withValue(askWindow) {
                do {
                    let proposal = try await actions.propose(action, note: text, projectContext: projectContext, noteID: sourceNoteID, refusal: refusal)
                    guard !Task.isCancelled, let self else { return }
                    self.aiState = proposal.isNoChange
                        ? .failed("\(action.title): nothing to change.")
                        : .ready(proposal, target)
                } catch is CancellationError {
                    return
                } catch let error as ModelError {
                    self?.aiState = .failed(error.message)
                } catch let error as AIActionError {
                    self?.aiState = .failed(error.message)
                } catch {
                    self?.aiState = .failed("The AI request failed.")
                }
                self?.render(preservingFocus: true)
            }
        }
    }

    /// Asks the file too: another program may have made the note private, or
    /// moved it to a folder no AI ever sees, and Context reads that only later.
    ///
    /// A companion can make it private too. One that leaves only parts out
    /// counts as well, because an action sends the whole note.
    static func isPrivateNow(_ pad: Pad, _ id: UUID, in workspace: Workspace) async -> Bool {
        let store = workspace.store(for: pad), vault = workspace.vault
        if let file = store.file(id: id) {
            let isPrivate = await withCheckedContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async {
                    // It may go by another name now. One that is gone says nothing.
                    let there = FileManager.default.fileExists(atPath: file.url.path) ? file.url : file.identity?.location(in: vault)
                    done.resume(returning: there.map { file in
                        guard let data = try? Data(contentsOf: file), let hidden = try? vault.hiddenFromAIs(), !hidden.hides(file, data),
                              PackManifest.mayOpen(String(decoding: data, as: UTF8.self), ai: nil) else { return true }
                        return CompanionRule(vault: vault).verdict(for: file, bytes: data) != .whole
                    } ?? false)
                }
            }
            if isPrivate { return true }
        }
        // One that isn't saved yet will be in the pad's folder.
        return store.note(id: id).map { !mayRead($0.text, of: store.folder, in: vault) } ?? false
    }

    /// `isPrivateNow` with the reason to tell. Nil when the note may go.
    static func whyKept(_ pad: Pad, _ id: UUID, in workspace: Workspace) async -> AIActionError? {
        guard await isPrivateNow(pad, id, in: workspace) else { return nil }
        let text = workspace.store(for: pad).note(id: id)?.text ?? ""
        return PackManifest.mayOpen(text, ai: nil) ? .privateNote : .clientData
    }

    func cancelAI() {
        aiTask?.cancel()
        aiTask = nil
        aiState = .idle
        render(preservingFocus: true)
    }

    /// Applies the proposal as one undoable edit. For the open note the
    /// edit goes through the text view, so ⌘Z undoes it natively; for
    /// another pad it goes through the command path, and ⌘Z takes back just
    /// that change (`ProposalUndo.swift`). If the target changed while the model was thinking, nothing
    /// is applied.
    func acceptProposal() {
        guard case .ready(let proposal, let target) = aiState else { return }
        flushNow()
        let store = workspace.store(for: target.pad)
        guard store.note(id: target.noteID)?.text == proposal.original else {
            aiState = .failed("\(target.label.capitalized) changed while the AI was working. Run it again.")
            render(preservingFocus: true)
            return
        }
        if target.pad == pad, target.noteID == noteID, let tv = ContextTextView.active, tv.string == LineEndings.plain(proposal.original) {
            let all = NSRange(location: 0, length: (tv.string as NSString).length)
            tv.window?.makeFirstResponder(tv)
            if tv.shouldChangeText(in: all, replacementString: proposal.proposed) {
                tv.replaceCharacters(in: all, with: proposal.proposed)
                tv.didChangeText()
                tv.undoManager?.setActionName(proposal.action.title)
            }
        } else {
            apply(.setText(target.pad, id: target.noteID, text: proposal.proposed))
            rememberForUndo(proposal, target)
            if target.pad.isProject { projects.refreshSoon(workspace.project(target.pad.title), workspace: workspace) }
        }
        WriterLedger.shared.wrote(proposal.proposed, replacing: proposal.original, in: workspace.store(for: target.pad).fileURL(id: target.noteID).flatMap(workspace.vault.relativePath(of:)))
        aiState = .idle
        render(preservingFocus: true)
    }

    func rejectProposal() {
        aiState = .idle
        render(preservingFocus: true)
    }
}
