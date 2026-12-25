import AppKit
import ContextAI
import ContextStore

/// ⌘Z for an AI's change to a note that isn't on the page.
extension ContextWindowController {
    func rememberForUndo(_ proposal: Proposal, _ target: AITarget) {
        undoElsewhere.beginUndoGrouping()
        undoElsewhere.registerUndo(withTarget: self) { $0.takeBack(proposal, from: target) }
        undoElsewhere.setActionName(proposal.action.title)
        undoElsewhere.endUndoGrouping()
        if let tv = ContextTextView.active, tv.window === window { tv.recordElsewhere(proposal.action.title) }
    }

    /// Only what the AI changed goes; anything written since stays. Where
    /// that touched the same words nothing is changed at all.
    private func takeBack(_ proposal: Proposal, from target: AITarget) {
        flushNow()
        let store = workspace.store(for: target.pad)
        store.reloadFromDisk()
        guard let note = store.note(id: target.noteID), !note.isTrashed else {
            return say("\(target.label.capitalized) is gone, so there was nothing to take back.")
        }
        let now = LineEndings.plain(note.text), proposed = LineEndings.plain(proposal.proposed)
        let back = TextEdit.between(proposed, LineEndings.plain(proposal.original), wholeWords: true)
        let since = TextEdit.between(proposed, now, wholeWords: true)
        let fitted = TextEdit.fit(weak: back, strong: since)
        guard !fitted.clash else {
            return say("\(target.label.capitalized) was changed in the same place since, so the AI’s change was left in.")
        }
        apply(.setText(target.pad, id: target.noteID, text: LineEndings.restored(fitted.weak.applied(to: now), like: note.text)))
        projectChanged()
    }

    private func say(_ message: String) {
        aiState = .failed(message)
        render(preservingFocus: true)
    }
}
