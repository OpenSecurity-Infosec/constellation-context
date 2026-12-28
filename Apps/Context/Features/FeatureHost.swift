import AppKit
import SwiftUI

/// A menu item a feature adds. `run` gets the window it was chosen in.
struct FeatureMenuItem {
    var id: String
    var title: String
    var key: String = ""
    var modifiers: NSEvent.ModifierFlags = .command
    /// Where it shows. Only the note menu has places; the other menus ignore this.
    var places: Set<ContextWindowController.NoteMenuPlace> = [.menuBar, .canvas, .more]
    var run: @MainActor (ContextWindowController) -> Void
}

/// A square tile a feature adds to the canvas header, left of the eye.
struct FeatureTile {
    var id: String
    var icon: CtxIcon
    var label: String
    var help: String = ""
    var run: @MainActor (ContextWindowController) -> Void
}

/// What a feature may do to the editor page, once for each page made.
typealias EditorSetup = @MainActor (NSTextView) -> Void

/// Small windows of features, one per id: asking again brings the same
/// window to the front. A closed window is forgotten.
@MainActor
final class FeatureWindows {
    private var open: [String: NSWindow] = [:]

    @discardableResult
    func show(id: String, make: () -> NSWindow) -> NSWindow {
        if let window = open[id] {
            window.makeKeyAndOrderFront(nil)
            return window
        }
        let window = make()
        open[id] = window
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] note in
            guard let closed = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                if let self, let id = self.open.first(where: { $0.value === closed })?.key { self.open[id] = nil }
            }
        }
        window.makeKeyAndOrderFront(nil)
        return window
    }

    func isOpen(_ id: String) -> Bool { open[id] != nil }
}

/// The per-window state features add to. `ContextWindowController` holds
/// one (`features`); the menus and the header read what is registered.
/// With no feature installed they are what they were before.
@MainActor
final class FeatureHost {
    private(set) var windowMenuItems: [FeatureMenuItem] = []
    private(set) var noteMenuItems: [FeatureMenuItem] = []
    private(set) var editMenuItems: [FeatureMenuItem] = []
    private(set) var headerTiles: [FeatureTile] = []
    private(set) var editorExtensions: [EditorSetup] = []
    private(set) var promptCommands: [PromptCommand] = []
    let windows = FeatureWindows()
    /// Per-window state a feature keeps, under its own key.
    var store: [String: Any] = [:]

    func addWindowMenuItem(_ item: FeatureMenuItem) { windowMenuItems.append(item) }
    func addNoteMenuItem(_ item: FeatureMenuItem) { noteMenuItems.append(item) }
    func addEditMenuItem(_ item: FeatureMenuItem) { editMenuItems.append(item) }
    func addHeaderTile(_ tile: FeatureTile) { headerTiles.append(tile) }
    func addPromptCommand(_ command: PromptCommand) { promptCommands.append(command) }
    func addEditorExtension(_ ext: @escaping EditorSetup) { editorExtensions.append(ext) }

    /// Runs every extension on a page. The editor calls this when it makes one.
    func extend(_ view: NSTextView) { editorExtensions.forEach { $0(view) } }
}
