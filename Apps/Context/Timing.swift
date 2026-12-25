import Foundation

/// The clock, and a call some time from now. Tests have their own, so none of
/// them waits for a moment to pass.
@MainActor
struct Timing {
    var now: @Sendable () -> Date
    /// Returns what calls it off.
    var after: (TimeInterval, @escaping @MainActor () -> Void) -> (() -> Void)

    static let real = Timing(now: { Date() }) { delay, work in
        let item = DispatchWorkItem { MainActor.assumeIsolated(work) }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return { item.cancel() }
    }
}
