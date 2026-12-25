import Foundation

/// A lightweight, allocation-conscious R-tree for 2D rectangles.
///
/// Supports arbitrary `Hashable` element identifiers, insertion with quadratic
/// node splitting, removal with tree condensation, updates, rectangle queries,
/// and point queries with tolerance. Used for viewport culling and hit-testing
/// on Boards and Notebook Pages.
public final class RTree<ID: Hashable> {
    private struct Entry {
        let id: ID
        let rect: Rect2D
    }

    private final class Node {
        var isLeaf: Bool
        var entries: [Entry]
        var children: [Node]
        weak var parent: Node?
        var rect: Rect2D

        init(isLeaf: Bool, rect: Rect2D = .zero) {
            self.isLeaf = isLeaf
            self.entries = []
            self.children = []
            self.parent = nil
            self.rect = rect
        }
    }

    public let maxEntries: Int
    public let minEntries: Int
    private var root: Node
    private var rects: [ID: Rect2D] = [:]

    public private(set) var count: Int = 0

    public var isEmpty: Bool { count == 0 }

    public init(maxEntries: Int = 8) {
        let clampedMax = max(4, maxEntries)
        self.maxEntries = clampedMax
        self.minEntries = max(2, clampedMax / 2)
        self.root = Node(isLeaf: true)
    }

    // MARK: - Insertion

    public func insert(id: ID, rect: Rect2D) {
        if rects[id] != nil {
            _ = remove(id: id)
        }
        let entry = Entry(id: id, rect: rect)
        rects[id] = rect
        count += 1
        if let sibling = insert(entry: entry, into: root) {
            let newRoot = Node(isLeaf: false)
            newRoot.children = [root, sibling]
            root.parent = newRoot
            sibling.parent = newRoot
            recomputeRect(newRoot)
            root = newRoot
        }
    }

    @discardableResult
    private func insert(entry: Entry, into node: Node) -> Node? {
        if node.isLeaf {
            node.entries.append(entry)
            recomputeRect(node)
            if node.entries.count > maxEntries {
                return splitNode(node)
            }
            return nil
        }

        let child = chooseChild(for: entry.rect, in: node)
        if let sibling = insert(entry: entry, into: child) {
            sibling.parent = node
            node.children.append(sibling)
        }
        recomputeRect(node)
        if node.children.count > maxEntries {
            return splitNode(node)
        }
        return nil
    }

    private func chooseChild(for rect: Rect2D, in node: Node) -> Node {
        var best = node.children[0]
        var bestEnlargement = enlargement(best.rect, rect)
        var bestArea = best.rect.area
        for child in node.children.dropFirst() {
            let childEnlargement = enlargement(child.rect, rect)
            let childArea = child.rect.area
            if childEnlargement < bestEnlargement - 1e-12
                || (abs(childEnlargement - bestEnlargement) <= 1e-12 && childArea < bestArea)
            {
                best = child
                bestEnlargement = childEnlargement
                bestArea = childArea
            }
        }
        return best
    }

    /// Partitions an overflowing node into itself and a new sibling using
    /// Guttman's quadratic split. Caller attaches the returned sibling.
    private func splitNode(_ node: Node) -> Node {
        let sibling: Node
        if node.isLeaf {
            let (firstGroup, secondGroup) = quadraticPartition(node.entries) { $0.rect }
            node.entries = firstGroup
            sibling = Node(isLeaf: true)
            sibling.entries = secondGroup
        } else {
            let (firstGroup, secondGroup) = quadraticPartition(node.children) { $0.rect }
            node.children = firstGroup
            for child in firstGroup { child.parent = node }
            sibling = Node(isLeaf: false)
            sibling.children = secondGroup
            for child in secondGroup { child.parent = sibling }
        }
        recomputeRect(node)
        recomputeRect(sibling)
        return sibling
    }

    private func quadraticPartition<T>(_ items: [T], rect: (T) -> Rect2D) -> ([T], [T]) {
        precondition(items.count >= 2)
        var seedA = 0
        var seedB = 1
        var maxWaste = -Double.infinity

        for i in 0..<items.count {
            let rectI = rect(items[i])
            for j in (i + 1)..<items.count {
                let rectJ = rect(items[j])
                let waste = rectI.union(rectJ).area - rectI.area - rectJ.area
                if waste > maxWaste {
                    maxWaste = waste
                    seedA = i
                    seedB = j
                }
            }
        }

        var groupA: [T] = [items[seedA]]
        var groupB: [T] = [items[seedB]]
        var rectA = rect(items[seedA])
        var rectB = rect(items[seedB])

        var remaining: [Int] = []
        remaining.reserveCapacity(items.count - 2)
        for index in 0..<items.count where index != seedA && index != seedB {
            remaining.append(index)
        }

        while !remaining.isEmpty {
            if groupA.count + remaining.count == minEntries {
                for index in remaining {
                    let itemRect = rect(items[index])
                    groupA.append(items[index])
                    rectA = rectA.union(itemRect)
                }
                remaining.removeAll(keepingCapacity: true)
                break
            }
            if groupB.count + remaining.count == minEntries {
                for index in remaining {
                    let itemRect = rect(items[index])
                    groupB.append(items[index])
                    rectB = rectB.union(itemRect)
                }
                remaining.removeAll(keepingCapacity: true)
                break
            }

            var bestPosition = 0
            var bestDifference = -Double.infinity
            for (position, index) in remaining.enumerated() {
                let itemRect = rect(items[index])
                let eA = enlargement(rectA, itemRect)
                let eB = enlargement(rectB, itemRect)
                let difference = abs(eA - eB)
                if difference > bestDifference {
                    bestDifference = difference
                    bestPosition = position
                }
            }

            let chosenIndex = remaining.remove(at: bestPosition)
            let itemRect = rect(items[chosenIndex])
            let eA = enlargement(rectA, itemRect)
            let eB = enlargement(rectB, itemRect)
            let goesToA: Bool
            if eA < eB {
                goesToA = true
            } else if eB < eA {
                goesToA = false
            } else {
                goesToA = rectA.area <= rectB.area
            }
            if goesToA {
                groupA.append(items[chosenIndex])
                rectA = rectA.union(itemRect)
            } else {
                groupB.append(items[chosenIndex])
                rectB = rectB.union(itemRect)
            }
        }

        return (groupA, groupB)
    }

    // MARK: - Removal & update

    @discardableResult
    public func remove(id: ID) -> Bool {
        guard let rect = rects[id], let leaf = findLeaf(containing: id, rect: rect) else {
            return false
        }
        guard let entryIndex = leaf.entries.firstIndex(where: { $0.id == id }) else {
            return false
        }

        leaf.entries.remove(at: entryIndex)
        rects.removeValue(forKey: id)
        count -= 1

        var currentNode: Node? = leaf
        if leaf.entries.isEmpty {
            while let node = currentNode, let parent = node.parent {
                parent.children.removeAll { $0 === node }
                currentNode = parent
                if !parent.children.isEmpty { break }
            }
        }

        var ancestor = currentNode
        while let node = ancestor {
            if node.isLeaf {
                if node.entries.isEmpty {
                    node.rect = .zero
                } else {
                    recomputeRect(node)
                }
            } else {
                if node.children.isEmpty {
                    node.rect = .zero
                } else {
                    recomputeRect(node)
                }
            }
            ancestor = node.parent
        }

        // Collapse single-child internal roots.
        while !root.isLeaf && root.children.count == 1 {
            let child = root.children[0]
            child.parent = nil
            root = child
        }
        if root.isLeaf && root.entries.isEmpty {
            root.rect = .zero
        }
        return true
    }

    @discardableResult
    public func update(id: ID, rect: Rect2D) -> Bool {
        guard let existing = rects[id] else { return false }
        if existing == rect { return true }
        _ = remove(id: id)
        insert(id: id, rect: rect)
        return true
    }

    public func removeAll() {
        root = Node(isLeaf: true)
        rects.removeAll(keepingCapacity: false)
        count = 0
    }

    private func findLeaf(containing id: ID, rect: Rect2D) -> Node? {
        var stack: [Node] = [root]
        while let node = stack.popLast() {
            if node.isLeaf {
                if node.entries.contains(where: { $0.id == id }) {
                    return node
                }
            } else {
                for child in node.children where child.rect.intersects(rect) {
                    stack.append(child)
                }
            }
        }
        return nil
    }

    // MARK: - Queries

    /// Returns identifiers of all entries whose rectangles intersect `rect`.
    public func query(rect: Rect2D) -> [ID] {
        guard count > 0 else { return [] }
        var results: [ID] = []
        var stack: [Node] = [root]
        while let node = stack.popLast() {
            if node.isLeaf {
                for entry in node.entries where entry.rect.intersects(rect) {
                    results.append(entry.id)
                }
            } else {
                for child in node.children where child.rect.intersects(rect) {
                    stack.append(child)
                }
            }
        }
        return results
    }

    /// Returns identifiers of all entries whose rectangles come within `tolerance`
    /// of `point` (i.e. intersect a square of half-size `tolerance`).
    public func query(point: Point2D, tolerance: Double = 0) -> [ID] {
        let t = max(0, tolerance)
        let rect = Rect2D(x: point.x - t, y: point.y - t, width: t * 2, height: t * 2)
        return query(rect: rect)
    }

    public func rect(for id: ID) -> Rect2D? {
        rects[id]
    }

    public func contains(id: ID) -> Bool {
        rects[id] != nil
    }

    // MARK: - Bounds helpers

    private func enlargement(_ a: Rect2D, _ b: Rect2D) -> Double {
        a.union(b).area - a.area
    }

    private func recomputeRect(_ node: Node) {
        if node.isLeaf {
            guard let first = node.entries.first else {
                node.rect = .zero
                return
            }
            var rect = first.rect
            for entry in node.entries.dropFirst() {
                rect = rect.union(entry.rect)
            }
            node.rect = rect
        } else {
            guard let first = node.children.first else {
                node.rect = .zero
                return
            }
            var rect = first.rect
            for child in node.children.dropFirst() {
                rect = rect.union(child.rect)
            }
            node.rect = rect
        }
    }
}
