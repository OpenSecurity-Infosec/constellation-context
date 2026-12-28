import AppKit

/// Where and how big the main windows open. The design draws a window of
/// 1180 by 760; a smaller screen gets the largest window that fits. A saved
/// frame wins afterwards, but never one that has left every screen.
@MainActor
enum WindowPlacement {
    static let designSize = NSSize(width: 1180, height: 760)
    /// Room kept around a window that is cut down to fit a screen.
    static let screenMargin: CGFloat = 24
    static let leastSize = NSSize(width: 360, height: 240)

    /// The design size, or the most of it that fits in the visible screen.
    static func fittedSize(in visible: NSRect) -> NSSize {
        NSSize(
            width: max(leastSize.width, min(designSize.width, visible.width - 2 * screenMargin)),
            height: max(leastSize.height, min(designSize.height, visible.height - 2 * screenMargin))
        )
    }

    /// The first screen's visible area, which is where a new window goes.
    static var primaryVisible: NSRect {
        (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    /// A frame that is on a screen: the same one when most of it already is,
    /// otherwise the same size (cut to fit) centred on the first screen.
    static func onScreen(_ frame: NSRect, screens: [NSRect]) -> NSRect {
        let area = frame.width * frame.height
        let shown = screens.map { $0.intersection(frame) }.filter { !$0.isNull }.map { $0.width * $0.height }.max() ?? 0
        let header = NSRect(x: frame.minX, y: frame.maxY - 40, width: frame.width, height: 40)
        let grabbable = screens.contains { $0.intersects(header) && $0.intersection(header).width >= 80 }
        if area > 0, shown >= area * 0.5, grabbable { return frame }
        let visible = screens.first ?? primaryVisible
        let size = NSSize(width: min(frame.width, visible.width), height: min(frame.height, visible.height))
        return NSRect(
            x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
            width: size.width, height: size.height
        )
    }

    /// Opens `window` at its saved place, or centred at the design size, and
    /// remembers it from now on under `autosaveName`, if there is one.
    static func place(_ window: NSWindow, autosaveName: String?) {
        window.setContentSize(fittedSize(in: primaryVisible))
        window.center()
        // Restores the saved frame when there is one.
        if let autosaveName { window.setFrameAutosaveName(autosaveName) }
        let fixed = onScreen(window.frame, screens: NSScreen.screens.map(\.visibleFrame))
        if fixed != window.frame { window.setFrame(fixed, display: false) }
    }
}
