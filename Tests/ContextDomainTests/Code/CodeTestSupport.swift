import ContextDomain
import Darwin
import Foundation

/// Every token, once the whole file is colored.
func allTokens(_ highlighter: CodeHighlighter) -> [CodeToken] {
    var highlighter = highlighter
    while highlighter.colorMore() != nil {}
    let colors = highlighter.colors(in: NSRange(location: 0, length: highlighter.lines.utf16Length))
    return colors.tokens(for: highlighter) ?? []
}

func allTokens(_ text: String, _ language: CodeLanguage) -> [CodeToken] {
    allTokens(CodeHighlighter(language: language, text: text))
}

/// The same edits on every run.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Processor time of this thread, which a busy Mac does not stretch.
func processorSeconds(_ work: () -> Void) -> Double {
    (0..<3).map { _ in
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        work()
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
    }.min() ?? 0
}

/// True if four times the size takes far less than the sixteen times that
/// quadratic work would.
func growsEvenly(_ size: Int, _ work: (Int) -> Void) -> Bool {
    let small = processorSeconds { work(size) }
    let large = processorSeconds { work(size * 4) }
    return large < max(small, 0.0005) * 9
}
