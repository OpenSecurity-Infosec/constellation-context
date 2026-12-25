import Foundation

/// Text compared byte for byte. Swift counts `é` in one code point and in two
/// as equal; to a file, and to everyone else reading it, they are different.
struct ExactText: Hashable, Sendable {
    let text: String

    init(_ text: String) { self.text = text }

    static func == (first: ExactText, second: ExactText) -> Bool {
        first.text == second.text && first.text.utf8.elementsEqual(second.text.utf8)
    }

    /// The order JavaScript uses, so a browser on the same board agrees.
    static func precedes(_ first: String, _ second: String) -> Bool {
        first.utf16.lexicographicallyPrecedes(second.utf16)
    }
}

/// Gives every shape an id of its own and an index that follows the array.
///
/// The array says what is on top of what, and an index that disagrees is the
/// one that is wrong. Excalidraw does the same on load: `restoreElements` in
/// `packages/excalidraw/data/restore.ts` calls `syncInvalidIndices` in
/// `packages/element/src/fractionalIndex.ts`, and gives a repeated id a new
/// random one (both read at commit c2afe49b0c37eef1983e65fc6a4a15d873a1fd0c).
/// Two differences, so that everyone who opens the same file gets the same
/// board: new ids are counted up instead of random, and as many indexes as
/// possible are kept, so moving one shape changes one index.
enum BoardOrder {
    /// The ids to use, in the order of `ids`. The first shape with an id keeps
    /// it; the second `a` becomes `a-2`. A shape with no id becomes `shape-2`.
    static func ids(for ids: [String?]) -> [String] {
        var taken = Set(ids.compactMap { $0.map(ExactText.init) })
        var used: Set<ExactText> = []
        var counts: [ExactText: Int] = [:]
        return ids.map { id in
            if let id, !id.isEmpty, used.insert(ExactText(id)).inserted { return id }
            let base = id.flatMap { $0.isEmpty ? nil : $0 } ?? "shape"
            var count = counts[ExactText(base)] ?? 1
            var name: String
            repeat {
                count += 1
                name = "\(base)-\(count)"
            } while !taken.insert(ExactText(name)).inserted
            counts[ExactText(base)] = count
            used.insert(ExactText(name))
            return name
        }
    }

    /// The indexes to use, in the order of `shapes`. Two shapes may share an
    /// index when their ids are in order, because that is what a merge gives
    /// when two people add a shape in the same place at the same time.
    static func indexes(for shapes: [(id: String, index: String?)]) -> [String] {
        func isBelow(_ first: Int, _ second: Int) -> Bool {
            let (low, high) = (shapes[first].index ?? "", shapes[second].index ?? "")
            return low == high ? ExactText.precedes(shapes[first].id, shapes[second].id) : ExactText.precedes(low, high)
        }

        // The longest run of indexes that are already in order.
        var ends: [Int] = []
        var before = [Int?](repeating: nil, count: shapes.count)
        for (position, shape) in shapes.enumerated() {
            guard let index = shape.index, FractionalIndex.isValid(index) else { continue }
            var (low, high) = (0, ends.count)
            while low < high {
                let middle = (low + high) / 2
                if isBelow(ends[middle], position) { low = middle + 1 } else { high = middle }
            }
            before[position] = low > 0 ? ends[low - 1] : nil
            if low == ends.count { ends.append(position) } else { ends[low] = position }
        }
        var isKept = [Bool](repeating: false, count: shapes.count)
        var last = ends.last
        while let position = last {
            isKept[position] = true
            last = before[position]
        }

        // Fill each gap between two that stay.
        var result = shapes.map { $0.index ?? "" }
        var position = 0
        while position < shapes.count {
            guard !isKept[position] else {
                position += 1
                continue
            }
            let lower = position > 0 ? result[position - 1] : nil
            var end = position
            // Nothing fits between two equal indexes, so go on to a higher one.
            while end < shapes.count, !isKept[end] || lower.map({ !ExactText.precedes($0, result[end]) }) == true { end += 1 }
            let new = FractionalIndex.between(lower, end < shapes.count ? result[end] : nil, count: end - position)
            result.replaceSubrange(position..<end, with: new)
            position = end
        }
        return result
    }

    /// Every id of another shape that a shape holds. `boundElementIds` is the
    /// name old files have for `boundElements`.
    static func references(in shape: LosslessJSON) -> Set<ExactText> {
        let single = [shape["frameId"], shape["containerId"], shape["startBinding"]?["elementId"], shape["endBinding"]?["elementId"]]
        let bound = (shape["boundElements"]?.arrayValue ?? []).map { $0["id"] }
        let old = (shape["boundElementIds"]?.arrayValue ?? []).map(Optional.some)
        return Set((single + bound + old).compactMap { $0?.stringValue.map(ExactText.init) })
    }

    static func repaired(_ elements: [LosslessJSON]) -> [LosslessJSON] {
        let ids = ids(for: elements.map { $0["id"]?.stringValue })
        let indexes = indexes(for: zip(ids, elements).map { ($0, $1["index"]?.stringValue) })
        return elements.indices.map { position in
            var element = elements[position]
            element.set("id", .string(ids[position]))
            element.set("index", .string(indexes[position]))
            return element
        }
    }
}
