import ContextAI
import InkCore

/// The things on a board as a person sees them. The file keeps a box and the
/// words in it as two shapes, and an arrow as one more; nobody who looks at a
/// box with two lines of words sees three things. Pure: no view, no disk.
enum BoardThings {
    /// How many things are in a loop. A box, an ellipse, a drawing, a picture
    /// and a text that stands by itself are one each; words in one of those
    /// boxes are part of it. An arrow is a shape like the others in the bar it
    /// is drawn with, so it is one when all of it is in the loop. One that only
    /// comes in from outside belongs to what is out there.
    ///
    /// `inside` is what goes to the model. When none of it is a thing by this
    /// rule (only an arrow passing through), its number is told, without the
    /// words tied to one of them, so that the card never says that nothing goes
    /// along.
    static func count(
        _ inside: [CanvasElement], in lasso: Lasso, box: (CanvasElement) -> LassoBox, path: (CanvasElement) -> [Point2D]?
    ) -> Int {
        // What the whole loop lies in is the ground, not a thing in the loop.
        let shapes = inside.filter { !encloses(box($0), lasso.box) }
        let count = standing(shapes, box: box).count + shapes.count { element in
            guard isLine(element), let path = path(element), let first = path.first, let last = path.last else { return false }
            return lasso.contains(x: first.x, y: first.y) && lasso.contains(x: last.x, y: last.y)
        }
        guard count == 0 else { return count }
        let ids = Set(inside.map(\.id))
        return max(inside.count { !isTied($0, to: ids) }, min(inside.count, 1))
    }

    /// Words of a shape that is there as well: its label.
    private static func isTied(_ element: CanvasElement, to ids: Set<String>) -> Bool {
        element.asText?.containerId.map(ids.contains) ?? false
    }

    /// The things without the arrows and lines, and without the words that
    /// are part of one of the others.
    static func standing(_ elements: [CanvasElement], box: (CanvasElement) -> LassoBox) -> [CanvasElement] {
        let holders = elements.filter(holdsWords).map { ($0.id, box($0)) }
        let ids = Set(elements.map(\.id))
        return elements.filter { element in
            if isLine(element) { return false }
            guard element.asText != nil else { return true }
            // Tied to its shape, or, as other programs do it, only put in it.
            if isTied(element, to: ids) { return false }
            let words = box(element)
            return !holders.contains { _, box in
                words.midX >= box.minX && words.midX <= box.maxX && words.midY >= box.minY && words.midY <= box.maxY
            }
        }
    }

    private static func isLine(_ element: CanvasElement) -> Bool {
        switch element {
        case .arrow: true
        case .shape(let shape): shape.shapeKind == .line
        default: false
        }
    }

    private static func holdsWords(_ element: CanvasElement) -> Bool {
        if case .shape(let shape) = element { shape.shapeKind != .line } else { false }
    }

    private static func encloses(_ outer: LassoBox, _ inner: LassoBox) -> Bool {
        outer.minX <= inner.minX && outer.minY <= inner.minY && outer.maxX >= inner.maxX && outer.maxY >= inner.maxY
    }
}
