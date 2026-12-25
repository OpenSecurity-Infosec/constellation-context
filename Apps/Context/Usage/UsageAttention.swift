import Foundation
import Observation

/// Whether today's token limit is reached, for the corner control's
/// dot. `CanvasControls.swift` belongs to another card: the pilot
/// draws the dot there — as a small badge on the "More" control in
/// the top-right corner — whenever `isAtLimit` is true. This card
/// only owns the value, watched by the Usage tab's model.
@MainActor
@Observable
final class UsageAttention {
    static let shared = UsageAttention()

    /// True while today's accounted tokens are at or over a non-zero
    /// daily limit.
    var isAtLimit = false

    func update(todayTokens: Int?, dailyLimit: Int) {
        isAtLimit = dailyLimit > 0 && (todayTokens ?? 0) >= dailyLimit && todayTokens != nil
    }
}

/// Tells an open Usage tab to re-read after a settled call, at
/// midnight, or when its window shows again. Bumps are batched: at
/// most one refresh a second reaches the tab, however many calls
/// settle at once; a bump inside the second is held and delivered
/// when the second is up.
@MainActor
@Observable
final class UsageRefresher {
    static let shared = UsageRefresher()

    private(set) var counter = 0

    @ObservationIgnored private var lastBump: Date?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private let nowProvider: @Sendable () -> Date

    init(nowProvider: @escaping @Sendable () -> Date = { Date() }) {
        self.nowProvider = nowProvider
    }

    func bump() {
        let now = nowProvider()
        if let last = lastBump, now.timeIntervalSince(last) < 1 {
            guard pending == nil else { return }
            let remaining = 1 - now.timeIntervalSince(last)
            pending = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(remaining))
                guard let self, !Task.isCancelled else { return }
                pending = nil
                lastBump = nowProvider()
                counter += 1
            }
            return
        }
        lastBump = now
        counter += 1
    }
}
