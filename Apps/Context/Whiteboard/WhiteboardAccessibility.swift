import AppKit
import InkCore

/// The shapes for VoiceOver. They are made when somebody asks and answer from
/// the board at that moment, so drawing and panning never pay for them.
extension WhiteboardView {
    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .group }
    public override func accessibilityLabel() -> String? { super.accessibilityLabel() ?? "Whiteboard" }

    /// The shapes in board order.
    public var accessibilityShapeElements: [WhiteboardAXElement] {
        if let list = accessibilityList, list.revision == editor.revision { return list.elements }
        // A label is read with its shape.
        let elements = editor.visibleElements.filter { $0.asText?.containerId == nil }.map { accessibilityShape($0.id) }
        accessibilityList = (editor.revision, elements)
        let ids = Set(elements.map(\.shapeID))
        accessibilityShapes = accessibilityShapes.filter { ids.contains($0.key) }
        return elements
    }

    func accessibilityShape(_ id: String) -> WhiteboardAXElement {
        if let known = accessibilityShapes[id] { return known }
        let made = WhiteboardAXElement(shapeID: id, board: self)
        accessibilityShapes[id] = made
        return made
    }

    public override func accessibilityChildren() -> [Any]? {
        accessibilityShapeElements + [textEditorView].compactMap { $0 }
    }

    public override var accessibilityFocusedUIElement: Any? {
        // AppKit asks on the main thread, but does not say so.
        nonisolated(unsafe) var focused: Any?
        MainActor.assumeIsolated {
            if window?.firstResponder === self { focused = editor.selection.first.map(accessibilityShape) }
        }
        return focused ?? super.accessibilityFocusedUIElement
    }

    public override func accessibilityPerformShowMenu() -> Bool {
        showStyleMenu()
        return true
    }
}

/// One shape as VoiceOver sees it.
@MainActor
public final class WhiteboardAXElement: NSAccessibilityElement {
    public let shapeID: String
    private nonisolated(unsafe) weak var board: WhiteboardView?

    init(shapeID: String, board: WhiteboardView) {
        self.shapeID = shapeID
        self.board = board
        super.init()
    }

    /// AppKit asks on the main thread, but does not say so.
    private nonisolated func ask<Answer: Sendable>(_ question: @MainActor (WhiteboardView, String) -> Answer) -> Answer? {
        let board = board
        let id = shapeID
        return MainActor.assumeIsolated { board.map { question($0, id) } }
    }

    public override func accessibilityParent() -> Any? { board }
    public override func accessibilityRole() -> NSAccessibility.Role? { .button }
    public override func accessibilityRoleDescription() -> String? { "shape" }
    public override func accessibilityLabel() -> String? { ask { $0.editor.accessibilityName(of: $1) } }
    public override func accessibilityValue() -> Any? { isAccessibilitySelected() ? "selected" : nil }
    public override func isAccessibilitySelected() -> Bool { ask { $0.editor.selection.contains($1) } ?? false }
    public override func isAccessibilityFocused() -> Bool { ask { $0.editor.selection.first == $1 } ?? false }

    public override func accessibilityFrame() -> NSRect {
        ask { board, id in
            board.editor.bounds(of: id).map { NSAccessibility.screenRect(fromView: board, rect: board.viewRect($0)) }
        }.flatMap { $0 } ?? .zero
    }

    public override func setAccessibilityFocused(_ focused: Bool) {
        if focused { _ = accessibilityPerformPress() }
    }

    public override func accessibilityPerformPress() -> Bool {
        ask { board, id in
            board.window?.makeFirstResponder(board)
            board.selectShape(id)
        } != nil
    }

    public override func accessibilityPerformShowMenu() -> Bool {
        accessibilityPerformPress() && ask { board, _ in board.showStyleMenu() } != nil
    }
}
