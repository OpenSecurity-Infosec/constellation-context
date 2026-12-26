import Foundation

/// How a copy of a skill in another app compares with the skill here.
public enum CopyState: Equatable, Sendable {
    /// Both sides are the same.
    case same
    /// Only this side changed since Context last wrote the copy. Can update.
    case behind
    /// Only the other app's copy changed. Never overwritten.
    case editedThere
    /// Both changed, or Context cannot say what it last wrote. Never overwritten.
    case bothEdited
    /// The other app has no copy.
    case gone
}

/// `sent` is the fingerprint from the last time Context wrote the copy.
/// `there` is nil when the other app has no copy.
public func copyState(here: String, sent: String, there: String?) -> CopyState {
    guard let there else { return .gone }
    if there == here { return .same }
    switch (here == sent, there == sent) {
    case (false, true): return .behind
    case (true, false): return .editedThere
    default: return .bothEdited
    }
}
