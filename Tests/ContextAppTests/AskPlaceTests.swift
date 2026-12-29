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
                        room: AskPlace.room(in: window, for: card, head: Self.head, foot: Self.foot))
    }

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
                            // Only a card too tall for the rest of the window goes over the bar.
                            if card.height <= window.height - 82 - 8 { #expect(place.card.maxY <= window.height - 82, what) }
                            if place.side == .over { continue }
                            #expect(!place.card.intersects(loop), what)
                        }
                    }
                }
            }
        }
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
        #expect(AskBarModel().field.insertionPointColor == ContextTheme.color(.accent))
    }
}
