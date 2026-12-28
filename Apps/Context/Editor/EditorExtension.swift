import AppKit
import ContextDomain

/// A part that adds to the editor without the editor knowing about it: a
/// ruler, a layer over the page, a key. Later features implement this and
/// are listed in `PlainTextEditor.extensions`; `ContextTextView` calls them
/// at the points below and nowhere else. Every method has an empty default.
///
/// Nothing an extension draws may enter `textStorage`: it is what gets saved.
@MainActor
protocol EditorExtension: AnyObject {
    /// Once, when the page is made: add a ruler or a layer.
    func install(textView: ContextTextView, scroll: NSScrollView)
    /// A key, after Vim has had its turn and before the text view's own.
    /// True takes the key. Not asked while an input method has marked text:
    /// its keys (Tab, Return) belong to the candidate list.
    func keyDown(_ event: NSEvent) -> Bool
    /// While this is true and Vim is not in the middle of a command,
    /// `keyDown` is asked before Vim: something on the page waits for a key.
    var comesBeforeVim: Bool { get }
    /// Esc, before Vim and before the page's own `onEscape`. True uses the
    /// press up. An extension never sets `onEscape` itself: SwiftUI sets that
    /// again on every update of the page. Not asked while composing.
    func escape() -> Bool
    /// The page's text changed, whoever changed it. After the page's own
    /// bookkeeping (saving, styling) is done.
    func textChanged(edit: TextEdit)
    /// The same, for a part that asks who it was: the person by hand, an undo
    /// or redo, or anybody else. The page calls only this one.
    func textChanged(edit: TextEdit, by source: HandHistory.Source)
    /// Another text was put in the page: another note, or the same one opened
    /// again. Nothing known about the old one holds.
    func textReplaced()
    /// The selection or the caret moved.
    func selectionChanged(_ range: NSRange)
    /// At the end of `refreshStyling`: `lines` is what was restyled, nil for
    /// the whole page. Display attributes only.
    func styling(storage: NSTextStorage, lines: NSRange?)
    /// The page was laid out, and only now is it known where its lines are:
    /// put what is drawn over them in its place. Inside the layout pass, so
    /// change nothing in `textStorage` here.
    func laidOut()
    /// It shows something on the page that waits for a key: faded words, a
    /// change it could make. Others keep theirs back, so there is one at a
    /// time (`ContextTextView.hasOffer`).
    var isOffering: Bool { get }
    /// It has a row of its own at the foot of the page, where the prompt box
    /// comes up. Post `PageFoot.changed` when that changes.
    var isAtFoot: Bool { get }
    /// Something else opens over the page. Not the person's "no".
    func stepAside()
}

extension EditorExtension {
    func install(textView: ContextTextView, scroll: NSScrollView) {}
    func keyDown(_ event: NSEvent) -> Bool { false }
    var comesBeforeVim: Bool { false }
    func escape() -> Bool { false }
    func textChanged(edit: TextEdit) {}
    func textChanged(edit: TextEdit, by source: HandHistory.Source) { textChanged(edit: edit) }
    func textReplaced() {}
    func selectionChanged(_ range: NSRange) {}
    func styling(storage: NSTextStorage, lines: NSRange?) {}
    func laidOut() {}
    var isOffering: Bool { false }
    var isAtFoot: Bool { false }
    func stepAside() { _ = escape() }
}

/// The foot of a page has room for one row.
enum PageFoot {
    static let changed = Notification.Name("ContextPageFootChanged")
}

extension ContextTextView {
    /// Whether another part than this one shows something that waits for a key.
    func hasOffer(besides part: EditorExtension) -> Bool { extensions.contains { $0 !== part && $0.isOffering } }
}

/// The editor's two switches that are read where they act. `Settings` keeps
/// the values in `general`; this tells the open pages after a change.
@MainActor
enum EditorSwitches {
    nonisolated static let changed = Notification.Name("ContextEditorSwitchesChanged")

    static var typewriterScroll: Bool { ContextSettings.shared.general.typewriterScroll }
    static var spelling: Bool { ContextSettings.shared.general.spelling }

    /// Call after `general.typewriterScroll` or `general.spelling` changed.
    static func didChange() { NotificationCenter.default.post(name: changed, object: nil) }
}
