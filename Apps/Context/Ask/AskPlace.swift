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
    /// What adding and taking away can be out by.
    private static let slack: CGFloat = 0.01

    /// The part of the window a card stands in when it can: below the header's
    /// tiles and above the bar. A card too tall for that goes over them, not out
    /// of the window. `head` and `foot` are what those two take.
    static func room(in size: CGSize, for card: CGSize, head: CGFloat, foot: CGFloat) -> CGRect {
        let side = max(0, min(margin, (size.width - card.width) / 2))
        var top = head + leastMargin, bottom = size.height - (foot > 0 ? foot + gap : leastMargin)
        if bottom - top < card.height { top = max(leastMargin, bottom - card.height) }
        if bottom - top < card.height { bottom = min(size.height - leastMargin, top + card.height) }
        return CGRect(x: side, y: top, width: max(size.width - 2 * side, 0), height: max(bottom - top, 0))
    }

    /// All of the window, the tiles and the bar too: over those is better than
    /// over the circle.
    static func whole(_ size: CGSize) -> CGRect {
        CGRect(x: leastMargin, y: leastMargin, width: max(size.width - 2 * leastMargin, 0), height: max(size.height - 2 * leastMargin, 0))
    }

    /// Below the circle; above it when there is no room below; else beside it.
    /// Without such a place in `room` the same sides are tried in all of the
    /// window, there also with less than the usual gap. Only when the circle
    /// leaves no place at all does the card stand over it, and then over as
    /// little of it as it can. Below and above it moves along, no further than
    /// to the circle's left edge, to where it covers the least of the others.
    static func choose(card: CGSize, loop: CGRect, circled: [CGRect] = [], others: [CGRect] = [], room: CGRect, whole: CGRect) -> AskPlace {
        // A circled shape can reach out of the circle. One that is bigger than
        // the circle is the ground it was drawn on, not in the way.
        let held = circled.filter { $0.width <= loop.width && $0.height <= loop.height }.reduce(loop) { $0.union($1) }
        // Below and above it stays as far from the window's sides as ever.
        let high = CGRect(x: room.minX, y: whole.minY, width: room.width, height: whole.height)
        for around in [held, loop] {
            for (upright, beside, least) in [(room, Self.wide(room, whole), gap), (high, whole, 0)] {
                for side in [Side.below, .above, .right, .left] {
                    let within = side == .below || side == .above ? upright : beside
                    if let place = stand(side, of: around, card: card, loop: loop, others: others, room: within, least: least) { return place }
                }
            }
        }
        // At the foot, above the bar; at another edge of the window when more of
        // the circle can be seen then.
        func covers(_ at: CGPoint) -> CGFloat {
            let hit = CGRect(origin: at, size: card).intersection(loop)
            return hit.isNull ? 0 : hit.width * hit.height
        }
        func spot(_ top: CGFloat, _ x: CGFloat? = nil) -> CGPoint {
            let top = max(top, whole.minY)
            return CGPoint(x: x ?? slid(card, top: top, loop: loop, others: others + circled, room: room), y: top)
        }
        var best = spot(room.maxY - card.height)
        for top in [whole.maxY - card.height, whole.minY] {
            for x in [nil, room.maxX - card.width, room.minX] {
                let next = spot(top, x)
                if covers(next) < covers(best) - 1 { best = next }
            }
        }
        return AskPlace(side: .over, card: CGRect(origin: best, size: card))
    }

    /// Beside the circle there is no other way to go, so there the card may
    /// stand nearer to the window's sides.
    private static func wide(_ room: CGRect, _ whole: CGRect) -> CGRect {
        CGRect(x: whole.minX, y: room.minY, width: whole.width, height: room.height)
    }

    /// `resized` in `room` or, without place there, over the tiles and the bar.
    func resized(to size: CGSize, room: CGRect, whole: CGRect) -> AskPlace? {
        resized(to: size, room: Self.wide(room, whole)) ?? resized(to: size, room: whole)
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

    /// Nil when there is less than `least` between the two on this side.
    private static func stand(_ side: Side, of around: CGRect, card: CGSize, loop: CGRect, others: [CGRect], room: CGRect, least: CGFloat) -> AskPlace? {
        guard card.width <= room.width + slack, card.height <= room.height + slack else { return nil }
        let lastX = max(room.minX, room.maxX - card.width), lastY = max(room.minY, room.maxY - card.height)
        var at = CGRect(origin: .zero, size: card)
        switch side {
        case .below:
            at.origin.y = min(max(around.maxY + gap, room.minY), lastY)
            guard at.minY >= around.maxY + least - slack else { return nil }
        case .above:
            at.origin.y = max(min(around.minY - gap - card.height, lastY), room.minY)
            guard at.maxY <= around.minY - least + slack else { return nil }
        case .right:
            at.origin.x = min(max(around.maxX + gap, room.minX), lastX)
            guard at.minX >= around.maxX + least - slack else { return nil }
        case .left:
            at.origin.x = max(min(around.minX - gap - card.width, lastX), room.minX)
            guard at.maxX <= around.minX - least + slack else { return nil }
        case .over: return nil
        }
        switch side {
        case .right, .left: at.origin.y = max(room.minY, min(around.minY, lastY))
        default: at.origin.x = slid(card, top: at.minY, loop: loop, others: others, room: room)
        }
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
        card.minX >= room.minX - slack && card.maxX <= room.maxX + slack && card.minY >= room.minY - slack && card.maxY <= room.maxY + slack
    }
}
