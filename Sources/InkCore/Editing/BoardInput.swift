import Foundation

/// The drawing tools. `image` has no pointer gesture of its own: selecting it
/// and clicking asks the app to pick a picture (see `EditOutcome.requestImageAt`).
public enum BoardTool: String, CaseIterable, Equatable, Sendable {
    case select
    case rectangle
    case ellipse
    case diamond
    case arrow
    case line
    case draw
    case text
    case image
}

/// Plain pointer modifiers, so the editor never sees an AppKit event.
public struct EditorModifiers: OptionSet, Hashable, Sendable {
    public var rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let shift = EditorModifiers(rawValue: 1 << 0)
    public static let option = EditorModifiers(rawValue: 1 << 1)
    public static let command = EditorModifiers(rawValue: 1 << 2)
    /// Space is held down, so dragging pans instead of drawing.
    public static let space = EditorModifiers(rawValue: 1 << 3)
}

public struct EditorPointer: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case down, moved, up }
    public var phase: Phase
    /// A point on the board (world coordinates, before pan and zoom).
    public var point: Point2D
    public var modifiers: EditorModifiers
    public var clickCount: Int

    public init(phase: Phase, point: Point2D, modifiers: EditorModifiers = [], clickCount: Int = 1) {
        self.phase = phase
        self.point = point
        self.modifiers = modifiers
        self.clickCount = clickCount
    }
}

/// Keyboard actions as commands, with no key codes attached. The view maps
/// real keys onto these; while text is being typed the view sends nothing.
public enum EditorKeyAction: Equatable, Sendable {
    case tool(BoardTool)
    case escape
    case deleteSelection
    case duplicateSelection
    case selectAll
    case groupSelection
    case ungroupSelection
    case undo
    case redo
    case copySelection
    case cutSelection
    case paste(Data)
    case nudge(x: Double, y: Double)
    case zoomActual
    case zoomFit
}

public enum EditorInput: Equatable, Sendable {
    case pointer(EditorPointer)
    case key(EditorKeyAction)
}

/// What one input did. `changedIDs` is the list a sharer sends to other
/// people (W5); it is empty when the board itself did not change, as when
/// only the selection, the tool or the camera moved.
public struct EditOutcome: Equatable, Sendable {
    public var changedIDs: [String] = []
    public var selectionChanged = false
    public var toolChanged = false
    public var cameraChanged = false
    /// Start (or keep) a text field over this shape.
    public var editingTextID: String? = nil
    /// Put this on the clipboard (Excalidraw's own format).
    public var copiedData: Data? = nil
    /// Ask for a picture to insert at this board point.
    public var requestImageAt: Point2D? = nil
    /// One plain sentence saying why something was refused.
    public var refusal: String? = nil

    public init() {}
}

