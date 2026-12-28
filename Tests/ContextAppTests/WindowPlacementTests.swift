import AppKit
@testable import ContextApp
import Testing

/// Where the main windows open. Mostly arithmetic.
@MainActor
struct WindowPlacementTests {
    let screen = NSRect(x: 0, y: 25, width: 1512, height: 920)

    @Test func theDesignSizeFitsABigScreen() {
        #expect(WindowPlacement.fittedSize(in: screen) == NSSize(width: 1180, height: 760))
    }

    @Test func aSmallScreenGetsTheMostThatFits() {
        let small = NSRect(x: 0, y: 25, width: 1024, height: 700)
        let size = WindowPlacement.fittedSize(in: small)
        #expect(size == NSSize(width: 976, height: 652))
        #expect(WindowPlacement.fittedSize(in: NSRect(x: 0, y: 0, width: 300, height: 200)) == WindowPlacement.leastSize)
    }

    @Test func aFrameOnScreenIsKept() {
        let frame = NSRect(x: 100, y: 100, width: 1180, height: 760)
        #expect(WindowPlacement.onScreen(frame, screens: [screen]) == frame)
    }

    @Test func aFrameThatLeftEveryScreenComesBackCentred() {
        let gone = NSRect(x: 4000, y: 100, width: 1180, height: 760)
        let back = WindowPlacement.onScreen(gone, screens: [screen])
        #expect(screen.contains(back))
        #expect(abs(back.midX - screen.midX) < 1 && abs(back.midY - screen.midY) < 1)
        #expect(back.size == gone.size)
    }

    @Test func aFrameBiggerThanTheScreenIsCutToIt() {
        let huge = NSRect(x: -200, y: -200, width: 3000, height: 2000)
        let back = WindowPlacement.onScreen(huge, screens: [screen])
        #expect(screen.contains(back))
    }

    @Test func aFrameWhoseTitleBarIsOffTheTopComesBack() {
        let high = NSRect(x: 100, y: 900, width: 1180, height: 760)
        let back = WindowPlacement.onScreen(high, screens: [screen])
        #expect(back != high && screen.contains(back))
    }

    @Test func theMainWindowSavesItsFrameUnderANewName() {
        #expect(ContextWindowController.frameName == "ContextMainWindow2")
    }

    /// A size one test gave its window came back in the next one, also in
    /// another process.
    @Test func aTestsWindowSavesNoFrame() throws {
        let desk = try Desk("Sample")
        defer { desk.close() }
        #expect(desk.controller.window.frameAutosaveName.isEmpty)
        #expect(desk.controller.window.contentRect(forFrameRect: desk.controller.window.frame).size == WindowPlacement.fittedSize(in: WindowPlacement.primaryVisible))
    }
}
