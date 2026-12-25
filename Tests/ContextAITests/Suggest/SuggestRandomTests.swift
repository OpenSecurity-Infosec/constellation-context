@testable import ContextAI
import Foundation
import Testing

/// Deterministic RNG (SplitMix64) so every random run is exactly
/// reproducible from its printed seed.
struct SplitMix64: Sendable {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func int(_ bound: Int) -> Int {
        bound <= 0 ? 0 : Int(next() % UInt64(bound))
    }
}

@Suite @MainActor struct SuggestRandomTests {
    /// 400 sequences x 50 events = 20,000 random events against a
    /// simple reference document. After every event: what is shown
    /// continues the text at the cursor (anchor + consumed ==
    /// reference before-cursor), nothing shows after clear, and at
    /// most one automatic request is ever open at the transport.
    @Test func randomEventSequencesKeepInvariants() async {
        let totalEvents = 400 * 50
        for sequence in 0..<400 {
            let seed = UInt64(0x5EED_0000 + sequence)
            print("suggest-random seed=\(seed) sequence=\(sequence)")
            await runSequence(seed: seed, events: 50)
        }
        print("suggest-random total events=\(totalEvents)")
    }

    @MainActor
    func runSequence(seed: UInt64, events: Int) async {
        var rng = SplitMix64(state: seed)
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        transport.clock = clock
        transport.delayMilliseconds = 200
        let replies = [
            " and then some more words",
            " continues here now today",
            " more text follows onward",
            " final words land here",
        ]
        transport.replyFor = { _, index in replies[index % replies.count] }
        var settings = SuggestSettings()
        settings.waitMilliseconds = 300
        let suggester = Suggester(clients: [suggestClient(transport)], settings: settings, clock: clock)

        var chars = Array("Alpha beta gamma delta epsilon zeta.")
        var cursor = chars.count
        var composing = false
        var enabled = true

        func beforeText() -> String { String(chars[..<cursor]) }
        func afterText() -> String { String(chars[cursor...]) }
        func report() {
            suggester.contextChanged(document: String(chars), before: beforeText(), after: afterText())
        }
        func insert(_ text: String) {
            let word = Array(text)
            chars.insert(contentsOf: word, at: cursor)
            cursor += word.count
        }

        suggester.noteChanged(document: String(chars), before: beforeText(), after: afterText())
        report()

        for step in 0..<events {
            let event = rng.int(12)
            var wasClear = false
            switch event {
            case 0: // type a word at the cursor
                let word = ["next", "more", "then", "word", "alpha"][rng.int(5)]
                let text = (cursor > 0 && chars[cursor - 1] != " " && chars[cursor - 1] != "\n") ? " " + word : word
                suggester.typed(text)
                insert(text)
                report()
            case 1: // type a character
                let ch = Character(["x", "y", ".", " ", "🎉"][rng.int(5)])
                suggester.typed(String(ch))
                insert(String(ch))
                report()
            case 2: // sentence end, invites a suggestion
                insert(rng.int(2) == 0 ? "." : ". ")
                report()
            case 3: // move the cursor
                cursor = rng.int(chars.count + 1)
                report()
            case 4: // advance virtual time
                await clock.advance(byMilliseconds: rng.int(900))
                await pump(turns: 40)
            case 5: // take all
                if let taken = suggester.takeAll() {
                    // Reference: text before cursor grows by exactly taken.
                    let expected = beforeText() + taken
                    insert(taken)
                    #expect(beforeText() == expected, "seed \(seed) step \(step): takeAll text")
                }
                report()
            case 6: // take one word
                if let taken = suggester.takeOneWord() {
                    let expected = beforeText() + taken
                    insert(taken)
                    #expect(beforeText() == expected, "seed \(seed) step \(step): takeOneWord text")
                }
                report()
            case 7: // cycle models (single model: harmless)
                if rng.int(2) == 0 { suggester.nextModel() } else { suggester.previousModel() }
            case 8: // clear
                suggester.clear()
                wasClear = true
            case 9: // ask by hand, or toggle composing
                if rng.int(2) == 0 {
                    suggester.requestByHand()
                } else if composing {
                    suggester.composingEnded()
                    composing = false
                } else {
                    suggester.composingBegan()
                    composing = true
                }
            case 10: // backspace
                if cursor > 0 {
                    chars.remove(at: cursor - 1)
                    cursor -= 1
                }
                report()
            default: // new note, or enable/disable
                if rng.int(2) == 0 {
                    chars = Array("Fresh note words here now.")
                    cursor = chars.count
                    composing = false
                    suggester.noteChanged(document: String(chars), before: beforeText(), after: afterText())
                    report()
                } else {
                    enabled.toggle()
                    suggester.setEnabled(enabled)
                }
            }

            // Invariants after every event.
            if wasClear {
                #expect(suggester.presentation == nil, "seed \(seed) step \(step): shown after clear")
            }
            if let presentation = suggester.presentation {
                #expect(suggester.offers.indices.contains(suggester.shown), "seed \(seed) step \(step): shown index")
                let offer = suggester.offers[suggester.shown]
                let consumed = offer.full.dropLast(offer.left.count)
                #expect(presentation.text == offer.left, "seed \(seed) step \(step): presentation text")
                #expect(offer.full.hasPrefix(consumed), "seed \(seed) step \(step): full prefix")
                #expect(offer.anchorBefore + String(consumed) == beforeText(),
                        "seed \(seed) step \(step): shown text must continue the cursor text; anchor=\(offer.anchorBefore.debugDescription) consumed=\(String(consumed).debugDescription) before=\(beforeText().debugDescription)")
                #expect(String(consumed) + offer.left == offer.full, "seed \(seed) step \(step): consumed + left == full")
            }
            #expect(transport.maxConcurrent <= 1,
                    "seed \(seed) step \(step): more than one automatic request open")
        }
    }
}
