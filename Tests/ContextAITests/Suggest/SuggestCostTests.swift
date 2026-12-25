import AppKit
import ContextAI
import Foundation
import Testing

@Suite @MainActor struct SuggestCostTests {
    /// An hour of writing with thinking pauses, through the real engine,
    /// counted as the usage records count it. Prints the table.
    @Test func tokensInAWritingHour() async {
        let words = "the plan for spring needs one more week because our supplier moved its delivery and nobody told us until friday".split(separator: " ")
        for (name, thinkChance) in [("steady", 4), ("thoughtful", 12)] {
            for pageTokens in [1000, 2000, 4000] {
                for systemTokens in [100, 3900] {
                    var set = SuggestSettings(); set.pageLimit = pageTokens * 4
                    var parts = SuggestParts(); parts.samples = String(repeating: "word ", count: max(0, systemTokens - 100) * 4 / 5)
                    let d = Desk(reply: "and we will see what the others say about it", delay: 900, settings: set, parts: parts)
                    var r = SuggestRandomTests.Random(state: 40), typed = 0
                    let text = NSMutableString(string: String(repeating: "An earlier line of the same page is here.\n", count: 500))
                    func tell() { d.s.update(text: text, selection: NSRange(location: text.length, length: 0), isComposing: false) }
                    while d.clock.time < 3_600_000 {
                        for paragraph in 0..<(3 + r.below(4)) {
                            let count = 7 + r.below(14)
                            for i in 0..<count {
                                for c in words[r.below(words.count)] { text.append(String(c)); tell(); await d.pass(90 + r.below(160)) }
                                typed += 1
                                text.append(i == count - 1 ? "." : " "); tell()
                                await d.pass(i == count - 1 ? 600 + r.below(4000) : r.below(100) < thinkChance ? 1000 + r.below(5000) : 120 + r.below(300))
                                if r.below(100) < 4 { text.deleteCharacters(in: NSRange(location: text.length - 1, length: 1)); tell(); await d.pass(300); text.append(" "); tell() }
                            }
                            _ = paragraph; text.append(" "); tell()
                        }
                        text.append("\n"); tell(); await d.pass(3000 + r.below(25_000))
                    }
                    let use = d.usage, cancelled = use.filter { $0.outcome == .cancelled }.count
                    print("suggest-cost \(name) page \(pageTokens) other \(systemTokens): \(typed) words, \(use.count) requests, \(cancelled) cancelled, \(use.map(\.use.total).reduce(0, +)) tokens")
                    #expect(use.count > 50)
                }
            }
        }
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
