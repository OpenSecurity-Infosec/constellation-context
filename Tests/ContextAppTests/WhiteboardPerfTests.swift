import AppKit
import Foundation
import InkCore
import Testing
@testable import ContextApp

/// 5,000 shapes: measures one frame while panning. Timings are reported,
/// never asserted (the machine is busy); run with
/// `swift test -c release --filter WhiteboardPerfTests` for the number
/// the brief asks for.
@MainActor
struct WhiteboardPerfTests {
    func privatePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("whiteboard-perf-\(UUID().uuidString)"))
    }


    @Test func fiveThousandShapesFrameTimeIsReported() throws {
        var elements: [CanvasElement] = []
        for index in 0..<5000 {
            let x = Double(index % 100) * 60
            let y = Double(index / 100) * 60
            elements.append(.shape(ShapeElement(
                id: "perf-\(index)", x: x, y: y, width: 40, height: 30,
                seed: UInt32(index + 1), shapeKind: index % 3 == 0 ? .ellipse : .rectangle)))
        }
        var document = BoardDocument(elements: elements)
        document.title = "Perf"
        let json = String(decoding: try ExcalidrawCodec.encode(document), as: UTF8.self)
        let editor = BoardEditor(file: try BoardFile(Data(json.utf8)))
        let view = WhiteboardView(
            editor: editor,
            pasteboard: privatePasteboard())
        view.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        view.layoutSubtreeIfNeeded()

        // Warm the path cache, then pan and time frames.
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let frames = 20
        let start = ContinuousClock.now
        for _ in 0..<frames {
            editor.camera.pan(by: Point2D(x: 3, y: 2))
            view.cacheDisplay(in: view.bounds, to: rep)
        }
        let elapsed = start.duration(to: ContinuousClock.now)
        let perFrame = Double(elapsed.components.seconds) / Double(frames) * 1000
            + Double(elapsed.components.attoseconds) / 1e15 / Double(frames)
        print("WhiteboardPerf: \(perFrame) ms per frame with 5000 shapes (panning, cache warm)")
        #expect(perFrame.isFinite)
    }
}
