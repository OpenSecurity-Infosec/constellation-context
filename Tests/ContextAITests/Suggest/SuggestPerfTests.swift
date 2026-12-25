@testable import ContextAI
import Foundation
import Testing

@Suite struct SuggestPerfTests {
    /// Cost of the moment rules per key in a 1 MB note. The shape is
    /// built once (as `Suggester` caches it per document); each call
    /// then does a binary search plus line-local work. The timed
    /// inputs are the current line up to the cursor — exactly what
    /// `moment(before:after:)` reads — so the number excludes the
    /// caller's own substring extraction. Numbers are printed for
    /// the report. Run with `-c release` for release timings.
    @Test func momentCostPerKeyInOneMegabyteNote() {
        let paragraph = "The quarterly review covered hiring, budgets and the launch plan in detail. "
        // Build in one allocation: repeated `+=` on a growing String
        // is O(n^2) and would dominate the test, not the rules.
        let unit = paragraph + "\n\n"
        let document = String(repeating: unit, count: 1_000_000 / unit.count + 1)

        let buildStart = ContinuousClock.now
        let shape = SuggestNoteShape(document: document)
        let buildElapsed = buildStart.duration(to: ContinuousClock.now)
        #expect(document.count >= 1_000_000)

        let lines = document.components(separatedBy: "\n")
        var probes: [(before: String, after: String, line: Int)] = []
        for lineIndex in stride(from: 10, to: lines.count - 10, by: 101) {
            let lineText = lines[lineIndex]
            guard !lineText.isEmpty else { continue }
            probes.append((lineText, "\n" + lines[lineIndex + 1], lineIndex))
        }
        #expect(probes.count > 50)

        var sink = 0
        for probe in probes {
            sink += SuggestRules.moment(before: probe.before, after: probe.after, shape: shape, cursorLine: probe.line).rawValueForTest
        }
        let start = ContinuousClock.now
        let iterations = 200
        for _ in 0..<iterations {
            for probe in probes {
                sink += SuggestRules.moment(before: probe.before, after: probe.after, shape: shape, cursorLine: probe.line).rawValueForTest
            }
        }
        let elapsed = start.duration(to: ContinuousClock.now)
        let calls = probes.count * (iterations + 1)
        let perCallMicros = (Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18) * 1e6 / Double(calls)
        let buildMillis = (Double(buildElapsed.components.seconds) + Double(buildElapsed.components.attoseconds) / 1e18) * 1e3
        print("suggest-perf: \(document.count) chars, \(shape.lineCount) lines, shape build \(buildMillis) ms once, \(calls) calls, \(perCallMicros) us/call, sink=\(sink)")
        #expect(sink > 0)
    }
}

private extension SuggestMoment {
    var rawValueForTest: Int {
        switch self {
        case .sentenceEnd: 1
        case .midSentence: 2
        case .emptyLine: 3
        case .none: 0
        }
    }
}
