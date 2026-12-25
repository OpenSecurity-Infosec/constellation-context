import AppKit

/// Keeps a small window's controller alive while its window is open, and lets
/// it go when the window closes. Also turns off AppKit's old habit of
/// freeing a closed window that Swift still holds, which crashed the app.
@MainActor
final class WindowKeeper: NSObject, NSWindowDelegate {
    private static var open: [ObjectIdentifier: WindowKeeper] = [:]
    private let owner: AnyObject

    private init(owner: AnyObject) { self.owner = owner }

    /// Call each time the window is shown. Close it with `close()`, not
    /// `orderOut`, or its controller stays.
    static func keep(_ owner: AnyObject, whileOpen window: NSWindow) {
        guard open[ObjectIdentifier(window)] == nil else { return }
        let keeper = WindowKeeper(owner: owner)
        window.isReleasedWhenClosed = false
        window.delegate = keeper
        open[ObjectIdentifier(window)] = keeper
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        window.delegate = nil
        Self.open[ObjectIdentifier(window)] = nil
    }
}
