import Foundation

/// The box with handles round the selection. One turned shape keeps its own
/// upright box, turned with it.
public struct SelectionFrame: Equatable, Sendable {
    public var box: Rect2D
    public var angle: Double

    /// A handle, or any point given on the upright box, where it is seen.
    public func seen(_ point: Point2D) -> Point2D { BoardGeometry.turn(point, box.center, angle) }

    /// Handles far enough apart to be told from each other at this zoom.
    public func handles(zoom: Double) -> [ResizeHandle: Point2D] {
        SelectionEngine.handlePositions(for: box).filter { handle, _ in
            switch handle {
            case .top, .bottom: return box.width * zoom >= 40
            case .left, .right: return box.height * zoom >= 40
            default: return true
            }
        }.mapValues(seen)
    }

    public func rotationHandle(zoom: Double) -> Point2D {
        seen(SelectionEngine.rotationHandlePosition(for: box, offset: 30 / max(zoom, 0.01)))
    }
}

/// Moves, resizes and turns shapes, and takes along what hangs on them: labels
/// stay in their shape, arrow ends stay on theirs, and what is in a frame goes
/// with the frame. Answers with the changed shapes only.
struct BoardTransform {
    let scene: BoardScene
    /// Where to move shapes from, when that is not where they are: somebody
    /// else may have moved one while it was being dragged.
    var origins: [String: CanvasElement] = [:]
    let canChange: (CanvasElement) -> Bool

    /// The shapes that take part when these are selected. A label stands for
    /// its shape. What is in a frame only comes along when the frame moves.
    func members(of ids: [String], withContents: Bool = false) -> [CanvasElement] {
        var wanted: Set<String> = []
        func add(_ id: String) {
            guard let element = scene[id], canChange(element) else { return }
            if let container = element.asText?.containerId, let shape = scene[container], canChange(shape) {
                wanted.insert(container)
            } else if wanted.insert(id).inserted, withContents, element.kind == .frame {
                scene.framed[id]?.forEach(add)
            }
        }
        ids.forEach(add)
        return scene.ordered(wanted).compactMap { scene[$0] }
    }

    func move(_ ids: [String], by delta: Point2D) -> [String: CanvasElement] {
        guard delta.lengthSquared > 0 else { return [:] }
        return apply(to: members(of: ids, withContents: true)) { $0.moveBy(delta) }
    }

    func rotate(_ ids: [String], by angle: Double, around pivot: Point2D) -> [String: CanvasElement] {
        guard angle != 0 else { return [:] }
        // Excalidraw keeps frames and elbow arrows upright.
        let members = members(of: ids).filter { $0.kind != .frame && $0.asArrow?.elbowed != true }
        return apply(to: members) { element in
            let center = BoardGeometry.center(of: element)
            element.moveBy(center.rotated(around: pivot, radians: angle) - center)
            let turned = (element.angle + angle).truncatingRemainder(dividingBy: 2 * .pi)
            element.angle = turned < 0 ? turned + 2 * .pi : turned
        }
    }

    /// Drags one handle of `frame` to `point`; the opposite side stays put.
    func resize(_ ids: [String], frame: SelectionFrame, handle: ResizeHandle, to point: Point2D,
                keepAspect: Bool) -> [String: CanvasElement] {
        let members = members(of: ids)
        guard !members.isEmpty else { return [:] }
        let old = frame.box
        let local = BoardGeometry.turn(point, old.center, -frame.angle)
        let across: Double = [.topLeft, .left, .bottomLeft].contains(handle) ? -1 : [.top, .bottom].contains(handle) ? 0 : 1
        let down: Double = [.topLeft, .top, .topRight].contains(handle) ? -1 : [.left, .right].contains(handle) ? 0 : 1
        func scale(_ size: Double, _ side: Double, _ distance: Double) -> Double {
            side == 0 || size < 1e-9 ? 1 : max(distance * side, min(1, size)) / size
        }
        var x = scale(old.width, across, local.x - (across > 0 ? old.minX : old.maxX))
        var y = scale(old.height, down, local.y - (down > 0 ? old.minY : old.maxY))
        // One text or picture keeps its shape, and so does a group that holds a
        // turned shape or a text, which could not be stretched truly.
        let single = members.count == 1 ? members.first : nil
        let isStiff = members.contains {
            if single == nil && $0.angle != 0 { return true }
            if case .image = $0 { return !keepAspect }
            return $0.asText != nil
        }
        if isStiff || (keepAspect && single?.kind != .image) {
            let both = across == 0 ? y : down == 0 ? x : max(x, y)
            (x, y) = (both, both)
        }
        guard x.isFinite, y.isFinite, x != 1 || y != 1 else { return [:] }

        // Where the box ends up, before it is turned about its new middle.
        let anchor = Point2D(x: across > 0 ? old.minX : across < 0 ? old.maxX : old.midX,
                             y: down > 0 ? old.minY : down < 0 ? old.maxY : old.midY)
        func scaled(_ point: Point2D) -> Point2D {
            Point2D(x: anchor.x + (point.x - anchor.x) * x, y: anchor.y + (point.y - anchor.y) * y)
        }
        let center = BoardGeometry.turn(scaled(old.center), old.center, frame.angle)

        return apply(to: members) { element in
            let box = BoardGeometry.box(of: element)
            let middle = single == nil ? scaled(box.center) : center
            if var text = element.asText {
                text.fontSize = max(text.fontSize * x, 1)
                text.width = box.width * x
                text.height = box.height * x
                element = .text(text)
            } else if let points = BoardGeometry.points(of: element) {
                let origin = Point2D(x: element.x, y: element.y)
                let angle = element.angle
                BoardGeometry.setPath(points.map { point in
                    let offset = point + origin - box.center
                    return BoardGeometry.turn(middle + Point2D(x: offset.x * x, y: offset.y * y), middle, angle)
                }, on: &element)
                return
            } else {
                element.width = max(box.width * x, 1)
                element.height = max(box.height * y, 1)
            }
            element.x = middle.x - element.width / 2
            element.y = middle.y - element.height / 2
        }
    }

    /// A shape that grew to hold its label.
    func replace(_ element: CanvasElement, with new: CanvasElement) -> [String: CanvasElement] {
        element == new ? [:] : apply(to: [element]) { $0 = new }
    }

    // MARK: - What hangs on them

    private func apply(to members: [CanvasElement], _ change: (inout CanvasElement) -> Void) -> [String: CanvasElement] {
        var changed: [String: CanvasElement] = [:]
        for member in members {
            var element = origins[member.id].map { BoardGeometry.placed(member, like: $0) } ?? member
            change(&element)
            changed[element.id] = element
        }
        for member in members { fitLabel(of: member.id, in: &changed) }
        let moved = changed
        for member in members where member.asArrow != nil { settle(member.id, among: moved, in: &changed) }
        var arrows: Set<String> = []
        for id in moved.keys { arrows.formUnion(scene.hanging[id] ?? []) }
        for id in arrows where changed[id] == nil {
            guard let old = scene[id], let arrow = old.asArrow, canChange(old) else { continue }
            changed[id] = follow(arrow, moved)
            fitLabel(of: id, in: &changed)
        }
        for member in members { setFrame(of: member.id, in: &changed) }
        return changed
    }

    /// An arrow that was moved itself lets go of a shape it is dragged away
    /// from, and measures its hold on one it stays beside.
    private func settle(_ id: String, among moved: [String: CanvasElement], in changed: inout [String: CanvasElement]) {
        guard var arrow = changed[id]?.asArrow, let path = BoardGeometry.path(of: .arrow(arrow)),
              let start = path.first, let end = path.last else { return }
        func held(_ binding: ArrowBinding?, at point: Point2D, from adjacent: Point2D) -> ArrowBinding? {
            guard let binding, let target = scene[binding.elementId], !target.isDeleted, moved[binding.elementId] == nil,
                  target.kind != .unknown else { return binding }
            guard BoardBinding.distance(from: point, to: target) <= BoardBinding.reach(of: target) else { return nil }
            return BoardBinding.binding(to: target, end: point, adjacent: adjacent, elbowed: arrow.elbowed)
        }
        arrow.startBinding = held(arrow.startBinding, at: start, from: path[1])
        arrow.endBinding = held(arrow.endBinding, at: end, from: path[path.count - 2])
        changed[id] = .arrow(arrow)
    }

    /// Takes the ends of an arrow along with the shapes they are on. The points
    /// in between stay where they are.
    private func follow(_ arrow: ArrowElement, _ moved: [String: CanvasElement]) -> CanvasElement {
        let before = CanvasElement.arrow(arrow)
        guard var path = BoardGeometry.path(of: before), path.count >= 2, let start = path.first, let end = path.last else { return before }
        func newPlace(of point: Point2D, _ binding: ArrowBinding?) -> Point2D {
            guard let binding, let old = scene[binding.elementId], let new = moved[binding.elementId] else { return point }
            return Self.carried(point, from: old, to: new)
        }
        let newStart = newPlace(of: start, arrow.startBinding)
        let newEnd = newPlace(of: end, arrow.endBinding)
        if newStart == start && newEnd == end { return before }

        var result = before
        if (newStart - start).distance(to: newEnd - end) < 1e-6 {
            result.moveBy(newStart - start)
            return result
        }
        path[0] = newStart
        path[path.count - 1] = newEnd
        if arrow.elbowed { path = Self.squared(path, was: BoardGeometry.path(of: before) ?? path) }
        BoardGeometry.setPath(path, on: &result)
        guard case .arrow(var next) = result else { return result }
        func measured(_ binding: ArrowBinding?, at point: Point2D, from adjacent: Point2D) -> ArrowBinding? {
            guard let binding, let target = moved[binding.elementId] ?? scene[binding.elementId],
                  !target.isDeleted, target.kind != .unknown else { return binding }
            var measured = BoardBinding.binding(to: target, end: point, adjacent: adjacent, elbowed: arrow.elbowed)
            if arrow.elbowed { measured.fixedPoint = binding.fixedPoint ?? measured.fixedPoint }
            return measured
        }
        next.startBinding = measured(arrow.startBinding, at: newStart, from: path[1])
        next.endBinding = measured(arrow.endBinding, at: newEnd, from: path[path.count - 2])
        if arrow.elbowed, path.count != arrow.points.count, next.extraFields["fixedSegments"] != nil {
            next.extraFields["fixedSegments"] = .null
        }
        return .arrow(next)
    }

    /// The same spot on a shape after the shape has moved, turned or grown. An
    /// end that had come loose is brought back to the outline.
    static func carried(_ point: Point2D, from old: CanvasElement, to new: CanvasElement) -> Point2D {
        let (before, after) = (BoardGeometry.box(of: old), BoardGeometry.box(of: new))
        let local = BoardGeometry.turn(point, before.center, -old.angle) - before.center
        let place = Point2D(x: after.midX + local.x * after.width / max(before.width, 1e-9),
                            y: after.midY + local.y * after.height / max(before.height, 1e-9))
        let carried: Point2D
        if old.angle == new.angle, before.width == after.width, before.height == after.height {
            carried = point + (after.center - before.center)
        } else {
            carried = BoardGeometry.turn(place, after.center, new.angle)
        }
        guard !BoardBinding.isInside(carried, new) else { return carried }
        let nearest = BoardBinding.nearest(carried, on: BoardBinding.outline(of: new))
        guard nearest.distance > 40 else { return carried }
        return nearest.point + (carried - nearest.point).normalized * BoardBinding.restingGap
    }

    /// Keeps every part of an elbow arrow level or upright after its ends moved.
    private static func squared(_ path: [Point2D], was old: [Point2D]) -> [Point2D] {
        var path = path
        func isLevel(_ first: Int, _ second: Int) -> Bool { abs(old[first].y - old[second].y) <= abs(old[first].x - old[second].x) }
        let last = path.count - 1
        if last >= 2 {
            if isLevel(0, 1) { path[1].y = path[0].y } else { path[1].x = path[0].x }
            if isLevel(last - 1, last) { path[last - 1].y = path[last].y } else { path[last - 1].x = path[last].x }
        }
        let isSquare = zip(path, path.dropFirst()).allSatisfy { abs($0.x - $1.x) < 0.01 || abs($0.y - $1.y) < 0.01 }
        if isSquare { return path }
        let (start, end) = (path[0], path[last])
        let middle = (start + end) / 2
        return isLevel(0, 1)
            ? [start, Point2D(x: middle.x, y: start.y), Point2D(x: middle.x, y: end.y), end]
            : [start, Point2D(x: start.x, y: middle.y), Point2D(x: end.x, y: middle.y), end]
    }

    private func fitLabel(of id: String, in changed: inout [String: CanvasElement]) {
        guard let element = changed[id], let labelID = scene.labels[id], let old = scene[id], let label = scene[labelID],
              canChange(label), var text = label.asText else { return }
        if let before = BoardGeometry.path(of: old), let after = BoardGeometry.path(of: element) {
            let delta = BoardText.middle(of: after) - BoardText.middle(of: before)
            changed[labelID] = label
            changed[labelID]?.moveBy(delta)
            return
        }
        if old.width == element.width, old.height == element.height, old.angle == element.angle {
            changed[labelID] = label
            changed[labelID]?.moveBy(Point2D(x: element.x - old.x, y: element.y - old.y))
            return
        }
        var container = element
        if old.width == element.width, old.height == element.height {
            let delta = BoardGeometry.turn(BoardGeometry.center(of: label), BoardGeometry.center(of: old), element.angle - old.angle)
                - BoardGeometry.center(of: label)
            text.x += delta.x + element.x - old.x
            text.y += delta.y + element.y - old.y
            text.angle = element.angle
        } else {
            BoardText.fit(&text, in: &container)
        }
        changed[labelID] = .text(text)
        changed[id] = container
    }

    /// A shape dragged out of its frame leaves it, and one dragged into a frame
    /// joins it.
    private func setFrame(of id: String, in changed: inout [String: CanvasElement]) {
        guard var element = changed[id], element.kind != .frame else { return }
        if let frame = element.frameId, changed[frame] != nil { return }
        let frame = Self.frame(for: element, in: scene)
        guard frame != element.frameId else { return }
        element.frameId = frame
        changed[id] = element
        if let label = scene.labels[id] { changed[label]?.frameId = frame }
    }

    static func frame(for element: CanvasElement, in scene: BoardScene) -> String? {
        let bounds = BoardGeometry.bounds(of: element)
        if let id = element.frameId {
            // A frame this board cannot show is not ours to leave.
            guard let frame = scene[id], frame.kind == .frame, !frame.isDeleted else { return id }
            if BoardGeometry.box(of: frame).intersects(bounds) { return id }
        }
        return scene.shown.last { position in
            let frame = scene.elements[position]
            return frame.kind == .frame && !frame.locked && BoardGeometry.box(of: frame).contains(bounds)
        }.map { scene.elements[$0].id }
    }
}

extension BoardBinding {
    static func distance(from point: Point2D, to element: CanvasElement) -> Double {
        nearest(point, on: outline(of: element)).distance
    }
}
