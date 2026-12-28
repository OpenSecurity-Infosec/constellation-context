import ContextDomain
import Foundation

/// One ⌘Z on a page: the edit, and where the selection was around it.
struct EditStep: Equatable {
    var edit: TextEdit
    var before: NSRange
    var after: NSRange
    /// As the menu has it: "Undo Typing".
    var name = "Typing"
    /// Not an edit to this page: an AI's change to another note, accepted
    /// here. It is taken back by its own undo manager, in its turn.
    var isElsewhere = false
    /// An AI's changes to this page that this step kept: they wait again
    /// after ⌘Z.
    var kept: Set<HeldKey> = []
    /// Does such a change again, once it was taken back. Nil when it can't be.
    var again: StepAgain?
    /// Vim's cursor and marks from before one of its steps.
    var vim: VimMoment?
    /// Vim's step isn't over: one stay in insert mode is one step.
    var isOpen = false

    /// One letter typed or deleted, however many code units it has.
    var isOneLetter: Bool {
        guard edit.changes.count == 1, let change = edit.changes.first, change.old.isEmpty || change.new.isEmpty else { return false }
        let letter = String(decoding: change.old + change.new, as: UTF16.self)
        return letter.count == 1 && letter != "\n"
    }

    /// Letters typed one after another are one step, and so are letters
    /// deleted one after another. Moving the caret away starts a new one.
    func joined(with next: EditStep) -> EditStep? {
        guard name == next.name, next.isOneLetter, next.before == after,
              edit.changes.count == 1, var change = edit.changes.first, let more = next.edit.changes.first else { return nil }
        if change.old.isEmpty, more.old.isEmpty, more.at == change.at + change.new.count {
            change.new += more.new
        } else if change.new.isEmpty, more.new.isEmpty, more.end == change.at {
            change.old = more.old + change.old
            change.at = more.at
        } else {
            return nil
        }
        return EditStep(edit: TextEdit(changes: [change]), before: before, after: next.after, name: name)
    }

    /// This step going on with another edit, whatever it is.
    func continued(with next: EditStep) -> EditStep {
        var step = self
        step.edit = edit.followed(by: next.edit)
        step.after = next.after
        return step
    }

    /// The steps behind and ahead of a page after an outside change to it, as
    /// if that change had been there first. Where a step and the change touch
    /// the same words the step gives way; one with nothing left goes.
    static func moved(_ steps: [EditStep], _ undone: [EditStep], over outside: TextEdit) -> ([EditStep], [EditStep]) {
        func place(_ range: NSRange, _ edit: TextEdit) -> NSRange {
            let start = edit.place(of: range.location, lineStart: false)
            return NSRange(location: start, length: max(0, edit.place(of: NSMaxRange(range), lineStart: false) - start))
        }
        var steps = steps, undone = undone
        // Where Vim's cursor and marks were is said in places that no longer hold.
        for i in steps.indices { steps[i].vim = nil }
        for i in undone.indices { undone[i].vim = nil }
        var change = outside
        for i in steps.indices.reversed() {
            let fitted = TextEdit.fit(weak: steps[i].edit.inverse, strong: change)
            steps[i].after = place(steps[i].after, change)
            steps[i].before = place(steps[i].before, fitted.strong)
            steps[i].edit = fitted.weak.inverse
            change = fitted.strong
        }
        change = outside
        for i in undone.indices.reversed() {
            let fitted = TextEdit.fit(weak: undone[i].edit, strong: change)
            undone[i].before = place(undone[i].before, change)
            undone[i].after = place(undone[i].after, fitted.strong)
            undone[i].edit = fitted.weak
            change = fitted.strong
        }
        return (steps.filter { !$0.edit.isEmpty || $0.isElsewhere }, undone.filter { !$0.edit.isEmpty || $0.isElsewhere })
    }
}

final class StepAgain: Equatable {
    let run: @MainActor () -> Void
    init(_ run: @escaping @MainActor () -> Void) { self.run = run }
    static func == (a: StepAgain, b: StepAgain) -> Bool { a === b }
}
