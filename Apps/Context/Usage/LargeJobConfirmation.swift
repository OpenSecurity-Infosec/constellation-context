import AppKit
import Foundation

/// The yes before a large job (card M3, point 3). The meter calls
/// its `Confirm` closure only for a foreground call over `askOver`;
/// background jobs never reach here. The question is asked as a
/// sheet on the window where the action was started — the caller
/// sets `window` before starting the work — with Cancel as the
/// safe (default) button, so pressing Return cancels. Waiting
/// suspends instead of blocking the main thread, and cancelling
/// the waiting task ends the sheet and answers no.
@MainActor
final class LargeJobConfirmation {
    static let shared = LargeJobConfirmation()

    /// The window the current action was started from. Set by
    /// `AIFlow.runAI` before the call and cleared when it ends.
    weak var window: NSWindow?

    /// Presentation override for tests. The production sheet is the
    /// default; a presenter must answer false promptly when its
    /// task is cancelled, as the sheet does.
    var presenter: (@MainActor (_ message: String, _ window: NSWindow) async -> Bool)?

    private var continuation: CheckedContinuation<Bool, Never>?
    private var sheetWindow: NSWindow?
    private var isAsking = false

    static func message(tokens: Int) -> String {
        "This job will use about \(UsageFormatting.full(tokens)) tokens. Run it?"
    }

    /// Asks the person. Returns false when there is no window to ask
    /// at, when a question is already showing, or when the wait is
    /// cancelled: silence is never yes.
    func ask(tokens: Int) async -> Bool {
        guard !Task.isCancelled, let window, !isAsking else { return false }
        isAsking = true
        defer { isAsking = false }
        let text = Self.message(tokens: tokens)
        if let presenter {
            return await presenter(text, window)
        }
        return await sheet(message: text, window: window)
    }

    private func sheet(message: String, window: NSWindow) async -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.alertStyle = .informational
        // Added first, so Cancel is the default button: Return
        // cancels, and Run is the choice that takes a click.
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Run")
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                self.continuation = continuation
                alert.beginSheetModal(for: window) { [weak self] response in
                    guard let self else { return }
                    self.sheetWindow = nil
                    // First button added is Cancel.
                    self.resume(response != .alertFirstButtonReturn)
                }
                self.sheetWindow = alert.window
            }
        } onCancel: {
            // The sheet only ever runs on `shared` (ask() is called
            // there in production); cancellation cannot capture self.
            Task { @MainActor in LargeJobConfirmation.shared.cancelPending() }
        }
    }

    /// Ends a showing sheet as Cancel, for task cancellation.
    func cancelPending() {
        guard continuation != nil else { return }
        if let sheetWindow, let window {
            window.endSheet(sheetWindow, returnCode: .alertFirstButtonReturn)
        } else {
            resume(false)
        }
    }

    private func resume(_ answer: Bool) {
        let pending = continuation
        continuation = nil
        pending?.resume(returning: answer)
    }
}
