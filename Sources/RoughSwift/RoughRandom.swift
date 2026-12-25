import Foundation

/// Park-Miller linear congruential generator matching `rough.js`:
/// `seed = (seed * 48271) % 2147483647`.
public struct RoughRandom: Sendable, Equatable {
    public static let modulus: UInt64 = 2_147_483_647
    public static let multiplier: UInt64 = 48_271

    private var state: UInt64

    public init(seed: UInt32) {
        let normalized = UInt64(seed) % Self.modulus
        self.state = normalized == 0 ? 1 : normalized
    }

    /// Advances the generator and returns the next value in `0..<1`.
    public mutating func next() -> Double {
        state = (state * Self.multiplier) % Self.modulus
        return Double(state) / Double(Self.modulus)
    }

    /// Next signed value in `-1...1`.
    public mutating func nextSigned() -> Double {
        next() * 2 - 1
    }

    /// Current raw seed value (useful for deterministic sub-streams).
    public var currentSeed: UInt32 {
        UInt32(truncatingIfNeeded: state)
    }
}
