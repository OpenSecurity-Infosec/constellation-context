import AppKit
import ContextAI
@testable import ContextApp
import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import InkCore
import SwiftUI
import Testing

/// Circle part of a board and ask (board 15), on made-up boards in temp vaults,
/// with a fake model and a private pasteboard. Nothing here touches the real
/// notes, keys, clipboard or model.
@MainActor
@Suite(.serialized) struct AskCircleTests {
    static let token = "ghp_aB3dE5gH7jK9mN1pQ3sT5vW7yZ9bC1eF3hJ5"
    static let path = "Work/Net.excalidraw"
    /// Round the VPN portal and the jump box, and the secret between them.
    static let loop = Lasso(points: [
        LassoPoint(x: 300, y: 100), LassoPoint(x: 900, y: 100), LassoPoint(x: 900, y: 300), LassoPoint(x: 300, y: 300),
    ])

    static func board(secret: String = token, extra: [String] = []) -> Data {
        Data(SampleBoards.json([
            SampleBoards.box("a", 330, 130, order: "a1", colour: "#d0ebff"), SampleBoards.words("b", "VPN portal", 355, 152, order: "a2"),
            SampleBoards.box("c", 620, 130, order: "a3", colour: "#fff3bf"), SampleBoards.words("d", "Jump box", 650, 152, order: "a4"),
            SampleBoards.words("e", secret, 480, 232, order: "a5"),
            SampleBoards.box("f", 480, 480, order: "a6", colour: "#ffdeeb"), SampleBoards.words("g", "Payroll", 520, 502, order: "a7"),
        ] + extra).utf8)
    }

    func desk(_ data: Data = board()) throws -> FileDesk {
        try FileDesk { root in try SampleFiles.write(data, Self.path, in: root) }
    }

    func environment(_ desk: FileDesk, _ tap: AskTap, models: [String] = ["gpt-6.1-terra"], copied: CopyBox? = nil) -> AskEnvironment {
        AskEnvironment(
            workspace: { desk.workspace },
            client: { ModelClient(apiKey: "made-up", transport: tap) },
            models: { models.map { ModelConfig(baseURL: URL(string: "https://example.invalid/v1") ?? URL(fileURLWithPath: "/"), model: $0) } },
            copy: { copied?.texts.append($0) },
            takesHeader: { desk.model.file.isUnderCard = $0 },
            openSettings: { copied?.settingsOpened = true })
    }

    final class CopyBox { var texts: [String] = []; var settingsOpened = false }

    /// An ask, begun and circled round the VPN portal and the jump box.
    func circled(_ desk: FileDesk, _ tap: AskTap, models: [String] = ["gpt-6.1-terra"], copied: CopyBox? = nil, loop: Lasso? = nil) async throws -> AskCircle {
        let view = try await desk.openBoard(Self.path)
        view.send(.key(.zoomFit))
        let board = try #require(desk.board)
        let ask = AskCircle(board: board, environment: environment(desk, tap, models: models, copied: copied))
        ask.begin()
        ask.circled(try #require(loop ?? Self.loop))
        return ask
    }

    func ask(_ question: String, _ ask: AskCircle) {
        ask.model.words = question
        ask.model.field.string = question
        ask.send()
    }

    func untilAnswered(_ ask: AskCircle, _ desk: FileDesk) async throws {
        try await desk.until("an answer") {
            if case .answer(_, streaming: false) = ask.model.stage { return true }
            if case .failed = ask.model.stage { return true }
            return false
        }
    }

    func pixels(_ data: Data) throws -> NSBitmapImageRep { try #require(NSBitmapImageRep(data: data)) }

    /// A pixel's sRGB numbers, as whoever opens the file sees them. `colorAt`
    /// calls them another RGB space, so converting its color shifts them.
    func color(_ rep: NSBitmapImageRep, x: Int, y: Int) throws -> (red: CGFloat, green: CGFloat, blue: CGFloat) {
        let image = try #require(rep.cgImage?.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes { buffer in
            try #require(CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)).draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        try #require(bytes[3] == 255, "nothing was drawn")
        return (CGFloat(bytes[0]) / 255, CGFloat(bytes[1]) / 255, CGFloat(bytes[2]) / 255)
    }

    func body(_ tap: AskTap) -> String { tap.sent.joined() }

    // MARK: - Proof: a secret in the circled region is blacked out, in the picture and in the data

    @Test func aSecretInTheCircleIsBlackedOutInThePictureAndTheData() async throws {
        let tap = AskTap(reply: "ANSWER\nThe jump box would lose the portal.")
        let desk = try desk()
        defer { desk.end() }
        let ask = try await circled(desk, tap)
        defer { ask.close() }
        let region = try #require(ask.region)
        // The data.
        let secretShape = try #require(region.shapes.first { $0.id == "e" })
        #expect(secretShape.text == BlackOut.mark)
        #expect(region.covered == 1)
        #expect(ask.model.told == BlackOut.line(1))
        // The picture: black where the secret is, and past where its box ends, because the words are longer.
        let png = try #require(region.picture)
        let rep = try pixels(png.data)
        let part = region.rect
        func at(_ x: Double, _ y: Double) throws -> (red: CGFloat, green: CGFloat, blue: CGFloat) {
            let px = Int((x - part.minX) / part.width * Double(rep.pixelsWide)), py = Int((y - part.minY) / part.height * Double(rep.pixelsHigh))
            return try color(rep, x: px, y: py)
        }
        for point in [(540.0, 245.0), (480 + 400.0, 245.0)] {
            let color = try at(point.0, point.1)
            #expect(color.red < 0.02 && color.green < 0.02 && color.blue < 0.02, "black at \(point)")
        }
        // The question goes out with neither form of the secret.
        ask.model.words = "What is \(Self.token) for?"
        ask.model.field.string = ask.model.words
        ask.send()
        try await untilAnswered(ask, desk)
        let sent = body(tap).replacingOccurrences(of: "\\/", with: "/")
        #expect(!sent.contains(Self.token))
        #expect(sent.contains("VPN portal") && sent.contains("Jump box") && sent.contains("image_url"))
        // And the picture that went is the painted one.
        let url = try #require(sent.range(of: "data:image/png;base64,"))
        let encoded = sent[url.upperBound...].prefix { $0 != "\"" }
        let went = try #require(Data(base64Encoded: String(encoded)))
        #expect(went == png.data)
    }

    @Test func secretsAreFoundAcrossShapesAndNamedWhole() {
        let ids = AskRegion.secretShapes([("a", "VPN portal"), ("b", "key " + Self.token), ("c", "Jump box")])
        #expect(ids == ["b"])
        // Whatever the scanner finds in one shape alone is found in the set.
        let texts = ["password: hunter2Qz9", "AKIAIOSFODNN7EXAMPLE", "plain words", Self.token]
        let found = AskRegion.secretShapes(texts.enumerated().map { ("s\($0.offset)", $0.element) })
        for (index, text) in texts.enumerated() where BlackOut.cover(text).count > 0 { #expect(found.contains("s\(index)")) }
        #expect(!found.contains("s2"))
    }

    @Test func aPictureOnTheBoardIsPaintedOverAndSaid() async throws {
        let image = ##"{"id":"p","type":"image","x":330,"y":240,"width":100,"height":50,"seed":1,"version":1,"versionNonce":1,"updated":1,"index":"a9","isDeleted":false,"strokeColor":"transparent","backgroundColor":"transparent","fillStyle":"solid","strokeWidth":1,"roughness":0,"opacity":100,"angle":0,"groupIds":[],"boundElements":null,"fileId":"f1","status":"pending","scale":[1,1]}"##
        let desk = try desk(Self.board(extra: [image]))
        defer { desk.end() }
        let tap = AskTap(reply: "ANSWER\nok")
        let ask = try await circled(desk, tap)
        defer { ask.close() }
        let region = try #require(ask.region)
        #expect(region.leftOut == 1)
        #expect(region.notes.contains(AskRegion.leftOutNote))
        #expect(ask.model.told?.contains("picture") == true)
    }

    @Test func outsideTheCircleThePictureIsBlankedToThePageColor() async throws {
        let desk = try desk()
        defer { desk.end() }
        let tap = AskTap(reply: "ANSWER\nok")
        // A triangle whose far corner holds the secret.
        let triangle = try #require(Lasso(points: [LassoPoint(x: 300, y: 100), LassoPoint(x: 900, y: 100), LassoPoint(x: 300, y: 300)]))
        let ask = try await circled(desk, tap, loop: triangle)
        defer { ask.close() }
        let region = try #require(ask.region)
        let rep = try pixels(try #require(region.picture).data)
        let corner = try color(rep, x: rep.pixelsWide - 3, y: rep.pixelsHigh - 3)
        let page = try #require(ContextTheme.color(.deep).usingColorSpace(.sRGB))
        #expect(abs(corner.red - page.redComponent) < 0.01 && abs(corner.green - page.greenComponent) < 0.01 && abs(corner.blue - page.blueComponent) < 0.01, "\(corner) \(page)")
    }

    @Test func aPictureThatCannotBePaintedIsNeverSent() throws {
        let lasso = try #require(Self.loop)
        #expect(AskRegion.paint(Data("not a picture".utf8), part: LassoBox(minX: 300, minY: 100, maxX: 900, maxY: 300), lasso: lasso, black: [], outside: .white) == nil)
    }

    // MARK: - Proof: a private board refuses

    @Test func aPrivateWordInTheCircleSendsNothing() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk(Self.board(secret: "#private payroll run"))
        defer { desk.end() }
        let ask = try await circled(desk, tap)
        defer { ask.close() }
        self.ask("what is here?", ask)
        try await untilAnswered(ask, desk)
        guard case .failed(let sentence, _) = ask.model.stage else { Issue.record("a private board must refuse"); return }
        #expect(sentence == AskCircle.privateBoard)
        #expect(tap.sent.isEmpty)
    }

    @Test func aBoardPrivateByWordsOutsideTheCircleRefusesToo() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk(Self.board(extra: [SampleBoards.words("z", "#private clients", 2000, 2000, order: "b1")]))
        defer { desk.end() }
        let ask = try await circled(desk, tap)
        defer { ask.close() }
        self.ask("what is here?", ask)
        try await untilAnswered(ask, desk)
        guard case .failed(let sentence, _) = ask.model.stage else { Issue.record("a private board must refuse"); return }
        #expect(sentence == AskCircle.privateBoard)
        #expect(tap.sent.isEmpty, "the file says it is private, though the circle does not")
    }

    @Test func aBoardMadePrivateWhileItWaitsDropsTheAnswer() async throws {
        let tap = AskTap(reply: "ANSWER\nthe answer")
        let desk = try desk()
        defer { desk.end() }
        let ask = try await circled(desk, tap)
        defer { ask.close() }
        tap.hold()
        self.ask("what is here?", ask)
        try await desk.until("it was sent") { !tap.sent.isEmpty }
        // Another program makes the file private.
        try SampleFiles.write(Self.board(extra: [SampleBoards.words("z", "#private now", 2000, 2000, order: "b1")]), Self.path, in: desk.vault.root)
        tap.release()
        try await untilAnswered(ask, desk)
        guard case .failed(let sentence, _) = ask.model.stage else { Issue.record("the answer must be dropped"); return }
        #expect(sentence == AskCircle.privateBoard)
    }

    // MARK: - Proof: the answer shows before it counts, and Esc leaves the board unchanged

    @Test func theAnswerIsOnlyShownUntilItIsDrawn() async throws {
        let tap = AskTap(reply: "ANSWER\nThe portal would lose its way in.")
        let desk = try desk()
        defer { desk.end() }
        let ask = try await circled(desk, tap)
        defer { ask.close() }
        let view = try #require(desk.boardView)
        let (revision, shapes) = (view.editor.revision, view.editor.visibleElements.count)
        self.ask("What would break?", ask)
        try await untilAnswered(ask, desk)
        #expect(ask.model.stage == .answer("The portal would lose its way in.", streaming: false))
        #expect(view.editor.revision == revision && view.editor.visibleElements.count == shapes, "nothing is on the board yet")
        #expect(ask.model.words.isEmpty)
    }

    @Test func escapeLetsGoOfEverythingAndTheBoardIsAsItWas() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk()
        defer { desk.end() }
        let before = try Data(contentsOf: desk.url(Self.path))
        let ask = try await circled(desk, tap)
        let view = try #require(desk.boardView)
        let (revision, shapes) = (view.editor.revision, view.editor.visibleElements.map(\.id))
        self.ask("What would break?", ask)
        try await untilAnswered(ask, desk)
        let overlay = try #require(ask.overlay), host = try #require(ask.host)
        ask.model.onEscape()
        #expect(!ask.isOpen)
        #expect(overlay.superview == nil && host.superview == nil)
        #expect(view.editor.revision == revision && view.editor.visibleElements.map(\.id) == shapes)
        #expect(!(view.window?.firstResponder is PromptTextView))
        #expect(try Data(contentsOf: desk.url(Self.path)) == before)
    }

    @Test func escapeInTheLassoStageLetsGoToo() async throws {
        let desk = try desk()
        defer { desk.end() }
        let view = try await desk.openBoard(Self.path)
        let ask = AskCircle(board: try #require(desk.board), environment: environment(desk, AskTap(reply: "")))
        ask.begin()
        let overlay = try #require(ask.overlay)
        #expect(view.window?.firstResponder === overlay)
        overlay.keyDown(with: try key(53))
        #expect(!ask.isOpen && overlay.superview == nil)
        #expect(view.window?.firstResponder === view)
    }

    @Test func escapeStopsAnAskThatIsWorkingAndNoAnswerComesLater() async throws {
        let tap = AskTap(reply: "ANSWER\nlate")
        let desk = try desk()
        defer { desk.end() }
        let ask = try await circled(desk, tap)
        defer { ask.close() }
        tap.hold()
        self.ask("What would break?", ask)
        try await desk.until("it was sent") { !tap.sent.isEmpty }
        ask.model.onEscape()
        #expect(ask.model.stage == .asking && ask.isOpen)
        tap.release()
        try await Task.sleep(for: .milliseconds(300))
        #expect(ask.model.stage == .asking, "a stopped ask does not answer")
    }

    // MARK: - Proof: drawing the answer back is one undo

    @Test func drawingTheAnswerBackIsOneUndo() async throws {
        let tap = AskTap(reply: "ANSWER\n**The portal** would lose its way in.\n\n- the jump box is its only path")
        let desk = try desk()
        defer { desk.end() }
        let ask = try await circled(desk, tap)
        defer { ask.close() }
        let view = try #require(desk.boardView)
        let before = view.editor.visibleElements.map(\.id)
        self.ask("What would break?", ask)
        try await untilAnswered(ask, desk)
        #expect(ask.model.canDraw)
        ask.draw()
        #expect(ask.model.isDrawn)
        let after = view.editor.visibleElements
        let added = after.filter { !before.contains($0.id) }
        #expect(added.count == 1)
        let text = try #require(added.first?.asText)
        #expect(text.text.contains("The portal would lose") && !text.text.contains("*"))
        // Below the circled part, not on top of it.
        let region = try #require(ask.region)
        #expect(text.y > region.rect.maxY)
        // Once is once.
        ask.draw()
        #expect(view.editor.visibleElements.count == before.count + 1)
        // One Undo takes all of it back.
        view.send(.key(.undo))
        #expect(view.editor.visibleElements.map(\.id) == before)
    }

    @Test func aBoardThatCanOnlyBeLookedAtOffersNoDrawing() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk()
        defer { desk.end() }
        let view = try await desk.openBoard(Self.path)
        view.isReadOnly = true
        let ask = AskCircle(board: try #require(desk.board), environment: environment(desk, tap))
        ask.begin()
        ask.circled(try #require(Self.loop))
        defer { ask.close() }
        #expect(!ask.model.canDraw)
        #expect(!ask.model.shapeLine.contains("draw back"))
        self.ask("What would break?", ask)
        try await untilAnswered(ask, desk)
        ask.draw()
        #expect(!ask.model.isDrawn)
    }

    // MARK: - The loop

    @Test func theShapeLineSaysWhatIsInTheCircle() async throws {
        let desk = try desk()
        defer { desk.end() }
        let ask = try await circled(desk, AskTap(reply: ""))
        defer { ask.close() }
        let region = try #require(ask.region)
        // The portal box and its words, the jump box and its words, the secret.
        #expect(region.inCircle == 5)
        // For a person: two boxes, and the words that stand by themselves.
        #expect(ask.model.shapeLine == "Plus the 3 shapes in it, so it can draw back")
        #expect(region.shapes.prefix(5).allSatisfy { $0.id != "f" && $0.id != "g" }, "payroll is not in the circle")
    }

    @Test func aCircleRoundNothingHasNoShapes() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk()
        defer { desk.end() }
        let empty = try #require(Lasso(points: [LassoPoint(x: 5000, y: 5000), LassoPoint(x: 5100, y: 5000), LassoPoint(x: 5100, y: 5100)]))
        let ask = try await circled(desk, tap, loop: empty)
        defer { ask.close() }
        // The picture is of empty page, so there is something to look at; no shapes.
        #expect(ask.region?.inCircle == 0)
        #expect(ask.model.shapeLine == "No shapes in it")
    }

    @Test func draggingTheMouseDrawsALoopAndAClickDoesNot() async throws {
        let desk = try desk()
        defer { desk.end() }
        let view = try await desk.openBoard(Self.path)
        view.send(.key(.zoomFit))
        let ask = AskCircle(board: try #require(desk.board), environment: environment(desk, AskTap(reply: "")))
        ask.begin()
        defer { ask.close() }
        let overlay = try #require(ask.overlay)
        // A click: nothing.
        let at = view.viewRect(Rect2D(x: 400, y: 150, width: 0, height: 0)).origin
        overlay.mouseDown(with: try mouse(.leftMouseDown, at, in: view))
        overlay.mouseUp(with: try mouse(.leftMouseUp, at, in: view))
        #expect(ask.region == nil && !overlay.isFinished)
        // A drag round the portal.
        let corners = [(300.0, 100.0), (900.0, 100.0), (900.0, 300.0), (300.0, 300.0)].map { view.viewRect(Rect2D(x: $0.0, y: $0.1, width: 0, height: 0)).origin }
        overlay.mouseDown(with: try mouse(.leftMouseDown, corners[0], in: view))
        for corner in corners.dropFirst() + [corners[0]] { overlay.mouseDragged(with: try mouse(.leftMouseDragged, corner, in: view)) }
        overlay.mouseUp(with: try mouse(.leftMouseUp, corners[0], in: view))
        let region = try #require(ask.region)
        #expect(overlay.isFinished && region.inCircle >= 4)
        #expect(region.shapes.contains { $0.text == "VPN portal" })
        // After the loop is closed a click anywhere else lets go.
        overlay.mouseDown(with: try mouse(.leftMouseDown, at, in: view))
        #expect(!ask.isOpen)
    }

    @Test func withoutAMouseReturnCirclesWhatIsSelectedOrAllThatIsSeen() async throws {
        let desk = try desk()
        defer { desk.end() }
        let view = try await desk.openBoard(Self.path)
        view.send(.key(.zoomFit))
        // Nothing selected: Return circles all that can be seen.
        let first = AskCircle(board: try #require(desk.board), environment: environment(desk, AskTap(reply: "")))
        first.begin()
        let overlay = try #require(first.overlay)
        overlay.keyDown(with: try key(36))
        let seen = try #require(first.region)
        #expect(seen.shapes.contains { $0.id == "g" } && seen.shapes.contains { $0.id == "b" })
        first.close()
        // Something selected: it is circled at once, with no drawing at all.
        view.editor.setSelection(["c"])
        let second = AskCircle(board: try #require(desk.board), environment: environment(desk, AskTap(reply: "")))
        second.begin()
        defer { second.close() }
        let region = try #require(second.region)
        #expect(second.overlay?.isFinished == true)
        #expect(region.shapes.contains { $0.id == "c" })
        #expect(region.inCircle >= 1 && region.inCircle < seen.inCircle)
    }

    @Test func theLoopHasAWordForVoiceOverAndPressDoesTheKeyboardThing() async throws {
        let desk = try desk()
        defer { desk.end() }
        let view = try await desk.openBoard(Self.path)
        view.send(.key(.zoomFit))
        let ask = AskCircle(board: try #require(desk.board), environment: environment(desk, AskTap(reply: "")))
        ask.begin()
        defer { ask.close() }
        let overlay = try #require(ask.overlay)
        #expect(overlay.isAccessibilityElement())
        #expect(overlay.accessibilityLabel() == "Circle part of the board")
        #expect(overlay.accessibilityHelp()?.contains("Return") == true)
        #expect(overlay.accessibilityPerformPress())
        #expect(ask.region != nil)
    }

    // MARK: - Targets and the card

    @Test func tabSwitchesBetweenRouterModelsOnlyWhenThereAreSeveral() async throws {
        let desk = try desk()
        defer { desk.end() }
        let one = try await circled(desk, AskTap(reply: ""))
        #expect(!one.model.canSwitch && !one.switchModel())
        #expect(one.model.modelName == "gpt-6.1-terra")
        one.close()
        let several = try await circled(desk, AskTap(reply: ""), models: ["gpt-6.1-terra", "muse-ember-1.1"])
        defer { several.close() }
        #expect(several.model.canSwitch)
        #expect(several.model.onSwitch())
        #expect(several.model.modelName == "muse-ember-1.1")
        #expect(several.switchModel() && several.model.modelName == "gpt-6.1-terra")
    }

    @Test func theSelectedModelIsTheOneAsked() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk()
        defer { desk.end() }
        let ask = try await circled(desk, tap, models: ["gpt-6.1-terra", "muse-ember-1.1"])
        defer { ask.close() }
        ask.switchModel()
        self.ask("What would break?", ask)
        try await untilAnswered(ask, desk)
        #expect(body(tap).contains("muse-ember-1.1"))
    }

    @Test func aMissingKeyOffersSettings() async throws {
        let desk = try desk()
        defer { desk.end() }
        let box = CopyBox()
        var env = environment(desk, AskTap(reply: ""), copied: box)
        env.client = { ModelClient(apiKey: nil, transport: AskTap(reply: "")) }
        let view = try await desk.openBoard(Self.path)
        view.send(.key(.zoomFit))
        let ask = AskCircle(board: try #require(desk.board), environment: env)
        ask.begin()
        ask.circled(try #require(Self.loop))
        defer { ask.close() }
        self.ask("What would break?", ask)
        try await untilAnswered(ask, desk)
        guard case .failed(_, let needsSettings) = ask.model.stage else { Issue.record("no key must fail"); return }
        #expect(needsSettings)
        ask.model.onSettings()
        #expect(box.settingsOpened)
    }

    @Test func copyPutsTheAnswerOnThePasteboardThatWasGiven() async throws {
        let tap = AskTap(reply: "ANSWER\nThe portal would go.")
        let desk = try desk()
        defer { desk.end() }
        let box = CopyBox()
        let ask = try await circled(desk, tap, copied: box)
        defer { ask.close() }
        ask.copy()
        #expect(box.texts.isEmpty, "nothing to copy before an answer")
        self.ask("What would break?", ask)
        try await untilAnswered(ask, desk)
        ask.model.field.onCopy?()
        #expect(box.texts == ["The portal would go."])
    }

    @Test func aFollowUpCarriesTheEarlierQuestion() async throws {
        let tap = AskTap(reply: "ANSWER\nFirst answer.")
        let desk = try desk()
        defer { desk.end() }
        let ask = try await circled(desk, tap)
        defer { ask.close() }
        self.ask("What would break?", ask)
        try await untilAnswered(ask, desk)
        tap.reply = "ANSWER\nSecond answer."
        self.ask("And after that?", ask)
        try await desk.until("second answer") { ask.model.stage == .answer("Second answer.", streaming: false) }
        let second = try #require(tap.sent.last)
        #expect(second.contains("What would break?") && second.contains("First answer."))
    }

    @Test func theCardIsTheSizeOfTheBoardAndHasItsWordsForVoiceOver() async throws {
        let desk = try desk()
        defer { desk.end() }
        let ask = try await circled(desk, AskTap(reply: ""))
        defer { ask.close() }
        let host = try #require(ask.host)
        host.layoutSubtreeIfNeeded()
        #expect(abs(host.fittingSize.width - (AskBarModel.width + 48)) < 2)
        #expect(host.superview === desk.board?.container)
        #expect(host.window?.firstResponder === ask.model.field, "it opens ready to type")
        // The card stays inside the board's window.
        let frame = host.convert(host.bounds, to: desk.board?.container)
        #expect(frame.minX >= -24 && frame.maxX <= (desk.board?.container.bounds.width ?? 0) + 24)
    }

    // MARK: - The note and the menu

    @Test func inANoteTheSameKeyOpensThePromptBoxOnTheSelection() throws {
        let desk = try Desk("The jump box sits in the DMZ and the VPN portal reaches it.")
        defer { desk.close() }
        let view = try desk.overlayView()
        view.setSelectedRange(NSRange(location: 4, length: 8))
        desk.controller.prompt.close()
        #expect(desk.controller.circleAndAsk() == .note)
        #expect(desk.controller.prompt.phase == .solid)
        #expect(desk.controller.prompt.subjectLine == "2 words selected")
    }

    @Test func theMenuHasOneItemWithTheKeyOfTheSetting() {
        let host = FeatureRegistry.makeHost([AskFeature.self])
        let item = host.windowMenuItems.first { $0.id == AskFeature.menuID }
        #expect(item?.title == "Circle and Ask…" && item?.key == "a")
        #expect(item?.modifiers == [.command, .shift])
        #expect(host.noteMenuItems.isEmpty && host.headerTiles.isEmpty && host.editMenuItems.isEmpty)
    }

    // MARK: - Review fixes: nothing outside the loop goes as data, the switch is reachable, Esc and the board leaving

    /// A triangle round the VPN portal. Its box also holds the spot where "n" is, which the loop does not.
    static let triangle = Lasso(points: [LassoPoint(x: 325, y: 125), LassoPoint(x: 560, y: 125), LassoPoint(x: 325, y: 205)])

    @Test func wordsOfAShapeInTheLoopsBoxButOutsideTheLoopAreNeverSent() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let neighbour = SampleBoards.words("n", "Q3 layoffs: forty percent", 520, 185, order: "a8")
        let desk = try desk(Self.board(extra: [neighbour]))
        defer { desk.end() }
        let ask = try await circled(desk, tap, loop: Self.triangle)
        defer { ask.close() }
        let region = try #require(ask.region)
        #expect(region.shapes.contains { $0.id == "a" } && region.shapes.allSatisfy { $0.id != "n" && $0.text?.contains("layoffs") != true })
        self.ask("What is this?", ask)
        try await untilAnswered(ask, desk)
        #expect(body(tap).contains("VPN portal"))
        #expect(!body(tap).contains("layoffs") && !body(tap).contains("forty"))
    }

    @Test func theLoopRoundASelectionDoesNotTakeInANeighbourBesideIt() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let neighbour = SampleBoards.words("n", "Spare budget", 490, 140, order: "a8")
        let desk = try desk(Self.board(extra: [neighbour]))
        defer { desk.end() }
        let view = try await desk.openBoard(Self.path)
        view.send(.key(.zoomFit))
        view.editor.setSelection(["a"])
        let ask = AskCircle(board: try #require(desk.board), environment: environment(desk, tap))
        ask.begin()
        defer { ask.close() }
        let region = try #require(ask.region)
        #expect(region.shapes.contains { $0.id == "a" } && region.shapes.allSatisfy { $0.id != "n" })
        self.ask("What is this?", ask)
        try await untilAnswered(ask, desk)
        #expect(!body(tap).contains("Spare budget"))
    }

    @Test func theModelsTheWindowOffersAreTheRouterOnesAndTypedModelsStandAlone() async throws {
        let desk = try desk()
        defer { desk.end() }
        // The window's own environment asks the settings, not the one-model default.
        #expect(ContextWindowController(workspace: desk.workspace, live: false).askEnvironment().models() == AskEnvironment.models(settings: ContextSettings.shared))
        let offered = AskEnvironment.models(settings: ContextSettings())
        #expect(offered.count > 1, "tab has something to switch to")
        #expect(offered.first?.model == "claude-opus-5-6" && offered.contains { $0.model == "muse-ember-1.1" })
        #expect(Set(offered.map(\.model)).count == offered.count)
        var typed = ContextSettings()
        typed.aiModel = "my-own-model"
        #expect(AskEnvironment.models(settings: typed).map(\.model) == ["my-own-model"])
        var custom = ContextSettings()
        custom.aiBaseURL = "https://models.example.invalid/v1"
        #expect(AskEnvironment.models(settings: custom).count == 1)
    }

    @Test func switchingModelKeepsTheClientsOwnOutputSettings() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk()
        defer { desk.end() }
        var env = environment(desk, tap, models: ["gpt-6.1-terra", "muse-ember-1.1"])
        env.client = { ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1") ?? URL(fileURLWithPath: "/"), model: "gpt-6.1-terra", outputCapField: .maxTokens), apiKey: "made-up", transport: tap) }
        let view = try await desk.openBoard(Self.path)
        view.send(.key(.zoomFit))
        let ask = AskCircle(board: try #require(desk.board), environment: env)
        ask.begin()
        ask.circled(try #require(Self.loop))
        defer { ask.close() }
        ask.switchModel()
        self.ask("What would break?", ask)
        try await untilAnswered(ask, desk)
        #expect(body(tap).contains("muse-ember-1.1"))
        #expect(body(tap).contains("max_tokens") && !body(tap).contains("max_completion_tokens"))
    }

    @Test func escapeClosesTheCardWhenTheQuestionFieldNoLongerHasTheKeyboard() async throws {
        let desk = try desk()
        defer { desk.end() }
        let ask = try await circled(desk, AskTap(reply: ""))
        let host = try #require(ask.host)
        let window = try #require(host.window)
        #expect(window.makeFirstResponder(host))
        #expect(!(window.firstResponder is PromptTextView))
        host.keyDown(with: try key(53))
        #expect(!ask.isOpen && host.superview == nil)
        let second = try await circled(desk, AskTap(reply: ""))
        let again = try #require(second.host)
        #expect(window.makeFirstResponder(again))
        again.cancelOperation(nil)
        #expect(!second.isOpen)
    }

    @Test func theCardGoesWhenTheBoardLeavesTheWindowAndItsAskStops() async throws {
        let tap = AskTap(reply: "ANSWER\nlate")
        let desk = try desk()
        defer { desk.end() }
        let ask = try await circled(desk, tap)
        let board = try #require(desk.board)
        var closed = 0
        ask.onClose = { closed += 1 }
        self.ask("What would break?", ask)
        board.container.removeFromSuperview()
        try await desk.until("the card to go") { !ask.isOpen }
        #expect(closed == 1)
        #expect(ask.host == nil && ask.overlay == nil)
        #expect(ask.model.stage != .answer("late", streaming: false))
    }

    // MARK: - What a person would count

    /// How many things are in the loop, and how many shapes the model is told of.
    func counted(_ shapes: [String], _ loop: Lasso? = nil) async throws -> (told: Int, sent: Int, line: String) {
        let desk = try desk(Data(SampleBoards.json(shapes).utf8))
        defer { desk.end() }
        let ask = try await circled(desk, AskTap(reply: ""), loop: loop)
        defer { ask.close() }
        let region = try #require(ask.region)
        #expect(ask.part?.inCircle == region.inCircle && region.shapes.count == region.inCircle, "all of it still goes")
        return (region.things, region.inCircle, ask.model.shapeLine)
    }

    static func arrow(_ id: String, _ x: Int, _ y: Int, _ dx: Int, _ dy: Int) -> String {
        ##"{"id":"\##(id)","type":"arrow","x":\##(x),"y":\##(y),"width":\##(abs(dx)),"height":\##(abs(dy)),"points":[[0,0],[\##(dx),\##(dy)]],"startArrowhead":null,"endArrowhead":"arrow","startBinding":null,"endBinding":null,"elbowed":false,"seed":7,"version":3,"versionNonce":5,"updated":1,"index":"b\##(id)","isDeleted":false,"strokeColor":"#1e1e1e","backgroundColor":"transparent","fillStyle":"solid","strokeWidth":2,"roughness":1,"opacity":100,"angle":0,"groupIds":[],"boundElements":null}"##
    }

    @Test func wordsInABoxAreNotAThingOfTheirOwn() async throws {
        let box = SampleBoards.box("a", 330, 130, order: "a1"), words = SampleBoards.words("b", "VPN portal", 345, 140, order: "a2")
        let more = SampleBoards.words("c", "9.1.4, old build", 345, 170, order: "a3")
        var found = try await counted([box, words, more])
        #expect(found == (1, 3, "Plus the 1 shape in it, so it can draw back"))
        // Tied to its box, as Excalidraw does it, wherever it says it is.
        let tied = SampleBoards.words("b", "VPN portal", 700, 240, order: "a2").replacingOccurrences(of: ##""containerId":null"##, with: ##""containerId":"a""##)
        found = try await counted([box, tied])
        #expect(found.told == 1 && found.sent == 2)
        // By itself it is one.
        found = try await counted([box, SampleBoards.words("b", "who owns this?", 700, 240, order: "a2")])
        #expect(found.told == 2 && found.sent == 2)
    }

    @Test func anArrowIsOneWhenAllOfItIsInTheCircle() async throws {
        let boxes = [SampleBoards.box("a", 330, 130, order: "a1"), SampleBoards.box("c", 620, 130, order: "a3")]
        var found = try await counted(boxes + [Self.arrow("x", 485, 165, 130, 0)])
        #expect(found.told == 3 && found.sent == 3)
        // One that comes in from outside goes along, but isn't in it.
        found = try await counted(boxes + [Self.arrow("x", 200, 60, 125, 100)])
        #expect(found.told == 2 && found.sent == 3)
        // With words on it, it is still one, all of it in the circle or only its middle.
        let label = SampleBoards.words("l", "who else?", 540, 180, order: "a9").replacingOccurrences(of: ##""containerId":null"##, with: ##""containerId":"x""##)
        found = try await counted([Self.arrow("x", 485, 165, 130, 0), label])
        #expect(found == (1, 2, "Plus the 1 shape in it, so it can draw back"))
        found = try await counted([Self.arrow("x", 200, 190, 1000, 0), label])
        #expect(found == (1, 2, "Plus the 1 shape in it, so it can draw back"))
        // Never "No shapes in it" while something goes.
        found = try await counted([Self.arrow("x", 200, 60, 125, 100)])
        #expect(found.told == 1 && found.sent == 1)
    }

    @Test func theGroundTheCircleIsDrawnOnIsNotCounted() async throws {
        let ground = SampleBoards.box("z", 100, 20, order: "a0").replacingOccurrences(of: ##""width":150,"height":70"##, with: ##""width":1400,"height":600"##)
        let notes = [SampleBoards.words("b", "first", 345, 140, order: "a2"), SampleBoards.words("c", "second", 600, 240, order: "a3")]
        var found = try await counted([ground] + notes)
        #expect(found.told == 2 && found.sent == 3)
        found = try await counted([ground])
        #expect(found.told == 1 && found.sent == 1)
    }

    // MARK: - Where the card stands

    /// The card without its shadow and what it has to keep off, from the top left.
    func stands(_ ask: AskCircle, _ desk: FileDesk) throws -> (card: NSRect, loop: NSRect, window: NSSize) {
        let host = try #require(ask.host), board = try #require(desk.board?.container), lasso = try #require(ask.lasso)
        board.layoutSubtreeIfNeeded()
        let frame = host.convert(host.bounds, to: board).insetBy(dx: AskBarView.bleed, dy: AskBarView.bleed)
        let card = board.isFlipped ? frame : NSRect(x: frame.minX, y: board.bounds.height - frame.maxY, width: frame.width, height: frame.height)
        return (card, ask.ground.frame(of: lasso), board.bounds.size)
    }

    /// The window as near to this size as it goes, and the board as big as the window.
    func resize(_ desk: FileDesk, _ size: NSSize) async throws {
        desk.window.setFrame(NSRect(origin: desk.window.frame.origin, size: size), display: true)
        try await desk.until("the board has the window") {
            guard let content = desk.window.contentView, let board = desk.board?.container else { return false }
            content.layoutSubtreeIfNeeded()
            return board.bounds.size == content.bounds.size && abs(content.bounds.width - size.width) < 60 && abs(content.bounds.height - size.height) < 60
        }
    }

    @Test(arguments: [NSSize(width: 520, height: 360), NSSize(width: 760, height: 520), NSSize(width: 1180, height: 760)])
    func theCardIsInTheWindowForACircleAtEveryEdge(_ size: NSSize) async throws {
        let desk = try desk()
        defer { desk.end() }
        let view = try await desk.openBoard(Self.path), board = try #require(desk.board)
        try await resize(desk, size)
        let size = board.container.bounds.size
        for (x, y) in [(0.0, 0.0), (0.5, 0.0), (1.0, 0.0), (0.0, 0.5), (1.0, 0.5), (0.0, 1.0), (0.5, 1.0), (1.0, 1.0)] {
            let ask = AskCircle(board: board, environment: environment(desk, AskTap(reply: "")))
            ask.begin()
            // A small circle in points of the view, put in the board's own.
            let place = NSPoint(x: 2 + x * (size.width - 124), y: 2 + y * (size.height - 84))
            let from = view.boardPoint(from: place), to = view.boardPoint(from: NSPoint(x: place.x + 120, y: place.y + 80))
            ask.circled(try #require(AskCircle.loop(round: Rect2D(x: from.x, y: from.y, width: to.x - from.x, height: to.y - from.y), room: 0)))
            let (card, loop, window) = try stands(ask, desk), what = Comment(rawValue: "\(size) \(x),\(y): \(card) \(loop)")
            #expect(card.minX >= 7.5 && card.maxX <= window.width - 7.5 && card.minY >= 7.5, what)
            if card.maxY > window.height - 70 - 11.5 {
                // Over the bar only when above it the card would be over what was circled.
                let held = ask.ground.things(round: try #require(ask.lasso)).circled.filter { $0.width <= loop.width && $0.height <= loop.height }.reduce(loop) { $0.union($1) }
                #expect(!AskPlaceTests.hasPlace(card.size, off: held.insetBy(dx: -12, dy: -12), in: AskPlaceTests.between(window)), what)
            }
            #expect(abs(card.width - 460) < 1 && card.height > 190, what)
            if ask.place?.side != .over { #expect(!card.insetBy(dx: 1, dy: 1).intersects(loop), what) }
            else { #expect(!AskPlaceTests.hasPlace(card.size, off: loop, in: AskPlace.whole(window)), what) }
            if size.height >= 760 { #expect(ask.place?.side != .over, what) }
            ask.close()
        }
    }

    /// The answer makes the card higher, in the lowest window and in a usual
    /// one, and a window made smaller takes the card along.
    @Test func theCardStaysInTheWindowWithAnAnswerAndWhenTheWindowShrinks() async throws {
        let long = String(repeating: "The jump box would lose its only way in. ", count: 60)
        let desk = try desk()
        defer { desk.end() }
        let ask = try await circled(desk, AskTap(reply: "ANSWER\n" + long))
        defer { ask.close() }
        func isInside() throws -> Bool {
            let (card, _, window) = try stands(ask, desk)
            return card.minX >= 7.5 && card.maxX <= window.width - 7.5 && card.minY >= 7.5 && card.maxY <= window.height - 7.5
        }
        self.ask("What would break?", ask)
        try await untilAnswered(ask, desk)
        try await desk.until("the card with its answer") { (try? stands(ask, desk).card.height).map { $0 > 400 } ?? false }
        // It grows first and is placed a turn of the run loop later.
        try await desk.until("it is inside with its answer") { (try? isInside()) ?? false }
        for size in [NSSize(width: 760, height: 520), NSSize(width: 520, height: 360)] {
            try await resize(desk, size)
            do { try await desk.until("it is inside at \(size)") { (try? isInside()) ?? false } } catch {
                Issue.record("\(try stands(ask, desk)) \(String(describing: ask.place)) \(ask.model.mostAnswer)")
                throw error
            }
        }
        #expect(ask.model.mostAnswer < AskBarModel.answerHeight)
    }

    // MARK: - Board 15

    /// The board as it is drawn there, without the question beside the arrow,
    /// and the loop of the drawing.
    func network(_ size: NSSize, _ look: NSAppearance.Name = .darkAqua, zoom: Bool = false) async throws -> (desk: FileDesk, ask: AskCircle) {
        var file = try #require(try JSONSerialization.jsonObject(with: WhiteboardBoardTests.network()) as? [String: Any])
        file["elements"] = (file["elements"] as? [[String: Any]])?.filter { $0["id"] as? String != "s18" }
        let data = try JSONSerialization.data(withJSONObject: file), path = "Larkspur network.excalidraw"
        let desk = try FileDesk { root in try SampleFiles.write(data, path, in: root) }
        desk.window.appearance = NSAppearance(named: look)
        desk.window.setFrame(NSRect(origin: NSPoint(x: 60, y: 60), size: size), display: true)
        desk.window.makeKeyAndOrderFront(nil)
        let view = try await desk.openBoard(path)
        // Near the top edge, where the header shows.
        desk.model.reveal.pointer(CGPoint(x: size.width / 2, y: 10), hasNote: true)
        try await resize(desk, size)
        if zoom { view.send(.key(.zoomFit)) }
        let ask = AskCircle(board: try #require(desk.board), environment: environment(desk, AskTap(reply: "ANSWER\nNothing."), models: ["Servitor", "gpt-6.1-terra"]))
        ask.begin()
        // Corner by corner.
        let corners: [[Double]] = [[424, 150, 500, 128, 930, 132, 1010, 214], [1010, 214, 1052, 300, 1016, 400, 930, 398], [930, 398, 800, 400, 640, 330, 470, 308], [470, 308, 404, 286, 396, 176, 424, 150]]
        let points = corners.flatMap { c in
            (0..<24).map { step -> LassoPoint in
                let t = Double(step) / 24, u = 1 - t
                func at(_ i: Int) -> Double { u * u * u * c[i] + 3 * u * u * t * c[i + 2] + 3 * u * t * t * c[i + 4] + t * t * t * c[i + 6] }
                return LassoPoint(x: at(0), y: at(1))
            }
        }
        let loop = try #require(Lasso(points: points))
        ask.overlay?.show(loop)
        ask.circled(loop)
        ask.model.words = "What would break if we moved the jump box here?"
        ask.model.field.string = ask.model.words
        return (desk, ask)
    }

    /// Board 15 in numbers: the card's place and size, and what it says.
    @Test func theCardStandsAndCountsAsOnTheBoard() async throws {
        let (desk, ask) = try await network(boardWindowSize)
        defer { desk.end() }
        defer { ask.close() }
        let (card, loop, _) = try stands(ask, desk)
        #expect(abs(card.minX - 690) < 1 && abs(card.minY - 410) < 2, "\(card) \(loop)")
        #expect(abs(card.width - 460) < 1 && abs(card.height - 196) < 1, "\(card)")
        // Two boxes and the arrow between them, not their words, not the arrow
        // that comes in from the left. The model is told of all seven as before.
        #expect(ask.model.shapeLine == "Plus the 3 shapes in it, so it can draw back")
        #expect(ask.region?.inCircle == 7 && ask.region?.shapes.count == 7)
        #expect(LibraryHeader.name(ofFile: desk.model.file.name, kind: desk.model.file.kind, listed: desk.model.listedFile).shown == "Larkspur network")
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board15() async throws {
        let saved = ContextSettings.shared.colorTheme
        defer { ContextSettings.shared.colorTheme = saved; ContextTheme.themeChanged() }
        ContextSettings.shared.colorTheme = .navy
        ContextTheme.themeChanged()
        let (desk, ask) = try await network(boardWindowSize)
        defer { desk.end() }
        defer { ask.close() }
        try await desk.until("the part") { ask.model.picture != nil }
        try await Task.sleep(for: .seconds(1))
        try boardPicture(desk.window, 15)
    }

    /// The same in the light theme, in a small window, and with an answer in
    /// one. No board has these; they are to look at.
    @Test(.enabled(if: boardPicturesEnabled)) func board15InLightAndInASmallWindow() async throws {
        let saved = ContextSettings.shared.colorTheme, look = NSApp.appearance
        defer { ContextSettings.shared.colorTheme = saved; ContextTheme.themeChanged(); NSApp.appearance = look }
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"]), isDirectory: true)
        for (name, theme, size, answers) in [
            ("ask-light", ColorTheme.paper, boardWindowSize, false), ("ask-light-small", .paper, NSSize(width: 640, height: 480), false),
            ("ask-small", .navy, NSSize(width: 520, height: 360), false), ("ask-answer", .navy, boardWindowSize, true), ("ask-answer-small", .paper, NSSize(width: 640, height: 480), true),
        ] {
            ContextSettings.shared.colorTheme = theme
            ContextTheme.themeChanged()
            // As on a Mac in light mode: all of the app, not only this window.
            NSApp.appearance = NSAppearance(named: theme == .navy ? .darkAqua : .aqua)
            let (desk, ask) = try await network(size, theme == .navy ? .darkAqua : .aqua, zoom: size != boardWindowSize)
            defer { desk.end() }
            defer { ask.close() }
            if answers {
                ask.send()
                try await untilAnswered(ask, desk)
            }
            try await Task.sleep(for: .seconds(1))
            let png = try #require(try windowPicture(desk.window).representation(using: .png, properties: [:]))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: folder.appendingPathComponent(name + ".png"))
        }
    }

    // MARK: - Helpers

    private func mouse(_ type: NSEvent.EventType, _ viewPoint: NSPoint, in view: WhiteboardView) throws -> NSEvent {
        let window = try #require(view.window)
        let place = view.convert(viewPoint, to: nil)
        return try #require(NSEvent.mouseEvent(
            with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private func key(_ code: UInt16) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code))
    }
}
