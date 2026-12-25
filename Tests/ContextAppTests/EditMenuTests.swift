import AppKit
import ContextDomain
@testable import ContextApp
import ContextStore
import ContextVault
import Foundation
import Testing

@MainActor
@Suite(.serialized) struct EditMenuTests {
    // MARK: - Draft-card checks

    @Test(arguments: [("Undo", "z"), ("Cut", "x"), ("Copy", "c"), ("Paste", "v"), ("Select All", "a")])
    func standardShortcuts(title: String, key: String) throws {
        let item = try #require(EditMenu.make().item(withTitle: title))
        #expect(item.keyEquivalent == key)
        #expect(item.keyEquivalentModifierMask == .command)
    }

    @Test func redoIsCommandShiftZ() throws {
        let item = try #require(EditMenu.make().item(withTitle: "Redo"))
        // Uppercase "Z" (with Shift in the mask): AppKit menu matching
        // needs the capital so ⌘⇧Z does not fall through to Undo's "z".
        #expect(item.keyEquivalent == "Z")
        #expect(item.keyEquivalentModifierMask == [.command, .shift])
    }

    @Test func editMenuItemActions() throws {
        let menu = EditMenu.make()
        #expect(try #require(menu.item(withTitle: "Cut")).action == #selector(NSText.cut(_:)))
        #expect(try #require(menu.item(withTitle: "Copy")).action == #selector(NSText.copy(_:)))
        #expect(try #require(menu.item(withTitle: "Paste")).action == #selector(NSText.paste(_:)))
        #expect(try #require(menu.item(withTitle: "Select All")).action == #selector(NSText.selectAll(_:)))
        // Nil targets: AppKit routes to the first responder.
        for title in ["Undo", "Redo", "Cut", "Copy", "Paste", "Select All"] {
            #expect(try #require(menu.item(withTitle: title)).target == nil)
        }
    }

    /// The real app menu: Edit sits after File, and no item besides
    /// Select All claims plain ⌘A (Toggle Context gave it up).
    @Test func appMenuHasEditAfterFileAndFreesCommandA() {
        let delegate = ContextAppDelegate()
        let menu = delegate.buildMenu()
        let submenuTitles = menu.items.compactMap { $0.submenu?.title }
        #expect(submenuTitles == ["", "File", "Edit", "Note", "Pads", "Share", "Window"])

        var claims: [(title: String, key: String, mask: NSEvent.ModifierFlags)] = []
        func collect(_ item: NSMenuItem) {
            claims.append((item.title, item.keyEquivalent, item.keyEquivalentModifierMask))
            item.submenu?.items.forEach(collect)
        }
        menu.items.forEach(collect)

        let commandA = claims.filter { $0.key == "a" && $0.mask == .command }
        #expect(commandA.map(\.title) == ["Select All"])
        let toggle = claims.first { $0.title == "Toggle Context" }
        #expect(toggle?.key == "")
        // Exactly one plain-⌘ claim each for Z, X, C, V.
        for key in ["z", "x", "c", "v"] {
            #expect(claims.filter { $0.key == key && $0.mask == .command }.count == 1, "⌘\(key)")
        }
        #expect(claims.filter { $0.key == "Z" && $0.mask == [.command, .shift] }.map(\.title) == ["Redo"])
    }

    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private static func windowsCanTakeKeys() -> Bool {
        let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40),
                             styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        defer { panel.orderOut(nil) }
        panel.makeKeyAndOrderFront(nil)
        // Returns at once when it gets the keyboard; a busy Mac can take a while.
        let deadline = Date().addingTimeInterval(3)
        while NSApp.keyWindow !== panel, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return NSApp.keyWindow === panel
    }

    // MARK: - Hosted checks
    //
    // The real editor text view in a real window, the real built menu
    // as NSApp.mainMenu, and key events driven through the main
    // menu's performKeyEquivalent — the path NSApplication uses for
    // menu key equivalents. The menu is restored afterwards.
    //
    // No test here reads or writes the shared system pasteboard:
    // AppKit's own copy/cut actions always write to it, and the
    // running app records every copy into Clipboard history. So
    // ⌘C/⌘X/⌘V are never pressed and cut/copy/paste actions are
    // never sent; instead their items' keys, actions, enablement
    // and responder-chain targets are checked, and the paste
    // clean-up is driven through paste(from:) on a private board.
    // Real ⌘C/⌘X/⌘V key presses are checked by hand only.

    func pump(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    func makeController() -> ContextWindowController {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-editmenu-\(UUID().uuidString)", isDirectory: true)
        let controller = ContextWindowController(workspace: Workspace(vault: BaseVault(root: root)), live: false)
        controller.window.makeKeyAndOrderFront(nil)
        pump(0.2)
        // Wait for the keyboard itself: 0.2 s is too short on a busy Mac.
        let deadline = Date().addingTimeInterval(30)
        while !controller.window.isKeyWindow, Date() < deadline {
            controller.window.makeKeyAndOrderFront(nil)
            pump(0.05)
        }
        return controller
    }

    func findTextView(in view: NSView) -> ContextTextView? {
        if let tv = view as? ContextTextView { return tv }
        for sub in view.subviews { if let tv = findTextView(in: sub) { return tv } }
        return nil
    }

    /// Sends one key equivalent through the main menu's
    /// performKeyEquivalent — the call NSApplication makes for menu
    /// key equivalents. It fires only enabled items, recursively.
    @discardableResult
    func press(_ window: NSWindow, _ chars: String, modifiers: NSEvent.ModifierFlags = .command, keyCode: UInt16, ignoringModifiers: String? = nil) -> Bool {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: chars, charactersIgnoringModifiers: ignoringModifiers ?? chars,
            isARepeat: false, keyCode: keyCode
        ) else { return false }
        return NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
    }

    /// Fires one Edit menu item the way the menu does: walk the
    /// responder chain from the text view to the first object that
    /// responds to the item's action (cut/copy/select-all land on
    /// the text view; undo:/redo: land on the window, which routes
    /// them to the first responder's undo manager), then send.
    /// Used where the window cannot be key (see the regular-window
    /// test): NSApp.target(forAction:) starts its search at the
    /// key window and returns nil there, so the chain is walked
    /// from the text view directly — the same walk AppKit makes.
    @discardableResult
    func fireMenuItem(_ title: String, at tv: ContextTextView) -> Bool {
        guard let edit = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "Edit" })?.submenu,
              let item = edit.item(withTitle: title), let action = item.action
        else { return false }
        var node: NSResponder? = tv
        while let current = node {
            if current.responds(to: action) {
                return NSApp.sendAction(action, to: current, from: tv)
            }
            node = current.nextResponder
        }
        return false
    }

    /// Full edit cycle in the overlay panel (a non-activating NSPanel):
    /// type, ⌘A, Copy/Cut enablement with a selection, dirty paste
    /// through the Markdown clean-up on a private board, ⌘Z, ⇧⌘Z,
    /// and Undo/Redo enablement.
    @Test(.enabled("needs an unlocked screen: no window gets the keyboard on a locked one") { await windowsCanTakeKeys() })
    func editShortcutsWorkInTheOverlayPanel() throws {
        let controller = makeController()
        let window = controller.window
        #expect(window.styleMask.contains(.nonactivatingPanel), "the overlay is a non-activating panel")
        defer { window.orderOut(nil) }

        let previousMenu = NSApp.mainMenu
        defer { NSApp.mainMenu = previousMenu }
        let delegate = ContextAppDelegate()
        NSApp.mainMenu = delegate.buildMenu()
        let editMenu = try #require(NSApp.mainMenu?.items.first { $0.submenu?.title == "Edit" }?.submenu)
        let undoItem = try #require(editMenu.item(withTitle: "Undo"))
        let redoItem = try #require(editMenu.item(withTitle: "Redo"))
        let cutItem = try #require(editMenu.item(withTitle: "Cut"))
        let copyItem = try #require(editMenu.item(withTitle: "Copy"))

        let tv = try #require(window.contentView.flatMap(findTextView))
        window.makeFirstResponder(tv)
        pump(0.05)
        tv.string = ""
        pump(0.05)

        // The menu's Paste action resolves to this text view — a
        // ContextTextView, whose paste(_:) override normalizes.
        let pasteTarget = NSApp.target(forAction: #selector(NSText.paste(_:)), to: nil, from: tv)
        #expect(pasteTarget as? ContextTextView === tv)
        for action in [#selector(NSText.cut(_:)), #selector(NSText.copy(_:)), #selector(NSText.selectAll(_:))] {
            #expect(NSApp.target(forAction: action, to: nil, from: tv) as? ContextTextView === tv)
        }
        for action in [Selector(("undo:")), Selector(("redo:"))] {
            let target = NSApp.target(forAction: action, to: nil, from: tv)
            #expect(target != nil, "\(action)")
            #expect((target as? NSObject)?.responds(to: action) == true)
        }

        tv.insertText("hello world", replacementRange: NSRange(location: 0, length: 0))
        pump(0.05)
        #expect(tv.string == "hello world")
        editMenu.update()
        #expect(undoItem.isEnabled, "Undo enables after an edit")
        #expect(!redoItem.isEnabled, "Redo stays disabled before any undo")

        // ⌘A selects all. With a selection, Cut and Copy enable.
        // Their keys, actions and targets were checked above; the
        // actions themselves are not sent (see the suite note).
        #expect(press(window, "a", keyCode: 0), "⌘A handled")
        #expect(tv.selectedRange() == NSRange(location: 0, length: 11))
        editMenu.update()
        #expect(copyItem.isEnabled, "Copy enables with a selection")
        #expect(cutItem.isEnabled, "Cut enables with a selection")

        // Paste goes through ContextTextView.paste(from:):
        // PlainText.normalizePaste turns CRLF into LF, NBSP into a
        // space, and drops zero-width junk. A plain NSTextView
        // paste would keep all three. Private board only.
        tv.setSelectedRange(NSRange(location: 11, length: 0))
        // Separate key events break undo coalescing; these direct
        // calls in one turn need it spelled out.
        tv.breakUndoCoalescing()
        let board = NSPasteboard(name: .init("context-tests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("a\r\nb\u{00A0}c\u{200B}d", forType: .string)
        tv.paste(from: board)
        #expect(tv.string == "hello worlda\nb cd")

        // ⌘Z undoes the paste as one step; ⇧⌘Z redoes it.
        #expect(press(window, "z", keyCode: 6), "⌘Z handled")
        pump(0.05)
        #expect(tv.string == "hello world")
        editMenu.update()
        #expect(redoItem.isEnabled, "Redo enables after an undo")
        #expect(press(window, "Z", modifiers: [.command, .shift], keyCode: 6), "⇧⌘Z handled")
        pump(0.05)
        #expect(tv.string == "hello worlda\nb cd")

        // Undo everything: the Undo item disables, Redo stays enabled.
        var steps = 0
        while steps < 10 {
            editMenu.update()
            guard undoItem.isEnabled else { break }
            #expect(press(window, "z", keyCode: 6), "⌘Z handled while undoing")
            pump(0.05)
            steps += 1
        }
        #expect(tv.string == "")
        editMenu.update()
        #expect(!undoItem.isEnabled, "Undo disables when history is exhausted")
        #expect(redoItem.isEnabled, "Redo remains enabled")
    }

    /// The same shortcuts in a plain (activating) window, like the
    /// Library window: a real ContextTextView as first responder.
    @Test func editShortcutsWorkInARegularWindow() throws {
        let tv = ContextTextView()
        tv.allowsUndo = true
        tv.string = ""
        let scroll = NSScrollView()
        scroll.documentView = tv
        let window = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 480, height: 320),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.contentView = scroll
        defer { window.orderOut(nil) }

        let previousMenu = NSApp.mainMenu
        defer { NSApp.mainMenu = previousMenu }
        NSApp.mainMenu = ContextAppDelegate().buildMenu()
        let editMenu = try #require(NSApp.mainMenu?.items.first { $0.submenu?.title == "Edit" }?.submenu)
        let copyItem = try #require(editMenu.item(withTitle: "Copy"))
        let cutItem = try #require(editMenu.item(withTitle: "Cut"))

        window.makeKeyAndOrderFront(nil)
        pump(0.2)
        window.makeFirstResponder(tv)
        pump(0.05)
        #expect(window.firstResponder === tv, "the text view is first responder")
        // Note: the test-host process cannot become the active app, so a
        // regular window never turns key here (the non-activating panel
        // can, and its test drives real key equivalents through the
        // menu). Here the menu items' actions are fired with the text
        // view as sender — the same responder-chain delivery a key
        // equivalent produces in the Library window when the app is
        // active.

        tv.insertText("library text", replacementRange: NSRange(location: 0, length: 0))
        #expect(fireMenuItem("Select All", at: tv), "Select All reaches the text view")
        #expect(tv.selectedRange() == NSRange(location: 0, length: 12), "⌘A selects all")
        // Copy/Cut are not fired (see the suite note): with a
        // selection the text view responds to their actions, and
        // their items' keys/actions are checked in the draft checks.
        #expect(tv.responds(to: #selector(NSText.copy(_:))), "text view responds to copy:")
        #expect(tv.responds(to: #selector(NSText.cut(_:))), "text view responds to cut:")
        #expect(copyItem.action == #selector(NSText.copy(_:)) && copyItem.keyEquivalent == "c")
        #expect(cutItem.action == #selector(NSText.cut(_:)) && cutItem.keyEquivalent == "x")
        #expect(fireMenuItem("Undo", at: tv), "Undo reaches the text view")
        pump(0.05)
        #expect(tv.string == "", "⌘Z undoes")
        #expect(fireMenuItem("Redo", at: tv), "Redo reaches the text view")
        pump(0.05)
        #expect(tv.string == "library text", "⇧⌘Z redoes")
    }
}
