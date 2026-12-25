import AppKit
@testable import ContextApp
import ContextStore
import ContextVault
import Foundation
import Testing

/// Pictures of the app for `Scripts/compare-boards.py`. Opt-in: set
/// CONTEXT_BOARD_DIR to a folder; every test that uses `boardPicture` is
/// skipped without it. Add one test per board, in your own file:
///
///     @Test(.enabled(if: boardPicturesEnabled)) func board07() throws {
///         ... set the window up like board 7 ...
///         try boardPicture(window, 7)
///     }
let boardPicturesEnabled = ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"] != nil

let boardWindowSize = NSSize(width: 1180, height: 760)

enum BoardPictureError: Error { case noDirectory, noView, noBitmap, noPNG }

/// Draws the whole window (title bar included) at 1180x760 points and
/// writes `board-NN.png` into CONTEXT_BOARD_DIR, always at 1x: 1180x760
/// pixels, even on a 2x display. Returns the file written.
@MainActor
@discardableResult
func boardPicture(_ window: NSWindow, _ number: Int) throws -> URL {
    guard let path = ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"] else { throw BoardPictureError.noDirectory }
    let dir = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    var frame = window.frame
    frame.size = boardWindowSize
    window.setFrame(frame, display: true)
    RunLoop.current.run(until: Date().addingTimeInterval(0.4))

    guard let view = window.contentView?.superview ?? window.contentView else { throw BoardPictureError.noView }
    guard let source = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw BoardPictureError.noBitmap }
    view.cacheDisplay(in: view.bounds, to: source)

    // Redraw into exactly 1180x760 pixels whatever the display's scale.
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 1180, pixelsHigh: 760, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0),
        let context = NSGraphicsContext(bitmapImageRep: rep)
    else { throw BoardPictureError.noBitmap }
    rep.size = boardWindowSize
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    source.draw(in: NSRect(origin: .zero, size: boardWindowSize))
    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else { throw BoardPictureError.noPNG }
    let url = dir.appendingPathComponent(String(format: "board-%02d.png", number))
    try png.write(to: url)
    return url
}

@MainActor
@Suite(.serialized) struct BoardPictures {
    /// Board 1: Scratch pad, just the page, dark.
    @Test(.enabled(if: boardPicturesEnabled)) func board01ScratchPad() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-board-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = ContextWindowController(workspace: Workspace(vault: BaseVault(root: root)), live: false)
        let window = controller.window
        defer { window.orderOut(nil) }
        window.appearance = NSAppearance(named: .darkAqua)
        window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: boardWindowSize), display: true)
        window.makeKeyAndOrderFront(nil)
        controller.appendToCurrent("Larkspur kickoff\nPriya, Tom and Ada on the call\nstart Jan 11, two weeks\nweb app + VPN portal, not payroll\ntests after 8pm only\nreport to Priya, not the board\nwho owns the jump box? ask Tom")
        controller.render()
        controller.chrome.pointer(nil, height: boardWindowSize.height)
        let url = try boardPicture(window, 1)
        window.appearance = nil
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    /// Without the variable, the helper refuses rather than writing anywhere.
    @Test(.enabled(if: !boardPicturesEnabled)) func helperNeedsTheFolder() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        #expect(throws: BoardPictureError.self) { try boardPicture(window, 99) }
    }
}
