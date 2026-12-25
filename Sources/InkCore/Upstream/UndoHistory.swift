import Foundation

/// A single element-level mutation inside an atomic undo command.
/// `before == nil` means the element was inserted; `after == nil` means it was removed.
public struct ElementChange: Codable, Equatable, Hashable, Sendable {
    public var elementId: String
    public var before: CanvasElement?
    public var after: CanvasElement?
    public var indexBefore: Int?
    public var indexAfter: Int?

    public init(
        elementId: String? = nil,
        before: CanvasElement?,
        after: CanvasElement?,
        indexBefore: Int? = nil,
        indexAfter: Int? = nil
    ) {
        self.elementId = elementId ?? before?.id ?? after?.id ?? ""
        self.before = before
        self.after = after
        self.indexBefore = indexBefore
        self.indexAfter = indexAfter
    }
}

/// An atomic, multi-element undo step. A Precision Eraser operation that replaces
/// one parent Stroke with N sub-strokes is a single `UndoCommand`.
public struct UndoCommand: Codable, Equatable, Hashable, Sendable {
    public let name: String
    public let changes: [ElementChange]

    public init(name: String, changes: [ElementChange]) {
        self.name = name
        self.changes = changes
    }

    public var isEmpty: Bool { changes.isEmpty }
}

public enum UndoDirection: String, Codable, Sendable {
    case undo
    case redo
}

/// Command-based undo/redo history with a bounded ring buffer (default 200 entries).
public struct UndoHistory: Equatable, Sendable {
    public typealias Command = UndoCommand

    public static let defaultMaxEntries = 200

    public let maxEntries: Int
    private var undoStack: [UndoCommand]
    private var redoStack: [UndoCommand]

    public init(maxEntries: Int = UndoHistory.defaultMaxEntries) {
        self.maxEntries = max(1, maxEntries)
        self.undoStack = []
        self.redoStack = []
    }

    // MARK: - State

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoCount: Int { undoStack.count }
    public var redoCount: Int { redoStack.count }
    public var nextUndoName: String? { undoStack.last?.name }
    public var nextRedoName: String? { redoStack.last?.name }

    // MARK: - Recording

    /// Pushes a command onto the undo buffer. Clears the redo branch and evicts
    /// the oldest entry if the buffer exceeds `maxEntries`.
    public mutating func record(_ command: UndoCommand) {
        guard !command.isEmpty else { return }
        redoStack.removeAll(keepingCapacity: true)
        undoStack.append(command)
        if undoStack.count > maxEntries {
            undoStack.removeFirst(undoStack.count - maxEntries)
        }
    }

    /// Diffs `before` and `after` element arrays and records a single atomic
    /// command if anything changed. Returns whether a command was recorded.
    @discardableResult
    public mutating func commit(
        name: String,
        before: [CanvasElement],
        after: [CanvasElement]
    ) -> Bool {
        guard let command = UndoHistory.makeCommand(name: name, before: before, after: after) else {
            return false
        }
        record(command)
        return true
    }

    // MARK: - Undo / redo

    /// Pops the most recent command from the undo stack and moves it to redo.
    @discardableResult
    public mutating func popUndo() -> UndoCommand? {
        guard let command = undoStack.popLast() else { return nil }
        redoStack.append(command)
        return command
    }

    /// Pops the most recent command from the redo stack and moves it to undo.
    @discardableResult
    public mutating func popRedo() -> UndoCommand? {
        guard let command = redoStack.popLast() else { return nil }
        undoStack.append(command)
        if undoStack.count > maxEntries {
            undoStack.removeFirst(undoStack.count - maxEntries)
        }
        return command
    }

    /// Applies the most recent command in reverse to `elements`.
    @discardableResult
    public mutating func undo(on elements: inout [CanvasElement]) -> UndoCommand? {
        guard let command = popUndo() else { return nil }
        UndoHistory.apply(command, direction: .undo, to: &elements)
        return command
    }

    /// Re-applies the most recently undone command to `elements`.
    @discardableResult
    public mutating func redo(on elements: inout [CanvasElement]) -> UndoCommand? {
        guard let command = popRedo() else { return nil }
        UndoHistory.apply(command, direction: .redo, to: &elements)
        return command
    }

    public mutating func clear() {
        undoStack.removeAll(keepingCapacity: false)
        redoStack.removeAll(keepingCapacity: false)
    }

    // MARK: - Diffing & applying

    /// Builds a command from the difference between two element arrays, keyed by
    /// element id. Returns `nil` when the arrays contain identical elements.
    public static func makeCommand(
        name: String,
        before: [CanvasElement],
        after: [CanvasElement]
    ) -> UndoCommand? {
        var beforeByID: [String: CanvasElement] = [:]
        beforeByID.reserveCapacity(before.count)
        var beforeIndex: [String: Int] = [:]
        var beforeOrder: [String] = []
        beforeOrder.reserveCapacity(before.count)
        for (index, element) in before.enumerated() {
            let id = element.id
            if beforeByID[id] == nil {
                beforeByID[id] = element
                beforeIndex[id] = index
                beforeOrder.append(id)
            }
        }

        var afterByID: [String: CanvasElement] = [:]
        afterByID.reserveCapacity(after.count)
        var afterIndex: [String: Int] = [:]
        var afterOrder: [String] = []
        afterOrder.reserveCapacity(after.count)
        for (index, element) in after.enumerated() {
            let id = element.id
            if afterByID[id] == nil {
                afterByID[id] = element
                afterIndex[id] = index
                afterOrder.append(id)
            }
        }

        var changes: [ElementChange] = []

        for id in beforeOrder {
            guard let oldElement = beforeByID[id] else { continue }
            let newElement = afterByID[id]
            if oldElement != newElement {
                changes.append(
                    ElementChange(
                        elementId: id,
                        before: oldElement,
                        after: newElement,
                        indexBefore: beforeIndex[id],
                        indexAfter: afterIndex[id]
                    )
                )
            }
        }

        for id in afterOrder where beforeByID[id] == nil {
            guard let newElement = afterByID[id] else { continue }
            changes.append(
                ElementChange(
                    elementId: id,
                    before: nil,
                    after: newElement,
                    indexBefore: nil,
                    indexAfter: afterIndex[id]
                )
            )
        }

        guard !changes.isEmpty else { return nil }
        return UndoCommand(name: name, changes: changes)
    }

    /// Applies a command in the given direction to an element array, preserving
    /// z-order at the recorded indices where possible.
    public static func apply(
        _ command: UndoCommand,
        direction: UndoDirection,
        to elements: inout [CanvasElement]
    ) {
        struct Target {
            let index: Int?
            let element: CanvasElement
            let order: Int
        }

        var targets: [Target] = []
        targets.reserveCapacity(command.changes.count)

        for (order, change) in command.changes.enumerated() {
            let target = direction == .undo ? change.before : change.after
            let targetIndex = direction == .undo ? change.indexBefore : change.indexAfter
            let id = change.elementId.isEmpty
                ? (change.before?.id ?? change.after?.id ?? "")
                : change.elementId

            if let target {
                targets.append(Target(index: targetIndex, element: target, order: order))
            } else if !id.isEmpty {
                elements.removeAll { $0.id == id }
            }
        }

        targets.sort { lhs, rhs in
            let lhsIndex = lhs.index ?? Int.max
            let rhsIndex = rhs.index ?? Int.max
            if lhsIndex != rhsIndex { return lhsIndex < rhsIndex }
            return lhs.order < rhs.order
        }

        for target in targets {
            let id = target.element.id
            elements.removeAll { $0.id == id }
            let insertIndex = min(max(target.index ?? elements.count, 0), elements.count)
            elements.insert(target.element, at: insertIndex)
        }
    }
}
