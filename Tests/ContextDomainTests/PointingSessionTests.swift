import ContextDomain
import Testing

@Suite struct PointingSessionTests {
    private typealias Session = PointingSession<Int>

    private func hold(_ id: Int, _ times: ClosedRange<Int>, in session: inout Session) {
        for time in stride(from: times.lowerBound, through: times.upperBound, by: 50) { session.observe(id, at: time) }
    }

    @Test func thisBehindThatUsesSpeechTimeAndConsumesTheObservations() {
        var session = Session()
        hold(7, 100...700, in: &session)
        hold(2, 950...1450, in: &session)
        hold(9, 1600...2000, in: &session)
        let words = [420..<510, 1310..<1390]
        #expect(session.finish(words: words, at: 2100) == [.highlight(7), .highlight(2)])
        #expect(session.finish(words: words, at: 2100) == nil)
    }

    @Test func passingOverATargetAndSwitchingDuringAWordNeedAQuestion() {
        var session = Session()
        hold(1, 0...150, in: &session)
        hold(3, 200...300, in: &session)
        hold(2, 350...650, in: &session)
        hold(4, 700...900, in: &session)
        #expect(session.finish(words: [0..<150, 210..<260, 600..<760], at: 900) ==
                [.highlight(1), .ask([1, 2]), .ask([4, 2])])
    }

    @Test func aLongPauseOrLeavingThePageBreaksTheRest() {
        var session = Session()
        hold(1, 0...200, in: &session)
        session.observe(nil, at: 225)
        hold(1, 250...450, in: &session)
        hold(1, 2000...2200, in: &session)
        #expect(session.finish(words: [180..<300, 1300..<1400], at: 2200) == [.ask([1]), .ask([1])])
        var cancelled = Session()
        hold(1, 0...200, in: &cancelled)
        cancelled.cancel()
        hold(1, 300...600, in: &cancelled)
        #expect(cancelled.finish(words: [310..<400], at: 600) == nil)
    }

    @Test func oldWordsFutureWordsAndOutOfOrderTimesCannotSelect() {
        for words in [[0..<110], [10_200..<10_401], [10_250..<10_300, 10_200..<10_250], [10_200..<10_200]] {
            var session = Session()
            hold(1, 0...300, in: &session)
            hold(2, 10_200...10_400, in: &session)
            #expect(session.finish(words: words, at: 10_500) == nil)
        }
        var session = Session()
        hold(2, 0...300, in: &session)
        session.observe(3, at: 290)
        #expect(session.finish(words: [50..<200], at: 300) == nil)
    }
}
