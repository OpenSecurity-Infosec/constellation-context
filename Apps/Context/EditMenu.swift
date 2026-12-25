import AppKit

/// The standard Edit menu. macOS routes ⌘Z, ⇧⌘Z, ⌘X, ⌘C, ⌘V and ⌘A
/// through these items, so without them the shortcuts do nothing.
/// Items have no explicit target: AppKit sends the action to the
/// first responder (the editor's text view), and validates enabled
/// state (notably Undo/Redo) against its undo manager.
@MainActor
enum EditMenu {
    static func make() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        // Uppercase "Z": AppKit menu matching treats a capital key
        // equivalent as Shift+letter, so ⌘⇧Z reaches Redo instead of
        // matching Undo's plain "z" first.
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        for (action, key) in zip(heldActions, [NSDownArrowFunctionKey, NSUpArrowFunctionKey, 0x0D, 0x08]) {
            let item = edit.addItem(withTitle: title(of: action, isOne: true) ?? "", action: action, keyEquivalent: UnicodeScalar(key).map(String.init) ?? "")
            item.keyEquivalentModifierMask = [.command, .option]
        }
        return edit
    }

    /// For what an AI holds on the open page. All with ⌥⌘, which neither Vim
    /// nor the text view has a use for on these keys.
    static let heldActions = [
        #selector(ContextTextView.nextHeldChange(_:)), #selector(ContextTextView.previousHeldChange(_:)),
        #selector(ContextTextView.keepHeldChange(_:)), #selector(ContextTextView.undoHeldChange(_:)),
    ]

    /// Keep and Undo are for one change when one is chosen, or for all of the
    /// AI's work.
    static func title(of action: Selector, isOne: Bool) -> String? {
        switch action {
        case heldActions[0]: "Next AI Change"
        case heldActions[1]: "Previous AI Change"
        case heldActions[2]: isOne ? "Keep AI Change" : "Keep AI Changes"
        case heldActions[3]: isOne ? "Undo AI Change" : "Undo AI Changes"
        default: nil
        }
    }
}
