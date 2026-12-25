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

/// One whiteboard being edited: the file, the tool, the selection, the
/// camera and the undo history. No AppKit, no disk: the app sends plain
/// pointer and key input and reads the board back.
///
/// Every change raises a shape's `version` by 1, gives it a new
/// `versionNonce` and sets `updated`; a shape born in the change starts at
/// version 1 with a fresh nonce. After a change of order `updateIndexes()`
/// runs first and the shapes it returns are raised too.
///
/// Undo is selective. Each step remembers the shapes it changed, and undoing
/// puts a shape back only when it still holds what this editor left there.
/// A shape somebody else changed since (merged in) is kept as they left it,
/// with a higher version, never a lower one.
@MainActor
public final class BoardEditor {
    /// Said when text cannot be changed in an Obsidian drawing.
    public static let textEditRefusal =
        "Text in an Obsidian drawing cannot be changed here, because its words also live in the Markdown."

    public private(set) var file: BoardFile
    public private(set) var tool: BoardTool = .select
    /// Selected shape ids, in board order.
    public private(set) var selection: [String] = []
    public var camera = Camera2D()
    /// The size of the view showing the board, for zoom-to-fit and ⌘0.
    public var viewportSize = Point2D(x: 800, y: 600)
    /// The shape whose text field is up, if any.
    public private(set) var editingTextID: String? = nil
    /// The marquee while one is being dragged, in board coordinates.
    public private(set) var marqueeRect: Rect2D? = nil

    private let now: () -> Int
    private let makeID: () -> String
    private let makeNonce: () -> Int
    private let makeSeed: () -> UInt32
    private let unreadableIDs: Set<String>
    private var gesture: Gesture?
    private var undoStack: [HistoryEntry] = []
    private var redoStack: [HistoryEntry] = []
    /// Board as it was when the current text edit began, and whether the
    /// shape being edited was created by that edit.
    private var textEditBefore: [CanvasElement]? = nil
    private var textEditIsNew = false

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    /// True while a pointer gesture is running (the bar steps aside then).
    public var isInteracting: Bool { gesture != nil }
    public var isObsidian: Bool { file.kind == .obsidianMarkdown }

    public init(
        file: BoardFile,
        now: (() -> Int)? = nil,
        makeID: (() -> String)? = nil,
        makeNonce: (() -> Int)? = nil,
        makeSeed: (() -> UInt32)? = nil
    ) {
        self.file = file
        self.now = now ?? { Int(Date().timeIntervalSince1970 * 1000) }
        self.makeID = makeID ?? { UUID().uuidString }
        self.makeNonce = makeNonce ?? { Int.random(in: 0...1_000_000_000) }
        self.makeSeed = makeSeed ?? { UInt32.random(in: 1...UInt32.max) }
        unreadableIDs = Set(file.unreadableShapes)
    }

    /// A new, empty Excalidraw board.
    public static func makeEmptyFile() throws -> BoardFile {
        let json = ##"{"type":"excalidraw","version":2,"source":"https://excalidraw.com","elements":[],"appState":{"gridMode":false,"viewBackgroundColor":"#ffffff"},"files":{}}"##
        return try BoardFile(Data(json.utf8))
    }

    public func element(id: String) -> CanvasElement? {
        file.board.elements.first { $0.id == id }
    }

    /// Shapes that can be drawn, hit-tested and selected: not deleted, not
    /// unreadable and not a kind this editor does not edit.
    public var visibleElements: [CanvasElement] {
        file.board.elements.filter { element in
            !element.isDeleted && !unreadableIDs.contains(element.id) && element.kind != .unknown
        }
    }

    private func isEditable(_ element: CanvasElement) -> Bool {
        !element.isDeleted && !unreadableIDs.contains(element.id)
            && element.kind != .unknown && !element.locked
    }

    private func isProtected(_ element: CanvasElement) -> Bool {
        // Never rewritten by an edit: unreadable shapes, kinds we do not
        // edit, and locked shapes (which cannot be moved or changed here).
        unreadableIDs.contains(element.id) || element.kind == .unknown || element.locked
    }

    // MARK: - Transactions

    private enum Gesture {
        case shape(tool: BoardTool, start: Point2D, id: String, before: [CanvasElement])
        case freehand(id: String, points: [StrokePoint], before: [CanvasElement])
        case marquee(start: Point2D, extend: Bool, base: [String])
        case move(last: Point2D, before: [CanvasElement])
        case resize(handle: ResizeHandle, initialBounds: Rect2D, before: [CanvasElement])
        case rotate(center: Point2D, startAngle: Double, before: [CanvasElement])
        case pan(last: Point2D)
    }

    private struct RecordedChange {
        var id: String
        var before: CanvasElement?
        var after: CanvasElement?
        /// What undo installed, so redo can tell whether it is still ours.
        var undoResult: CanvasElement? = nil
    }

    private struct FileChange {
        var id: String
        var before: ExcalidrawEmbeddedFile?
        var after: ExcalidrawEmbeddedFile?
    }

    private struct HistoryEntry {
        var name: String
        var changes: [RecordedChange]
        var fileChanges: [FileChange]
        var beforeOrder: [String]
        var afterOrder: [String]
    }

    /// Content without the fields a change itself rewrites. Bound-element
    /// back-references are sorted: their order is repair noise, not content,
    /// and must not make a shape look changed by somebody else.
    private func normalized(_ element: CanvasElement) -> CanvasElement {
        var copy = element
        copy.version = 0
        copy.versionNonce = 0
        copy.updated = 0
        copy.index = nil
        if let refs = copy.boundElements {
            copy.boundElements = refs.sorted { ($0.type.rawValue, $0.id) < ($1.type.rawValue, $1.id) }
        }
        return copy
    }

    /// Undo/redo conflict test. Arrow and text back-references are derived
    /// from the arrows and texts themselves (and repairs rewrite them
    /// without a history entry), so they do not count as somebody else
    /// changing a shape.
    private func sameContent(_ first: CanvasElement, _ second: CanvasElement) -> Bool {
        func comparable(_ element: CanvasElement) -> CanvasElement {
            var copy = normalized(element)
            if let refs = copy.boundElements {
                let kept = refs.filter { $0.type != .arrow && $0.type != .text }
                copy.boundElements = kept.isEmpty ? nil : kept
            }
            return copy
        }
        return comparable(first) == comparable(second)
    }

    private func touch(_ element: inout CanvasElement, from current: CanvasElement) {
        element.version = current.version &+ 1
        element.versionNonce = makeNonce()
        element.updated = now()
    }

    /// Finishes an edit already made to `file.board`. `before` is the board
    /// as it was before the edit and `beforeFiles` its files. Shapes the
    /// edit was not allowed to touch are put back first, then indexes are
    /// repaired, then versions are raised and the step is recorded for undo.
    private func finalize(
        before: [CanvasElement],
        beforeFiles: [String: ExcalidrawEmbeddedFile],
        name: String
    ) -> EditOutcome {
        let beforeByID = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var elements = file.board.elements

        // Protected shapes keep exactly what they had, wherever they are.
        for index in elements.indices where isProtected(elements[index]) {
            if let original = beforeByID[elements[index].id] {
                elements[index] = original
            }
        }
        let present = Set(elements.map(\.id))
        for (index, element) in before.enumerated() where isProtected(element) && !present.contains(element.id) {
            elements.insert(element, at: min(index, elements.count))
        }
        elements = reconciledArrowRefs(in: elements, beforeByID: beforeByID).elements
        file.board.elements = elements

        let orderChanged = elements.map(\.id) != before.map(\.id)
        var indexChanged: [String] = []
        if orderChanged {
            indexChanged = file.updateIndexes()
            elements = file.board.elements
        }

        let afterByID = Dictionary(elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changed: [String] = []
        var recorded: [RecordedChange] = []
        let idsInOrder = before.map(\.id) + elements.map(\.id).filter { beforeByID[$0] == nil }
        var seen = Set<String>()
        for id in idsInOrder where seen.insert(id).inserted {
            let old = beforeByID[id]
            let new = afterByID[id]
            let contentDiffers: Bool
            switch (old, new) {
            case (nil, nil): contentDiffers = false
            case (nil, .some): contentDiffers = true
            case (.some, nil): contentDiffers = true
            case let (.some(old), .some(new)):
                contentDiffers = normalized(old) != normalized(new) || old.index != new.index
            }
            if contentDiffers { changed.append(id) }
            if old != new {
                recorded.append(RecordedChange(id: id, before: old, after: new))
            }
        }

        // Raise versions: changed shapes that were already there, the ones
        // whose index moved, and fresh nonces for shapes born in this edit.
        let bumped = Set(changed).union(indexChanged)
        for index in elements.indices {
            let id = elements[index].id
            guard bumped.contains(id) || (!orderChanged && changed.contains(id)) else { continue }
            if beforeByID[id] != nil {
                var element = elements[index]
                let current = element
                touch(&element, from: current)
                elements[index] = element
            } else {
                elements[index].versionNonce = makeNonce()
                elements[index].updated = now()
            }
        }
        if bumped.isEmpty == false || changed.contains(where: { beforeByID[$0] == nil }) {
            file.board.elements = elements
        }

        // Record what undo needs: the touched shapes, in their final form.
        let finalByID = Dictionary(file.board.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for position in recorded.indices {
            recorded[position].after = recorded[position].after.map { finalByID[$0.id] ?? $0 }
        }
        var fileChanges: [FileChange] = []
        for id in Set(beforeFiles.keys).union(file.board.files.keys).sorted() {
            if beforeFiles[id] != file.board.files[id] {
                fileChanges.append(FileChange(id: id, before: beforeFiles[id], after: file.board.files[id]))
            }
        }

        let positionChanged = stride(from: 0, to: max(before.count, elements.count), by: 1)
            .filter { $0 < before.count && $0 < elements.count && before[$0].id != elements[$0].id }
            .map { elements[$0].id }
        let movedIDs = Array(Set(indexChanged).union(positionChanged)).sorted()

        if !recorded.isEmpty || !fileChanges.isEmpty || orderChanged {
            redoStack.removeAll()
            undoStack.append(HistoryEntry(
                name: name,
                changes: recorded,
                fileChanges: fileChanges,
                beforeOrder: before.map(\.id),
                afterOrder: file.board.elements.map(\.id)
            ))
            if undoStack.count > 200 { undoStack.removeFirst(undoStack.count - 200) }
        }

        pruneSelection()
        var outcome = EditOutcome()
        let allChanged = Set(changed).union(movedIDs)
        outcome.changedIDs = file.board.elements.map(\.id).filter { allChanged.contains($0) }
            + allChanged.subtracting(finalByID.keys).sorted()
        return outcome
    }

    /// Keeps `boundElements` honest for arrows whose bindings changed in
    /// this edit: a shape lists an arrow exactly when the arrow binds to it.
    /// Moving an arrow by itself drops its bindings (the transform clears
    /// them), so without this the shapes would still claim it.
    private func reconciledArrowRefs(
        in elements: [CanvasElement],
        beforeByID: [String: CanvasElement],
        forceArrowIDs: Set<String>? = nil
    ) -> (elements: [CanvasElement], fixedIDs: Set<String>) {
        var result = elements
        var fixedIDs = Set<String>()
        for index in result.indices {
            guard case .arrow(let arrow) = result[index] else { continue }
            let newIDs = Set([arrow.startBinding?.elementId, arrow.endBinding?.elementId].compactMap { $0 })
            var oldIDs = Set<String>()
            if let old = beforeByID[arrow.id], case .arrow(let oldArrow) = old {
                oldIDs = Set([oldArrow.startBinding?.elementId, oldArrow.endBinding?.elementId].compactMap { $0 })
            }
            let forced = forceArrowIDs?.contains(arrow.id) == true
            guard oldIDs != newIDs || arrow.isDeleted || forced else { continue }
            var targetIDs = oldIDs.union(newIDs)
            if forced {
                for element in result where element.boundElements?.contains(where: { $0.id == arrow.id && $0.type == .arrow }) == true {
                    targetIDs.insert(element.id)
                }
            }
            for targetID in targetIDs {
                guard let targetIndex = result.firstIndex(where: { $0.id == targetID }),
                      !isProtected(result[targetIndex])
                else { continue }
                var refs = result[targetIndex].boundElements ?? []
                let beforeRefs = refs
                let alreadyListed = refs.contains { $0.id == arrow.id && $0.type == .arrow }
                if !newIDs.contains(targetID) || arrow.isDeleted {
                    refs.removeAll { $0.id == arrow.id && $0.type == .arrow }
                } else if !alreadyListed {
                    refs.append(BoundElementRef(id: arrow.id, type: .arrow))
                }
                if refs != beforeRefs {
                    result[targetIndex].boundElements = refs.isEmpty ? nil : refs
                    fixedIDs.insert(targetID)
                }
            }
        }
        // Bound texts are the same promise in the other direction: a text
        // names its container, and the container lists the text.
        for index in result.indices {
            guard case .text(let text) = result[index] else { continue }
            let newContainer = text.isDeleted ? nil : text.containerId
            var oldContainer: String? = nil
            if let old = beforeByID[text.id], case .text(let oldText) = old {
                oldContainer = oldText.isDeleted ? nil : oldText.containerId
            }
            let forced = forceArrowIDs?.contains(text.id) == true
            guard oldContainer != newContainer || forced else { continue }
            var targetIDs = Set([oldContainer, newContainer].compactMap { $0 })
            if forced {
                for element in result where element.boundElements?.contains(where: { $0.id == text.id && $0.type == .text }) == true {
                    targetIDs.insert(element.id)
                }
            }
            for targetID in targetIDs {
                guard let targetIndex = result.firstIndex(where: { $0.id == targetID }),
                      !isProtected(result[targetIndex]), !result[targetIndex].isDeleted
                else { continue }
                var refs = result[targetIndex].boundElements ?? []
                let beforeRefs = refs
                let alreadyListed = refs.contains { $0.id == text.id && $0.type == .text }
                if newContainer != targetID {
                    refs.removeAll { $0.id == text.id && $0.type == .text }
                } else if !alreadyListed {
                    refs.append(BoundElementRef(id: text.id, type: .text))
                }
                if refs != beforeRefs {
                    result[targetIndex].boundElements = refs.isEmpty ? nil : refs
                    fixedIDs.insert(targetID)
                }
            }
        }
        return (result, fixedIDs)
    }

    private func pruneSelection() {
        let alive = Set(file.board.elements.filter { !$0.isDeleted }.map(\.id))
        selection = selection.filter { alive.contains($0) }
    }

    private func reorder(_ elements: [CanvasElement], to order: [String]) -> [CanvasElement] {
        let byID = Dictionary(elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [CanvasElement] = []
        result.reserveCapacity(elements.count)
        var placed = Set<String>()
        for id in order {
            if let element = byID[id], placed.insert(id).inserted { result.append(element) }
        }
        for element in elements where !placed.contains(element.id) {
            result.append(element)
        }
        return result
    }

    /// Raises the versions of shapes whose index `updateIndexes` just moved,
    /// except ones already raised in this same step.
    private func bumpIndexChanges(alreadyBumped: Set<String>) -> [String] {
        let moved = file.updateIndexes()
        var changed: [String] = []
        for id in moved where !alreadyBumped.contains(id) {
            guard let index = file.board.elements.firstIndex(where: { $0.id == id }) else { continue }
            var element = file.board.elements[index]
            let current = element
            touch(&element, from: current)
            file.board.elements[index] = element
            changed.append(id)
        }
        return changed
    }

    // MARK: - Undo and redo, selectively

    /// Puts back what the last step changed. A shape somebody else changed
    /// in the meantime (its content no longer matches what this editor left)
    /// is not rolled back.
    public func undo() -> EditOutcome {
        guard var entry = undoStack.popLast() else { return EditOutcome() }
        let preUndoByID = Dictionary(file.board.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var elements = file.board.elements
        var changed: [String] = []
        var bumped = Set<String>()
        for position in entry.changes.indices.reversed() {
            let change = entry.changes[position]
            guard let after = change.after,
                  let index = elements.firstIndex(where: { $0.id == change.id }),
                  sameContent(elements[index], after)
            else { continue }
            let current = elements[index]
            var restored: CanvasElement
            if let before = change.before {
                restored = before
            } else {
                restored = current
                restored.isDeleted = true
            }
            touch(&restored, from: current)
            elements[index] = restored
            entry.changes[position].undoResult = restored
            changed.append(change.id)
            bumped.insert(change.id)
        }
        for fileChange in entry.fileChanges {
            if let before = fileChange.before {
                file.board.files[fileChange.id] = before
            } else {
                file.board.files[fileChange.id] = nil
            }
        }
        file.board.elements = reorder(elements, to: entry.beforeOrder)
        changed += bumpFixedRefs(preStateByID: preUndoByID, alreadyBumped: bumped, forceArrowIDs: Set(entry.changes.map(\.id)))
        pruneSelection()
        redoStack.append(entry)
        var outcome = EditOutcome()
        outcome.changedIDs = changed
        outcome.selectionChanged = selectionContainsDeleted(changed)
        return outcome
    }

    public func redo() -> EditOutcome {
        guard let entry = redoStack.popLast() else { return EditOutcome() }
        let preRedoByID = Dictionary(file.board.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var elements = file.board.elements
        var changed: [String] = []
        var bumped = Set<String>()
        for position in entry.changes.indices {
            let change = entry.changes[position]
            guard let after = change.after, let undone = change.undoResult,
                  let index = elements.firstIndex(where: { $0.id == change.id }),
                  sameContent(elements[index], undone)
            else { continue }
            let current = elements[index]
            var restored = after
            touch(&restored, from: current)
            elements[index] = restored
            changed.append(change.id)
            bumped.insert(change.id)
        }
        for fileChange in entry.fileChanges {
            if let after = fileChange.after {
                file.board.files[fileChange.id] = after
            } else {
                file.board.files[fileChange.id] = nil
            }
        }
        file.board.elements = reorder(elements, to: entry.afterOrder)
        changed += bumpFixedRefs(preStateByID: preRedoByID, alreadyBumped: bumped, forceArrowIDs: Set(entry.changes.map(\.id)))
        pruneSelection()
        undoStack.append(entry)
        var outcome = EditOutcome()
        outcome.changedIDs = changed
        return outcome
    }

    /// After undo/redo, repairs arrow back-references the restore may have
    /// left one-sided (a skipped shape keeps its new content while its
    /// arrow rolls back), then raises versions and indexes as usual.
    private func bumpFixedRefs(preStateByID: [String: CanvasElement], alreadyBumped: Set<String>, forceArrowIDs: Set<String>) -> [String] {
        let reconciled = reconciledArrowRefs(in: file.board.elements, beforeByID: preStateByID, forceArrowIDs: forceArrowIDs)
        file.board.elements = reconciled.elements
        var changed: [String] = []
        var bumped = alreadyBumped
        for id in reconciled.fixedIDs.sorted() where !bumped.contains(id) {
            guard let index = file.board.elements.firstIndex(where: { $0.id == id }) else { continue }
            var element = file.board.elements[index]
            let current = element
            touch(&element, from: current)
            file.board.elements[index] = element
            bumped.insert(id)
            changed.append(id)
        }
        changed += bumpIndexChanges(alreadyBumped: bumped)
        return changed
    }

    private func selectionContainsDeleted(_ changed: [String]) -> Bool {
        changed.contains { id in element(id: id)?.isDeleted == true && selection.contains(id) }
    }

    // MARK: - Taking in somebody else's changes

    /// Merges a whole board file from someone else (or from disk). Their
    /// shapes keep their own versions; this editor's undo steps stay in
    /// place and skip the shapes they no longer match.
    @discardableResult
    public func applyRemote(data: Data) throws -> EditOutcome {
        let before = file.board.elements
        let remote = try BoardFile(data)
        _ = try file.merge(remote.elements())
        for (id, embedded) in remote.board.files where file.board.files[id] == nil {
            file.board.files[id] = embedded
        }
        if gesture != nil { cancelGesture(restore: false) }
        if let editing = editingTextID, element(id: editing) == nil {
            editingTextID = nil
            textEditBefore = nil
        }
        let beforeByID = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changed: [String] = []
        for element in file.board.elements {
            if let old = beforeByID[element.id] {
                if !sameContent(old, element) { changed.append(element.id) }
            } else {
                changed.append(element.id)
            }
        }
        pruneSelection()
        var outcome = EditOutcome()
        outcome.changedIDs = changed
        return outcome
    }

    // MARK: - Selection

    private func editableIDs(_ ids: [String]) -> [String] {
        let wanted = Set(ids)
        return file.board.elements.filter {
            wanted.contains($0.id) && isEditable($0)
        }.map(\.id)
    }

    /// The selection a hit grows into: the whole group, plus the texts bound
    /// inside any of its containers.
    private func selectionForHit(_ id: String) -> [String] {
        var seeds = [id]
        if let hit = element(id: id), case .text(let text) = hit,
           let containerID = text.containerId,
           let container = element(id: containerID), isEditable(container)
        {
            seeds = [containerID]
        }
        let expanded = SelectionEngine.expandToGroups(ids: seeds, elements: visibleElements)
        var wanted = Set(expanded)
        for element in visibleElements {
            if case .text(let text) = element, let container = text.containerId, wanted.contains(container) {
                wanted.insert(element.id)
            }
        }
        return file.board.elements.filter {
            wanted.contains($0.id) && isEditable($0)
        }.map(\.id)
    }

    public func hitID(at point: Point2D) -> String? {
        let tolerance = 8.0 / max(camera.zoom, 0.01)
        return SelectionEngine.hitTest(point: point, elements: visibleElements, tolerance: tolerance)
    }

    /// Selects what is at a point (for a right-click). Returns the selection.
    @discardableResult
    public func selectHit(at point: Point2D) -> [String] {
        guard let hit = hitID(at: point) else { return selection }
        selection = selectionForHit(hit)
        return selection
    }

    public var selectionBounds: Rect2D? {
        guard !selection.isEmpty else { return nil }
        return SelectionEngine.selectionBounds(elements: file.board.elements, ids: Set(selection))
    }

    public func setSelection(_ ids: [String]) {
        selection = editableIDs(ids)
    }

    // MARK: - New shapes

    private static let defaultStrokeColor = "#1e1e1e"

    private func shapeGeometry(
        tool: BoardTool,
        start: Point2D,
        current: Point2D,
        modifiers: EditorModifiers
    ) -> (rect: Rect2D, from: Point2D, to: Point2D) {
        var end = current
        let dx = current.x - start.x
        let dy = current.y - start.y
        if modifiers.contains(.shift) {
            switch tool {
            case .rectangle, .ellipse, .diamond:
                let size = max(abs(dx), abs(dy))
                let sx: Double = dx < 0 ? -1 : 1
                let sy: Double = dy < 0 ? -1 : 1
                end = Point2D(x: start.x + sx * size, y: start.y + sy * size)
            case .arrow, .line:
                let length = hypot(dx, dy)
                let step = Double.pi / 4
                let angle = (atan2(dy, dx) / step).rounded() * step
                end = Point2D(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
            default:
                break
            }
        }
        let from = start
        let to = end
        let rect: Rect2D
        if modifiers.contains(.option) {
            rect = Rect2D(x: from.x - abs(to.x - from.x), y: from.y - abs(to.y - from.y),
                          width: abs(to.x - from.x) * 2, height: abs(to.y - from.y) * 2)
        } else {
            rect = Rect2D(x: min(from.x, to.x), y: min(from.y, to.y),
                          width: abs(to.x - from.x), height: abs(to.y - from.y))
        }
        return (rect, from, to)
    }

    private func makeProvisionalShape(tool: BoardTool, at point: Point2D) -> CanvasElement {
        let id = makeID()
        let seed = makeSeed()
        switch tool {
        case .ellipse, .diamond, .rectangle:
            let kind: ShapeKind = tool == .ellipse ? .ellipse : tool == .diamond ? .diamond : .rectangle
            return .shape(ShapeElement(
                id: id, x: point.x, y: point.y, width: 0, height: 0,
                strokeColor: Self.defaultStrokeColor, backgroundColor: "transparent",
                strokeWidth: 2, roughness: 1, seed: seed,
                shapeKind: kind, fillStyle: .solid, strokeStyle: .solid,
                roundness: kind == .rectangle ? Roundness(type: 3) : nil
            ))
        case .line:
            return .shape(ShapeElement(
                id: id, x: point.x, y: point.y, width: 0, height: 0,
                strokeColor: Self.defaultStrokeColor, backgroundColor: "transparent",
                strokeWidth: 2, roughness: 1, seed: seed,
                shapeKind: .line, fillStyle: .solid, strokeStyle: .solid,
                points: [Point2D(x: 0, y: 0), Point2D(x: 0, y: 0)]
            ))
        case .arrow:
            return .arrow(ArrowElement(
                id: id, x: point.x, y: point.y, width: 0, height: 0,
                strokeColor: Self.defaultStrokeColor, roughness: 1, seed: seed,
                points: [Point2D(x: 0, y: 0), Point2D(x: 0, y: 0)],
                arrowheadStart: false, arrowheadEnd: true
            ))
        default:
            return .shape(ShapeElement(id: id, x: point.x, y: point.y, width: 0, height: 0, seed: seed))
        }
    }

    private func updateProvisionalShape(tool: BoardTool, id: String, start: Point2D, current: Point2D, modifiers: EditorModifiers) {
        guard let index = file.board.elements.firstIndex(where: { $0.id == id }) else { return }
        let geometry = shapeGeometry(tool: tool, start: start, current: current, modifiers: modifiers)
        switch file.board.elements[index] {
        case .shape(var shape):
            shape.x = geometry.rect.x
            shape.y = geometry.rect.y
            shape.width = geometry.rect.width
            shape.height = geometry.rect.height
            if shape.shapeKind == .line {
                shape.points = [
                    Point2D(x: geometry.from.x - geometry.rect.x, y: geometry.from.y - geometry.rect.y),
                    Point2D(x: geometry.to.x - geometry.rect.x, y: geometry.to.y - geometry.rect.y),
                ]
            }
            file.board.elements[index] = .shape(shape)
        case .arrow(var arrow):
            arrow.x = geometry.rect.x
            arrow.y = geometry.rect.y
            arrow.width = geometry.rect.width
            arrow.height = geometry.rect.height
            arrow.points = [
                Point2D(x: geometry.from.x - geometry.rect.x, y: geometry.from.y - geometry.rect.y),
                Point2D(x: geometry.to.x - geometry.rect.x, y: geometry.to.y - geometry.rect.y),
            ]
            file.board.elements[index] = .arrow(arrow)
        default:
            break
        }
    }

    private func discardProvisional(id: String) {
        file.board.elements.removeAll { $0.id == id }
    }

    // MARK: - Pointer input

    @discardableResult
    public func handle(_ input: EditorInput) -> EditOutcome {
        switch input {
        case .pointer(let pointer):
            switch pointer.phase {
            case .down: return pointerDown(pointer)
            case .moved: return pointerMoved(pointer)
            case .up: return pointerUp(pointer)
            }
        case .key(let action):
            return keyAction(action)
        }
    }

    private func pointerDown(_ pointer: EditorPointer) -> EditOutcome {
        var outcome = EditOutcome()
        if gesture != nil { cancelGesture(restore: true) }
        if pointer.modifiers.contains(.space) {
            gesture = .pan(last: pointer.point)
            return outcome
        }
        switch tool {
        case .select:
            if pointer.clickCount >= 2 {
                return beginTextFromHit(at: pointer.point)
            }
            // Resize and rotate handles come first.
            if let bounds = selectionBounds, !selection.isEmpty {
                let zoom = max(camera.zoom, 0.01)
                let center = bounds.center
                let rotationHandle = Point2D(x: bounds.midX, y: bounds.minY - 30.0 / zoom)
                if pointer.point.distance(to: rotationHandle) <= 14.0 / zoom {
                    gesture = .rotate(center: center, startAngle: atan2(pointer.point.y - center.y, pointer.point.x - center.x),
                                      before: file.board.elements)
                    return outcome
                }
                if let handle = SelectionEngine.handle(at: pointer.point, bounds: bounds, tolerance: 10.0 / zoom) {
                    gesture = .resize(handle: handle, initialBounds: bounds, before: file.board.elements)
                    return outcome
                }
            }
            let beforeSelection = selection
            if let hit = hitID(at: pointer.point) {
                let hitSelection = selectionForHit(hit)
                if pointer.modifiers.contains(.shift) {
                    if hitSelection.allSatisfy({ selection.contains($0) }) && !hitSelection.isEmpty {
                        selection = selection.filter { !hitSelection.contains($0) }
                    } else {
                        selection = editableIDs(selection + hitSelection)
                    }
                } else if !hitSelection.allSatisfy({ selection.contains($0) }) {
                    selection = hitSelection
                }
                gesture = .move(last: pointer.point, before: file.board.elements)
            } else {
                if !pointer.modifiers.contains(.shift) { selection = [] }
                marqueeRect = Rect2D(x: pointer.point.x, y: pointer.point.y, width: 0, height: 0)
                gesture = .marquee(start: pointer.point, extend: pointer.modifiers.contains(.shift), base: beforeSelection)
            }
            outcome.selectionChanged = selection != beforeSelection
            return outcome
        case .rectangle, .ellipse, .diamond, .arrow, .line:
            let shape = makeProvisionalShape(tool: tool, at: pointer.point)
            file.board.elements.append(shape)
            gesture = .shape(tool: tool, start: pointer.point, id: shape.id, before: Array(file.board.elements.dropLast()))
            return outcome
        case .draw:
            let id = makeID()
            let stroke = StrokeElement(id: id, points: [StrokePoint(point: pointer.point)],
                                       strokeColor: Self.defaultStrokeColor, strokeWidth: 4, seed: makeSeed())
            file.board.elements.append(.stroke(stroke))
            gesture = .freehand(id: id, points: [StrokePoint(point: pointer.point)],
                                before: Array(file.board.elements.dropLast()))
            return outcome
        case .text:
            if let hit = hitID(at: pointer.point) {
                return beginTextEditing(hitID: hit)
            }
            return beginNewText(at: pointer.point, containerID: nil)
        case .image:
            outcome.requestImageAt = pointer.point
            return outcome
        }
    }

    private func pointerMoved(_ pointer: EditorPointer) -> EditOutcome {
        var outcome = EditOutcome()
        guard let current = gesture else { return outcome }
        switch current {
        case .pan(let last):
            let delta = Point2D(x: (pointer.point.x - last.x) * camera.zoom,
                                y: (pointer.point.y - last.y) * camera.zoom)
            camera.pan(by: delta)
            gesture = .pan(last: pointer.point)
            outcome.cameraChanged = true
        case .shape(let tool, let start, let id, _):
            updateProvisionalShape(tool: tool, id: id, start: start, current: pointer.point, modifiers: pointer.modifiers)
        case .freehand(let id, var points, let before):
            let last = points.last?.point ?? pointer.point
            if last.distance(to: pointer.point) >= max(1.0 / max(camera.zoom, 0.01), 0.5) {
                points.append(StrokePoint(point: pointer.point))
                gesture = .freehand(id: id, points: points, before: before)
                if let index = file.board.elements.firstIndex(where: { $0.id == id }),
                   case .stroke(var stroke) = file.board.elements[index] {
                    stroke.setWorldPoints(points)
                    file.board.elements[index] = .stroke(stroke)
                }
            }
        case .marquee(let start, _, _):
            marqueeRect = Rect2D(x: min(start.x, pointer.point.x), y: min(start.y, pointer.point.y),
                                 width: abs(pointer.point.x - start.x), height: abs(pointer.point.y - start.y))
        case .move(let last, let before):
            let delta = pointer.point - last
            if delta.lengthSquared > 0 {
                file.board.elements = SelectionEngine.translate(
                    elements: file.board.elements, ids: Set(selection), by: delta)
                gesture = .move(last: pointer.point, before: before)
            }
        case .resize(let handle, let initialBounds, let before):
            file.board.elements = SelectionEngine.resize(
                elements: before, ids: Set(selection), initialBounds: initialBounds,
                handle: handle, to: pointer.point,
                keepAspect: pointer.modifiers.contains(.shift))
        case .rotate(let center, let startAngle, let before):
            let angle = atan2(pointer.point.y - center.y, pointer.point.x - center.x) - startAngle
            var delta = angle.truncatingRemainder(dividingBy: 2 * Double.pi)
            if delta > Double.pi { delta -= 2 * Double.pi }
            if delta < -Double.pi { delta += 2 * Double.pi }
            file.board.elements = SelectionEngine.rotate(
                elements: before, ids: Set(selection), by: delta, around: center)
        }
        return outcome
    }

    private func pointerUp(_ pointer: EditorPointer) -> EditOutcome {
        guard let current = gesture else { return EditOutcome() }
        gesture = nil
        marqueeRect = nil
        switch current {
        case .pan:
            return EditOutcome()
        case .shape(let shapeTool, let start, let id, let before):
            updateProvisionalShape(tool: shapeTool, id: id, start: start, current: pointer.point, modifiers: pointer.modifiers)
            guard let created = element(id: id), isDrawableSize(created, tool: shapeTool) else {
                discardProvisional(id: id)
                var outcome = EditOutcome()
                outcome.changedIDs = [id]
                return outcome
            }
            if shapeTool == .arrow { bindNewArrow(id: id) }
            let outcome = finalize(before: before, beforeFiles: file.board.files, name: "Draw")
            selection = [id]
            tool = .select
            var result = outcome
            result.selectionChanged = true
            result.toolChanged = true
            return result
        case .freehand(let id, let points, let before):
            guard points.count >= 2, let index = file.board.elements.firstIndex(where: { $0.id == id }),
                  case .stroke(var stroke) = file.board.elements[index] else {
                discardProvisional(id: id)
                var outcome = EditOutcome()
                outcome.changedIDs = [id]
                return outcome
            }
            stroke.setWorldPoints(points)
            file.board.elements[index] = .stroke(stroke)
            let outcome = finalize(before: before, beforeFiles: file.board.files, name: "Draw")
            selection = [id]
            tool = .select
            var result = outcome
            result.selectionChanged = true
            result.toolChanged = true
            return result
        case .marquee(let start, let extend, let base):
            let rect = Rect2D(x: min(start.x, pointer.point.x), y: min(start.y, pointer.point.y),
                              width: abs(pointer.point.x - start.x), height: abs(pointer.point.y - start.y))
            if rect.width < 2 && rect.height < 2 {
                selection = extend ? base : []
            } else {
                let ids = SelectionEngine.boxSelect(rect: rect, elements: visibleElements, mode: .intersect)
                let picked = editableIDs(SelectionEngine.expandToGroups(ids: ids, elements: visibleElements))
                selection = extend ? editableIDs(base + picked) : picked
            }
            var outcome = EditOutcome()
            outcome.selectionChanged = true
            return outcome
        case .move(_, let before):
            return finalize(before: before, beforeFiles: file.board.files, name: "Move")
        case .resize(_, _, let before):
            return finalize(before: before, beforeFiles: file.board.files, name: "Resize")
        case .rotate(_, _, let before):
            return finalize(before: before, beforeFiles: file.board.files, name: "Rotate")
        }
    }

    private func isDrawableSize(_ element: CanvasElement, tool: BoardTool) -> Bool {
        switch tool {
        case .arrow, .line:
            let length = hypot(element.width, element.height)
            return length >= 2 && element.x.isFinite && element.y.isFinite
        default:
            return element.width >= 2 && element.height >= 2
        }
    }

    private func cancelGesture(restore: Bool) {
        guard let current = gesture else { return }
        gesture = nil
        marqueeRect = nil
        switch current {
        case .shape(_, _, let id, let before):
            if restore { file.board.elements = before } else { discardProvisional(id: id) }
        case .freehand(let id, _, let before):
            if restore { file.board.elements = before } else { discardProvisional(id: id) }
        case .move(_, let before), .resize(_, _, let before), .rotate(_, _, let before):
            if restore { file.board.elements = before }
        case .marquee, .pan:
            break
        }
    }

    /// Cancels the current pointer gesture, putting shapes back as they were.
    public func cancelPointerGesture() {
        cancelGesture(restore: true)
    }

    // MARK: - Arrow binding

    /// Binds a new arrow's ends to the shapes they start and end near, on
    /// both sides: the arrow gains its bindings and each shape gains a
    /// `boundElements` entry. Other shapes and unknown fields are untouched.
    private func bindNewArrow(id: String) {
        guard let index = file.board.elements.firstIndex(where: { $0.id == id }),
              case .arrow(var arrow) = file.board.elements[index]
        else { return }
        let candidates = file.board.elements.filter {
            $0.id != id && !$0.isDeleted && !unreadableIDs.contains($0.id) && $0.kind != .unknown
        }
        func binding(for point: Point2D) -> ArrowBinding? {
            var best: (id: String, point: Point2D, fixed: Point2D, distance: Double)?
            for candidate in candidates where ElementGeometry.canBind(candidate) {
                guard let anchor = ElementGeometry.nearestPerimeterAnchor(to: point, on: candidate),
                      anchor.distance <= 24, anchor.distance < (best?.distance ?? .infinity)
                else { continue }
                best = (candidate.id, anchor.point, anchor.fixedPoint, anchor.distance)
            }
            guard let best else { return nil }
            let fixed = best.fixed
            let focus: Double
            if abs(fixed.x - 0.5) > abs(fixed.y - 0.5) {
                focus = min(max(fixed.y * 2 - 1, -1), 1)
            } else {
                focus = min(max(fixed.x * 2 - 1, -1), 1)
            }
            return ArrowBinding(elementId: best.id, focus: focus, gap: 0, fixedPoint: fixed)
        }
        let endpoints = ShapeSnapper.worldEndpoints(of: arrow)
        arrow.startBinding = binding(for: endpoints.start)
        arrow.endBinding = binding(for: endpoints.end)
        let boundIDs = [arrow.startBinding?.elementId, arrow.endBinding?.elementId].compactMap { $0 }
        if !boundIDs.isEmpty {
            arrow = ShapeSnapper.routeArrow(arrow, among: file.board.elements)
        }
        file.board.elements[index] = .arrow(arrow)
        for boundID in Set(boundIDs) {
            guard let shapeIndex = file.board.elements.firstIndex(where: { $0.id == boundID }) else { continue }
            var refs = file.board.elements[shapeIndex].boundElements ?? []
            if !refs.contains(where: { $0.id == id && $0.type == .arrow }) {
                refs.append(BoundElementRef(id: id, type: .arrow))
                file.board.elements[shapeIndex].boundElements = refs
            }
        }
    }

    /// Lets go of every arrow bound to a deleted shape, and drops bound
    /// entries that point at deleted shapes. Applied inside an edit, before
    /// versions are raised.
    private func unbindDeletedArrows(in elements: [CanvasElement], deletedIDs: Set<String>) -> [CanvasElement] {
        elements.map { element in
            var copy = element
            if case .arrow(var arrow) = copy {
                if let binding = arrow.startBinding, deletedIDs.contains(binding.elementId) {
                    arrow.startBinding = nil
                }
                if let binding = arrow.endBinding, deletedIDs.contains(binding.elementId) {
                    arrow.endBinding = nil
                }
                copy = .arrow(arrow)
            }
            if let refs = copy.boundElements {
                copy.boundElements = refs.filter { !deletedIDs.contains($0.id) }
            }
            return copy
        }
    }

    // MARK: - Text

    private var textBlocked: Bool { isObsidian }

    private func boundTextID(for containerID: String) -> String? {
        file.board.elements.first {
            if case .text(let text) = $0 { return text.containerId == containerID && !$0.isDeleted }
            return false
        }?.id
    }

    private func beginTextFromHit(at point: Point2D) -> EditOutcome {
        guard let hit = hitID(at: point) else { return EditOutcome() }
        return beginTextEditing(hitID: hit)
    }

    /// Starts editing the text at a hit: the text itself, the label inside a
    /// hit container, or a new label for a container or arrow with none.
    public func beginTextEditing(hitID: String) -> EditOutcome {
        var outcome = EditOutcome()
        if textBlocked {
            outcome.refusal = Self.textEditRefusal
            return outcome
        }
        guard let hit = element(id: hitID), !hit.isDeleted, !unreadableIDs.contains(hitID) else { return outcome }
        var targetID = hitID
        if case .text = hit {
            // Editing a label edits the label.
        } else if let labelID = boundTextID(for: hitID) {
            targetID = labelID
        } else if hit.kind == .shape || hit.kind == .frame || hit.kind == .image || hit.kind == .arrow {
            return beginNewText(at: ElementGeometry.center(of: hit), containerID: hitID)
        }
        guard let target = element(id: targetID), case .text = target else { return outcome }
        textEditBefore = file.board.elements
        textEditIsNew = false
        editingTextID = targetID
        selection = selectionForHit(targetID)
        outcome.editingTextID = targetID
        outcome.selectionChanged = true
        return outcome
    }

    /// Creates an empty text shape and asks the app to edit it. Nothing is
    /// recorded until `commitText` keeps it.
    public func beginNewText(at point: Point2D, containerID: String?) -> EditOutcome {
        var outcome = EditOutcome()
        if textBlocked {
            outcome.refusal = Self.textEditRefusal
            return outcome
        }
        let before = file.board.elements
        let id = makeID()
        var text = TextElement(
            id: id, x: point.x, y: point.y, width: 10, height: 25,
            strokeColor: Self.defaultStrokeColor, seed: makeSeed(),
            text: "", fontSize: 20, fontFamily: .handDrawn,
            textAlign: containerID != nil ? .center : .left,
            verticalAlign: containerID != nil ? .middle : .top,
            containerId: containerID, lineHeight: 1.25
        )
        if let containerID, let container = element(id: containerID) {
            text.width = max(container.width - 20, 10)
            text.height = max(container.height - 12, 25)
            text.x = container.x + 10
            text.y = container.y + 6
            var refs = container.boundElements ?? []
            if !refs.contains(where: { $0.id == id && $0.type == .text }) {
                refs.append(BoundElementRef(id: id, type: .text))
                if let containerIndex = file.board.elements.firstIndex(where: { $0.id == containerID }) {
                    file.board.elements[containerIndex].boundElements = refs
                }
            }
        }
        file.board.elements.append(.text(text))
        textEditBefore = before
        textEditIsNew = true
        editingTextID = id
        selection = [id]
        outcome.editingTextID = id
        outcome.selectionChanged = true
        return outcome
    }

    /// Keeps a text edit. An empty text vanishes (a label being cleared is
    /// deleted with its binding). Refused in an Obsidian drawing.
    public func commitText(id: String, text: String) -> EditOutcome {
        editingTextID = nil
        guard let before = textEditBefore, let index = file.board.elements.firstIndex(where: { $0.id == id }),
              case .text(var textElement) = file.board.elements[index]
        else {
            textEditBefore = nil
            return EditOutcome()
        }
        textEditBefore = nil
        if textBlocked {
            file.board.elements = before
            var outcome = EditOutcome()
            outcome.refusal = Self.textEditRefusal
            return outcome
        }
        if text.isEmpty {
            if textEditIsNew {
                file.board.elements.removeAll { $0.id == id }
            } else {
                file.board.elements[index].isDeleted = true
            }
            if let containerID = textElement.containerId,
               let containerIndex = file.board.elements.firstIndex(where: { $0.id == containerID }) {
                var refs = file.board.elements[containerIndex].boundElements ?? []
                refs.removeAll { $0.id == id && $0.type == .text }
                file.board.elements[containerIndex].boundElements = refs
            }
            return finishTextEdit(before: before, name: "Text", select: nil)
        }
        textElement.text = text
        textElement.originalText = nil
        let lines = text.components(separatedBy: "\n")
        let longest = lines.map(\.count).max() ?? 0
        let lineHeight = textElement.lineHeight ?? 1.25
        if textElement.containerId == nil {
            textElement.width = max(10, Double(longest) * textElement.fontSize * 0.52)
        }
        textElement.height = max(textElement.fontSize * lineHeight, Double(lines.count) * textElement.fontSize * lineHeight)
        file.board.elements[index] = .text(textElement)
        if let containerID = textElement.containerId,
           let container = element(id: containerID) {
            let origin = SelectionEngine.centeredTextOrigin(container: container, text: textElement)
            file.board.elements[index].x = origin.x
            file.board.elements[index].y = origin.y
        }
        return finishTextEdit(before: before, name: "Text", select: id)
    }

    private func finishTextEdit(before: [CanvasElement], name: String, select: String?) -> EditOutcome {
        let outcome = finalize(before: before, beforeFiles: file.board.files, name: name)
        if let select { selection = [select] }
        return outcome
    }

    /// Gives up a text edit: a new text vanishes, an old one comes back.
    public func cancelText() {
        editingTextID = nil
        if let before = textEditBefore {
            file.board.elements = before
        }
        textEditBefore = nil
        textEditIsNew = false
        pruneSelection()
    }

    // MARK: - Key actions and editing operations

    private func keyAction(_ action: EditorKeyAction) -> EditOutcome {
        switch action {
        case .tool(let newTool):
            let changed = tool != newTool
            tool = newTool
            var outcome = EditOutcome()
            outcome.toolChanged = changed
            return outcome
        case .escape:
            var outcome = EditOutcome()
            if gesture != nil {
                cancelGesture(restore: true)
            } else if tool != .select {
                tool = .select
                outcome.toolChanged = true
            } else if !selection.isEmpty {
                selection = []
                outcome.selectionChanged = true
            }
            return outcome
        case .deleteSelection:
            return deleteSelection()
        case .duplicateSelection:
            return duplicateSelection()
        case .selectAll:
            let before = selection
            selection = file.board.elements.filter(isEditable).map(\.id)
            var outcome = EditOutcome()
            outcome.selectionChanged = selection != before
            return outcome
        case .groupSelection:
            return groupSelection()
        case .ungroupSelection:
            guard !selection.isEmpty else { return EditOutcome() }
            let before = file.board.elements
            file.board.elements = SelectionEngine.ungroup(elements: before, ids: Set(selection))
            return finalize(before: before, beforeFiles: file.board.files, name: "Ungroup")
        case .undo:
            return undo()
        case .redo:
            return redo()
        case .copySelection:
            var outcome = EditOutcome()
            outcome.copiedData = copyPayload()
            return outcome
        case .cutSelection:
            var outcome = EditOutcome()
            outcome.copiedData = copyPayload()
            if outcome.copiedData != nil {
                let deleted = deleteSelection()
                outcome.changedIDs = deleted.changedIDs
            }
            return outcome
        case .paste(let data):
            return pastePayload(data)
        case .nudge(let dx, let dy):
            return moveSelection(by: Point2D(x: dx, y: dy))
        case .zoomActual:
            zoomToActual()
            var outcome = EditOutcome()
            outcome.cameraChanged = true
            return outcome
        case .zoomFit:
            zoomToFit()
            var outcome = EditOutcome()
            outcome.cameraChanged = true
            return outcome
        }
    }

    /// Moves the selection. Bound arrows follow their shapes and bound text
    /// stays centred inside its container.
    @discardableResult
    public func moveSelection(by delta: Point2D) -> EditOutcome {
        guard !selection.isEmpty, delta.lengthSquared > 0 else { return EditOutcome() }
        let before = file.board.elements
        file.board.elements = SelectionEngine.translate(elements: before, ids: Set(selection), by: delta)
        return finalize(before: before, beforeFiles: file.board.files, name: "Move")
    }

    /// Rotates the selection around its own centre.
    @discardableResult
    public func rotateSelection(by angle: Double) -> EditOutcome {
        guard !selection.isEmpty, abs(angle) > 1e-9,
              let center = selectionBounds?.center else { return EditOutcome() }
        let before = file.board.elements
        file.board.elements = SelectionEngine.rotate(elements: before, ids: Set(selection), by: angle, around: center)
        return finalize(before: before, beforeFiles: file.board.files, name: "Rotate")
    }

    /// Deletes the selection (setting `isDeleted`, never removing shapes).
    /// Labels inside a deleted container go with it, and arrows bound to a
    /// deleted shape are let go.
    @discardableResult
    public func deleteSelection() -> EditOutcome {
        let ids = editableIDs(selection)
        guard !ids.isEmpty else { return EditOutcome() }
        let before = file.board.elements
        var deleteIDs = Set(ids)
        for element in before {
            if case .text(let text) = element, let container = text.containerId, deleteIDs.contains(container) {
                deleteIDs.insert(element.id)
            }
        }
        var elements = before.map { element -> CanvasElement in
            guard deleteIDs.contains(element.id) else { return element }
            var copy = element
            copy.isDeleted = true
            return copy
        }
        elements = unbindDeletedArrows(in: elements, deletedIDs: deleteIDs)
        file.board.elements = elements
        selection = selection.filter { !deleteIDs.contains($0) }
        return finalize(before: before, beforeFiles: file.board.files, name: "Delete")
    }

    private func groupSelection() -> EditOutcome {
        guard selection.count >= 2 else { return EditOutcome() }
        let before = file.board.elements
        file.board.elements = SelectionEngine.group(
            elements: before, ids: Set(selection), groupId: makeID())
        return finalize(before: before, beforeFiles: file.board.files, name: "Group")
    }

    /// Copies the selection with new ids, the copies offset a little and
    /// selected, bindings between copies remapped.
    @discardableResult
    public func duplicateSelection() -> EditOutcome {
        let ids = editableIDs(selection)
        guard !ids.isEmpty else { return EditOutcome() }
        let before = file.board.elements
        let copies = cleanedCopies(of: SelectionEngine.duplicateElements(
            in: before, ids: Set(ids), offset: Point2D(x: 16, y: 16)))
        guard !copies.isEmpty else { return EditOutcome() }
        file.board.elements.append(contentsOf: copies)
        let outcome = finalize(before: before, beforeFiles: file.board.files, name: "Duplicate")
        selection = copies.map(\.id)
        var result = outcome
        result.selectionChanged = true
        return result
    }

    /// Drops binding entries that point outside the copied set, and text
    /// containers that were not copied.
    private func cleanedCopies(of copies: [CanvasElement]) -> [CanvasElement] {
        let copyIDs = Set(copies.map(\.id))
        return copies.map { copy in
            var result = copy
            if let refs = result.boundElements {
                result.boundElements = refs.filter { copyIDs.contains($0.id) }
            }
            if case .text(var text) = result, let container = text.containerId, !copyIDs.contains(container) {
                // `result` is `.text` already through the enum copy below.
                text.containerId = nil
                result = .text(text)
            }
            return result
        }
    }

    @discardableResult
    public func bringToFront() -> EditOutcome {
        guard !selection.isEmpty else { return EditOutcome() }
        let before = file.board.elements
        file.board.elements = SelectionEngine.bringToFront(elements: before, ids: Set(selection))
        return finalize(before: before, beforeFiles: file.board.files, name: "Bring to Front")
    }

    @discardableResult
    public func sendToBack() -> EditOutcome {
        guard !selection.isEmpty else { return EditOutcome() }
        let before = file.board.elements
        file.board.elements = SelectionEngine.sendToBack(elements: before, ids: Set(selection))
        return finalize(before: before, beforeFiles: file.board.files, name: "Send to Back")
    }

    // MARK: - Styles (the right-click menu)

    @discardableResult
    public func setSelectionStrokeColor(_ hex: String) -> EditOutcome {
        restyle(name: "Stroke Colour") { element in element.strokeColor = hex }
    }

    @discardableResult
    public func setSelectionBackgroundColor(_ hex: String) -> EditOutcome {
        restyle(name: "Fill") { element in element.backgroundColor = hex }
    }

    @discardableResult
    public func setSelectionStrokeWidth(_ width: Double) -> EditOutcome {
        restyle(name: "Line Width") { element in
            switch element.kind {
            case .shape, .arrow, .stroke: element.strokeWidth = width
            default: break
            }
        }
    }

    private func restyle(name: String, apply: (inout CanvasElement) -> Void) -> EditOutcome {
        let ids = Set(editableIDs(selection))
        guard !ids.isEmpty else { return EditOutcome() }
        let before = file.board.elements
        file.board.elements = before.map { element in
            guard ids.contains(element.id) else { return element }
            var copy = element
            apply(&copy)
            return copy
        }
        return finalize(before: before, beforeFiles: file.board.files, name: name)
    }

    // MARK: - Pictures

    /// The largest picture one insert will take, in bytes.
    public static let maximumImageBytes = 10_000_000

    /// Inserts a picture at a board point, its bytes stored in `files` the
    /// Excalidraw way (a base64 data URL under a fresh id).
    @discardableResult
    public func insertImage(data: Data, mimeType: String, naturalWidth: Double, naturalHeight: Double, at point: Point2D) -> EditOutcome {
        var outcome = EditOutcome()
        guard data.count <= Self.maximumImageBytes else {
            outcome.refusal = "That picture is larger than 10 MB, so it was not added."
            return outcome
        }
        guard point.x.isFinite, point.y.isFinite,
              abs(point.x) <= BoardFile.maximumCoordinate, abs(point.y) <= BoardFile.maximumCoordinate else {
            outcome.refusal = "That picture lands too far from the board to be added."
            return outcome
        }
        let before = file.board.elements
        let beforeFiles = file.board.files
        let fileID = makeID()
        let scale: Double
        let longest = max(naturalWidth, naturalHeight)
        if longest > 0 {
            scale = min(1, 512 / longest)
        } else {
            scale = 1
        }
        let width = max(naturalWidth * scale, 1)
        let height = max(naturalHeight * scale, 1)
        let element = ImageElement(
            id: makeID(), x: point.x - width / 2, y: point.y - height / 2,
            width: width, height: height, seed: makeSeed(),
            fileId: fileID, mimeType: mimeType,
            naturalWidth: naturalWidth > 0 ? naturalWidth : width,
            naturalHeight: naturalHeight > 0 ? naturalHeight : height
        )
        file.board.files[fileID] = ExcalidrawEmbeddedFile(
            id: fileID, mimeType: mimeType,
            dataURL: "data:\(mimeType);base64,\(data.base64EncodedString())",
            created: now()
        )
        file.board.elements.append(.image(element))
        let result = finalize(before: before, beforeFiles: beforeFiles, name: "Insert Image")
        selection = [element.id]
        tool = .select
        var combined = result
        combined.selectionChanged = true
        combined.toolChanged = true
        return combined
    }

    // MARK: - Clipboard (Excalidraw's own format)

    /// The selection as Excalidraw writes it to the clipboard: one JSON
    /// object with `type`, `elements` as they would be saved, and `files`.
    public func copyPayload() -> Data? {
        let ids = Set(editableIDs(selection))
        guard !ids.isEmpty, let shapes = try? file.elements() else { return nil }
        let picked = shapes.filter { shape in
            guard let id = shape["id"]?.stringValue else { return false }
            return ids.contains(id)
        }
        guard !picked.isEmpty else { return nil }
        var files: [String: JSONValue] = [:]
        if let encoded = ExcalidrawCodec.encodeJSONObject(file.board)["files"],
           case .object(let all) = encoded {
            for element in file.board.elements where ids.contains(element.id) {
                if case .image(let image) = element, let value = all[image.fileId] {
                    files[image.fileId] = value
                }
            }
        }
        do {
            let root = LosslessJSON.object([
                .init(key: "type", value: .string("excalidraw")),
                .init(key: "version", value: .number("2")),
                .init(key: "source", value: .string("https://excalidraw.com")),
                .init(key: "elements", value: .array(picked)),
                .init(key: "files", value: try LosslessJSON(.object(files))),
            ])
            return Data(root.encoded())
        } catch {
            return nil
        }
    }

    /// Pastes shapes from an Excalidraw clipboard payload: fresh ids, a small
    /// offset, bindings between the pasted shapes remapped, then selected.
    @discardableResult
    public func pastePayload(_ data: Data) -> EditOutcome {
        var outcome = EditOutcome()
        guard let root = try? LosslessJSON(parsing: [UInt8](data)) else { return outcome }
        let elementsJSON: LosslessJSON
        var filesJSON: LosslessJSON = .object([])
        switch root {
        case .array:
            elementsJSON = root
        case .object:
            guard root["type"]?.stringValue == "excalidraw", let elements = root["elements"] else { return outcome }
            elementsJSON = elements
            filesJSON = root["files"] ?? .object([])
        default:
            return outcome
        }
        var objects: [[String: JSONValue]] = []
        guard case .array(let shapes) = elementsJSON else { return outcome }
        for shape in shapes {
            objects.append(shape.jsonValue.objectValue ?? [:])
        }
        guard !objects.isEmpty else { return outcome }

        // Files ride along through a temporary board, so the codec reads
        // them the same way it wrote them.
        var fileObjects: [String: JSONValue] = [:]
        if case .object(let members) = filesJSON.jsonValue {
            fileObjects = members
        }
        let filesLossless = (try? LosslessJSON(.object(fileObjects))) ?? .object([])
        let payload = LosslessJSON.object([
            .init(key: "type", value: .string("excalidraw")),
            .init(key: "version", value: .number(root["version"]?.stringValue ?? "2")),
            .init(key: "elements", value: elementsJSON),
            .init(key: "files", value: filesLossless),
            .init(key: "appState", value: .object([])),
        ])
        guard let temporary = try? BoardFile(Data(payload.encoded())) else { return outcome }

        let before = file.board.elements
        let beforeFiles = file.board.files
        let sourceIDs = temporary.board.elements.map(\.id)
        var copies = SelectionEngine.duplicateElements(
            in: temporary.board.elements, ids: Set(sourceIDs), offset: Point2D(x: 24, y: 24))
        // Fresh ids from this editor's generator would be nicer, but the
        // duplicate pass already made unique ones; just drop outside refs.
        copies = cleanedCopies(of: copies)
        guard !copies.isEmpty else { return outcome }
        for (id, embedded) in temporary.board.files where file.board.files[id] == nil {
            file.board.files[id] = embedded
        }
        file.board.elements.append(contentsOf: copies)
        let result = finalize(before: before, beforeFiles: beforeFiles, name: "Paste")
        selection = copies.map(\.id)
        var combined = result
        combined.selectionChanged = true
        return combined
    }

    // MARK: - Camera

    public func zoomToActual() {
        camera.setZoom(1, about: Point2D(x: viewportSize.x / 2, y: viewportSize.y / 2))
    }

    public func zoomToFit() {
        let targets = file.board.elements.filter { !$0.isDeleted && !unreadableIDs.contains($0.id) }
        guard let bounds = targets.reduce(nil as Rect2D?) { result, element in
            let next = ElementGeometry.worldBounds(of: element)
            return result?.union(next) ?? next
        }, bounds.width > 0 || bounds.height > 0 else {
            camera = Camera2D()
            return
        }
        camera.fit(bounds.expanded(by: 20), in: viewportSize, padding: 24)
    }
}
