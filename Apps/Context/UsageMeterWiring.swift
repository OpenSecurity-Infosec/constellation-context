import AppKit
import ContextAI
import ContextDomain
import ContextMeter
import Foundation

/// The one usage meter for the app, shared by every `ModelClient`
/// `AIConfig` makes so reservations and day totals are never split
/// across instances. The composition root lives here, not in a view:
/// views never touch the disk. No screen reads the meter yet (card
/// M3); this only counts and holds calls to the limits.
///
/// The usage file is `~/Library/Application Support/ConstellationContext/usage.sqlite`.
/// It cannot be rebuilt, so if it cannot be opened the recorder
/// keeps counts in memory for the session (foreground calls still
/// run; background jobs wait) instead of deleting or recreating it.
///
/// On quit, `NSApplication.willTerminateNotification` drains the
/// writer queue synchronously, so queued rows reach the file before
/// the process exits.
enum UsageMetering {
    static let recorder: UsageRecorder = {
        let directory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ConstellationContext", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return UsageRecorder(path: directory.appendingPathComponent("usage.sqlite").path)
    }()

    static let meter = Meter(
        recorder: recorder,
        // Re-read on every call, so a limit changed in Settings
        // applies to the next call without rebuilding the client.
        rules: { ContextSettings.shared.usage },
        // No confirmation screen exists yet (card M3), so a call over
        // the ask-before limit is refused with a plain sentence.
        confirm: { _ in false }
    )

    private nonisolated(unsafe) static var terminateObserver: NSObjectProtocol?

    static var sink: UsageSink {
        flushOnQuit()
        return meter.makeSink()
    }

    static var gate: ModelGate {
        flushOnQuit()
        return meter.makeGate()
    }

    /// Flushes pending usage rows on quit. Called once, lazily, the
    /// first time the shared meter is used.
    static func flushOnQuit() {
        guard terminateObserver == nil else { return }
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil, queue: nil
        ) { _ in
            recorder.flush()
        }
    }
}
