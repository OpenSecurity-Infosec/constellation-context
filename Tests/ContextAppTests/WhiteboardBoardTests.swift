import AppKit
@testable import ContextApp
import ContextDomain
import Foundation
import InkCore
import Testing

/// Board 11: the whiteboard in the Library, and the look of its bar and colours.
@MainActor
@Suite(.serialized) struct WhiteboardBoardTests {
    // MARK: Made-up board, in the window's own coordinates

    private static let common = ##""angle":0,"groupIds":[],"boundElements":null,"isDeleted":false,"opacity":100,"roughness":1,"strokeWidth":2,"fillStyle":"hachure","backgroundColor":"transparent","version":3,"versionNonce":5,"updated":1"##

    private static func shape(_ type: String, _ id: Int, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: String) -> String {
        ##"{"id":"s\##(id)","type":"\##(type)","x":\##(x),"y":\##(y),"width":\##(w),"height":\##(h),"seed":\##(id * 31),"index":"a\##(id)","strokeColor":"\##(color)",\##(common)}"##
    }

    private static func arrow(_ id: Int, _ x: Double, _ y: Double, _ dx: Double, _ dy: Double, _ color: String) -> String {
        ##"{"id":"s\##(id)","type":"arrow","x":\##(x),"y":\##(y),"width":\##(dx),"height":\##(dy),"seed":\##(id * 31),"index":"a\##(id)","strokeColor":"\##(color)","points":[[0,0],[\##(dx),\##(dy)]],"startArrowhead":null,"endArrowhead":"arrow","startBinding":null,"endBinding":null,"elbowed":false,\##(common)}"##
    }

    private static func words(_ id: Int, _ text: String, _ x: Double, _ y: Double, _ w: Double, size: Double, _ color: String, align: String = "center") -> String {
        let line = size * 4 / 3
        return ##"{"id":"s\##(id)","type":"text","x":\##(x),"y":\##(y),"width":\##(w),"height":\##(line),"text":"\##(text)","originalText":"\##(text)","fontSize":\##(size),"fontFamily":1,"textAlign":"\##(align)","verticalAlign":"top","containerId":null,"lineHeight":1.3333,"seed":\##(id * 31),"index":"a\##(id)","strokeColor":"\##(color)",\##(common)}"##
    }

    static func network() -> Data {
        let ink = "#1e1e1e", blue = "#1971c2", purple = "#9c36b5", pink = "#e03131", grey = "#868e96"
        let items = [
            shape("rectangle", 1, 130, 250, 191, 92, ink),
            shape("rectangle", 2, 450, 179, 211, 97, blue),
            shape("rectangle", 3, 450, 389, 211, 97, ink),
            shape("ellipse", 4, 790, 241, 199, 118, purple),
            shape("rectangle", 5, 799, 460, 191, 88, pink),
            arrow(6, 326, 286, 115, -53, ink),
            arrow(7, 325, 311, 116, 119, ink),
            arrow(8, 664, 229, 118, 55, blue),
            arrow(9, 666, 441, 126, 59, pink),
            ##"{"id":"s10","type":"freedraw","x":689,"y":590,"width":297,"height":9,"seed":3,"index":"a10","strokeColor":"\##(pink)","points":[[0,0],[90,8],[210,0],[297,9]],"pressures":[],"simulatePressure":true,\##(common.replacingOccurrences(of: #""strokeWidth":2,"#, with: #""strokeWidth":1,"#))}"##,
            words(11, "Guest Wi-Fi", 130, 280, 190, size: 24, ink),
            words(12, "VPN portal", 450, 196, 210, size: 24, ink),
            words(13, "9.1.4, old build", 450, 228, 210, size: 19, grey),
            words(14, "Admin page", 450, 422, 210, size: 24, ink),
            words(15, "Jump box", 785, 284, 210, size: 24, ink),
            words(16, "Payroll", 800, 488, 190, size: 24, ink),
            words(17, "out of scope, do not touch", 690, 556, 260, size: 22, pink, align: "left"),
            words(18, "is this patched?", 700, 196, 160, size: 20, blue, align: "left"),
        ]
        return Data(##"{"type":"excalidraw","version":2,"source":"made up","elements":[\##(items.joined(separator: ","))],"appState":{},"files":{}}"##.utf8)
    }

    private func container(_ data: Data = network(), size: NSSize = NSSize(width: 900, height: 620)) throws -> WhiteboardContainerView {
        let view = WhiteboardContainerView(
            editor: BoardEditor(file: try BoardFile(data)),
            pasteboard: NSPasteboard(name: NSPasteboard.Name("board-tests-\(UUID().uuidString)")))
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        return view
    }

    private func withTheme<T>(_ theme: ColorTheme, _ body: () throws -> T) rethrows -> T {
        let saved = ContextSettings.shared.colorTheme
        defer { ContextSettings.shared.colorTheme = saved; ContextTheme.themeChanged() }
        ContextSettings.shared.colorTheme = theme
        ContextTheme.themeChanged()
        return try body()
    }

    // MARK: The bar

    @Test func theBarIsTheFloatingPillOfTheBoard() throws {
        let board = try container(size: NSSize(width: 1180, height: 760))
        // 330 by 46, centred, 24 above the foot (the view's origin is at the bottom).
        #expect(board.bar.frame.size == NSSize(width: 330, height: 46))
        #expect(board.bar.frame.minX == 425)
        #expect(board.bar.frame.minY == 24)
        board.bar.layoutSubtreeIfNeeded()
        let frames = board.bar.toolButtons.map(\.button.frame)
        #expect(frames.count == 7)
        for (index, frame) in frames.enumerated() {
            #expect(frame == NSRect(x: 15 + 44 * CGFloat(index), y: 6, width: 34, height: 34), "\(index)")
        }
    }

    @Test func theChosenToolIsInTheAccentAndTheBarStepsAside() throws {
        let board = try container()
        board.bar.update(tool: .arrow, interacting: false)
        let chosen = board.bar.toolButtons.compactMap { $0.button as? WhiteboardToolButton }.filter(\.isChosen)
        #expect(chosen.map(\.icon) == [.arrow])
        #expect(board.bar.button(for: .arrow)?.accessibilityValue() as? String == "selected")
        #expect(board.bar.button(for: .select)?.accessibilityValue() == nil)
        board.bar.update(tool: .arrow, interacting: true)
        waitUntil { board.bar.alphaValue == 0 }
        #expect(board.bar.alphaValue == 0)
        board.bar.update(tool: .arrow, interacting: false)
        waitUntil { board.bar.alphaValue == 1 }
        #expect(board.bar.alphaValue == 1)
    }

    /// The bar fades unless Reduce Motion is on: wait for the end state.
    private func waitUntil(_ condition: () -> Bool) {
        let end = ContinuousClock.now + .seconds(60)
        while !condition(), ContinuousClock.now < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    }

    // MARK: Colours

    @Test func linesTakeTheThemesColoursAndTheFileKeepsItsOwn() throws {
        let board = try container()
        let painter = board.boardView.painter
        let before = try BoardFile(Self.network()).board.elements.map(\.strokeColor)
        withTheme(.navy) {
            painter.follow(NSAppearance(named: .darkAqua) ?? NSAppearance.currentDrawing())
            func hex(_ color: CGColor?) -> String {
                guard let color = color.flatMap({ NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }) else { return "" }
                return String(format: "%02X%02X%02X", Int((color.redComponent * 255).rounded()), Int((color.greenComponent * 255).rounded()), Int((color.blueComponent * 255).rounded()))
            }
            #expect(hex(painter.ink("#1e1e1e")) == "D8DBEE")
            #expect(hex(painter.ink("#1e1e1e", words: true)) == "E6E8F6")
            #expect(hex(painter.ink("#1971c2")) == "8FB8FF")
            #expect(hex(painter.ink("#9c36b5")) == "C4B3FF")
            #expect(hex(painter.ink("#e03131")) == "F28CAA")
            #expect(hex(painter.ink("#868e96", words: true)) == "A2A7C6")
            #expect(hex(painter.paper(for: board.boardView.editor.file.board)) == "171825")
        }
        // Drawing changes nothing in the file.
        board.boardView.display()
        #expect(board.boardView.editor.file.board.elements.map(\.strokeColor) == before)
        #expect(board.boardView.editor.revision == 0)
    }

    @Test func everyThemeGivesItsOwnPaper() throws {
        for theme in ColorTheme.allCases {
            try withTheme(theme) {
                let board = try container()
                let painter = board.boardView.painter
                painter.follow(NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing())
                let paper = NSColor(cgColor: painter.paper(for: board.boardView.editor.file.board))?.usingColorSpace(.sRGB)
                let want = ContextTheme.resolved(.window, in: theme, dark: painter.isDark).usingColorSpace(.sRGB)
                #expect(paper == want, "\(theme)")
            }
        }
    }

    // MARK: Hooks for later cards

    @Test func theLayerAboveTheBoardNeverTakesAClick() throws {
        let board = try container()
        #expect(board.overlay.frame == board.boardView.frame)
        #expect(board.subviews.firstIndex(of: board.overlay).map { $0 > board.subviews.firstIndex(of: board.boardView) ?? 0 } == true)
        #expect(board.overlay.hitTest(NSPoint(x: 200, y: 200)) == nil)
        #expect(board.hitTest(NSPoint(x: 200, y: 200)) === board.boardView)
    }

    @Test func aRegionGivesItsShapesAndAPicture() throws {
        let board = try container(size: NSSize(width: 1180, height: 760))
        let region = board.boardView.region(Rect2D(x: 120, y: 170, width: 560, height: 330))
        let ids = Set(region.shapes.map(\.id))
        #expect(ids.isSuperset(of: ["s1", "s2", "s3", "s6", "s7", "s11", "s12", "s14"]))
        #expect(!ids.contains("s5"), "Payroll is outside")
        let picture = try #require(region.picture.flatMap(NSBitmapImageRep.init(data:)))
        #expect(picture.pixelsWide == 1120 || picture.pixelsWide == 560 * 2)
        // Paper colour in the corner, something drawn in the middle.
        let corner = try #require(picture.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB))
        let line = try #require(picture.colorAt(x: 2 * 10, y: 2 * 80)?.usingColorSpace(.sRGB))
        #expect(corner != line)
        #expect(board.boardView.region(Rect2D(x: 0, y: 0, width: 0, height: 10)).picture == nil)
        #expect(board.boardView.editor.revision == 0)
    }

    // MARK: The picture of the board

    @Test(.enabled(if: boardPicturesEnabled)) func board11() async throws {
        let savedSize = ContextSettings.shared.fontSize
        let savedTheme = ContextSettings.shared.colorTheme
        defer {
            ContextSettings.shared.fontSize = savedSize
            ContextSettings.shared.colorTheme = savedTheme
            ContextTheme.themeChanged()
        }
        ContextSettings.shared.fontSize = 18
        ContextSettings.shared.colorTheme = .navy
        ContextTheme.themeChanged()
        let desk = try FileDesk { root in try SampleFiles.write(Self.network(), "Larkspur network.excalidraw", in: root) }
        defer { desk.end() }
        desk.window.appearance = NSAppearance(named: .darkAqua)
        desk.window.setFrame(NSRect(x: 80, y: 80, width: 1180, height: 760), display: true)
        desk.window.makeKeyAndOrderFront(nil)
        try await desk.showAll()
        let view = try await desk.openBoard("Larkspur network.excalidraw")
        view.send(.key(.tool(.arrow)))
        desk.model.reveal.pointer(CGPoint(x: 600, y: 400), hasNote: true)
        try await Task.sleep(for: .milliseconds(500))
        let url = try boardPicture(desk.window, 11)
        desk.window.appearance = nil
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}
