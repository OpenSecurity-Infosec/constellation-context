import Foundation

/// One whiteboard being edited: the file, the tool, the selection, the camera
/// and the undo history. No AppKit, no disk: the app sends plain pointer and
/// key input and reads the board back.
///
/// `file` only ever holds finished changes. A shape that is being drawn,
/// dragged or typed lives beside it until the pointer is let go, so a save in
/// the middle writes the board from before, and somebody else's shapes can be
/// taken in underneath.
///
/// Every finished change goes through `commit`. It raises a shape's `version`
/// by 1 and gives it a new `versionNonce`; a new shape starts at version 1.
@MainActor
public final class BoardEditor {
    /// Said when text cannot be changed in an Obsidian drawing.
    public static let textEditRefusal =
        "Text in an Obsidian drawing cannot be changed here, because its words also live in the Markdown."
    static let tooFarRefusal = "That is too large or too far away to keep on a board, so nothing was changed."
    static let fullRefusal = "This board has no room for more shapes."

    public internal(set) var file: BoardFile
    /// Goes up with every change to `file`, by this person or from outside.
    public internal(set) var revision = 0
    public internal(set) var tool: BoardTool = .select
    /// Selected shape ids, in board order.
    public internal(set) var selection: [String] = []
    public var camera = Camera2D()
    /// The size of the view showing the board, for zoom-to-fit and ⌘0.
    public var viewportSize = Point2D(x: 800, y: 600)
    /// The marquee while one is being dragged, in board coordinates.
    public private(set) var marqueeRect: Rect2D?

    let now: () -> Int
    let makeID: () -> String
    let makeNonce: () -> Int
    let makeSeed: () -> UInt32
    var unreadable: Set<String>
    var typing: Typing?
    var undoStack: [HistoryEntry] = []
    var redoStack: [HistoryEntry] = []
    /// Counts what was taken in from outside, and when each shape last was.
    var joins = 0
    var lastJoined: [String: Int] = [:]
    var lastReordered: [String: Int] = [:]

    private var gesture: Gesture?
    /// Shapes as the running gesture shows them.
    private var overlay: [String: CanvasElement] = [:]
    /// The shape being drawn.
    private var drawing: CanvasElement?
    private var cachedScene: BoardScene?
    private var presentedPaths: [String: BoardDrawing.PresentedPath] = [:]
    private let presenting: Bool
    private var cachedFrame: (revision: Int, selection: [String], frame: SelectionFrame?)?

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    /// True while a pointer gesture is running (the bar steps aside then).
    public var isInteracting: Bool { gesture != nil }
    public var isObsidian: Bool { file.kind == .obsidianMarkdown }

    public init(
        file: BoardFile,
        presenting: Bool = false,
        now: (() -> Int)? = nil,
        makeID: (() -> String)? = nil,
        makeNonce: (() -> Int)? = nil,
        makeSeed: (() -> UInt32)? = nil
    ) {
        self.file = file
        self.presenting = presenting
        self.now = now ?? { Int(Date().timeIntervalSince1970 * 1000) }
        self.makeID = makeID ?? { UUID().uuidString }
        self.makeNonce = makeNonce ?? { Int.random(in: 0...1_000_000_000) }
        self.makeSeed = makeSeed ?? { UInt32.random(in: 1...UInt32(Int32.max)) }
        unreadable = Set(file.unreadableShapes)
    }

    /// A new, empty Excalidraw board.
    public static func makeEmptyFile() throws -> BoardFile {
        let json = ##"{"type":"excalidraw","version":2,"source":"https://excalidraw.com","elements":[],"appState":{"gridMode":false,"viewBackgroundColor":"#ffffff"},"files":{}}"##
        return try BoardFile(Data(json.utf8))
    }

    // MARK: - Looking at the board

    var scene: BoardScene {
        if let cachedScene { return cachedScene }
        let scene = BoardScene(file.board.elements, unreadable: unreadable)
        cachedScene = scene
        return scene
    }

    /// Call after `file` was replaced or changed.
    func boardChanged() {
        cachedScene = nil
        presentedPaths.removeAll()
        revision += 1
    }

    /// Another board, already looked at. The old one is let go of elsewhere: to
    /// free thousands of shapes takes a while too.
    func replaceBoard(_ next: BoardFile, scene: BoardScene) {
        let old = Old(file: file, scene: cachedScene)
        file = next
        boardChanged()
        cachedScene = scene
        Task.detached(priority: .utility) { await old.letGo() }
    }

    private actor Old {
        private var kept: (BoardFile, BoardScene?)?
        init(file: BoardFile, scene: BoardScene?) { kept = (file, scene) }
        func letGo() { kept = nil }
    }

    /// A shape as it is on screen: in mid-drag, where the pointer has it.
    public func element(id: String) -> CanvasElement? {
        if let typing, typing.id == id { return .text(draft(of: typing)) }
        return overlay[id] ?? (drawing?.id == id ? drawing : nil) ?? scene[id]
    }

    /// True for a shape that differs from the one in `file` at the moment.
    public func isBeingChanged(_ id: String) -> Bool { overlay[id] != nil || drawing?.id == id }

    /// Shapes that can be drawn and selected, bottom first: not deleted, not
    /// unreadable and not a kind this editor does not edit.
    public var visibleElements: [CanvasElement] {
        scene.shown.map { overlay[scene.elements[$0].id] ?? scene.elements[$0] } + [drawing].compactMap { $0 }
    }

    /// The visible shapes that touch `rect`.
    public func shapes(in rect: Rect2D) -> [CanvasElement] {
        let scene = scene
        var result: [CanvasElement] = []
        for (position, bounds) in zip(scene.shown, scene.bounds) {
            if overlay.isEmpty {
                let element = scene.elements[position]
                // A curve or arrowhead can be in the walkthrough even when
                // its control points are outside the painter's padded tile.
                let extent = presenting ? presentedPath(element)?.bounds ?? bounds : bounds
                if touches(extent, rect) { result.append(element) }
            } else if let changed = overlay[scene.elements[position].id] {
                if touches(BoardGeometry.bounds(of: changed), rect) { result.append(changed) }
            } else if touches(bounds, rect) {
                result.append(scene.elements[position])
            }
        }
        return result + [drawing].compactMap { $0 }
    }

    /// Like `intersects`, and true for a level line, which has no height.
    private func touches(_ first: Rect2D, _ second: Rect2D) -> Bool {
        first.minX <= second.maxX && first.maxX >= second.minX && first.minY <= second.maxY && first.maxY >= second.minY
    }

    /// The label a shape or an arrow carries, as it is on screen.
    public func label(of id: String) -> TextElement? {
        scene.labels[id].flatMap { element(id: $0)?.asText }
    }

    /// The upright box round a shape on screen.
    public func bounds(of id: String) -> Rect2D? { element(id: id).map(BoardGeometry.bounds) }

    /// Where a line's, an arrow's or a drawing's points are on the board. Nil
    /// for the other shapes.
    public func path(of id: String) -> [Point2D]? { element(id: id).flatMap(BoardGeometry.path) }

    func canChange(_ element: CanvasElement) -> Bool {
        !element.isDeleted && !element.locked && element.kind != .unknown && !unreadable.contains(element.id)
    }

    // MARK: - The one way to change the board

    /// Puts finished changes into the file, all or nothing. Shapes that may not
    /// be changed are left alone, the shapes at both ends of an arrow or a
    /// label agree afterwards, and what did not really change keeps its version.
    @discardableResult
    func commit(
        _ changes: [String: CanvasElement],
        adding new: [CanvasElement] = [],
        pictures: [String: ExcalidrawEmbeddedFile] = [:],
        recorded: Bool = true
    ) -> EditOutcome {
        var outcome = EditOutcome()
        guard gesture == nil else { return outcome }
        guard file.board.elements.count + new.count <= BoardFile.maximumShapes else {
            outcome.refusal = Self.fullRefusal
            return outcome
        }
        let scene = scene
        var next = changes
        Self.putRight(&next, adding: new, in: scene, unreadable: unreadable)
        guard next.values.allSatisfy(BoardFile.isInRange) else {
            outcome.refusal = Self.tooFarRefusal
            return outcome
        }
        if next.isEmpty && pictures.isEmpty { return outcome }

        let time = now()
        var entry = HistoryEntry(joins: joins)
        cachedScene = nil
        for position in file.board.elements.indices {
            let old = file.board.elements[position]
            guard var element = next[old.id] else { continue }
            element.version = old.version &+ 1
            element.versionNonce = makeNonce()
            element.updated = time
            file.board.elements[position] = element
            outcome.changedIDs.append(old.id)
            entry.changes.append(.init(was: old, left: element))
        }
        let indexes = FractionalIndex.between(file.board.elements.last?.index, nil, count: new.count)
        for (added, index) in zip(new, indexes) {
            guard var element = next[added.id] else { continue }
            element.index = index
            element.versionNonce = makeNonce()
            element.updated = time
            file.board.elements.append(element)
            outcome.changedIDs.append(element.id)
            var gone = element
            gone.isDeleted = true
            entry.changes.append(.init(was: gone, left: element))
        }
        if entry.changes.contains(where: { $0.was.index != $0.left.index }) {
            file.board.elements.sort {
                let (first, second) = ($0.index ?? "", $1.index ?? "")
                return first == second ? ExactText.precedes($0.id, $1.id) : ExactText.precedes(first, second)
            }
        }
        file.board.files.merge(pictures) { mine, _ in mine }
        boardChanged()
        if recorded {
            undoStack.append(entry)
            if undoStack.count > 200 { undoStack.removeFirst() }
            redoStack = []
        }
        pruneSelection()
        return outcome
    }

    /// Leaves in `next` what really changes and may, with its links agreeing.
    /// False when that is nothing.
    @discardableResult
    nonisolated static func putRight(_ next: inout [String: CanvasElement], adding new: [CanvasElement] = [],
                                     in scene: BoardScene, unreadable: Set<String>) -> Bool {
        next = next.filter { id, _ in
            scene[id].map { !$0.locked && $0.kind != .unknown && !unreadable.contains(id) } ?? false
        }
        for element in new { next[element.id] = element }
        repairLinks(in: &next, scene, unreadable)
        next = next.filter { id, element in scene[id].map { !isSame($0, element, links: true) } ?? true }
        return !next.isEmpty
    }

    /// Makes a shape list exactly the arrows and the label that hang on it, for
    /// every shape in `next` and every shape one of them hangs on or let go of.
    private nonisolated static func repairLinks(in next: inout [String: CanvasElement], _ scene: BoardScene, _ unreadable: Set<String>) {
        var hanging: [String: Set<String>] = [:]
        var targets = Set(next.keys)
        for (id, element) in next {
            for anchor in element.anchors {
                hanging[anchor, default: []].insert(id)
                targets.insert(anchor)
            }
            targets.formUnion(scene[id]?.anchors ?? [])
        }
        func current(_ id: String) -> CanvasElement? { next[id] ?? scene[id] }
        func hangs(_ id: String, on target: String) -> Bool? {
            guard let element = current(id), element.asText != nil || element.asArrow != nil,
                  !unreadable.contains(id) else { return nil }
            return !element.isDeleted && element.anchors.contains(target)
        }
        for target in targets {
            guard var element = current(target), !element.isDeleted, element.kind != .unknown,
                  !unreadable.contains(target) else { continue }
            let old = element.boundElements ?? []
            var links = old.filter { link in
                (link.type != .arrow && link.type != .text) || hangs(link.id, on: target) != false
            }
            let missing = hanging[target, default: []].union(scene.hanging[target] ?? [])
                .filter { id in hangs(id, on: target) == true && !links.contains { $0.id == id } }
            links += missing.sorted().map { BoundElementRef(id: $0, type: current($0)?.asText == nil ? .arrow : .text) }
            guard links != old else { continue }
            element.boundElements = links.isEmpty ? nil : links
            next[target] = element
        }
    }

    /// Whether two states of a shape are the same but for the fields a change
    /// always rewrites. The links back to arrows and labels follow from those,
    /// so they only count when asked.
    nonisolated static func isSame(_ first: CanvasElement, _ second: CanvasElement, links: Bool) -> Bool {
        var second = second
        second.version = first.version
        second.versionNonce = first.versionNonce
        second.updated = first.updated
        if !links {
            second.index = first.index
            func others(_ element: CanvasElement) -> [BoundElementRef] {
                (element.boundElements ?? []).filter { $0.type != .arrow && $0.type != .text }
            }
            if others(first) == others(second) { second.boundElements = first.boundElements }
        }
        return first == second
    }

    // MARK: - Selection

    func pruneSelection() {
        selection = selection.filter { id in scene[id].map(canChange) ?? false }
    }

    private func changeable(_ ids: Set<String>) -> [String] {
        scene.ordered(ids).filter { id in scene[id].map(canChange) ?? false }
    }

    /// What a click on a shape selects: the shape a label is in, and the whole
    /// group.
    private func selectionForHit(_ id: String) -> [String] { changeable(withGroups([id])) }

    private func withGroups(_ ids: Set<String>) -> Set<String> {
        let scene = scene
        var wanted = Set(ids.map { id in
            guard let container = scene[id]?.asText?.containerId, let shape = scene[container], canChange(shape) else { return id }
            return container
        })
        let groups = Set(wanted.compactMap { scene[$0]?.groupIds.last })
        if !groups.isEmpty {
            for position in scene.shown where !groups.isDisjoint(with: scene.elements[position].groupIds) {
                wanted.insert(scene.elements[position].id)
            }
        }
        return wanted.union(wanted.compactMap { scene.labels[$0] })
    }

    public func hitID(at point: Point2D) -> String? {
        hitID(at: point, viewport: nil)
    }

    /// Presentation follows paint order even for shapes locked against
    /// editing. A fully transparent element cannot obscure a visible one.
    public func presentedID(at point: Point2D, in viewport: Rect2D) -> String? {
        guard viewport.contains(point) else { return nil }
        return hitID(at: point, viewport: viewport)
    }

    private func presentedPath(_ element: CanvasElement) -> BoardDrawing.PresentedPath? {
        if let cached = presentedPaths[element.id] { return cached }
        switch element {
        case .arrow: break
        case .shape(let shape) where shape.shapeKind == .line: break
        default: return nil
        }
        let path = BoardDrawing.PresentedPath(element)
        presentedPaths[element.id] = path
        return path
    }

    public func presentedBounds(of id: String) -> Rect2D? {
        guard let element = scene[id] else { return nil }
        return presentedPath(element)?.bounds ?? BoardGeometry.bounds(of: element)
    }

    private func presented(_ element: CanvasElement, path: BoardDrawing.PresentedPath?, at point: Point2D, in viewport: Rect2D, reach: Double) -> Bool {
        guard element.opacity > 0 else { return false }
        func visible(_ color: String) -> Bool {
            !color.isEmpty && ColorMath.displayedColor(forStoredHex: color, context: .boardLight).a > 0
        }
        let solid: Bool
        switch element {
        case .shape, .arrow, .stroke:
            solid = visible(element.backgroundColor) && BoardDrawing.canFill(element)
            guard solid || visible(element.strokeColor) else { return false }
        case .text(let label):
            guard label.text.contains(where: { !$0.isWhitespace }) else { return false }
            solid = true
        case .image: solid = true
        case .frame: solid = false
        case .unknown: return false
        }
        // Only the visible part of a segment gets hit tolerance. A diagonal
        // can be entirely clipped even when its bounds cover the pointer.
        func hits(_ path: [Point2D], closed: Bool, filled: Bool) -> Bool {
            guard let first = path.first, let last = path.last else { return false }
            if filled && ElementGeometry.pointInPolygon(point, polygon: path) { return true }
            if closed && BoardGeometry.nearVisibleSegment(point, last, first, in: viewport, reach: reach) { return true }
            return zip(path, path.dropFirst()).contains { a, b in
                BoardGeometry.nearVisibleSegment(point, a, b, in: viewport, reach: reach)
            }
        }
        if let path {
            return path.ink.contains { hits($0, closed: true, filled: true) } || path.paths.contains { hits($0, closed: solid, filled: solid) }
        }
        if case .stroke(let stroke) = element, stroke.points.count == 1, let dot = BoardGeometry.path(of: element)?.first {
            return viewport.contains(dot) && point.distance(to: dot) <= reach
        }
        let outline = ElementGeometry.outline(of: BoardGeometry.cornered(element))
        return outline.polygons.contains { hits($0, closed: true, filled: solid) } || outline.polylines.contains { hits($0, closed: solid, filled: solid) }
    }

    private func hitID(at point: Point2D, viewport: Rect2D?) -> String? {
        let scene = scene
        let slack = 8 / camera.zoom
        for (position, bounds) in zip(scene.shown, scene.bounds).reversed() {
            let element = scene.elements[position]
            let reach = slack + max(element.strokeWidth, 4)
            if let viewport {
                let path = presentedPath(element), extent = path?.bounds ?? bounds
                guard viewport.intersects(extent), extent.expanded(by: reach).contains(point) else { continue }
                let radius = switch element {
                case .text, .image: slack / 2
                case .frame: slack
                default: reach
                }
                if presented(element, path: path, at: point, in: viewport, reach: radius) { return element.id }
                continue
            }
            guard !element.locked, bounds.expanded(by: reach + 20).contains(point) else { continue }
            switch element {
            case .frame:
                // Only the edge, or nothing in a frame could be reached.
                if BoardBinding.distance(from: point, to: element) <= slack { return element.id }
            case .text, .image:
                if BoardGeometry.distance(from: point, to: element) <= slack / 2 { return element.id }
            default:
                if BoardGeometry.distance(from: point, to: element) <= reach { return element.id }
            }
        }
        return nil
    }

    /// Selects what is at a point (for a right-click), unless it is selected.
    public func selectHit(at point: Point2D) {
        guard gesture == nil, let hit = hitID(at: point) else { return }
        let hits = selectionForHit(hit)
        if !Set(hits).isSubset(of: selection) { selection = hits }
    }

    public func setSelection(_ ids: [String]) { selection = changeable(Set(ids)) }

    /// The box with handles. Follows the shapes while they are being dragged.
    public var selectionFrame: SelectionFrame? {
        if let known = cachedFrame, overlay.isEmpty, known.revision == revision, known.selection == selection { return known.frame }
        let frame = makeSelectionFrame()
        cachedFrame = overlay.isEmpty ? (revision, selection, frame) : nil
        return frame
    }

    private func makeSelectionFrame() -> SelectionFrame? {
        let selected = Set(selection)
        let shapes = selection.compactMap { element(id: $0) }
        let roots = shapes.filter { shape in
            shape.asText?.containerId.map { !selected.contains($0) } ?? true
        }
        guard let first = roots.first else { return nil }
        if roots.count == 1 { return SelectionFrame(box: BoardGeometry.box(of: first), angle: first.angle) }
        let box = roots.dropFirst().reduce(BoardGeometry.bounds(of: first)) { Self.union($0, BoardGeometry.bounds(of: $1)) }
        return SelectionFrame(box: box, angle: 0)
    }

    public var selectionBounds: Rect2D? {
        selectionFrame.map { .bounding(BoardGeometry.corners(of: $0.box, angle: $0.angle)) }
    }

    /// Unlike `Rect2D.union`, this counts a level line, which has no height.
    static func union(_ first: Rect2D, _ second: Rect2D) -> Rect2D {
        .bounding([Point2D(x: first.minX, y: first.minY), Point2D(x: first.maxX, y: first.maxY),
                   Point2D(x: second.minX, y: second.minY), Point2D(x: second.maxX, y: second.maxY)])
    }

    // MARK: - Pointer input

    private struct Gesture {
        enum Kind {
            case pan
            case marquee(extending: [String])
            case move
            case resize(ResizeHandle, SelectionFrame)
            case rotate(around: Point2D)
            case shape(BoardTool)
            case freehand([Point2D])
        }
        var kind: Kind
        let start: Point2D
        /// The latest pointer event.
        var last: EditorPointer
        /// The shapes being dragged, as they were when it began.
        let origins: [String: CanvasElement]
    }

    /// Far enough for any drawing, and room for a shape twice this wide.
    private static let edge = BoardFile.maximumCoordinate / 4

    @discardableResult
    public func handle(_ input: EditorInput) -> EditOutcome {
        switch input {
        case .key(let action): return keyAction(action)
        case .pointer(var pointer):
            guard pointer.point.x.isFinite, pointer.point.y.isFinite else { return EditOutcome() }
            pointer.point.x = min(max(pointer.point.x, -Self.edge), Self.edge)
            pointer.point.y = min(max(pointer.point.y, -Self.edge), Self.edge)
            switch pointer.phase {
            case .down: return pointerDown(pointer)
            case .moved: return pointerMoved(pointer)
            case .up: return pointerUp(pointer)
            }
        }
    }

    private func pointerDown(_ pointer: EditorPointer) -> EditOutcome {
        // The last mouse-up never came.
        var outcome = finishGesture()
        let point = pointer.point
        func begin(_ kind: Gesture.Kind) {
            let ids = BoardTransform(scene: scene, canChange: canChange).members(of: selection, withContents: true)
            gesture = Gesture(kind: kind, start: point, last: pointer,
                              origins: Dictionary(ids.map { ($0.id, $0) }) { first, _ in first })
        }
        if pointer.modifiers.contains(.space) {
            begin(.pan)
            return outcome
        }
        switch tool {
        case .select:
            if pointer.clickCount >= 2 { return beginText(at: point) }
            if let frame = selectionFrame {
                if point.distance(to: frame.rotationHandle(zoom: camera.zoom)) <= 14 / camera.zoom {
                    begin(.rotate(around: frame.box.center))
                    return outcome
                }
                // Always the same one of two that are equally near.
                let near = frame.handles(zoom: camera.zoom).map { ($0.key, $0.value.distance(to: point)) }
                    .min { ($0.1, $0.0.rawValue) < ($1.1, $1.0.rawValue) }
                if let near, near.1 <= 10 / camera.zoom {
                    begin(.resize(near.0, frame))
                    return outcome
                }
            }
            let before = selection
            let extends = pointer.modifiers.contains(.shift)
            if let hit = hitID(at: point) {
                let hits = Set(selectionForHit(hit))
                if extends {
                    selection = changeable(hits.isSubset(of: selection) ? Set(selection).subtracting(hits) : hits.union(selection))
                } else if !hits.isSubset(of: selection) {
                    selection = changeable(hits)
                }
                begin(.move)
            } else {
                if !extends { selection = [] }
                begin(.marquee(extending: selection))
                marqueeRect = Rect2D(x: point.x, y: point.y, width: 0, height: 0)
            }
            outcome.selectionChanged = selection != before
        case .rectangle, .ellipse, .diamond, .arrow, .line:
            begin(.shape(tool))
            drawing = newShape(tool, at: point)
        case .draw:
            begin(.freehand([point]))
            // Thin, as Excalidraw draws it, and as wide as the pointer is fast.
            // `customData` is what the file says for this pen, so that the line
            // reads back as it was made.
            drawing = .stroke(StrokeElement(
                id: makeID(), points: [StrokePoint(point: point)], strokeWidth: 1, roughness: 1, seed: makeSeed(),
                customData: ["inkDraw": .object(["penStyle": .string("ballpoint")])], extraFields: ["simulatePressure": true]))
        case .text:
            return beginText(at: point)
        case .image:
            break
        }
        return outcome
    }

    private func pointerMoved(_ pointer: EditorPointer) -> EditOutcome {
        var outcome = EditOutcome()
        guard var current = gesture else { return outcome }
        current.last = pointer
        switch current.kind {
        case .pan:
            // `point` is under the pointer now; `start` should be.
            camera.pan(by: (pointer.point - current.start) * camera.zoom)
            outcome.cameraChanged = true
        case .freehand(var points):
            if let last = points.last, last.distance(to: pointer.point) >= min(1 / camera.zoom, 2) {
                points.append(pointer.point)
                current.kind = .freehand(points)
            }
        default: break
        }
        gesture = current
        showGesture()
        return outcome
    }

    /// Works out what the running gesture looks like. Also called when the
    /// board changed underneath it.
    private func showGesture() {
        guard let gesture else { return }
        let point = gesture.last.point
        let transform = BoardTransform(scene: scene, origins: gesture.origins, canChange: canChange)
        switch gesture.kind {
        case .pan: break
        case .marquee: marqueeRect = .bounding([gesture.start, point])
        case .move: overlay = transform.move(selection, by: point - gesture.start)
        case .resize(let handle, let frame):
            overlay = transform.resize(selection, frame: frame, handle: handle, to: point,
                                       keepAspect: gesture.last.modifiers.contains(.shift))
        case .rotate(let center):
            func angle(_ point: Point2D) -> Double { atan2(point.y - center.y, point.x - center.x) }
            overlay = transform.rotate(selection, by: angle(point) - angle(gesture.start), around: center)
        case .shape(let tool):
            if let shape = drawing { drawing = stretched(shape, tool: tool, from: gesture.start, to: point, gesture.last.modifiers) }
        case .freehand(let points):
            if case .stroke(var stroke)? = drawing {
                stroke.points = points.map { StrokePoint(point: $0) }
                drawing = .stroke(stroke)
                if var element = drawing {
                    BoardGeometry.setPath(points, on: &element)
                    drawing = element
                }
            }
        }
    }

    private func pointerUp(_ pointer: EditorPointer) -> EditOutcome {
        guard gesture != nil else { return EditOutcome() }
        _ = pointerMoved(pointer)
        guard let done = gesture else { return EditOutcome() }
        let (changes, shape, rect) = (overlay, drawing, marqueeRect)
        dropGesture()
        var outcome = EditOutcome()
        switch done.kind {
        case .pan: outcome.cameraChanged = true
        case .move, .resize, .rotate: outcome = commit(changes)
        case .marquee(let base):
            if let rect, rect.width >= 2 || rect.height >= 2 {
                let scene = scene
                let hits = zip(scene.shown, scene.bounds).filter { touches($0.1, rect) }.map { scene.elements[$0.0] }
                    .filter { $0.kind != .frame || rect.contains(BoardGeometry.bounds(of: $0)) }
                selection = changeable(withGroups(Set(hits.map(\.id))).union(base))
            }
            outcome.selectionChanged = true
        case .shape, .freehand:
            guard var shape, max(shape.width, shape.height) >= 2 else { break }
            if case .arrow(let arrow) = shape { shape = .arrow(BoardBinding.bound(arrow, in: scene)) }
            shape.frameId = BoardTransform.frame(for: shape, in: scene)
            outcome = commit([:], adding: [shape])
            select([shape.id], &outcome)
        }
        return outcome
    }

    /// Selects new shapes and puts the tool back to Select.
    func select(_ ids: Set<String>, _ outcome: inout EditOutcome) {
        guard outcome.refusal == nil else { return }
        selection = changeable(ids)
        outcome.selectionChanged = true
        outcome.toolChanged = tool != .select
        tool = .select
    }

    /// Ends a running gesture as if the mouse were let go where it is. For
    /// closing the board in the middle of one.
    @discardableResult
    public func finishGesture() -> EditOutcome {
        gesture.map { pointerUp($0.last) } ?? EditOutcome()
    }

    private func dropGesture() {
        gesture = nil
        overlay = [:]
        drawing = nil
        marqueeRect = nil
    }

    /// Carries a running gesture over to a board that changed underneath it.
    /// What is being dragged stays under the pointer.
    func rebaseGesture() {
        overlay = [:]
        showGesture()
    }

    // MARK: - New shapes

    private func newShape(_ tool: BoardTool, at point: Point2D) -> CanvasElement {
        if tool == .arrow {
            return .arrow(ArrowElement(id: makeID(), x: point.x, y: point.y, width: 0, height: 0,
                                       seed: makeSeed(), points: [.zero, .zero]))
        }
        let kind: ShapeKind = tool == .ellipse ? .ellipse : tool == .diamond ? .diamond : tool == .line ? .line : .rectangle
        return .shape(ShapeElement(
            id: makeID(), x: point.x, y: point.y, width: 0, height: 0, seed: makeSeed(), shapeKind: kind, fillStyle: .solid,
            points: kind == .line ? [.zero, .zero] : [], roundness: kind == .rectangle ? Roundness(type: 3) : nil))
    }

    /// Shift keeps proportions, or turns a line in steps of 45°. Option draws a
    /// shape from its middle; Excalidraw does not do that for lines.
    private func stretched(_ shape: CanvasElement, tool: BoardTool, from start: Point2D, to end: Point2D,
                           _ modifiers: EditorModifiers) -> CanvasElement {
        var shape = shape
        var delta = end - start
        if tool == .arrow || tool == .line {
            if modifiers.contains(.shift) {
                let angle = (atan2(delta.y, delta.x) / (.pi / 4)).rounded() * .pi / 4
                let along = Point2D(x: cos(angle), y: sin(angle))
                delta = along * delta.dot(along)
            }
            BoardGeometry.setPath([start, start + delta], on: &shape)
            return shape
        }
        if modifiers.contains(.shift) {
            let size = max(abs(delta.x), abs(delta.y))
            delta = Point2D(x: delta.x < 0 ? -size : size, y: delta.y < 0 ? -size : size)
        }
        let origin = modifiers.contains(.option) ? start - delta : start
        let box = Rect2D.bounding([origin, start + delta])
        shape.x = box.minX
        shape.y = box.minY
        let isDrawn = max(box.width, box.height) >= 1
        shape.width = isDrawn ? max(box.width, 1) : 0
        shape.height = isDrawn ? max(box.height, 1) : 0
        return shape
    }

    // MARK: - Key actions

    private func keyAction(_ action: EditorKeyAction) -> EditOutcome {
        var outcome = EditOutcome()
        if gesture != nil {
            // Any other key waits until the mouse is let go.
            if action == .escape { dropGesture() }
            return outcome
        }
        switch action {
        case .tool(.image):
            outcome.requestImageAt = camera.screenToWorld(viewportSize / 2)
        case .tool(let new):
            outcome.toolChanged = tool != new
            tool = new
        case .escape:
            outcome.toolChanged = tool != .select
            outcome.selectionChanged = tool == .select && !selection.isEmpty
            if tool == .select { selection = [] }
            tool = .select
        case .deleteSelection: return deleteSelection()
        case .duplicateSelection: return duplicateSelection()
        case .selectAll:
            setSelection(scene.shown.map { scene.elements[$0].id })
            outcome.selectionChanged = true
        case .groupSelection:
            guard Set(selection.map { scene[$0]?.asText?.containerId ?? $0 }).count >= 2 else { break }
            let group = makeID()
            return changeSelection { $0.groupIds.append(group) }
        case .ungroupSelection:
            // One level at a time, as Excalidraw does.
            let outer = Set(selection.compactMap { scene[$0]?.groupIds.last })
            return changeSelection { $0.groupIds.removeAll(where: outer.contains) }
        case .undo: return undo()
        case .redo: return redo()
        case .copySelection: outcome.copiedData = copyPayload()
        case .cutSelection:
            guard let data = copyPayload() else { break }
            outcome = deleteSelection()
            outcome.copiedData = data
        case .paste(let data): return pastePayload(data)
        case .nudge(let x, let y): return moveSelection(by: Point2D(x: x, y: y))
        case .zoomActual:
            camera.setZoom(1, about: viewportSize / 2)
            outcome.cameraChanged = true
        case .zoomFit:
            let scene = scene
            if let first = scene.bounds.first {
                camera.fit(scene.bounds.dropFirst().reduce(first, Self.union).expanded(by: 20), in: viewportSize, padding: 24)
            } else {
                camera = Camera2D()
            }
            outcome.cameraChanged = true
        }
        return outcome
    }

    // MARK: - Changing the selection

    private var transform: BoardTransform { BoardTransform(scene: scene, canChange: canChange) }

    @discardableResult
    public func moveSelection(by delta: Point2D) -> EditOutcome { commit(transform.move(selection, by: delta)) }

    /// Turns the selection round its own middle.
    @discardableResult
    public func rotateSelection(by angle: Double) -> EditOutcome {
        guard let center = selectionFrame?.box.center else { return EditOutcome() }
        return commit(transform.rotate(selection, by: angle, around: center))
    }

    private func changeSelection(_ change: (inout CanvasElement) -> Void) -> EditOutcome {
        let ids = Set(selection).union(selection.compactMap { scene.labels[$0] })
        return commit(Dictionary(uniqueKeysWithValues: ids.compactMap { id in
            scene[id].map { element in
                var element = element
                change(&element)
                return (id, element)
            }
        }))
    }

    /// Deletes the selection with its labels.
    @discardableResult
    public func deleteSelection() -> EditOutcome {
        var outcome = commit(deletion(of: Set(selection).union(selection.compactMap { scene.labels[$0] })))
        outcome.selectionChanged = true
        return outcome
    }

    /// Marks shapes as deleted; they stay in the file. Arrows let go of them,
    /// and what was in a deleted frame stays.
    func deletion(of gone: Set<String>) -> [String: CanvasElement] {
        let scene = scene
        var changes: [String: CanvasElement] = [:]
        for id in gone {
            for other in (scene.hanging[id] ?? []) + (scene.framed[id] ?? []) where !gone.contains(other) {
                guard var element = changes[other] ?? scene[other] else { continue }
                if element.frameId == id { element.frameId = nil }
                if case .arrow(var arrow) = element {
                    if arrow.startBinding?.elementId == id { arrow.startBinding = nil }
                    if arrow.endBinding?.elementId == id { arrow.endBinding = nil }
                    element = .arrow(arrow)
                }
                changes[other] = element
            }
            changes[id] = scene[id]
            changes[id]?.isDeleted = true
        }
        return changes
    }

    @discardableResult
    public func bringToFront() -> EditOutcome { reorder(toFront: true) }

    @discardableResult
    public func sendToBack() -> EditOutcome { reorder(toFront: false) }

    /// Gives the selected shapes new places in the order. No other shape's
    /// index changes, so nobody else's shape does.
    private func reorder(toFront: Bool) -> EditOutcome {
        let scene = scene
        let ids = scene.ordered(Set(selection).union(selection.compactMap { scene.labels[$0] }))
        let there = toFront ? scene.elements.suffix(ids.count) : scene.elements.prefix(ids.count)
        if ids.isEmpty || there.map(\.id) == ids { return EditOutcome() }
        let indexes = toFront
            ? FractionalIndex.between(scene.elements.last?.index, nil, count: ids.count)
            : FractionalIndex.between(nil, scene.elements.first?.index, count: ids.count)
        var changes: [String: CanvasElement] = [:]
        for (id, index) in zip(ids, indexes) {
            changes[id] = scene[id]
            changes[id]?.index = index
        }
        return commit(changes)
    }

    @discardableResult
    public func setSelectionStrokeColor(_ hex: String) -> EditOutcome { changeSelection { $0.strokeColor = hex } }

    @discardableResult
    public func setSelectionBackgroundColor(_ hex: String) -> EditOutcome {
        changeSelection { if $0.asText == nil { $0.backgroundColor = hex } }
    }

    @discardableResult
    public func setSelectionStrokeWidth(_ width: Double) -> EditOutcome {
        changeSelection { if [.shape, .arrow, .stroke].contains($0.kind) { $0.strokeWidth = width } }
    }
}
