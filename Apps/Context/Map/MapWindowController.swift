import AppKit
import ContextIndex
import ContextStore

/// The window of the live map (Window menu). It looks for new look-ups while it
/// is on screen, and lets go of everything when it closes.
@MainActor
final class MapWindowController {
    let window: NSWindow
    let model: MapModel
    let view: MapView
    private var observers: [NSObjectProtocol] = []

    init(model: MapModel, index: AppIndex? = nil, pause: Duration = .seconds(1), openNote: @escaping (String) -> Bool) {
        self.model = model
        view = MapView(model: model)
        view.openNote = openNote
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Live Map"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.contentMinSize = NSSize(width: 640, height: 440)
        window.backgroundColor = ContextTheme.color(.deep)
        TrafficLights.attach(to: window)
        window.contentView = view
        window.initialFirstResponder = view
        window.center()
        WindowKeeper.keep(self, whileOpen: window)
        let center = NotificationCenter.default
        observers = [
            // The list of what no AI sees has no notice of its own, so coming
            // back to the map asks again.
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak model] _ in
                MainActor.assumeIsolated { model?.notesChanged() }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak model] _ in
                MainActor.assumeIsolated { model?.stop() }
            },
        ]
        if let index {
            observers.append(center.addObserver(forName: AppIndex.changed, object: index, queue: .main) { [weak model] _ in
                MainActor.assumeIsolated { model?.notesChanged() }
            })
        }
        model.start(every: pause) { [weak window] in window.map { $0.isVisible && !$0.isMiniaturized } ?? false }
    }

    isolated deinit {
        model.stop()
        observers.forEach(NotificationCenter.default.removeObserver)
    }
}
