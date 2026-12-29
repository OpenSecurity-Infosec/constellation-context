import CoreGraphics

/// Where the card of an ask stands: under the circle and to the right of it,
/// its left edge at the circle's middle, clear of what was circled. Pure
/// arithmetic, in points from the top left of what it stands on.
struct AskPlace: Equatable {
    enum Side: Equatable { case below, above, right, left, over }

    var side: Side
    var card: CGRect

    /// Between the circle and the card, and between the card and the bar.
    static let gap: CGFloat = 12
    /// To the window's sides. Less in a window with no room for it.
    static let margin: CGFloat = 30
    static let leastMargin: CGFloat = 8
    /// How far the card is moved along to uncover something: a point further
    /// away from the middle has to uncover this many square points.
    private static let pull: CGFloat = 8

    /// The part of the window a card may stand in: below the header's tiles and
    /// above the bar. A card too tall for that goes over them, not out of the
    /// window. `head` and `foot` are what those two take.
    static func room(in size: CGSize, for card: CGSize, head: CGFloat, foot: CGFloat) -> CGRect {
        let side = max(0, min(margin, (size.width - card.width) / 2))
        var top = head + leastMargin, bottom = size.height - (foot > 0 ? foot + gap : leastMargin)
        if bottom - top < card.height { top = max(leastMargin, bottom - card.height) }
        if bottom - top < card.height { bottom = min(size.height - leastMargin, top + card.height) }
        return CGRect(x: side, y: top, width: max(size.width - 2 * side, 0), height: max(bottom - top, 0))
    }

    /// Below the circle; above it when there is no room below; else beside it.
    /// Under a circle as big as the window there is no such place, and the card
    /// stands at the foot. Below and above it moves along, no further than to
    /// the circle's left edge, to where it covers the least of the others.
    static func choose(card: CGSize, loop: CGRect, circled: [CGRect] = [], others: [CGRect] = [], room: CGRect) -> AskPlace {
        // A circled shape can reach out of the circle. One that is bigger than
        // the circle is the ground it was drawn on, not in the way.
        let held = circled.filter { $0.width <= loop.width && $0.height <= loop.height }.reduce(loop) { $0.union($1) }
        for (around, sides) in [(held, [Side.below, .above, .right, .left]), (loop, [.below, .above])] {
            for side in sides {
                if let place = stand(side, of: around, card: card, loop: loop, others: others, room: room) { return place }
            }
        }
        let top = max(room.minY, room.maxY - card.height)
        return AskPlace(side: .over, card: CGRect(origin: CGPoint(x: slid(card, top: top, loop: loop, others: others + circled, room: room), y: top), size: card))
    }

    /// The same place with a card that has grown or shrunk, so that it doesn't
    /// jump while an answer comes. Nil when it no longer fits there.
    func resized(to size: CGSize, room: CGRect) -> AskPlace? {
        var next = CGRect(origin: card.origin, size: size)
        switch side {
        case .below: break
        case .above: next.origin.y = card.maxY - size.height
        case .right, .left: next.origin.y = min(card.minY, room.maxY - size.height)
        case .over: return nil
        }
        return Self.fits(next, room) ? AskPlace(side: side, card: next) : nil
    }

    private static func stand(_ side: Side, of around: CGRect, card: CGSize, loop: CGRect, others: [CGRect], room: CGRect) -> AskPlace? {
        var at = CGRect(origin: .zero, size: card)
        switch side {
        case .below:
            at.origin.y = max(around.maxY + gap, room.minY)
            guard at.maxY <= room.maxY else { return nil }
        case .above:
            at.origin.y = min(around.minY - gap, room.maxY) - card.height
            guard at.minY >= room.minY else { return nil }
        case .right, .left:
            at.origin.x = side == .right ? around.maxX + gap : around.minX - gap - card.width
            at.origin.y = max(room.minY, min(around.minY, room.maxY - card.height))
            return fits(at, room) ? AskPlace(side: side, card: at) : nil
        case .over: return nil
        }
        at.origin.x = slid(card, top: at.minY, loop: loop, others: others, room: room)
        return AskPlace(side: side, card: at)
    }

    /// The left edge: the middle of the circle, or as near to it as uncovers
    /// what can be uncovered.
    private static func slid(_ card: CGSize, top: CGFloat, loop: CGRect, others: [CGRect], room: CGRect) -> CGFloat {
        let last = max(room.minX, room.maxX - card.width)
        let middle = min(max(loop.midX, room.minX), last), least = min(max(loop.minX, room.minX), last)
        let near = others.filter { $0.maxY > top && $0.minY < top + card.height && $0.maxX > least && $0.minX < middle + card.width }
        func cost(_ x: CGFloat) -> CGFloat {
            let at = CGRect(x: x, y: top, width: card.width, height: card.height)
            return near.reduce((middle - x) * pull) { sum, other in
                let hit = other.intersection(at)
                return hit.isNull ? sum : sum + hit.width * hit.height
            }
        }
        var best = (x: middle, cost: cost(middle)), x = middle
        while !near.isEmpty, x > least {
            x = max(least, x - 8)
            let next = cost(x)
            if next < best.cost { best = (x, next) }
        }
        return best.x
    }

    private static func fits(_ card: CGRect, _ room: CGRect) -> Bool {
        card.minX >= room.minX && card.maxX <= room.maxX && card.minY >= room.minY && card.maxY <= room.maxY
    }
}
