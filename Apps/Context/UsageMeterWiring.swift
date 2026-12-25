import AppKit
import ContextAI
import ContextDomain
import ContextMeter
import Foundation

/// The one usage meter for the app, shared by every `ModelClient`
/// `AIConfig` makes so reservations and day totals are never split
/// across instances. The composition root lives here, not in a view:
/// views never touch the disk. The Usage tab (card M3) reads the
/// meter through `UsageTabModel`; this file only composes them.
///
/// The usage file is `~/Library/Application Support/ConstellationContext/usage.sqlite`.
/// Creating the recorder and meter touches no disk: the recorder's
/// worker opens and migrates the file off the main thread and loads
/// confirmed day totals into the meter. If the file cannot be used,
/// the worker retries with back-off and keeps rows in memory;
/// foreground calls still run and count, background jobs wait with
/// their own reason (see `ModelError.usageStoreUnavailable`).
///
/// Rules are handed over as a value: the meter never reads
/// `ContextSettings.shared` itself (the settings panel writes that
/// on the main actor -- a data race). `refreshRules()` runs on the
/// main thread when a usage setting changes (the panel's relayer)
/// and again whenever a client is made, updating the meter's copy.
///
/// Two app instances running at once each keep their own in-memory
/// reservations and day totals, so each enforces the limit on its
/// own calls; rows still land in the one shared file. Accepted:
/// the alternative is cross-process reservation, which a meter
/// should not need.
///
/// On quit, `NSApplication.willTerminateNotification` hands the
/// recorder the reservations of calls still running (stored as
/// estimated rows) and runs one bounded flush -- at most a second,
/// then whatever is left goes to the side file the next launch
/// imports exactly once.
enum UsageMetering {
    static let recorder: UsageRecorder = {
        let directory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ConstellationContext", isDirectory: true)
        return UsageRecorder(path: directory.appendingPathComponent("usage.sqlite").path)
    }()

    static let meter = Meter(
        recorder: recorder,
        // The initial value, read where the shared meter is first
        // touched (in practice the main thread, from `AIFlow`);
        // `refreshRules` keeps it current afterwards.
        rules: ContextSettings.shared.usage,
        // A foreground call over the ask-before limit asks the
        // person at the window where it was started (card M3);
        // with no such window the answer is no. Background jobs
        // never reach this closure.
        confirm: { tokens in
            let confirmer = await MainActor.run { LargeJobConfirmation.shared }
            return await confirmer.ask(tokens: tokens)
        }
    )

    /// Copies the current usage rules from the shared settings into
    /// the meter. Must run on the main thread (where the panel
    /// writes the shared settings); off the main thread it leaves
    /// the meter's copy alone rather than racing the panel.
    static func refreshRules() {
        guard Thread.isMainThread else { return }
        meter.updateRules(ContextSettings.shared.usage)
        meter.setPaused(ContextSettings.shared.usage.paused)
    }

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
            // Rows for calls still running, then one bounded flush
            // (at most a second, then the side file) -- quit never
            // waits row by row on a locked file.
            recorder.finishAtQuit(reservationRows: meter.reservationRows())
        }
    }
}
