import AppKit
import ContextDomain

/// A part that adds to the editor without the editor knowing about it: a
/// ruler, a layer over the page, a key. Later features implement this and
/// are listed in `PlainTextEditor.extensions`; `ContextTextView` calls them
/// at seven points and nowhere else. Every method has an empty default.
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
    /// The selection or the caret moved.
    func selectionChanged(_ range: NSRange)
    /// At the end of `refreshStyling`: `lines` is what was restyled, nil for
    /// the whole page. Display attributes only.
    func styling(storage: NSTextStorage, lines: NSRange?)
    /// The page was laid out, and only now is it known where its lines are:
    /// put what is drawn over them in its place. Inside the layout pass, so
    /// change nothing in `textStorage` here.
    func laidOut()
}

extension EditorExtension {
    func install(textView: ContextTextView, scroll: NSScrollView) {}
    func keyDown(_ event: NSEvent) -> Bool { false }
    var comesBeforeVim: Bool { false }
    func escape() -> Bool { false }
    func textChanged(edit: TextEdit) {}
    func selectionChanged(_ range: NSRange) {}
    func styling(storage: NSTextStorage, lines: NSRange?) {}
    func laidOut() {}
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
