import AppKit
import InkCore
import Testing
@testable import ContextApp

/// 5,000 shapes, panned with real scroll events. The times are printed and
/// never checked, because the machine is busy. For numbers that mean something:
/// `swift test -c release -Xswiftc -enable-testing --filter WhiteboardPerfTests`
@MainActor
struct WhiteboardPerfTests {
    /// Time on the processor. The clock on the wall also counts the time other
    /// programs had it.
    func milliseconds(_ work: () throws -> Void) rethrows -> Double {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        try work()
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6
    }

    func makeBoard() throws -> WhiteboardView {
        let shapes = (0..<5000).map { index in
            let place = "\"x\":\((index % 100) * 60),\"y\":\((index / 100) * 60)"
            return "{\"id\":\"s\(index)\",\"type\":\"\(index % 3 == 0 ? "ellipse" : "rectangle")\",\(place),\"width\":40,\"height\":30,\"seed\":\(index + 1),\"index\":\"b\(String(format: "%04d", index))1\",\"strokeColor\":\"#1e1e1e\",\"backgroundColor\":\"\(index % 5 == 0 ? "#ffc9c9" : "transparent")\",\"fillStyle\":\"hachure\"}"
        }
        let file = try BoardFile(Data("{\"type\":\"excalidraw\",\"version\":2,\"elements\":[\(shapes.joined(separator: ","))]}".utf8))
        let view = WhiteboardView(editor: BoardEditor(file: file), pasteboard: NSPasteboard(name: NSPasteboard.Name("whiteboard-perf-\(UUID().uuidString)")))
        view.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        return view
    }

    /// The frames of a pan, each from a scroll event to the finished picture.
    func pan(_ view: WhiteboardView, frames: Int) throws -> [Double] {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -4, wheel2: -6, wheel3: 0))
        let event = try #require(NSEvent(cgEvent: scroll))
        view.cacheDisplay(in: view.bounds, to: rep)
        let before = view.editor.camera.offset
        let times = (0..<frames).map { _ in
            milliseconds {
                view.scrollWheel(with: event)
                view.cacheDisplay(in: view.bounds, to: rep)
            }
        }
        #expect(view.editor.camera.offset != before)
        return times.sorted()
    }

    @Test func fiveThousandShapesFrameTimeIsReported() throws {
        let view = try makeBoard()
        let editor = view.editor
        func report(_ what: String, _ times: [Double]) {
            let seen = editor.shapes(in: editor.camera.visibleWorldRect(screenSize: editor.viewportSize)).count
            print(String(format: "WhiteboardPerf: %@, %d shapes in view: %.1f ms in the middle, %.1f ms at worst", what, seen, times[times.count / 2], times[times.count - 1]))
        }
        report("pan", try pan(view, frames: 60))

        editor.handle(.key(.selectAll))
        report("pan with everything selected", try pan(view, frames: 20))
        let start = Point2D(x: 60, y: 60)
        view.send(.pointer(EditorPointer(phase: .down, point: start)))
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        report("drag of all 5,000", (1...10).map { step in
            milliseconds {
                view.send(.pointer(EditorPointer(phase: .moved, point: start + Point2D(x: Double(step) * 5, y: 0))))
                view.cacheDisplay(in: view.bounds, to: rep)
            }
        }.sorted())
        report("letting go of all 5,000", [milliseconds { view.send(.pointer(EditorPointer(phase: .up, point: start + Point2D(x: 50, y: 0)))) }])
        report("undo of moving all 5,000", [milliseconds { view.send(.key(.undo)) }])
        report("VoiceOver list, only when asked", [milliseconds { _ = view.accessibilityChildren() }])
        #expect(editor.visibleElements.first?.x == 0)

        editor.setSelection([])
        editor.handle(.key(.zoomFit))
        report("pan with the whole board in view", try pan(view, frames: 20))
    }
}
