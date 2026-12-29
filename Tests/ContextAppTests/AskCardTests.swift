import AppKit
import ContextAI
@testable import ContextApp
import ContextDomain
import ContextVault
import Foundation
import InkCore
import SwiftUI
import Testing

/// The card of a circle-and-ask in small windows: off the circle, in the
/// window, and in nobody's way. In the real Library, on made-up boards.
@MainActor
@Suite(.serialized) struct AskCardTests {
    private let help = AskCircleTests()

    /// A loop round a box in points of the view.
    private func loop(_ box: NSRect, in view: WhiteboardView) throws -> Lasso {
        let from = view.boardPoint(from: box.origin), to = view.boardPoint(from: NSPoint(x: box.maxX, y: box.maxY))
        return try #require(AskCircle.loop(round: Rect2D(x: from.x, y: from.y, width: to.x - from.x, height: to.y - from.y), room: 0))
    }

    private func isInside(_ card: NSRect, _ window: NSSize) -> Bool {
        card.minX >= 7.5 && card.maxX <= window.width - 7.5 && card.minY >= 7.5 && card.maxY <= window.height - 7.5
    }

    /// One box in a small window, circled at every height, and then an answer.
    @Test(arguments: [NSSize(width: 520, height: 360), NSSize(width: 640, height: 480), NSSize(width: 800, height: 560)])
    func theCardCoversTheCircleOnlyWhenTheWindowHasNoOtherPlace(_ size: NSSize) async throws {
        for y in [80, 120, 160, 190, 230, 270] {
            let shapes = [SampleBoards.box("a", 250, y, order: "a1"), SampleBoards.words("b", "Jump box", 275, y + 22, order: "a2")]
            let desk = try help.desk(Data(SampleBoards.json(shapes).utf8))
            defer { desk.end() }
            let view = try await desk.openBoard(AskCircleTests.path)
            try await help.resize(desk, size)
            view.editor.camera = Camera2D()
            let ask = AskCircle(board: try #require(desk.board), environment: help.environment(desk, AskTap(reply: "ANSWER\nOne line.")))
            ask.begin()
            defer { ask.close() }
            ask.circled(try loop(NSRect(x: 242, y: y - 8, width: 166, height: 86), in: view))
            func check(_ when: String) throws {
                let (card, loop, window) = try help.stands(ask, desk)
                let what = Comment(rawValue: "\(when) \(window) \(loop) \(card)")
                #expect(isInside(card, window), what)
                let covers = card.insetBy(dx: 0.5, dy: 0.5).intersects(loop)
                #expect(!covers || !AskPlaceTests.hasPlace(card.size, off: loop, in: AskPlace.whole(window)), what)
            }
            try check("asking")
            help.ask("What?", ask)
            try await help.untilAnswered(ask, desk)
            // It has grown, and stands where it goes with that height.
            try await desk.until("the card with its answer") {
                guard let card = try? help.stands(ask, desk).card, let place = ask.place?.card else { return false }
                return card.height > 250 && abs(card.height - place.height) < 1 && abs(card.minY - place.minY) < 1
            }
            try check("answered")
        }
    }

    /// A long answer, and five lines of a second question under way.
    @Test(arguments: [NSSize(width: 1100, height: 680), NSSize(width: 760, height: 520), NSSize(width: 520, height: 360)])
    func aLongAnswerAndALongSecondQuestionStayInTheWindow(_ size: NSSize) async throws {
        let desk = try help.desk()
        defer { desk.end() }
        let ask = try await help.circled(desk, AskTap(reply: "ANSWER\n" + String(repeating: "The jump box would lose its only way in. ", count: 60)))
        defer { ask.close() }
        try await help.resize(desk, size)
        help.ask("What would break?", ask)
        try await help.untilAnswered(ask, desk)
        /// The card is as high as what is in it, and all of that is in the window.
        func untilInside(_ when: String) async throws {
            func now() throws -> (fits: Bool, card: NSRect, content: CGFloat) {
                let (card, _, window) = try help.stands(ask, desk), content = try #require(ask.host).fittingSize.height - 2 * AskBarView.bleed
                return (isInside(card, window) && abs(card.height - content) < 1, card, content)
            }
            do { try await desk.until(when) { (try? now().fits) ?? false } } catch {
                Issue.record("\(when): \(try now()) \(ask.model.rooms)")
                throw error
            }
        }
        try await untilInside("the answer")
        let whole = ask.model.mostAnswer
        ask.model.field.insertText(String(repeating: "and what about the guest network then? ", count: 9), replacementRange: NSRange(location: 0, length: 0))
        try await desk.until("five lines") { ask.model.fieldHeight == 5 * PromptTextView.lineHeight && (size.height > 600 || ask.model.mostAnswer != whole) }
        try await untilInside("the second question")
        #expect(ask.model.mostAnswer >= 2 * AskRooms.line && ask.model.fieldShown >= 2 * AskRooms.line, "\(ask.model.rooms)")
        // A usual window has room for all of it.
        if size.height > 600 { #expect(ask.model.rooms.showsPart && ask.model.rooms.field == 5 * AskRooms.line) }
        // Drawn on the board: one more line on the card.
        ask.model.isDrawn = true
        ask.reposition()
        try await untilInside("the answer is drawn")
        // And why there is no answer, when that is what came.
        ask.model.stage = .failed(String(repeating: "Something went wrong with that. ", count: 20), needsSettings: true)
        try await untilInside("a failure")
    }

    /// A press beside the card, where only its shadow is.
    @Test func theRoomRoundTheCardLetsClicksThrough() async throws {
        let desk = try help.desk()
        defer { desk.end() }
        let view = try await desk.openBoard(AskCircleTests.path)
        try await help.resize(desk, NSSize(width: 640, height: 480))
        let board = try #require(desk.board?.container)
        let ask = AskCircle(board: try #require(desk.board), environment: help.environment(desk, AskTap(reply: "")))
        ask.begin()
        ask.circled(try loop(NSRect(x: 230, y: 70, width: 180, height: 90), in: view))
        defer { ask.close() }
        let host = try #require(ask.host), overlay = try #require(ask.overlay)
        board.layoutSubtreeIfNeeded()
        let card = host.convert(host.bounds, to: board).insetBy(dx: AskBarView.bleed, dy: AskBarView.bleed)
        func hit(_ point: NSPoint) -> NSView? { board.hitTest(board.convert(point, to: board.superview)) }
        // The board's way up: its foot is at 0.
        let bar = try #require(board.subviews.compactMap { $0 as? WhiteboardBarView }.first)
        try #require(!board.isFlipped && card.minY > bar.frame.maxY && card.minY - AskBarView.bleed < bar.frame.maxY - 6, "the shadow lies over the bar: \(card) \(bar.frame)")
        let button = try #require(bar.toolButtons.dropFirst().first?.button)
        let place = button.convert(button.bounds, to: board)
        for y in [place.minY + 2, place.midY, place.maxY - 2] { #expect(hit(NSPoint(x: place.midX, y: y)) === button, "\(y)") }
        // Beside the card and over it: the loop's own layer, which lets go.
        for point in [NSPoint(x: card.minX - 10, y: card.midY), NSPoint(x: card.maxX + 10, y: card.midY), NSPoint(x: card.midX, y: card.maxY + 10)] {
            #expect(hit(point) === overlay, "\(point)")
        }
        // On the card itself nothing changes.
        for point in [NSPoint(x: card.minX + 12, y: card.midY), NSPoint(x: card.midX, y: card.minY + 4), NSPoint(x: card.midX, y: card.midY)] {
            #expect(hit(point)?.isDescendant(of: host) == true, "\(point)")
        }
    }

    /// A card that reaches up under the window's header can be used there: the
    /// header gives way to it, and is back when it goes.
    @Test func theHeaderGivesWayToACardUnderIt() async throws {
        let desk = try help.desk()
        defer { desk.end() }
        let view = try await desk.openBoard(AskCircleTests.path)
        try await help.resize(desk, NSSize(width: 640, height: 480))
        let content = try #require(desk.window.contentView)
        let ask = AskCircle(board: try #require(desk.board), environment: help.environment(desk, AskTap(reply: "")))
        ask.begin()
        defer { ask.close() }
        // Low in the window, so the card has only the top.
        ask.circled(try loop(NSRect(x: 230, y: 215, width: 180, height: 90), in: view))
        #expect(ask.place?.side == .above && desk.model.file.isUnderCard)
        let host = try #require(ask.host), card = try help.stands(ask, desk).card
        try #require(card.minY < 16)
        /// From the window's top left.
        func isOnTheCard(_ x: CGFloat, _ y: CGFloat) -> Bool {
            let point = NSPoint(x: x, y: content.isFlipped ? y : content.bounds.height - y)
            return content.hitTest(content.convert(point, to: content.superview))?.isDescendant(of: host) == true
        }
        try await desk.until("the question can be clicked") { content.layoutSubtreeIfNeeded(); return isOnTheCard(card.minX + 60, card.minY + 26) }
        ask.close()
        #expect(!desk.model.file.isUnderCard, "and the header is back")
    }

    /// Outside the loop the picture has the page's color as the board shows it,
    /// whatever appearance the app has while it is made.
    @Test(arguments: [(NSAppearance.Name.aqua, NSAppearance.Name.darkAqua), (.darkAqua, .aqua)])
    func roundTheLoopThePictureHasTheColorOfTheBoardsOwnAppearance(_ look: NSAppearance.Name, _ around: NSAppearance.Name) async throws {
        let saved = ContextSettings.shared.colorTheme
        defer { ContextSettings.shared.colorTheme = saved; ContextTheme.themeChanged() }
        ContextSettings.shared.colorTheme = .paper
        ContextTheme.themeChanged()
        let desk = try help.desk()
        defer { desk.end() }
        desk.window.appearance = NSAppearance(named: look)
        let view = try await desk.openBoard(AskCircleTests.path)
        try await desk.until("the look") { view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == look }
        let triangle = try #require(Lasso(points: [LassoPoint(x: 300, y: 100), LassoPoint(x: 900, y: 100), LassoPoint(x: 300, y: 300)]))
        var made: AskRegion?
        try #require(NSAppearance(named: around)).performAsCurrentDrawingAppearance {
            made = MainActor.assumeIsolated { AskRegion.make(lasso: triangle, in: view) }
        }
        let picture = try #require(made?.picture), rep = try help.pixels(picture.data)
        let corner = try help.color(rep, x: rep.pixelsWide - 3, y: rep.pixelsHigh - 3)
        let page = ContextTheme.resolved(.deep, in: .paper, dark: look == .darkAqua)
        #expect(abs(corner.red - page.redComponent) < 0.01 && abs(corner.green - page.greenComponent) < 0.01 && abs(corner.blue - page.blueComponent) < 0.01, "\(corner) \(page)")
    }

    /// Over the bar, under the tiles, and with a long second question, to look
    /// at. No board has these.
    @Test(.enabled(if: boardPicturesEnabled)) func smallWindowsToLookAt() async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"]), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, size, y, asks) in [
            ("card-over-bar", NSSize(width: 640, height: 480), 130, false), ("card-under-tiles", NSSize(width: 640, height: 480), 250, false),
            ("card-second-760", NSSize(width: 760, height: 520), 130, true), ("card-second-520", NSSize(width: 520, height: 360), 130, true),
        ] {
            let shapes = [SampleBoards.box("a", 250, y, order: "a1"), SampleBoards.words("b", "Jump box", 275, y + 22, order: "a2")]
            let desk = try help.desk(Data(SampleBoards.json(shapes).utf8))
            defer { desk.end() }
            let view = try await desk.openBoard(AskCircleTests.path)
            desk.window.makeKeyAndOrderFront(nil)
            desk.model.reveal.pointer(CGPoint(x: size.width / 2, y: 10), hasNote: true)
            try await help.resize(desk, size)
            view.editor.camera = Camera2D()
            let ask = AskCircle(board: try #require(desk.board), environment: help.environment(desk, AskTap(reply: "ANSWER\n" + String(repeating: "The jump box would lose its only way in. ", count: 30))))
            ask.begin()
            defer { ask.close() }
            let part = try loop(NSRect(x: 242, y: y - 8, width: 166, height: 86), in: view)
            ask.overlay?.show(part)
            ask.circled(part)
            if asks {
                help.ask("What would break?", ask)
                try await help.untilAnswered(ask, desk)
            }
            ask.model.field.insertText(asks ? String(repeating: "and what about the guest network then? ", count: 9) : "What would break?", replacementRange: NSRange(location: 0, length: 0))
            try await Task.sleep(for: .seconds(1))
            let png = try #require(try windowPicture(desk.window).representation(using: .png, properties: [:]))
            try png.write(to: folder.appendingPathComponent(name + ".png"))
        }
    }
}
