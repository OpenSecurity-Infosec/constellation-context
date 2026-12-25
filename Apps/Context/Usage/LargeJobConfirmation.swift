import AppKit
import Foundation

/// The window one AI action was started from, carried by the task
/// that runs that action. Each request owns its window value: an
/// earlier action ending cannot take away a later one's question,
/// because nothing shared is set to nil when a run finishes.
final class LargeJobWindowBox: @unchecked Sendable {
    weak var window: NSWindow?
    init(_ window: NSWindow?) { self.window = window }
}

enum LargeJobWindow {
    /// Set by `AIFlow.runAI` around the one action's work, so the
    /// meter's confirm closure (which runs in that same task) asks
    /// at that action's own window.
    @TaskLocal static var current: LargeJobWindowBox?
}

/// The yes before a large job (card M3, point 3). The meter calls
/// its `Confirm` closure only for a foreground call over `askOver`;
/// background jobs never reach here. The question is asked as a
/// sheet on the window where the action was started, carried into
/// `ask` with the request — never through a shared mutable window.
/// Waiting suspends instead of blocking the main thread, and
/// cancelling the waiting task ends the sheet and answers no.
@MainActor
final class LargeJobConfirmation {
    static let shared = LargeJobConfirmation()

    /// Presentation override for tests. The production sheet is the
    /// default; a presenter must answer false promptly when its
    /// task is cancelled, as the sheet does.
    var presenter: (@MainActor (_ message: String, _ window: NSWindow) async -> Bool)?

    static func message(tokens: Int) -> String {
        "This job will use about \(UsageFormatting.full(tokens)) tokens. Run it?"
    }

    /// The alert for one question. Cancel is added first and
    /// carries the Esc key equivalent; Run is an ordinary button
    /// with no key equivalent, so it takes a click, or Tab to it
    /// and Space. Return needs code, not configuration: AppKit
    /// gives a default button the Return key and rewrites that
    /// button's key equivalent to Return, so Cancel cannot be
    /// both the default button and the Esc button. `Request`
    /// therefore intercepts Return and Esc key-downs on the sheet
    /// itself (see `isCancelKey`) and answers Cancel for both.
    static func makeAlert(message: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = message
        alert.alertStyle = .informational
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Run")
        return alert
    }

    /// Whether a key-down presses Cancel on the question sheet:
    /// Esc (53), Return (36) and keypad Enter (76) do; Space (49),
    /// which activates a Tab-focused Run button, does not.
    static func isCancelKey(keyCode: UInt16) -> Bool {
        keyCode == 53 || keyCode == 36 || keyCode == 76
    }

    /// Asks at the window of the action running in this task.
    /// False when that action has no window, or the wait is
    /// cancelled: silence is never yes.
    func ask(tokens: Int) async -> Bool {
        await ask(tokens: tokens, window: LargeJobWindow.current?.window)
    }

    /// Asks at `window`. Every call is its own request with its own
    /// continuation and sheet state, so two overlapping actions
    /// never refuse or answer for each other, in either end order.
    func ask(tokens: Int, window: NSWindow?) async -> Bool {
        guard !Task.isCancelled, let window else { return false }
        let text = Self.message(tokens: tokens)
        if let presenter {
            return await presenter(text, window)
        }
        let request = Request(parent: window)
        return await request.run(message: text)
    }

    /// One question's state: its continuation, its sheet and the
    /// observer that ends the sheet if the parent window closes.
    @MainActor
    final class Request {
        private let parent: NSWindow
        /// The alert is retained for the whole question: AppKit
        /// keeps the sheet panel, but the `NSAlert` that owns its
        /// buttons must live until the sheet ends.
        private var alert: NSAlert?
        private var continuation: CheckedContinuation<Bool, Never>?
        private var sheetWindow: NSWindow?
        private var closeObserver: NSObjectProtocol?
        private var keyMonitor: Any?
        private var finished = false

        init(parent: NSWindow) { self.parent = parent }

        func run(message: String) async -> Bool {
            let alert = LargeJobConfirmation.makeAlert(message: message)
            self.alert = alert
            let box = LargeJobRequestBox()
            box.request = self
            return await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    self.continuation = continuation
                    self.observeParentClose()
                    self.installKeyMonitor(sheet: alert.window, box: box)
                    alert.beginSheetModal(for: parent) { [weak self] response in
                        guard let self else { return }
                        self.sheetWindow = nil
                        // First button added is Cancel.
                        self.resume(response != .alertFirstButtonReturn)
                    }
                    self.sheetWindow = alert.window
                }
            } onCancel: {
                Task { @MainActor in box.request?.cancel() }
            }
        }

        /// Return and Esc press Cancel on this sheet (Run takes a
        /// click, or Tab and Space); other keys pass through. The
        /// monitor runs before the event reaches the sheet, and
        /// returning nil consumes the key-down so AppKit cannot
        /// also activate a button for it.
        private func installKeyMonitor(sheet: NSWindow, box: LargeJobRequestBox) {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.window === sheet, LargeJobConfirmation.isCancelKey(keyCode: event.keyCode) else {
                    return event
                }
                Task { @MainActor in box.request?.cancel() }
                return nil
            }
        }

        /// If the window the sheet hangs from closes while it is
        /// up, the sheet ends with it and the answer is no — never
        /// a question left unanswered for ever.
        private func observeParentClose() {
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: parent,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.cancel() }
            }
        }

        /// Ends this request as Cancel, for task cancellation and
        /// for its parent window closing. The sheet is ended
        /// through its own `sheetParent`.
        func cancel() {
            guard !finished, continuation != nil else { return }
            if let sheetWindow, let sheetParent = sheetWindow.sheetParent {
                sheetParent.endSheet(sheetWindow, returnCode: .alertFirstButtonReturn)
            } else {
                resume(false)
            }
        }

        private func resume(_ answer: Bool) {
            guard !finished else { return }
            finished = true
            if let closeObserver {
                NotificationCenter.default.removeObserver(closeObserver)
                self.closeObserver = nil
            }
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
            sheetWindow = nil
            self.alert = nil
            let pending = continuation
            continuation = nil
            pending?.resume(returning: answer)
        }
    }

}

/// Hands one request to a cancellation handler, which runs off the
/// main actor and so cannot capture the request itself.
final class LargeJobRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: LargeJobConfirmation.Request?
    var request: LargeJobConfirmation.Request? {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}
