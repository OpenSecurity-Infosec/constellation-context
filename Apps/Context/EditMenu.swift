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
        return edit
    }
}
