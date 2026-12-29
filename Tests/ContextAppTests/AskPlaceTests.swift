import AppKit
@testable import ContextApp
import CoreGraphics
import Foundation
import Testing

/// Where the card of an ask stands, as plain arithmetic: no window, no board.
@Suite struct AskPlaceTests {
    static let card = CGSize(width: 460, height: 196)
    /// The header's tiles, and the bar 24 above the foot.
    static let head: CGFloat = 52, foot: CGFloat = 70

    static func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect { CGRect(x: x, y: y, width: width, height: height) }

    func choose(_ window: CGSize, _ loop: CGRect, circled: [CGRect] = [], others: [CGRect] = [], card: CGSize = card) -> AskPlace {
        AskPlace.choose(card: card, loop: loop, circled: circled, others: others,
                        room: AskPlace.room(in: window, for: card, head: Self.head, foot: Self.foot), whole: AskPlace.whole(window))
    }

    /// Whether a card of this size has a place in `room` clear of `loop`,
    /// looked for with no regard to how `AskPlace` does it.
    static func hasPlace(_ card: CGSize, off loop: CGRect, in room: CGRect) -> Bool {
        guard card.width <= room.width, card.height <= room.height else { return false }
        return room.maxY - loop.maxY >= card.height || loop.minY - room.minY >= card.height
            || room.maxX - loop.maxX >= card.width || loop.minX - room.minX >= card.width
    }

    /// Below the tiles and above the bar.
    static func between(_ window: CGSize) -> CGRect { rect(8, head + 8, window.width - 16, window.height - 82 - head - 8) }

    /// The numbers of board 15: the circle, the two shapes in it, and the boxes,
    /// the words and the line round it.
    @Test func itStandsWhereTheBoardHasIt() {
        let place = choose(
            CGSize(width: 1180, height: 760), Self.rect(408, 134, 620, 264),
            circled: [Self.rect(450, 179, 211, 97), Self.rect(790, 241, 199, 118)],
            others: [Self.rect(130, 250, 191, 92), Self.rect(450, 389, 211, 97), Self.rect(799, 460, 191, 88), Self.rect(690, 556, 260, 29), Self.rect(689, 590, 297, 9)])
        #expect(place == AskPlace(side: .below, card: Self.rect(690, 410, 460, 196)))
    }

    @Test func withRoomItsLeftEdgeIsTheMiddleOfTheCircle() {
        let place = choose(CGSize(width: 1180, height: 760), Self.rect(200, 100, 200, 120))
        #expect(place == AskPlace(side: .below, card: Self.rect(300, 232, 460, 196)))
        // Something that lies there anyway moves nothing.
        let same = choose(CGSize(width: 1180, height: 760), Self.rect(200, 100, 200, 120), others: [Self.rect(500, 260, 60, 40), Self.rect(20, 260, 150, 90)])
        #expect(same == place)
    }

    @Test func itMovesAlongToCoverTheLeast() {
        let window = CGSize(width: 1180, height: 760), loop = Self.rect(300, 100, 400, 120)
        // The middle is at 500, so it would cover this one, up to 960.
        let right = Self.rect(850, 260, 100, 100)
        let place = choose(window, loop, others: [right])
        #expect(place.side == .below && place.card.maxX <= right.minX && place.card.maxX > right.minX - 9)
        // Not past the circle's left edge.
        let wide = choose(window, loop, others: [Self.rect(700, 260, 300, 100)])
        #expect(wide.card.minX >= loop.minX && wide.card.minX <= loop.midX)
        // A sliver isn't worth going far for.
        #expect(choose(window, loop, others: [Self.rect(955, 260, 100, 4)]).card.minX == loop.midX)
    }

    @Test func withoutRoomBelowItStandsAboveThenBeside() {
        let window = CGSize(width: 1180, height: 760)
        let above = choose(window, Self.rect(300, 420, 300, 160))
        #expect(above == AskPlace(side: .above, card: Self.rect(450, 212, 460, 196)))
        let right = choose(window, Self.rect(100, 200, 300, 400))
        #expect(right == AskPlace(side: .right, card: Self.rect(412, 200, 460, 196)))
        let left = choose(window, Self.rect(700, 200, 300, 450))
        #expect(left.side == .left && left.card.maxX == 688)
        // Round everything: nowhere is clear, and it stands at the foot, above the bar.
        let over = choose(window, Self.rect(4, 4, 1172, 752))
        #expect(over.side == .over && over.card.maxY == 760 - 70 - 12)
    }

    @Test func itKeepsOffACircledShapeThatReachesOut() {
        let window = CGSize(width: 1180, height: 760), loop = Self.rect(300, 100, 300, 120)
        #expect(choose(window, loop, circled: [Self.rect(320, 180, 200, 90)]).card.minY == CGFloat(282))
        // The big box it was drawn in is not in the way.
        #expect(choose(window, loop, circled: [Self.rect(100, 80, 900, 500)]).card.minY == CGFloat(232))
    }

    /// Circles of every size at every edge and past it, in every window the
    /// Library can have.
    @Test func itIsAlwaysInTheWindowAndOffTheCircle() {
        for window in [CGSize(width: 520, height: 360), CGSize(width: 640, height: 480), CGSize(width: 820, height: 560), CGSize(width: 1180, height: 760), CGSize(width: 1800, height: 1100)] {
            for size in [CGSize(width: 40, height: 30), CGSize(width: 220, height: 140), CGSize(width: 480, height: 300)] {
                for x in [-20, 0, (window.width - size.width) / 2, window.width - size.width, window.width - size.width + 20] {
                    for y in [-20, 0, (window.height - size.height) / 2, window.height - size.height, window.height - size.height + 20] {
                        for height: CGFloat in [196, 300, 520] {
                            let loop = CGRect(origin: CGPoint(x: x, y: y), size: size), card = CGSize(width: 460, height: min(height, window.height - 16))
                            let place = choose(window, loop, others: [Self.rect(200, 200, 90, 90)], card: card)
                            let what = Comment(rawValue: "\(window) \(loop) \(height) \(place)")
                            #expect(place.card.minX >= 8 && place.card.maxX <= window.width - 8, what)
                            #expect(place.card.minY >= 8 && place.card.maxY <= window.height - 8, what)
                            // Over the bar only when there is nowhere above it, or it would be over the circle.
                            if place.card.maxY > window.height - 82, card.height <= window.height - 82 - 8 {
                                #expect(!Self.hasPlace(card, off: loop.insetBy(dx: -12, dy: -12), in: Self.between(window)), what)
                            }
                            // Over the circle only when all of the window has no other place.
                            if place.side == .over { #expect(!Self.hasPlace(card, off: loop, in: AskPlace.whole(window)), what) } else {
                                #expect(!place.card.intersects(loop), what)
                            }
                        }
                    }
                }
            }
        }
    }

    /// One box circled in a small window, as it was found: the card stood on
    /// it, though the bar or the tiles were all there was in the way.
    @Test func overTheBarOrTheTilesIsBetterThanOverTheCircle() {
        let window = CGSize(width: 640, height: 480), loops = stride(from: 82, through: 272, by: 10).map { Self.rect(242, $0, 166, 86) }
        #expect(choose(window, loops[4]) == AskPlace(side: .below, card: Self.rect(150, 220, 460, 196)))
        for loop in loops {
            let place = choose(window, loop), covered = place.card.intersection(loop)
            #expect((place.side == .over) == !Self.hasPlace(Self.card, off: loop, in: AskPlace.whole(window)), "\(loop) \(place)")
            // Two of these leave no place, by a hair. That is all that is covered.
            #expect(covered.isNull || covered.height <= 2.01, "\(loop) \(place)")
        }
        #expect(loops.count { choose(window, $0).side == .over } == 2)
        // Clear with less than the usual gap is still clear.
        let close = choose(window, Self.rect(242, 180, 166, 90))
        #expect(close == AskPlace(side: .below, card: Self.rect(150, 276, 460, 196)))
        // And under the tiles when there is less room at the foot.
        let under = choose(window, Self.rect(242, 220, 166, 86))
        #expect(under == AskPlace(side: .above, card: Self.rect(150, 12, 460, 196)))
        // A circle past the window's edge is in nobody's way.
        #expect(choose(window, Self.rect(-400, 20, 200, 440)).side != .over)
    }

    /// An answer makes it higher: over the bar at the same place, then to a
    /// side that is clear, and on the circle only when there is none.
    @Test func aCardMadeHigherKeepsOffTheCircleToo() throws {
        let window = CGSize(width: 1180, height: 760), loop = Self.rect(408, 134, 620, 264), whole = AskPlace.whole(window)
        var place = choose(window, loop)
        for height in stride(from: CGFloat(196), through: 744, by: 4) {
            let size = CGSize(width: 460, height: height), room = AskPlace.room(in: window, for: size, head: Self.head, foot: Self.foot)
            place = place.resized(to: size, room: room, whole: whole) ?? choose(window, loop, card: size)
            let what = Comment(rawValue: "\(height) \(place)")
            #expect(whole.contains(place.card), what)
            #expect((place.side == .over) == !Self.hasPlace(size, off: loop, in: whole), what)
            #expect(place.side == .over || !place.card.intersects(loop), what)
            if height <= 342 { #expect(place.card.origin == CGPoint(x: 690, y: 410), what) }
        }
    }

    // MARK: - The rooms in the card

    /// The card's height with these rooms, for an answer that would like all it can get.
    private func height(_ rooms: AskRooms, part: CGFloat, field: CGFloat, hasReply: Bool, isDrawn: Bool) -> CGFloat {
        let partRoom = rooms.showsPart ? AskRooms.overPart + part + (hasReply ? AskRooms.partLine : 0) : 0
        return AskRooms.frame + partRoom + min(field, rooms.field) + (hasReply ? AskRooms.reply + rooms.answer + (isDrawn ? AskRooms.drawn : 0) : 0)
    }

    @Test func theCardFitsInEveryWindow() {
        #expect(height(AskRooms(), part: 46, field: 26, hasReply: false, isDrawn: false) == 196, "the card of the board")
        for window in stride(from: CGFloat(320), through: 1100, by: 5) {
            for part: CGFloat in [46, 66, 106, 126] {
                for lines in 1...5 {
                    for (hasReply, isDrawn) in [(false, false), (true, false), (true, true)] {
                        let field = CGFloat(lines) * AskRooms.line
                        let rooms = AskRooms.fitted(in: window - 16, part: part, field: field, hasReply: hasReply, isDrawn: isDrawn)
                        let what = Comment(rawValue: "\(window) \(part) \(lines) \(hasReply) \(isDrawn) \(rooms)")
                        #expect(height(rooms, part: part, field: field, hasReply: hasReply, isDrawn: isDrawn) <= window - 16, what)
                        #expect(rooms.field >= AskRooms.line && rooms.answer >= AskRooms.line, what)
                        #expect(hasReply || rooms.showsPart, "it is seen before it is sent. \(what)")
                        // A usual window gives everything its room.
                        if window >= 760 { #expect(rooms == AskRooms(), what) }
                    }
                }
            }
        }
        // What gives way first: the answer, then the picture, then the question.
        #expect(AskRooms.fitted(in: 504, part: 46, field: 130, hasReply: true) == AskRooms(field: 130, answer: 99, showsPart: true))
        #expect(AskRooms.fitted(in: 404, part: 46, field: 130, hasReply: true) == AskRooms(field: 130, answer: 77, showsPart: false))
        #expect(AskRooms.fitted(in: 344, part: 46, field: 130, hasReply: true) == AskRooms(field: 52, answer: 95, showsPart: false))
    }

    @Test func aCardThatGrowsStaysWhereItIsWhileThereIsRoom() throws {
        let window = CGSize(width: 1180, height: 760), taller = CGSize(width: 460, height: 400)
        let room = AskPlace.room(in: window, for: taller, head: Self.head, foot: Self.foot)
        let below = choose(window, Self.rect(200, 100, 200, 120))
        #expect(below.resized(to: taller, room: room) == AskPlace(side: .below, card: Self.rect(300, 232, 460, 400)))
        #expect(below.resized(to: CGSize(width: 460, height: 460), room: room) == nil)
        let above = AskPlace(side: .above, card: Self.rect(450, 412, 460, 196))
        #expect(above.resized(to: taller, room: room) == AskPlace(side: .above, card: Self.rect(450, 208, 460, 400)))
        let beside = AskPlace(side: .right, card: Self.rect(450, 412, 460, 196))
        #expect(beside.resized(to: taller, room: room) == AskPlace(side: .right, card: Self.rect(450, 278, 460, 400)))
    }

    /// The caret is as high as the words and two points wide, in a line of 26.
    @MainActor @Test func theCaretIsTheOneOfTheBoard() {
        #expect(PromptTextView.caret(in: Self.rect(40, 0, 1, 26)) == Self.rect(40, 6, 2, 20))
        #expect(PromptTextView.caret(in: Self.rect(0, 26, 1, 14)) == Self.rect(0, 26, 2, 14))
        // All of it is drawn and taken away again, though AppKit asks for one point.
        for x: CGFloat in [0, 20.5, 60.15] {
            let line = Self.rect(x, 0.01, 1, 25.98), drawn = PromptTextView.withCaret(line)
            #expect(drawn.minX <= x && drawn.maxX >= PromptTextView.caret(in: line).maxX, "\(drawn)")
        }
        for same in [Self.rect(0, 0, 260, 26), .zero, .infinite] { #expect(PromptTextView.withCaret(same) == same) }
        let asked = #selector(NSTextView.setNeedsDisplay(_:avoidAdditionalLayout:))
        #expect(PromptTextView.instanceMethod(for: asked) != NSTextView.instanceMethod(for: asked), "it is where AppKit asks")
        #expect(AskBarModel().field.insertionPointColor == ContextTheme.color(.accent))
    }
}
