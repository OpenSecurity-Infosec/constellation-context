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
