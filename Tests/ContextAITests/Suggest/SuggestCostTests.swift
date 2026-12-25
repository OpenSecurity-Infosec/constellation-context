import AppKit
import ContextAI
import Foundation
import Testing

@Suite(.timeLimit(.minutes(120))) @MainActor struct SuggestCostTests {
    /// Ten minutes of writing with thinking pauses, through the real
    /// engine, counted as the usage records count it.
    @Test func tokensWhileWriting() async {
        let words = "the plan for spring needs one more week because our supplier moved its delivery and nobody told us until friday".split(separator: " ")
        let d = Desk(reply: "and we will see what the others say about it", delay: 900)
        var r = SuggestRandomTests.Random(state: 40)
        let text = NSMutableString(string: String(repeating: "An earlier line of the same page is here.\n", count: 200))
        func tell() { d.s.update(text: text, selection: NSRange(location: text.length, length: 0), isComposing: false) }
        while d.clock.time < 600_000 {
            for _ in 0..<(3 + r.below(4)) {
                let count = 7 + r.below(14)
                for i in 0..<count {
                    for c in words[r.below(words.count)] { text.append(String(c)); tell(); await d.pass(90 + r.below(160)) }
                    text.append(i == count - 1 ? ". " : " "); tell()
                    await d.pass(i == count - 1 ? 600 + r.below(4000) : r.below(100) < 4 ? 1000 + r.below(5000) : 120 + r.below(300))
                }
            }
            text.append("\n"); tell(); await d.pass(3000 + r.below(25_000))
        }
        let use = d.usage, tokens = use.map(\.use.total).reduce(0, +)
        print("suggest-cost: \(use.count) requests, \(tokens) tokens in ten minutes")
        #expect((10...45).contains(use.count)); #expect(tokens < use.count * 1300)
    }

    /// One key costs the same in a small note as in a large one. CPU time
    /// of this thread, so a busy Mac doesn't matter.
    @Test func aKeyReadsOnlyNearTheCursor() async {
        func middle(ofKeysIn lines: Int) async -> Double {
            let d = Desk(reply: String(repeating: "a", count: 120)), storage = NSTextStorage(string: String(repeating: "Größere Wörter 🎉 are here.\n", count: lines) + "Done. ")
            func update() { d.s.update(text: storage.mutableString, selection: NSRange(location: storage.length, length: 0), isComposing: false) }
            update(); await d.pass(700); #expect(d.shown != nil)
            var times: [UInt64] = []
            for i in 0..<200 {
                storage.append(NSAttributedString(string: i < 100 ? "a" : "x"))
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID); update(); times.append(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start)
            }
            return Double(times.sorted()[100]) / 1e6
        }
        let small = await middle(ofKeysIn: 300), large = await middle(ofKeysIn: 40_000)
        print("suggest-cost key: \(small) ms small, \(large) ms large")
        #expect(large < small * 20)
    }
}
