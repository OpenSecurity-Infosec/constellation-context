import AppKit
import InkCore

/// The right-click menu: colours, line and order of what is selected. ⌃Return
/// opens it from the keyboard.
extension WhiteboardView {
    private static let strokeColours = [
        ("Black", "#1e1e1e"), ("Red", "#e03131"), ("Green", "#2f9e44"),
        ("Blue", "#1971c2"), ("Orange", "#f08c00"), ("White", "#ffffff"),
    ]
    private static let fillColours = [
        ("None", "transparent"), ("Pale yellow", "#fff3bf"), ("Pale green", "#d3f9d8"),
        ("Pale blue", "#d0ebff"), ("Pale pink", "#ffdeeb"), ("Pale grey", "#e9ecef"),
    ]
    private static let lineWidths = [("Thin", 1.0), ("Medium", 2.0), ("Thick", 4.0)]

    func makeStyleMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let hasSelection = !editor.selection.isEmpty
        func add(_ title: String, to menu: NSMenu, enabled: Bool = hasSelection, _ change: @escaping (BoardEditor) -> EditOutcome) {
            let item = NSMenuItem(title: title, action: #selector(performStyle(_:)), keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            item.representedObject = StyleChange(change)
            menu.addItem(item)
        }
        func addMenu(_ title: String, _ fill: (NSMenu) -> Void) {
            let submenu = NSMenu(title: title)
            submenu.autoenablesItems = false
            fill(submenu)
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            item.isEnabled = hasSelection
            menu.addItem(item)
        }
        addMenu("Stroke Colour") { menu in
            for (name, hex) in Self.strokeColours { add(name, to: menu) { $0.setSelectionStrokeColor(hex) } }
        }
        addMenu("Fill") { menu in
            for (name, hex) in Self.fillColours { add(name, to: menu) { $0.setSelectionBackgroundColor(hex) } }
        }
        addMenu("Line Width") { menu in
            for (name, width) in Self.lineWidths { add(name, to: menu) { $0.setSelectionStrokeWidth(width) } }
        }
        menu.addItem(.separator())
        add("Bring to Front", to: menu) { $0.bringToFront() }
        add("Send to Back", to: menu) { $0.sendToBack() }
        add("Group", to: menu, enabled: editor.selection.count >= 2) { $0.handle(.key(.groupSelection)) }
        add("Delete", to: menu) { $0.deleteSelection() }
        return menu
    }

    private final class StyleChange {
        let apply: (BoardEditor) -> EditOutcome
        init(_ apply: @escaping (BoardEditor) -> EditOutcome) { self.apply = apply }
    }

    @objc private func performStyle(_ item: NSMenuItem) {
        guard let change = item.representedObject as? StyleChange else { return }
        applyOutcome(change.apply(editor))
    }

    /// Opens the menu under the selection, or in the middle of the board.
    func showStyleMenu() {
        guard !editor.isInteracting, !isReadOnly else { return }
        let place = editor.selectionBounds.map { NSPoint(x: viewRect($0).midX, y: viewRect($0).maxY) }
        makeStyleMenu().popUp(positioning: nil, at: place ?? NSPoint(x: bounds.midX, y: bounds.midY), in: self)
    }
}
