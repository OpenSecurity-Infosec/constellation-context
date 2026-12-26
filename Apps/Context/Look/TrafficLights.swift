import AppKit

/// Puts the three window buttons where the design draws them: 12-point
/// circles 20 apart, the first centered 23 from the window's left edge and 22
/// from its top. The buttons stay AppKit's own (colors, hover glyphs, the
/// full-screen behaviour); only their places change, and AppKit's habit of
/// putting them back is answered each time it does.
@MainActor
final class TrafficLights: NSObject {
    static let firstCenterX: CGFloat = 23, centerY: CGFloat = 22, spacing: CGFloat = 20

    private weak var window: NSWindow?
    private nonisolated(unsafe) var watching: [NSObjectProtocol] = []
    private var isPlacing = false
    private nonisolated(unsafe) static var key = 0

    /// Only a window whose content runs under a hidden title, as the boards
    /// draw it. One with a plain title bar keeps AppKit's own places.
    static func isDrawnLikeTheBoards(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.titled) && window.styleMask.contains(.fullSizeContentView) && window.titleVisibility == .hidden
    }

    /// One call per window; more are harmless.
    static func attach(to window: NSWindow?) {
        guard let window, isDrawnLikeTheBoards(window), objc_getAssociatedObject(window, &key) == nil else { return }
        let lights = TrafficLights(window)
        objc_setAssociatedObject(window, &key, lights, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        lights.place()
    }

    private init(_ window: NSWindow) {
        self.window = window
        super.init()
        let center = NotificationCenter.default
        let names: [NSNotification.Name] = [
            NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didExitFullScreenNotification,
            NSWindow.didBecomeKeyNotification, NSWindow.didChangeScreenNotification,
        ]
        for name in names {
            watching.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            })
        }
        // AppKit lays the title bar out again on its own turns.
        for kind in Self.kinds {
            guard let button = window.standardWindowButton(kind), let bar = button.superview else { continue }
            bar.postsFrameChangedNotifications = true
            watching.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: bar, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            })
            break
        }
    }

    deinit { watching.forEach(NotificationCenter.default.removeObserver) }

    private static let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    /// Where button `index` goes, as the frame's origin in `bar`, whose
    /// height is `barHeight` and whose top is the window's top.
    static func origin(index: Int, size: NSSize, barHeight: CGFloat) -> NSPoint {
        let centerX = firstCenterX + CGFloat(index) * spacing
        return NSPoint(x: (centerX - size.width / 2).rounded(), y: (barHeight - centerY - size.height / 2).rounded())
    }

    func place() {
        guard !isPlacing, let window, Self.isDrawnLikeTheBoards(window), !window.styleMask.contains(.fullScreen) else { return }
        isPlacing = true
        defer { isPlacing = false }
        for (index, kind) in Self.kinds.enumerated() {
            guard let button = window.standardWindowButton(kind), let bar = button.superview else { continue }
            // The title bar's top is the window's top.
            let origin = Self.origin(index: index, size: button.frame.size, barHeight: bar.frame.height)
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }
}
