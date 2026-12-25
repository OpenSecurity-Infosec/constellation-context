import Foundation

/// A board looked at once and remembered: where each shape is in the list, its
/// box, and what hangs on what. Made again after every change.
struct BoardScene {
    let elements: [CanvasElement]
    private let positions: [String: Int]
    /// Positions of the shapes that are drawn and can be selected, bottom first.
    let shown: [Int]
    /// The box of each shown shape, in the order of `shown`.
    let bounds: [Rect2D]
    /// The label of a shape or an arrow.
    let labels: [String: String]
    /// Shown arrows and texts by the shape they hang on.
    let hanging: [String: [String]]
    /// Frames that shapes can be put in, topmost first.
    let frames: [CanvasElement]
    /// Shown shapes by the frame they are in.
    let framed: [String: [String]]

    init(_ elements: [CanvasElement], unreadable: Set<String>) {
        self.elements = elements
        var positions: [String: Int] = [:]
        positions.reserveCapacity(elements.count)
        var shown: [Int] = []
        var labels: [String: String] = [:]
        var hanging: [String: [String]] = [:]
        var framed: [String: [String]] = [:]
        for (position, element) in elements.enumerated() {
            let id = element.id
            positions[id] = position
            if element.isDeleted || element.kind == .unknown || unreadable.contains(id) { continue }
            shown.append(position)
            for anchor in Set(element.anchors) { hanging[anchor, default: []].append(id) }
            if let container = element.asText?.containerId, labels[container] == nil { labels[container] = id }
            if let frame = element.frameId { framed[frame, default: []].append(id) }
        }
        self.positions = positions
        self.shown = shown
        self.labels = labels
        self.hanging = hanging
        self.framed = framed
        frames = shown.reversed().map { elements[$0] }.filter { $0.kind == .frame && !$0.locked }
        bounds = shown.map { BoardGeometry.bounds(of: elements[$0]) }
    }

    func position(of id: String) -> Int? { positions[id] }
    subscript(id: String) -> CanvasElement? { positions[id].map { elements[$0] } }

    /// Ids in board order.
    func ordered(_ ids: Set<String>) -> [String] {
        ids.compactMap { id in positions[id].map { (id, $0) } }.sorted { $0.1 < $1.1 }.map(\.0)
    }
}
