import AppKit
@testable import ContextApp
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import IOKit.pwr_mgt
import SwiftUI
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

enum BoardPictureError: Error { case noDirectory, noView, noBitmap, noPNG, displayAsleep, neverDrawn }

/// Takes the whole window (title bar included) at 1180x760 points and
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
    // The boards are navy. Another suite can have changed the theme since the
    // test set it; nothing else runs on this thread until the picture is taken.
    let theme = ContextSettings.shared.colorTheme
    if theme != .navy || ThemeStore.shared.theme != .navy {
        ContextSettings.shared.colorTheme = .navy
        ContextTheme.themeChanged()
    }
    defer {
        if theme != .navy {
            ContextSettings.shared.colorTheme = theme
            ContextTheme.themeChanged()
        }
    }
    guard let png = try windowPicture(window).representation(using: .png, properties: [:]) else { throw BoardPictureError.noPNG }
    let url = dir.appendingPathComponent(String(format: "board-%02d.png", number))
    try png.write(to: url)
    return url
}

/// What a person sees of this window, in sRGB, one pixel per point: the window
/// server's own picture of it. Every check on pixels uses this.
///
/// Not `cacheDisplay`: since macOS 26 that leaves out whatever sits in a layer
/// of its own, so scroll views, lists and table rows came out blank although
/// they are on the screen. Not `CALayer.render` either, which misses the same.
///
/// The test windows are fully transparent (`QuietWindows`), and a picture of
/// one is too. For the moment it takes, the window is opaque but behind the
/// desktop's own picture, so nobody at this Mac sees it.
@MainActor
func windowPicture(_ window: NSWindow) throws -> NSBitmapImageRep {
    guard window.isVisible, window.windowNumber > 0, let server = WindowServer.shared else { throw BoardPictureError.noView }
    try wakeDisplay()
    let id = UInt32(window.windowNumber), level = window.level, isHidden = window.alphaValue == 0
    if isHidden {
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
    }
    defer {
        if isHidden {
            server.setAlpha(of: id, to: 0)
            window.level = level
        }
    }
    // SwiftUI draws a moment after the layout, later the busier the Mac is:
    // the picture is done once three in a row are the same. A blinking caret
    // never is, so there is an end to it.
    var last: NSBitmapImageRep?, same = 0, drawn = 0
    let end = ContinuousClock.now + .seconds(60)
    while same < 2, drawn < 20 {
        guard ContinuousClock.now < end else { throw BoardPictureError.neverDrawn }
        window.displayIfNeeded()
        CATransaction.flush()
        // Each time: a window that has just come up is told its own
        // transparency again, a moment later.
        if isHidden { server.setAlpha(of: id, to: 1) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        guard let next = server.picture(of: id, size: window.frame.size) else { throw BoardPictureError.noBitmap }
        guard !next.isClear else { continue }
        drawn += 1
        same = next.tiffRepresentation == last?.tiffRepresentation ? same + 1 : 0
        last = next
    }
    guard let last else { throw BoardPictureError.noBitmap }
    return last
}

/// With the display asleep the window server draws nothing, and every picture
/// is empty. Turns it on as a key press would; it goes off again by itself.
@MainActor
private func wakeDisplay() throws {
    let display = CGMainDisplayID()
    guard CGDisplayIsAsleep(display) != 0 else { return }
    var activity: IOPMAssertionID = 0
    IOPMAssertionDeclareUserActivity("Context test pictures" as CFString, kIOPMUserActiveLocal, &activity)
    defer { IOPMAssertionRelease(activity) }
    let end = ContinuousClock.now + .seconds(60)
    while CGDisplayIsAsleep(display) != 0 {
        guard ContinuousClock.now < end else { throw BoardPictureError.displayAsleep }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }
}

private extension NSBitmapImageRep {
    /// Nothing in it at all: the window server has no drawing of the window yet.
    var isClear: Bool {
        guard let bitmapData, samplesPerPixel == 4 else { return true }
        for y in stride(from: 0, to: pixelsHigh, by: 4) {
            for x in stride(from: 0, to: pixelsWide, by: 4) where bitmapData[y * bytesPerRow + x * 4 + 3] != 0 { return false }
        }
        return true
    }
}

/// A process may take pictures of its own windows without asking anybody. The
/// function for it works on macOS 26 but is no longer in the Swift headers, and
/// the test windows refuse `alphaValue`, so both are looked up by name.
@MainActor
private struct WindowServer {
    typealias Picture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    typealias Connection = @convention(c) () -> Int32
    typealias SetAlpha = @convention(c) (Int32, UInt32, Float) -> Int32

    static let shared = WindowServer()

    private let take: Picture
    private let connection: Connection
    private let alpha: SetAlpha

    private init?() {
        let graphics = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY)
        let server = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        guard let take = dlsym(graphics, "CGWindowListCreateImage"), let connection = dlsym(server, "SLSMainConnectionID"),
              let alpha = dlsym(server, "SLSSetWindowAlpha") else { return nil }
        self.take = unsafeBitCast(take, to: Picture.self)
        self.connection = unsafeBitCast(connection, to: Connection.self)
        self.alpha = unsafeBitCast(alpha, to: SetAlpha.self)
    }

    func setAlpha(of window: UInt32, to value: Float) { _ = alpha(connection(), window, value) }

    /// The window alone, without its shadow, whatever the display's scale and colours.
    func picture(of window: UInt32, size: NSSize) -> NSBitmapImageRep? {
        let only = CGWindowListOption.optionIncludingWindow.rawValue
        let how = CGWindowImageOption([.boundsIgnoreFraming, .bestResolution]).rawValue
        guard let image = take(.null, only, window, how)?.takeRetainedValue(),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: CGSize(width: context.width, height: context.height)))
        return context.makeImage().map(NSBitmapImageRep.init(cgImage:))
    }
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
        controller.appendToCurrent("# Larkspur kickoff\nPriya, Tom and Ada on the call\nstart Jan 11, two weeks\nweb app + VPN portal, **not** payroll\ntests after 8pm only\nreport to Priya, not the board\nwho owns the jump box? ask To")
        controller.render()
        controller.chrome.pointer(nil, height: boardWindowSize.height)
        // Text that comes in from elsewhere leaves the caret on the title.
        let tv = try #require(ContextTextView.active)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        let url = try boardPicture(window, 1)
        window.appearance = nil
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    /// What a scroll view, a list and a table hold must be in the picture: with
    /// `cacheDisplay` they came out blank on macOS 26.
    @Test func thePictureHasWhatIsInsideScrollViewsAndLists() throws {
        struct Sample: View {
            var body: some View {
                HStack(spacing: 0) {
                    ScrollView { Color(.sRGB, red: 1, green: 0, blue: 0).frame(height: 900) }.frame(width: 100)
                    List { Color(.sRGB, red: 0, green: 1, blue: 0).frame(height: 900).listRowInsets(EdgeInsets()) }
                        .listStyle(.plain).frame(width: 100)
                    Color(.sRGB, red: 0, green: 0, blue: 1).frame(width: 100)
                }
            }
        }
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        window.contentView = NSHostingView(rootView: Sample())
        window.orderFront(nil)
        let level = window.level, alpha = window.alphaValue
        let picture = try windowPicture(window)
        #expect(window.level == level && window.alphaValue == alpha)
        #expect(picture.pixelsWide == 300 && picture.pixelsHigh == Int(window.frame.height))
        func color(_ x: Int) -> [Int] {
            guard let c = picture.colorAt(x: x, y: picture.pixelsHigh - 100) else { return [] }
            return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 4).rounded()) }
        }
        #expect(color(50) == [4, 0, 0], "a scroll view")
        #expect(color(150) == [0, 4, 0], "a list")
        #expect(color(250) == [0, 0, 4], "no scroll view")
    }

    /// Without the variable, the helper refuses rather than writing anywhere.
    @Test(.enabled(if: !boardPicturesEnabled)) func helperNeedsTheFolder() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        #expect(throws: BoardPictureError.self) { try boardPicture(window, 99) }
    }
}

