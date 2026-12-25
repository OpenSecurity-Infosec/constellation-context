@testable import ContextAI
import Foundation
import Testing

/// A mutable boolean the test can flip between schedule and send,
/// standing in for the note's privacy state.
final class BoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    var get: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ newValue: Bool) { lock.lock(); value = newValue; lock.unlock() }
}

@MainActor
func pump(turns: Int = 60) async {
    for _ in 0..<turns { await Task.yield() }
}

@MainActor
func waitForPresentation(_ suggester: Suggester) async -> Bool {
    await waitUntil("presentation") { suggester.presentation != nil }
}

@Suite @MainActor struct SuggestEngineTests {
    @Test func basicAutomaticSuggestion() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        let suggester = Suggester(clients: [suggestClient(transport)], clock: clock)
        suggester.noteChanged(document: "Done.", before: "Done.", after: "")
        suggester.contextChanged(document: "Done.", before: "Done.", after: "")

        await clock.advance(byMilliseconds: 699)
        await pump()
        #expect(transport.calls == 0, "waited less than the 700 ms setting")

        await clock.advance(byMilliseconds: 1)
        #expect(await waitForPresentation(suggester))
        #expect(suggester.presentation?.text == " and then it worked")
        #expect(suggester.presentation?.model == "test-model")
        #expect(suggester.presentation?.offerCount == 1)
        #expect(transport.calls == 1)
    }

    @Test func lateAnswerIsDroppedWhenTypingDoesNotMatch() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        transport.clock = clock
        transport.delayMilliseconds = 1500
        transport.replyFor = { _, _ in "the wrong continuation" }
        let suggester = Suggester(clients: [suggestClient(transport)], clock: clock)
        suggester.noteChanged(document: "Done.", before: "Done.", after: "")
        suggester.contextChanged(document: "Done.", before: "Done.", after: "")

        await clock.advance(byMilliseconds: 700)
        #expect(await waitUntil("request sent") { transport.calls == 1 })

        // The writer types something else while the answer flies.
        suggester.contextChanged(document: "Done.X", before: "Done.X", after: "")

        await clock.advance(byMilliseconds: 5000)
        await pump(turns: 200)
        #expect(suggester.presentation == nil, "a late mismatched answer must be dropped")
    }

    @Test func answerShortenedWhenTypedAheadMatches() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        transport.clock = clock
        transport.delayMilliseconds = 1500
        transport.replyFor = { _, _ in "five more words here" }
        let suggester = Suggester(clients: [suggestClient(transport)], clock: clock)
        let doc0 = "one two three four "
        suggester.noteChanged(document: doc0, before: doc0, after: "")
        suggester.contextChanged(document: doc0, before: doc0, after: "")

        await clock.advance(byMilliseconds: 700)
        #expect(await waitUntil("request sent") { transport.calls == 1 })

        let doc1 = doc0 + "fi"
        suggester.contextChanged(document: doc1, before: doc1, after: "")

        await clock.advance(byMilliseconds: 1500)
        #expect(await waitForPresentation(suggester))
        #expect(suggester.presentation?.text == "ve more words here")
    }

    @Test func cancellingReachesTheTransport() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        transport.clock = clock
        transport.delayMilliseconds = 1000
        let suggester = Suggester(clients: [suggestClient(transport)], clock: clock)
        suggester.noteChanged(document: "Done.", before: "Done.", after: "")
        suggester.contextChanged(document: "Done.", before: "Done.", after: "")

        await clock.advance(byMilliseconds: 700)
        #expect(await waitUntil("request sent") { transport.calls == 1 })

        suggester.clear()
        #expect(await waitUntil("transport cancelled") { transport.cancelledCount >= 1 })
        #expect(suggester.presentation == nil)

        await clock.advance(byMilliseconds: 5000)
        await pump()
        #expect(suggester.presentation == nil, "nothing shows after clear")
    }

    @Test func cursorJumpCancelsInFlightRequest() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        transport.clock = clock
        transport.delayMilliseconds = 1000
        let suggester = Suggester(clients: [suggestClient(transport)], clock: clock)
        suggester.noteChanged(document: "Done.", before: "Done.", after: "")
        suggester.contextChanged(document: "Done.", before: "Done.", after: "")

        await clock.advance(byMilliseconds: 700)
        #expect(await waitUntil("request sent") { transport.calls == 1 })

        suggester.cursorMoved(document: "Done.", before: "", after: "Done.")
        #expect(await waitUntil("transport cancelled") { transport.cancelledCount >= 1 })
        #expect(suggester.presentation == nil)
    }

    @Test func typedMatchingAdvancesGhostWithoutNewRequest() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        let suggester = Suggester(clients: [suggestClient(transport)], clock: clock)
        suggester.noteChanged(document: "Done.", before: "Done.", after: "")
        suggester.contextChanged(document: "Done.", before: "Done.", after: "")
        await clock.advance(byMilliseconds: 700)
        #expect(await waitForPresentation(suggester))

        #expect(suggester.typed(" and") == true)
        #expect(suggester.presentation?.text == " then it worked")

        // The editor inserts and reports the new text: still the
        // same offer, no new request.
        suggester.contextChanged(document: "Done. and", before: "Done. and", after: "")
        await clock.advance(byMilliseconds: 5000)
        await pump()
        #expect(transport.calls == 1)
        #expect(suggester.presentation?.text == " then it worked")

        // Typing the rest by hand consumes the ghost.
        #expect(suggester.typed(" then it worked") == false)
        #expect(suggester.presentation == nil)
    }

    @Test func takeOneWordThenTakeAllKeepsTextRight() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        let suggester = Suggester(clients: [suggestClient(transport)], clock: clock)
        suggester.noteChanged(document: "Done.", before: "Done.", after: "")
        suggester.contextChanged(document: "Done.", before: "Done.", after: "")
        await clock.advance(byMilliseconds: 700)
        #expect(await waitForPresentation(suggester))

        let one = suggester.takeOneWord()
        #expect(one == " and")
        #expect(suggester.presentation?.text == " then it worked")

        let rest = suggester.takeAll()
        #expect(rest == " then it worked")
        #expect(suggester.presentation == nil)
        #expect(suggester.takeAll() == nil)

        #expect("Done." + (one ?? "") + (rest ?? "") == "Done. and then it worked")
    }

    @Test func privateNoteGetsZeroCallsIncludingByHand() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        let privacy = BoolBox(false)
        let suggester = Suggester(
            clients: [suggestClient(transport)], clock: clock,
            privacyCheck: { privacy.get }
        )
        suggester.noteChanged(document: "Done.", before: "Done.", after: "")
        suggester.contextChanged(document: "Done.", before: "Done.", after: "")
        await clock.advance(byMilliseconds: 5000)
        await pump()
        #expect(transport.calls == 0)

        suggester.requestByHand()
        await clock.advance(byMilliseconds: 5000)
        await pump()
        #expect(transport.calls == 0, "manual asking never bypasses privacy")
        #expect(suggester.presentation == nil)
    }

    @Test func turningPrivateDuringTheWaitStopsTheRequest() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        let privacy = BoolBox(true)
        let suggester = Suggester(
            clients: [suggestClient(transport)], clock: clock,
            privacyCheck: { privacy.get }
        )
        suggester.noteChanged(document: "Done.", before: "Done.", after: "")
        suggester.contextChanged(document: "Done.", before: "Done.", after: "")

        await clock.advance(byMilliseconds: 350)
        await pump()
        privacy.set(false)
        await clock.advance(byMilliseconds: 5000)
        await pump()
        #expect(transport.calls == 0, "privacy is asked again right before sending")

        // And it works again once the note is no longer private.
        privacy.set(true)
        suggester.requestByHand()
        #expect(await waitForPresentation(suggester))
        #expect(transport.calls == 1)
    }

    @Test func manualSkipsWaitAndEmptyLineSetting() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        let suggester = Suggester(clients: [suggestClient(transport)], clock: clock)
        suggester.noteChanged(document: "", before: "", after: "")
        suggester.contextChanged(document: "", before: "", after: "")

        await clock.advance(byMilliseconds: 5000)
        await pump()
        #expect(transport.calls == 0, "empty line is off by default")

        suggester.requestByHand()
        #expect(await waitForPresentation(suggester), "manual fires without the wait")
        #expect(transport.calls == 1)
    }

    @Test func quietAfterFourPassesUntilNextParagraph() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        let suggester = Suggester(clients: [suggestClient(transport)], clock: clock)
        var document = "Alpha beta gamma delta."
        suggester.noteChanged(document: document, before: document, after: "")
        suggester.contextChanged(document: document, before: document, after: "")

        for pass in 1...4 {
            await clock.advance(byMilliseconds: 700)
            #expect(await waitForPresentation(suggester), "pass \(pass) should show")

            // Type past it without matching.
            suggester.contextChanged(document: document + "x", before: document + "x", after: "")
            document += "x."
            suggester.contextChanged(document: document, before: document, after: "")
            #expect(suggester.presentation == nil)
        }
        let callsAfterPasses = transport.calls
        #expect(callsAfterPasses == 4)

        // One more sentence end in the same paragraph: quiet.
        let fifth = document + " More."
        suggester.contextChanged(document: fifth, before: fifth, after: "")
        await clock.advance(byMilliseconds: 5000)
        await pump()
        #expect(transport.calls == callsAfterPasses, "quiet after four passes")
        #expect(suggester.presentation == nil)

        // Manual asking still works while quiet.
        suggester.requestByHand()
        #expect(await waitForPresentation(suggester))
        suggester.clear()

        // The next paragraph ends the quiet period.
        let fresh = fifth + "\n\nFresh paragraph starts."
        suggester.contextChanged(document: fresh, before: fresh, after: "")
        await clock.advance(byMilliseconds: 700)
        #expect(await waitForPresentation(suggester))
    }

    @Test func nextModelLaunchesOthersWithTheSameRequest() async {
        let clock = FakeClock()
        let transports = (0..<3).map { _ in
            let transport = FakeSuggestTransport()
            transport.clock = clock
            return transport
        }
        transports[0].replyFor = { _, _ in "first model words" }
        transports[0].delayMilliseconds = 0
        transports[1].replyFor = { _, _ in "second model words" }
        transports[1].delayMilliseconds = 300
        transports[2].replyFor = { _, _ in "third model words" }
        transports[2].delayMilliseconds = 600
        let clients = (0..<3).map { suggestClient(transports[$0], model: "model-\($0 + 1)") }
        let suggester = Suggester(clients: clients, clock: clock)
        suggester.noteChanged(document: "Done.", before: "Done.", after: "")
        suggester.contextChanged(document: "Done.", before: "Done.", after: "")

        await clock.advance(byMilliseconds: 700)
        #expect(await waitForPresentation(suggester))
        #expect(suggester.presentation?.model == "model-1")
        await pump()
        #expect(transports[1].calls == 0 && transports[2].calls == 0, "only the first model runs by itself")

        suggester.nextModel()
        #expect(await waitUntil("others sent") { transports[1].calls == 1 && transports[2].calls == 1 })

        await clock.advance(byMilliseconds: 300)
        #expect(await waitUntil("second shown") { suggester.presentation?.model == "model-2" })

        await clock.advance(byMilliseconds: 300)
        #expect(await waitUntil("third shown") { suggester.presentation?.model == "model-3" })
        #expect(suggester.presentation?.offerCount == 3)

        suggester.previousModel()
        #expect(suggester.presentation?.model == "model-2")
        suggester.nextModel()
        suggester.nextModel()
        #expect(suggester.presentation?.model == "model-1", "cycling wraps around")

        // Exactly the same request went to all three.
        func messages(_ body: Data) -> [[String: String]] {
            let json = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
            return json["messages"] as? [[String: String]] ?? []
        }
        #expect(transports.allSatisfy { $0.bodies.count == 1 })
        let all = transports.map { messages($0.bodies.first ?? Data()) }
        #expect(all[0] == all[1] && all[1] == all[2])
        #expect(all[0].last?["content"] == "Done.")
    }

    @Test func askAllEveryTimeAsksAllAtOnce() async {
        let clock = FakeClock()
        let first = FakeSuggestTransport()
        let second = FakeSuggestTransport()
        second.replyFor = { _, _ in "another take on it" }
        var settings = SuggestSettings()
        settings.askAllModelsEveryTime = true
        let suggester = Suggester(
            clients: [suggestClient(first, model: "m1"), suggestClient(second, model: "m2")],
            settings: settings, clock: clock
        )
        suggester.noteChanged(document: "Done.", before: "Done.", after: "")
        suggester.contextChanged(document: "Done.", before: "Done.", after: "")
        await clock.advance(byMilliseconds: 700)
        #expect(await waitUntil("both offers") { suggester.offers.count == 2 })
        #expect(first.calls == 1 && second.calls == 1)
    }

    @Test func meterRefusalSilentAutomaticallyHandedOnByHand() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        let gate: ModelGate = { _, _, _, _ in
            throw ModelError.waitsUntil(Date(timeIntervalSince1970: 1_900_000_000))
        }
        let suggester = Suggester(clients: [suggestClient(transport, gate: gate)], clock: clock)
        suggester.noteChanged(document: "Done.", before: "Done.", after: "")
        suggester.contextChanged(document: "Done.", before: "Done.", after: "")

        await clock.advance(byMilliseconds: 700)
        await pump(turns: 300)
        #expect(suggester.presentation == nil)
        #expect(suggester.notice == nil, "automatic refusal is silent")
        #expect(transport.calls == 0)

        suggester.requestByHand()
        #expect(await waitUntil("notice") { suggester.notice != nil })
        #expect(suggester.notice?.contains("token limit") == true)
        #expect(transport.calls == 0)
    }

    @Test func cyclingAfterTakingAWordStillContinuesTheCursor() async {
        let clock = FakeClock()
        let first = FakeSuggestTransport()
        first.replyFor = { _, _ in "and then we left" }
        let second = FakeSuggestTransport()
        second.replyFor = { _, _ in "and so we stayed" }
        var settings = SuggestSettings()
        settings.askAllModelsEveryTime = true
        let suggester = Suggester(
            clients: [suggestClient(first, model: "m1"), suggestClient(second, model: "m2")],
            settings: settings, clock: clock
        )
        suggester.noteChanged(document: "Done.", before: "Done.", after: "")
        suggester.contextChanged(document: "Done.", before: "Done.", after: "")
        await clock.advance(byMilliseconds: 700)
        #expect(await waitUntil("both offers") { suggester.offers.count == 2 })

        // Take the first word of whichever offer is shown, as the
        // editor would insert it and report the new text.
        let taken = suggester.takeOneWord()
        #expect(taken != nil)
        let before = "Done." + (taken ?? "")
        suggester.contextChanged(document: before, before: before, after: "")

        // Cycle to the other model: it must continue from here,
        // not restart from the original anchor.
        suggester.nextModel()
        #expect(suggester.presentation != nil)
        if let presentation = suggester.presentation {
            let offer = suggester.offers[suggester.shown]
            #expect(offer.anchorBefore + String(offer.full.dropLast(offer.left.count)) == before)
            #expect(presentation.text == offer.left)
        }

        // Moving the cursor back behind the taken word clears it.
        suggester.cursorMoved(document: "Done.", before: "Done.", after: "")
        #expect(suggester.presentation == nil)
    }

    @Test func noAnswerWithinTimeoutMeansNothingToSay() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        transport.clock = clock
        transport.delayMilliseconds = 5000
        let suggester = Suggester(clients: [suggestClient(transport)], clock: clock)
        suggester.noteChanged(document: "Done.", before: "Done.", after: "")
        suggester.contextChanged(document: "Done.", before: "Done.", after: "")

        await clock.advance(byMilliseconds: 700)
        #expect(await waitUntil("sent") { transport.calls == 1 })

        await clock.advance(byMilliseconds: 2000)
        #expect(await waitUntil("transport cancelled by timeout") { transport.cancelledCount >= 1 })
        await clock.advance(byMilliseconds: 5000)
        await pump()
        #expect(suggester.presentation == nil)
    }

    @Test func composingBlocksAndCancels() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        let suggester = Suggester(clients: [suggestClient(transport)], clock: clock)
        suggester.noteChanged(document: "Done.", before: "Done.", after: "")
        suggester.contextChanged(document: "Done.", before: "Done.", after: "")

        await clock.advance(byMilliseconds: 350)
        await pump()
        suggester.composingBegan()
        await clock.advance(byMilliseconds: 5000)
        await pump()
        #expect(transport.calls == 0, "nothing is asked while composing")

        suggester.composingEnded()
        await clock.advance(byMilliseconds: 700)
        #expect(await waitForPresentation(suggester))
    }

    @Test func turnedOffClearsAndCancels() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        transport.clock = clock
        transport.delayMilliseconds = 1000
        let suggester = Suggester(clients: [suggestClient(transport)], clock: clock)
        suggester.noteChanged(document: "Done.", before: "Done.", after: "")
        suggester.contextChanged(document: "Done.", before: "Done.", after: "")

        await clock.advance(byMilliseconds: 700)
        #expect(await waitUntil("sent") { transport.calls == 1 })

        suggester.setEnabled(false)
        #expect(suggester.presentation == nil)
        #expect(suggester.state == .disabled)
        #expect(await waitUntil("cancelled") { transport.cancelledCount >= 1 })

        await clock.advance(byMilliseconds: 5000)
        await pump()
        #expect(transport.calls == 1)
        #expect(suggester.presentation == nil)
    }

    @Test func noteChangedForgetsTheOldNote() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        let suggester = Suggester(clients: [suggestClient(transport)], clock: clock)
        suggester.noteChanged(document: "Done.", before: "Done.", after: "")
        suggester.contextChanged(document: "Done.", before: "Done.", after: "")
        await clock.advance(byMilliseconds: 700)
        #expect(await waitForPresentation(suggester))

        suggester.noteChanged(document: "Other note here.", before: "Other note here.", after: "")
        #expect(suggester.presentation == nil)
        await clock.advance(byMilliseconds: 5000)
        await pump()
        #expect(transport.calls == 1, "the old note asks nothing more")
    }

    @Test func headingAndCodeNeverAskEvenByHand() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        let suggester = Suggester(clients: [suggestClient(transport)], clock: clock)
        let heading = "# A heading here."
        suggester.noteChanged(document: heading, before: heading, after: "")
        suggester.contextChanged(document: heading, before: heading, after: "")
        suggester.requestByHand()
        await clock.advance(byMilliseconds: 5000)
        await pump()
        #expect(transport.calls == 0)

        let fenced = "Text.\n\n```\ncode here now."
        suggester.noteChanged(document: fenced, before: fenced, after: "")
        suggester.contextChanged(document: fenced, before: fenced, after: "")
        suggester.requestByHand()
        await clock.advance(byMilliseconds: 5000)
        await pump()
        #expect(transport.calls == 0)
    }

    @Test func twoRequestsSamePartsSameBytesUpToPage() async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        let parts = SuggestParts(told: "Told text.", voice: "Voice text.", skills: "Skill text.", samples: "Sample text.", facts: "Fact text.")
        let suggester = Suggester(
            clients: [suggestClient(transport)], clock: clock,
            partsProvider: { parts }
        )
        suggester.noteChanged(document: "Page one ends.", before: "Page one ends.", after: "")
        suggester.requestByHand()
        #expect(await waitForPresentation(suggester))
        suggester.clear()

        suggester.noteChanged(document: "Page two is different.", before: "Page two is different.", after: "")
        suggester.requestByHand()
        #expect(await waitUntil("second call") { transport.calls == 2 })

        func messages(_ index: Int) -> [[String: String]] {
            let bodies = transport.bodies
            guard bodies.indices.contains(index) else { return [] }
            let json = (try? JSONSerialization.jsonObject(with: bodies[index]) as? [String: Any]) ?? [:]
            return json["messages"] as? [[String: String]] ?? []
        }
        let first = messages(0)
        let second = messages(1)
        #expect(first.first == second.first, "stable prefix identical byte for byte")
        #expect(first.last?["content"] == "Page one ends.")
        #expect(second.last?["content"] == "Page two is different.")
        #expect(transport.bodies.count == 2)
        #expect((transport.bodies.first?.count ?? 0) > 0)
    }

    /// Typing at 40 words a minute (one word every 1500 ms) through
    /// twenty suggestions, with the fake model answering after
    /// 0, 300 and 1500 ms. A suggestion is never shown in the wrong
    /// place: whenever one is showing, anchor + consumed equals the
    /// text before the cursor.
    @Test func typingAt40WordsPerMinuteNeverShowsWrongPlace() async {
        for delay in [0, 300, 1500] {
            await runTypingScenario(modelDelayMilliseconds: delay)
        }
    }

    @MainActor
    func runTypingScenario(modelDelayMilliseconds delay: Int) async {
        let clock = FakeClock()
        let transport = FakeSuggestTransport()
        transport.clock = clock
        transport.delayMilliseconds = delay
        transport.replyFor = { _, _ in " and then the meeting moved on" }
        let suggester = Suggester(clients: [suggestClient(transport)], clock: clock)

        var before = "Opening line is finished."
        suggester.noteChanged(document: before, before: before, after: "")
        var shownCorrectly = 0

        func checkInvariant(_ phase: String) {
            guard let presentation = suggester.presentation else { return }
            let offer = suggester.offers[suggester.shown]
            let consumed = offer.full.dropLast(offer.left.count)
            #expect(presentation.text == offer.left, "delay \(delay) \(phase)")
            #expect(offer.anchorBefore + consumed == before,
                    "delay \(delay) \(phase): shown text does not continue the cursor text")
        }

        for cycle in 0..<20 {
            suggester.contextChanged(document: before, before: before, after: "")

            // The 700 ms wait fires the request; the writer then
            // has the rest of the 1500 ms typing interval (800 ms)
            // before their next word. Answers landing inside it
            // (0 and 300 ms) show; a 1500 ms answer lands after
            // the writer typed and must be dropped.
            await clock.advance(byMilliseconds: 700)
            await pump(turns: 60)
            await clock.advance(byMilliseconds: 800)
            await pump(turns: 120)
            if suggester.presentation != nil { shownCorrectly += 1 }
            checkInvariant("before typing")

            // The writer types their own word (never the ghost's),
            // ending a sentence so the next round can start.
            // A fresh paragraph each cycle, so the quiet-after-passes
            // rule (same paragraph) does not stop the scenario.
            let typed = "\n\nWord\(cycle) lands here."
            before += typed
            suggester.contextChanged(document: before, before: before, after: "")
            checkInvariant("after typing")

            // The rest of this cycle: a late answer may land now.
            // It must be dropped, or shortened only onto this text.
            await clock.advance(byMilliseconds: delay + 600)
            await pump(turns: 160)
            checkInvariant("after late answer")
        }
        // Answers at 0 and 300 ms arrive inside the typing interval
        // and show; at 1500 ms they land after the writer typed
        // past them and must be dropped every time.
        if delay < 1500 {
            #expect(shownCorrectly == 20, "delay \(delay): expected 20 shown, got \(shownCorrectly)")
        } else {
            #expect(shownCorrectly == 0, "delay \(delay): late answers must not show")
        }
    }
}


