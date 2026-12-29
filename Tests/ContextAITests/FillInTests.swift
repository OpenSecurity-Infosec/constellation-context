@testable import ContextAI
import Foundation
import Testing

private struct FillFake: ModelTransport {
    var text = #"{"items": []}"#
    let seen = Seen()
    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [[String: Any]] = []
        func add(_ json: [String: Any]) { lock.withLock { all.append(json) } }
        var bodies: [[String: Any]] { lock.withLock { all } }
    }

    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        seen.add(try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:])
        return (200, try JSONSerialization.data(withJSONObject: [
            "model": "m", "choices": [["message": ["content": text]]], "usage": ["prompt_tokens": 50, "completion_tokens": 40],
        ]))
    }
}

private let kickoff = """
# Larkspur kickoff

Priya, Tom and Ada on the call
start Jan 11, two weeks
web app + VPN portal, **not** payroll
tests after 8pm only
who owns the jump box? ask Tom

## Transcript

[00:01:10] Ada: We start on January 11 and we finish on the twenty-second.
[00:02:30] Priya: I want a first look at findings by January 15.
[00:06:02] Priya: Payroll runs at another company, so leave it out.
[00:14:05] Tom: Nothing before eight. The call center is still taking calls.
[00:14:40] Tom: I will be on call both weeks.
[00:21:00] Tom: The jump box is mine. I'll send access by January 8.
"""

@Suite struct FillInPageTests {
    private func rough(_ text: String) -> [String] { FillInPage(text).rough.map(\.text) }

    @Test func theRoughLinesAreTheirsAndTheTranscriptIsNot() {
        let page = FillInPage(kickoff)
        #expect(page.rough.map(\.text) == [
            "Priya, Tom and Ada on the call", "start Jan 11, two weeks", "web app + VPN portal, **not** payroll", "tests after 8pm only", "who owns the jump box? ask Tom",
        ])
        #expect(page.spoken.map(\.title) == ["Ada, 1 minute in", "Priya, 2 minutes in", "Priya, 6 minutes in", "Tom, 14 minutes in", "Tom, 14 minutes in", "Tom, 21 minutes in"])
        #expect(page.spoken[3].words == "Nothing before eight. The call center is still taking calls.")
        let bytes = Array(kickoff.utf8)
        for line in page.rough { #expect(String(decoding: bytes[line.range], as: UTF8.self) == line.text) }
    }

    @Test func nothingGoesBelowWhatIsNoLineOfWords() {
        let text = """
        ---
        project: Larkspur
        ---
        Kickoff
        - first point
          * a nested one
        1. counted
        ```
        code
        ```
        | a | b |
        > a quote
        ![[plan.png]]
        <!-- not
        this --> 
        ::sum
        #larkspur #kickoff
        Part
        ----
        last
        """
        let page = FillInPage(text)
        #expect(page.rough.map(\.text) == ["- first point", "* a nested one", "1. counted", "last"])
        #expect(page.rough.map(\.indent) == ["  ", "    ", "   ", ""])
        #expect(page.rest.values.sorted() == ["Kickoff", "Part"])
    }

    @Test func windowsLineEndsAndALastLineWithoutOne() {
        let page = FillInPage("Title\r\none\r\ntwo")
        #expect(page.rough.map(\.text) == ["one", "two"])
        #expect(page.rough.map(\.lineBreak) == ["\r\n", "\r\n"])
        #expect(FillInPage("").rough.isEmpty && FillInPage("\n\n").rough.isEmpty)
    }

    /// A day's plan has times as well, and one time says nothing at all.
    @Test func timesAreNotAlwaysACall() {
        #expect(rough("Day\n9:00 stand-up\n10:30 call Tom") == ["9:00 stand-up", "10:30 call Tom"])
        #expect(rough("Day\n14:05 Tom: call back") == ["14:05 Tom: call back"])
        #expect(rough("Day\n10:00-12:00 workshop\n13:00-14:00 lunch\n15:00-16:00 more").count == 3)
    }

    /// Written while the call went on, with the time in front of each line.
    @Test func whatThePersonTimedIsTheirs() {
        let lines = ["14:02 Tom joins", "14:10 no tests before 8pm", "14:20 ask who owns the jump box", "14:31 next call Monday"]
        #expect(rough("Larkspur call\n" + lines.joined(separator: "\n")) == lines)
        #expect(FillInPage("Larkspur call\n" + lines.joined(separator: "\n")).spoken.isEmpty)
        #expect(rough("Day\n9:00 stand-up\n10:30 call Tom\n14:00 review scope").count == 3)
        // One of them with a name in front is no call yet.
        #expect(rough("Day\n9:00 stand-up\n10:30 Tom: call back\n14:00 review scope").count == 3)
        // A heading says what they are, and so do brackets and seconds.
        for text in ["Call\n## Transcript\n" + lines.joined(separator: "\n"), "Call\n[0:01] hello\n[0:04] nothing before eight\n[0:09] fine", "Call\n00:00:01 hello\n00:00:04 nothing before eight\n00:00:09 fine"] {
            #expect(FillInPage(text).rough.isEmpty && FillInPage(text).spoken.count >= 3, "\(text)")
        }
    }

    @Test func aCallWithoutTimes() {
        let page = FillInPage("Kickoff\nask Tom\n\n## Transcript\nTom: Nothing before eight.\nReally.\n\n**Ada:** Fine.\n- Tom: Bye.\n\n## Next\nScope: the lab")
        #expect(page.rough.map(\.text) == ["ask Tom", "Scope: the lab"])
        #expect(page.spoken.map { "\($0.title): \($0.words)" } == ["Tom: Nothing before eight. Really.", "Ada: Fine.", "Tom: Bye."])
        // Only a heading says so, and a title only when someone speaks twice.
        #expect(rough("Kickoff\nScope: web app\nTests: after eight\nOwner: Tom").count == 3)
        #expect(rough("Notes on the transcript\nScope: web app\nTests: after eight").count == 2)
        #expect(rough("Transcript\nTom: One.\nAda: Two.\nTom: Three.").isEmpty)
    }

    /// What is typed below a call is not said in it.
    @Test func whatStandsBelowTheCallIsTheirs() {
        let call = "Kickoff\nask Tom\n\n## Transcript\n\n[00:01:10] Ada: We start on January 11.\nReally.\n\n[00:21:00] Tom: The jump box is mine."
        let own = ["start Jan 11", "I don't trust Tom", "Tom: send access", "Scope: web app"]
        let page = FillInPage(call + "\n\n\n\n" + own.joined(separator: "\n"))
        #expect(page.rough.map(\.text) == ["ask Tom"] + own)
        #expect(page.spoken.map(\.words) == ["We start on January 11. Really.", "The jump box is mine."])
        #expect(rough("Kickoff\n## Transcript\nTom: One.\nAda: Two.\n\nScope: web app\nask Ada") == ["Scope: web app", "ask Ada"])
        #expect(rough("Kickoff\n## Transcript\nTom: One.\n\nAda: Two.\n\nPriya: Three.\n\nask Ada") == ["ask Ada"])
        // Below a time that stands alone a second paragraph is theirs, when someone goes on after it.
        let teams = FillInPage("Kickoff\n## Transcript\nTom Miller   0:14\nNothing before eight.\n\nNot on Friday.\n\nAda Lee   0:20\nFine.\n\nask Ada")
        #expect(teams.spoken.map(\.words) == ["Nothing before eight. Not on Friday.", "Fine."] && teams.rough.map(\.text) == ["ask Ada"])
    }

    @Test func aHeadingThatOnlySpeaksOfATranscriptIsNone() {
        let lines = "\nTom: send access\nAda: book the room\ncall Halden"
        for heading in ["To do with the transcript", "Questions about the transcript", "Transcript questions", "Review transcript"] {
            #expect(rough("Kickoff\n## \(heading)" + lines).count == 3 && FillInPage("Kickoff\n## \(heading)" + lines).spoken.isEmpty, "\(heading)")
        }
        for heading in ["Transcript", "Call transcript", "Transcript:", "Transcript of the Larkspur call", "Larkspur transcript", "Transcript (Zoom)", "Transcript Jan 11", "Mitschrift vom 3. Mai"] {
            #expect(FillInPage("Kickoff\n## \(heading)" + lines).spoken.count == 2, "\(heading)")
        }
    }

    @Test(arguments: [
        ["[9:00] stand-up", "[10:30] call Ada", "[14:00] review scope"], ["(9:00) stand-up", "(10:30) call Ada", "(14:00) review scope"], ["[14:02] Tom joins", "[14:10] no tests before 8pm", "[14:21] ask who owns it"],
        ["9:00 Tom: stand-up", "10:30 Ada: review scope", "14:00 lunch"], ["Tom 8:00", "Ada 16:00", "Priya 23:00"], ["Tom 8:12", "Ada 16:40"], ["[9:00] a", "[10:00] b", "[11:00] c", "[12:00] d"],
    ])
    func aPlanIsNoCall(lines: [String]) {
        let page = FillInPage("Day\n" + lines.joined(separator: "\n"))
        #expect(page.rough.map(\.text) == lines && page.spoken.isEmpty)
    }

    @Test func otherWaysToWriteACallDown() {
        func said(_ text: String) -> [String] { FillInPage(text).spoken.map { "\($0.title): \($0.words)" } }
        #expect(said("Call\n**Tom** 14:05\nNothing before eight.\nReally.\n\n**Ada** 14:06\nFine.") == ["Tom at 14:05: Nothing before eight. Really.", "Ada at 14:06: Fine."])
        #expect(said("Call\nTom (0:14): One.\nAda (1:02:00): Two.").first == "Tom, in the first minute: One.")
        #expect(said("Call\n## Transcript\nWEBVTT\n\n1\n00:00:05.000 --> 00:00:08.000\nTom: Hello there.\n\n2\n01:04:09.000 --> 01:04:12.000\nTom: Bye now.") == ["Tom, in the first minute: Hello there.", "Tom, 1 hour 4 minutes in: Bye now."])
        #expect(said("Call\n2:01 PM Tom: One thing.\n2:03 PM Ada: Another thing.") == ["Tom at 2:01 pm: One thing.", "Ada at 2:03 pm: Another thing."])
        // What the person typed right under it is theirs.
        #expect(rough("Call\n[00:01] Tom: One.\n[00:02] Ada: Two.\nask about the lab") == ["ask about the lab"])
    }

    /// "Speaker 1 00:12", with the words below, and no heading.
    @Test func aSpeakerMayBeANumber() {
        let page = FillInPage("Call\nask Tom\n\nSpeaker 1 00:12\nWe decide on Monday.\n\nSpeaker 2 00:20\nWhen is it?\n\nSpeaker 1 00:24\nOn the third of March.")
        #expect(page.rough.map(\.text) == ["ask Tom"])
        #expect(page.spoken.map { "\($0.speaker ?? "–"): \($0.words)" } == ["Speaker 1: We decide on Monday.", "Speaker 2: When is it?", "Speaker 1: On the third of March."])
        #expect(FillInPage("Call\nSpeaker 1 (00:12): One.\nSpeaker 2 (00:20): Two.").rough.isEmpty)
        // No name, and no call.
        #expect(rough("Day\nRoom 4 10:00\nRoom 5 12:00") == ["Room 4 10:00", "Room 5 12:00"])
    }

    @Test func captionsSayWhoSpeaksInTheirOwnWay() {
        let call = "WEBVTT\n\n1\n00:00:03.000 --> 00:00:06.000\n<v Tom>We only test the portal.</v>\n\n00:00:07.000 --> 00:00:09.000\n<v.loud Ada Lee>Not the <i>mail</i> server.\n<v Tom>Right."
        for heading in ["", "## Transcript\n\n"] {
            let page = FillInPage("Call\nask Tom\n\n" + heading + call)
            #expect(page.rough.map(\.text) == ["ask Tom"])
            #expect(page.spoken.first.map { [$0.speaker, $0.words] } == ["Tom", "We only test the portal."])
            #expect(page.spoken.dropFirst().map(\.words).joined(separator: " ").contains("Not the mail server."))
        }
        #expect(FillInPassage.read("Box\n\n" + call, title: "Box", path: "Box.md").first { $0.speaker == "Tom" }?.words == "We only test the portal.")
        // The times are never a line of the person's, also when nobody speaks.
        #expect(rough("Call\nask Tom\n00:00:03.000 --> 00:00:06.000\ncall Ada") == ["ask Tom", "call Ada"])
        #expect(rough("Call\nfrom a --> b").count == 1)
    }

    /// A heading is what looks like one, too. It is only one when a call follows.
    @Test(arguments: ["**Transcript (Teams)**", "**Transcript**:", "__Larkspur transcript__", "Transcript", "Transcript:", "Call transcript", "transcript (Zoom)", "Transkript"])
    func aLineThatOnlySaysTranscript(line: String) {
        let page = FillInPage("Call\nask Tom\n\n\(line)\n\nTom Miller: We charge 400 a day.\nPriya Rao: And who signs?\nTom Miller: Ada in legal.\n\n## Next\nScope: the lab")
        #expect(page.rough.map(\.text) == ["ask Tom", "Scope: the lab"] && page.spoken.map(\.words) == ["We charge 400 a day.", "And who signs?", "Ada in legal."])
        // A list of the person's is none.
        #expect(rough("Call\n\(line)\nScope: web app\nTests: after eight\nOwner: Tom") == [line, "Scope: web app", "Tests: after eight", "Owner: Tom"])
        #expect(rough("Call\n\(line)\nask Ada") == [line, "ask Ada"])
    }

    @Test(arguments: ["send the transcript", "Transcript of the Larkspur call", "**Questions about the transcript**", "Tom has the transcript"])
    func aLineThatSpeaksOfATranscriptIsTheirs(line: String) {
        #expect(rough("Call\n\(line)\nTom: One.\nAda: Two.\nTom: Three.").count == 4)
    }

    @Test func anotherNoteInPieces() {
        let passages = FillInPassage.read("# Scope\n\nThe portal is in.\nThe lab is out.\n\n## People\n- Tom owns it\n- [ ] ask Ada\n\n| who | what |\n|---|---|\n| Ada | keys |", title: "Scope", path: "Projects/L/docs/Scope.md")
        #expect(passages.map(\.words) == ["The portal is in. The lab is out.", "Tom owns it", "ask Ada", "who | what", "Ada | keys"])
        #expect(passages.map(\.heading) == [nil, "People", "People", "People", "People"])
        #expect(passages.allSatisfy { $0.title == "Scope" && $0.note == "Projects/L/docs/Scope.md" })
    }

    @Test func aLongNoteIsReadQuickly() {
        // Processor time: other tests may be busy beside this one.
        let text = "Title\n" + String(repeating: "- a line of words with **bold** in it and a [[link]]\n", count: 20_000)
        let start = clock()
        #expect(FillInPage(text).rough.count == 20_000)
        #expect(Double(clock() - start) / Double(CLOCKS_PER_SEC) < 20)
    }

    // MARK: - Finding the lines again

    @Test func aLineIsFoundAgainOnlyWhenNobodyCouldMistakeIt() {
        func place(_ number: Int, _ old: String, _ new: String) -> Int? { FillInPage.place([number], from: old, to: new)[number]?.number }
        #expect(place(1, "T\nask Tom\nx", "T\nnew\nask Tom\nx") == 2)
        #expect(place(1, "T\nask Tom\nx", "T\nask Tom and Ada\nx") == nil)
        #expect(place(3, "T\nask Tom\nx\nask Tom\ny", "T\nnew\nask Tom\nx\nask Tom\ny") == 4)
        // Typed right beside one of two: which one is it?
        #expect(place(3, "T\nask Tom\nx\nask Tom\ny", "T\nask Tom\nx\nnew\nask Tom\ny") == nil)
        #expect(place(1, "T\nask Tom", "T\nask Tom\nask Tom") == nil)
        // It became code.
        #expect(place(1, "T\nask Tom", "T\n```\nask Tom\n```") == nil)
    }

    /// Lines are typed, taken out and copied at random. The model knows each
    /// line by a number of its own and not by its words.
    @Test(arguments: [5, 17, 291, 4_444, 81_818, 700_001])
    func aLineIsNeverTakenForAnother(seed: UInt64) {
        var random = FillDice(state: seed), found = 0
        for _ in 0..<60 {
            struct Known { var id: Int, words: String }
            let some = ["ask Tom", "call Ada", "ask Tom again", "plan", "next week"]
            var count = 0
            func line(_ random: inout FillDice) -> Known { count += 1; return Known(id: count, words: Int.random(in: 0..<3, using: &random) == 0 ? "only \(count)" : some.randomElement(using: &random) ?? "") }
            let old = [Known(id: 0, words: "Title")] + (0..<Int.random(in: 1...8, using: &random)).map { _ in line(&random) }
            var new = old
            // Only in one place: then what is unique around a line stays true.
            let at = Int.random(in: 1...new.count, using: &random)
            switch Int.random(in: 0..<3, using: &random) {
            case 0: new.insert(line(&random), at: at)
            case 1: if at < new.count { new[at].words += "!" ; new[at].id = -1 }
            default: if at < new.count, new.count > 2 { new.remove(at: at) }
            }
            let places = FillInPage.place(1..<old.count, from: old.map(\.words).joined(separator: "\n"), to: new.map(\.words).joined(separator: "\n"))
            for (number, there) in places {
                #expect(there.text == old[number].words, "seed \(seed)")
                // Among lines with the same words it is that very one, unless
                // that one is gone.
                if new.contains(where: { $0.id == old[number].id }) { #expect(new[there.number].id == old[number].id, "seed \(seed): \(old.map(\.words)) → \(new.map(\.words)), line \(number)") }
                found += 1
            }
        }
        #expect(found > 60)
    }
}

@Suite struct FillInAnswerTests {
    private func reply(_ items: [(line: Int, text: String, from: [(Int, String)])]) -> String {
        let json = ["items": items.map { item in
            ["line": item.line, "add": [["text": item.text, "from": item.from.map { ["id": $0.0, "words": $0.1] }]]] as [String: Any]
        }]
        return String(decoding: (try? JSONSerialization.data(withJSONObject: json)) ?? Data(), as: UTF8.self)
    }

    private func check(_ items: [(line: Int, text: String, from: [(Int, String)])], _ note: String = kickoff) -> [FillInAddition] {
        let page = FillInPage(note)
        return FillInAnswer.check(reply(items), lines: page.rough, passages: page.spoken, page: page, known: LensGuard.names(ofPage: note), holdsMark: { $0.contains("[blacked out]") }) ?? []
    }

    @Test func theAdditionsOfTheDrawingPass() throws {
        let all = check([
            (2, "Ends Jan 22.", [(1, "we finish on the twenty-second")]), (2, "Priya wants a first look at findings by Jan 15.", [(2, "a first look at findings by January 15")]),
            (3, "Payroll runs at another company, so it is out of scope.", [(3, "Payroll runs at another company")]),
            (4, "The call center is live until 8.", [(4, "Nothing before eight")]), (4, "Tom will be on call both weeks.", [(5, "I will be on call both weeks")]),
            (5, "Tom does.", [(6, "The jump box is mine")]), (5, "He sends access by Jan 8.", [(6, "I'll send access by January 8")]),
        ])
        #expect(all.map(\.text) == [
            "Ends Jan 22. Priya wants a first look at findings by Jan 15.", "Payroll runs at another company, so it is out of scope.",
            "The call center is live until 8. Tom will be on call both weeks.", "Tom does. He sends access by Jan 8.",
        ])
        let source = try #require(all[2].sentences[0].sources.first)
        #expect(source.passage.title == "Tom, 14 minutes in")
        #expect(source.quote == "Nothing before eight.")
    }

    @Test(arguments: [
        "Ends Jan 23.", "Halden finishes on the twenty-second.", "Ends on Friday the 22.", "Ends Jan 22 for $400.", "Ends Jan 22 on srv-mail.", "See [[Lab]] by Jan 22.", "Jan 22 #private.", "Ends at [blacked out] Jan 22.", "# Ends Jan 22",
    ])
    func whatTheSourceDoesNotSayIsLeftOut(text: String) {
        #expect(check([(2, text, [(1, "we finish on the twenty-second")])]).isEmpty)
    }

    /// The same digits say another amount.
    @Test func aNumberIsBackedOnlyByWhatItIsANumberOf() {
        func holds(_ line: Int, _ text: String, _ from: [Int]) -> Bool { !check([(line, text, from.map { ($0, "") })]).isEmpty }
        #expect(!holds(4, "Tests run for 8 weeks.", [5]))
        #expect(!holds(4, "Tests run for 8 weeks.", [4, 5]))
        #expect(!holds(4, "Tom will be on call for 8 weeks.", [5]))
        #expect(!holds(2, "Ends in 11 weeks.", [1]))
        #expect(!holds(2, "Ends Jan 11 at 22.", [1]))
        #expect(!holds(4, "The call center is live until 8am.", [4]))
        #expect(holds(4, "The call center is live until 8pm.", [4]) && holds(4, "The call center is live until 8 o'clock.", [4]) && holds(4, "The call center takes calls until 8:00.", [4]))
        #expect(holds(2, "It runs for 2 weeks from January 11.", [1]))
    }

    @Test(arguments: [
        ("It takes two or three weeks.", "Takes 2 to 3 weeks.", true), ("It takes two, maybe three weeks.", "Takes 2 weeks.", true), ("It takes two, maybe three weeks.", "Takes 2 days.", false),
        ("The portal has 40 users.", "The portal has forty users.", true), ("The portal has 40 users.", "The portal has 40% of them.", false), ("How many users? Forty.", "There are 40 users.", true),
        ("Leave port 443 open.", "Port 443 stays open.", true), ("It costs $400.", "It costs 400 dollars.", true), ("It costs $400.", "It takes 400 hours.", false),
        ("We finish on the twenty-second.", "Ends on the 22.", true), ("Room 22 is ours on March 3.", "Meet in room 3.", false), ("Due by March 3, 2027.", "Due on 3 March 2027.", true),
        ("Due by March 3 and not in April.", "Due by April 3.", false), ("It takes a week.", "Takes a month.", false), ("The risk is low.", "The risk is high.", false),
        ("Um 20 Uhr geht es los.", "Beginn um 20 Uhr.", true), ("Es dauert zwei Wochen.", "Dauert 2 Tage.", false),
        // An hour is no date and counts nothing.
        ("Nothing before eight. The call center is still taking calls.", "The call center is taking 8 calls.", false), ("Nothing before eight. The call center is still taking calls.", "There are 8 call centers.", false),
        ("Nothing before eight.", "Nothing before Jan 8.", false), ("There are 12 of us.", "Ends March 12.", false), ("The test runs January 11 to 22.", "Ends January 22.", true), ("We start January 11 and 8 of us come.", "Starts January 8.", false),
        ("We have 40 users and 3 servers there.", "There are 3 users and 40 servers.", false), ("It's 2 people on nights and 12 on days.", "There are 12 apps.", false),
        // The word behind an hour doesn't make it a count.
        ("The call center closes at 8pm.", "The call center closes at 8 every evening.", true), ("I'll call at 3pm tomorrow.", "Tom calls at 3 tomorrow.", true), ("Nothing before eight.", "After 8 they stop taking calls.", true), ("After 3 retests we stop.", "There are 3 retests.", true), ("Nothing after 3.", "There are 3 retests.", false),
        ("Leave out 10.0.0.5.", "10.0.0.5 stays out.", true), ("The range is 10.0.0.0/24.", "Scope is 10.0.0.0/24 only.", true), ("Leave out 10.0.0.5.", "10.0.0.6 stays out.", false),
        ("It takes a week.", "It takes one week.", true), ("It takes one hour.", "It takes an hour.", true), ("We test every day.", "It takes one day.", false), ("It is $400 a day.", "It is 400 dollars every day.", true), ("It is $400 a day.", "It takes one day.", false),
        ("Twenty thousand dollars.", "The budget is $20,000.", true), ("Twenty thousand dollars.", "The budget is $20.", false), ("We finish on the twenty-second.", "It runs until 22.", true), ("We finish on the twenty-second.", "It ends at 22.", false),
    ])
    func amountsInOtherWords(given: String, text: String, isBacked: Bool) {
        #expect(FillInAmount.areBacked(text, by: given) == isBacked, "\(FillInAmount.all(in: text)) by \(FillInAmount.all(in: given))")
    }

    @Test func aSpelledNumberIsAboutTheSameThing() {
        let given = FillInPassage(title: "Tom", words: "Forty people use it.", speaker: "Tom")
        #expect(FillInAnswer.isBacked("The portal has 40 users.", by: [given], line: "size?", known: []))
        #expect(!FillInAnswer.isBacked("The portal has many users.", by: [given], line: "size?", known: []))
    }

    @Test func aSentenceWithoutASourceIsLeftOut() {
        #expect(check([(2, "Ends Jan 22.", [])]).isEmpty)
        #expect(check([(2, "Ends Jan 22.", [(99, "we finish")])]).isEmpty)
        #expect(check([(77, "Ends Jan 22.", [(1, "we finish")])]).isEmpty)
        // Nothing to do with it.
        #expect(check([(4, "Bring sandwiches along.", [(1, "we finish")])]).isEmpty)
    }

    @Test func whatTheNoteSaysAlreadyIsNotSaidAgain() {
        #expect(check([(2, "tests after 8pm only", [(4, "Nothing before eight")])]).isEmpty)
        #expect(check([(4, "Tom will be on call both weeks.", [(5, "both weeks")]), (5, "Tom will be on call both weeks", [(5, "both weeks")])]).map(\.line) == [5])
    }

    /// Words the model made up are never shown as the source's.
    @Test func theQuoteIsAlwaysOfTheSource() {
        for words in ["Tom shouted: never before eight!", "", "eight", "NOTHING BEFORE eight."] {
            let quote = FillInAnswer.quote(words, in: "Nothing before eight. The call center is still taking calls.", for: "The call center is live until 8.")
            #expect("Nothing before eight. The call center is still taking calls.".contains(quote) && !quote.isEmpty, "\(words)")
        }
    }

    @Test func anAnswerThatIsNoneIsNone() {
        let page = FillInPage(kickoff)
        for reply in ["", "Sorry.", "{", #"{"lines": 2}"#] {
            #expect(FillInAnswer.check(reply, lines: page.rough, passages: page.spoken, page: page, holdsMark: { _ in false }) == nil)
        }
    }
}

@Suite struct NoteFillerTests {
    private func filler(_ fake: FillFake, maxTokens: Int? = nil) -> NoteFiller {
        NoteFiller(
            client: ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "m"), apiKey: "k", transport: fake),
            textGuard: TextGuard(isPrivate: { $0.contains("#private") }, cover: { $0.replacingOccurrences(of: "hunter2", with: "[blacked out]") }, holdsMark: { $0.contains("[blacked out]") }),
            maxTokens: maxTokens)
    }

    private let answer = #"{"items": [{"line": 5, "add": [{"text": "He sends access by Jan 8.", "from": [{"id": 6, "words": "I'll send access by January 8"}]}]}]}"#

    @Test func theLinesAreNumberedAndTheAnswerFindsThem() async throws {
        let fake = FillFake(text: answer)
        let reply = try await filler(fake).fill(kickoff)
        #expect(reply.additions.map(\.line) == [6])
        let sent = String(describing: fake.seen.bodies)
        #expect(sent.contains("who owns the jump box? ask Tom") && sent.contains("Tom, 14 minutes in"))
    }

    @Test func aLineWithAPasswordGetsNothingAndIsNotSent() async throws {
        let note = kickoff.replacingOccurrences(of: "tests after 8pm only", with: "the box says hunter2")
        let fake = FillFake(text: answer)
        // Four lines are asked about now, so the fifth is no line at all.
        await #expect(throws: FillInError.nothingMissing) { try await filler(fake).fill(note) }
        let sent = String(describing: fake.seen.bodies)
        #expect(!sent.contains("hunter2") && sent.contains("[blacked out]"))
    }

    @Test func nothingComesBetweenAPasswordAndItsLabel() async throws {
        let fake = FillFake(text: answer)
        var filler = filler(fake)
        // Only the line above says that it is one.
        filler.textGuard = TextGuard(isPrivate: { _ in false }, cover: { $0.replacing(/(?m)^code:\n+[a-z]+$/, with: { "code:" + $0.output.dropFirst(5).filter { $0 == "\n" } + "[blacked out]" }) }, holdsMark: { $0.contains("[blacked out]") })
        for gap in ["\n", "\n\n"] {
            _ = try? await filler.fill(kickoff.replacingOccurrences(of: "tests after 8pm only", with: "code:" + gap + "swordfish"))
            let sent = try #require((fake.seen.bodies.last?["messages"] as? [[String: Any]])?.last?["content"] as? String)
            #expect(!sent.contains("swordfish") && sent.contains("code:"))
            // Four lines are left to ask about.
            #expect(sent.contains(#""line":4"#) && !sent.contains(#""line":5"#))
        }
    }

    /// One asks for it and the other says it, so no line calls it a password.
    @Test func aPasswordSaidAsAnAnswerIsCovered() async throws {
        let fake = FillFake(text: answer)
        var filler = filler(fake)
        filler.textGuard = TextGuard(isPrivate: { _ in false }, cover: { $0.replacing(/the (password|pin) is [^\s.]*[0-9][^\s.]*/, with: { "the \($0.output.1) is [blacked out]" }) }, holdsMark: { $0.contains("[blacked out]") })
        let call = "\n[00:22:05] Ada: What is the password?\n[00:22:07] Tom: Wait.\n[00:22:09] Tom: It's sw0rdfish.\n[00:30:00] Ada: The PIN? 4417 again?\n[00:40:00] Tom: Room 4418 is ours."
        _ = try await filler.fill(kickoff + call, passages: [FillInPassage(title: "Box", words: "password?", note: "Box.md"), FillInPassage(title: "Box", words: "hunter22 for now", note: "Box.md"), FillInPassage(title: "Lab", words: "bench 12b", note: "Lab.md")])
        let sent = try #require((fake.seen.bodies.last?["messages"] as? [[String: Any]])?.last?["content"] as? String)
        #expect(!sent.contains("sw0rdfish") && !sent.contains("4417") && !sent.contains("hunter22"))
        // Nothing else is lost, and another note is not about it.
        #expect(sent.contains("What is the password?") && sent.contains("Wait.") && sent.contains("Nothing before eight") && sent.contains("bench 12b"))
    }

    /// What was found is hidden in all that goes, with the rule the app brings,
    /// and the answer is held against what went and nothing else.
    @Test func whatIsHiddenInOnePlaceIsHiddenInAll() async throws {
        let fake = FillFake(text: #"{"items": [{"line": 1, "add": [{"text": "The box takes it until Friday.", "from": [{"id": 1, "words": "The box takes hunter2 until Friday."}]}]}]}"#)
        var filler = filler(fake)
        filler.textGuard.coverTogether = { page, others, values in
            func one(_ text: String) -> String { (values + ["hunter2", "swordfish"]).reduce(text) { $0.replacingOccurrences(of: $1, with: "[blacked out]") } }
            return (one(page), others.map { $0.map(one) })
        }
        let note = "# Kickoff swordfish\nask Tom\nit is swordfish\n\n## Transcript\n[00:01] Tom: The box takes hunter2 until Friday.\n[00:02] Ada: So swordfish."
        let reply = try await filler.fill(note, passages: [FillInPassage(title: "Box swordfish", words: "swordfish again", note: "Box.md", heading: "On swordfish"), FillInPassage(title: "Lab", words: "bench 12b", note: "Lab.md")])
        let sent = try #require((fake.seen.bodies.last?["messages"] as? [[String: Any]])?.last?["content"] as? String)
        #expect(!sent.contains("swordfish") && !sent.contains("hunter2") && sent.contains("On [blacked out]") && sent.contains("bench 12b"))
        // One line is left to ask about, and the card shows what went.
        #expect(sent.contains(#""line":1"#) && !sent.contains(#""line":2"#))
        #expect(reply.additions.map(\.line) == [1] && reply.additions.first?.sentences.first?.sources.map(\.quote) == ["The box takes [blacked out] until Friday."])
        // The line above is no label: it stays one that something may go below.
        #expect(sent.contains("ask Tom"))
    }

    // MARK: - What stands near a password

    /// Only a word that says so. What it is worth is for the app's own rules.
    private func gapFiller(_ fake: FillFake) -> NoteFiller {
        var out = filler(fake)
        out.textGuard.speaksOfSecret = { ($0.map { $0.lowercased().contains("password") }, []) }
        return out
    }

    /// The numbers of what went, and all of the text.
    private func sent(_ note: String, _ passages: [FillInPassage] = []) async throws -> (turns: [Int], lines: [String], all: String) {
        let fake = FillFake()
        await #expect(throws: FillInError.nothingMissing) { try await gapFiller(fake).fill(note, passages: passages) }
        let messages = try #require(fake.seen.bodies.last?["messages"] as? [[String: Any]]).compactMap { $0["content"] as? String }
        let json = try #require(try JSONSerialization.jsonObject(with: Data((messages.last ?? "").utf8)) as? [String: Any])
        let words = (json["passages"] as? [[String: Any]] ?? []).compactMap { $0["words"] as? String }
        return (words.compactMap { $0.hasPrefix("turn ") ? Int($0.dropFirst(5)) : nil }, (json["note"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }, messages.joined(separator: "\n"))
    }

    private func call(_ count: Int, _ mentions: Set<Int>) -> String {
        "\n\n## Transcript\n" + (1...count).map { "[\(String(format: "%02d:%02d:%02d", $0 / 3600, $0 / 60 % 60, $0 % 60))] \($0 % 2 == 0 ? "Tom" : "Ada"): " + (mentions.contains($0) ? "the password?" : "turn \($0)") }.joined(separator: "\n")
    }

    /// Two turns before, eight after, and each mention begins the run again.
    @Test(arguments: [([], []), ([1], Array(1...9)), ([50], Array(48...58)), ([50, 55], Array(48...63)), ([20, 80], Array(18...28) + Array(78...88)), ([100], Array(98...100))] as [(Set<Int>, [Int])])
    func thePartOfACallAroundAPasswordIsNotSent(mentions: Set<Int>, gone: [Int]) async throws {
        let went = try await sent("Call\nask Tom" + call(100, mentions))
        #expect(went.turns == (1...100).filter { !gone.contains($0) })
        // The model hears that something isn't there, and not how much.
        #expect(!went.all.contains("the password?") && went.all.contains("is not given to you") == !gone.isEmpty)
        #expect(!went.all.contains("\(gone.count) turns"))
    }

    /// What follows in the same few lines is its name or itself. A longer line
    /// is something else.
    @Test(arguments: [
        ("wifi password\nHalden Guest\nsunflower\nask Ada about the lab and the portal", 3), ("wifi password is sunflower\n\nask Ada about the lab and the portal", 1), ("wifi password\n\nsunflower\n\nask Ada about the lab and the portal", 2),
        ("It is sunflower.\nThat is the password\n\nask Ada about the lab and the portal", 2), ("4417\npassword of the pad\n\nask Ada about the lab and the portal", 1), ("password\n1. lantern\n2. orbit\n3. velvet\n4. gravel\n5. piano\n6. sunset\n7. walnut\n8. copper\n9. ribbon\n10. meadow\n\nask Ada about the lab and the portal", 11),
        ("password\nlantern orbit velvet gravel\npiano sunset walnut copper\n\nask Ada about the lab and the portal", 3), ("## Passwords\nsunflower for everybody who comes as a guest\n\nand moonlight for those who work here\n\n## Plan\nask Ada about the lab and the portal", 3), ("> the password\nsunflower\n\nask Ada about the lab and the portal", 1),
        // It was found right below, and what comes then is something else.
        ("password:\n[blacked out]\nHalden\n\nask Ada about the lab and the portal", 3), ("passwords:\n[blacked out]\nand moonlight\n\nask Ada about the lab and the portal", 3),
        ("What is the password?\nI will look for it.\nOne moment.\nIt is sunflower.\n\nask Ada about the lab and the portal", 4),
    ])
    func theLinesOfTheirsAroundOneAreNotSent(lines: String, count: Int) async throws {
        for note in ["Call\nwho decides about the budget and when\n\n" + lines, "Call\nwho decides about the budget and when\n\n" + lines.replacingOccurrences(of: "\n", with: "\r\n")] {
            let went = try await sent(note, [FillInPassage(title: "Lab", words: "The lab opens on Monday", note: "Lab.md")])
            #expect(went.lines.filter { $0 != "## Plan" } == ["Call", "who decides about the budget and when", "ask Ada about the lab and the portal"])
            for word in ["sunflower", "moonlight", "lantern", "meadow", "piano", "Halden", "4417", "password?"] { #expect(!went.all.contains(word), "\(word)") }
            // Two lines are left that something may go below.
            #expect(went.all.contains(#""line":2"#) && !went.all.contains(#""line":3"#) && FillInPage(note).rough.count == count + 2 - (lines.hasPrefix("##") ? 1 : 0))
        }
    }

    @Test func theLinesOfAnotherNoteAroundOneAreNotSent() async throws {
        let office = "# Office\n\nThe printer is on the second floor.\n\nThe password:\n\n- sunflower\n- moonlight for staff\n\nThe door is green and the stairs are at the back\n\n## Desks\n\n| Who | Password |\n|---|---|\n| Ada | lantern |\n\n## Lunch\n\nLunch is at noon."
        let passages = FillInPassage.read(office, title: "Office", path: "Office.md") + FillInPassage.read("# Lab\n\nThe lab opens on Monday.", title: "Lab", path: "Lab.md") + FillInPassage.read("# Our passwords\n\nEverybody takes walnut", title: "Our passwords", path: "P.md")
        let went = try await sent("Call\nask Tom", passages)
        for word in ["printer", "green", "Lunch is at noon", "lab opens"] { #expect(went.all.contains(word), "\(word)") }
        for word in ["sunflower", "moonlight", "lantern", "walnut", "The password", "Who | Password", "Our passwords"] { #expect(!went.all.contains(word), "\(word)") }
    }

    /// Whose column is named for one has none of its cells sent, in any row.
    @Test func theCellsBelowAPasswordAreNotSent() async throws {
        #expect(FillInTable.cells(#"| [[Lab|the lab]] | a \| b | `x | y` | | last |"#).count == 5)
        let table = "| Room | Password | Who |\n|---|---|---|\n| Hall | sunflower | Ada has the keys |\n| Attic | moonlight | Tom |", note = "Call\nask Tom\n\n\(table)" + call(12, [])
        for (note, passages) in [(note, []), ("Call\nask Tom" + call(12, []), FillInPassage.read("# Rooms\n\n" + table, title: "Rooms", path: "Rooms.md"))] {
            let went = try await sent(note, passages)
            for word in ["sunflower", "moonlight", "Password"] { #expect(!went.all.contains(word), "\(word)") }
            #expect(went.turns == Array(1...12) && (passages.isEmpty || went.all.contains("Hall | Ada has the keys")))
        }
    }

    /// A heading is about all that is below it, up to the next one as high, and
    /// the last words before a call are about how it begins.
    @Test func aHeadingIsAboutWhatIsBelowIt() async throws {
        let office = "# Office\n\n## Passwords\n\n### Guests\n\nEverybody who comes for a day gets sunflower from the desk\n\n## Bins\n\nThey go out on Thursday evening"
        let went = try await sent("Call\nask Tom" + call(12, []), FillInPassage.read(office, title: "Office", path: "Office.md"))
        #expect(!went.all.contains("sunflower") && went.all.contains("Thursday evening") && went.turns == Array(1...12))
        for above in ["the password?", "## The password"] { #expect(try await sent("Call\nask Tom\n\n\(above)" + call(20, [])).turns == Array(9...20), "\(above)") }
        let list = try await sent("Call\nask Tom\n- the password\n  - downstairs it has been sunflower since the spring and nobody minds\n- ask Ada about the lab and the portal" + call(12, []))
        #expect(!list.all.contains("sunflower") && list.all.contains("the lab and the portal"))
    }

    /// What was found in there is hidden wherever else it is said.
    @Test func whatWasFoundThereIsHiddenEverywhereElse() async throws {
        let fake = FillFake()
        var filler = gapFiller(fake)
        filler.textGuard.coverTogether = { page, others, values in
            // Digits are a secret below a line that speaks of one, as in the app.
            func one(_ text: String) -> String { (values + (text.hasPrefix("the password?\n4417") ? ["4417"] : [])).reduce(text) { $0.replacingOccurrences(of: $1, with: "[blacked out]") } }
            return (one(page), others.map { $0.map(one) })
        }
        let note = "Call\nask Tom" + call(20, [3]).replacingOccurrences(of: "turn 5\n", with: "Use 4417 for it\n").replacingOccurrences(of: "turn 6\n", with: "The password is sunflower.\n").replacingOccurrences(of: "turn 18\n", with: "So 4417 and sunflower\n")
        _ = try? await filler.fill(note, passages: [FillInPassage(title: "Lab", words: "The lab has 4417 on the door", note: "Lab.md")])
        let sent = String(describing: fake.seen.bodies)
        #expect(!sent.contains("4417") && !sent.contains("sunflower") && sent.contains("So [blacked out] and [blacked out]") && sent.contains("The lab has [blacked out] on"))
    }

    @Test func whenAllOfItIsNearAPasswordThatIsSaid() async throws {
        let fake = FillFake(), filler = gapFiller(fake), seen = fake.seen
        await #expect(throws: FillInError.onlyNearPassword) { try await filler.fill("Call\nask Tom" + self.call(5, [2])) }
        await #expect(throws: FillInError.onlyNearPassword) { try await filler.fill("Call\nthe password" + self.call(30, [])) }
        #expect(seen.bodies.isEmpty && FillInError.onlyNearPassword.message.contains("password"))
        let reply = try await gapFiller(FillFake(text: #"{"items": [{"line": 1, "add": [{"text": "Tom has turn 14.", "from": [{"id": 3, "words": "turn 14"}]}]}]}"#)).fill("Call\nask Tom" + call(20, [3]))
        #expect(reply.hasGap && reply.additions.first?.sentences.first?.sources.first?.passage.words == "turn 14")
    }

    /// Only side by side do two pieces show it, right before they go. Then no
    /// answer can be from there.
    @Test func whatWasHiddenAtTheVeryLastIsNoSource() async throws {
        let fake = FillFake(text: #"{"items": [{"line": 1, "add": [{"text": "The box opens on Friday.", "from": [{"id": 1, "words": "opens on Friday"}]}, {"text": "The lab opens on Monday.", "from": [{"id": 2, "words": "opens on Monday"}]}]}]}"#)
        var filler = filler(fake)
        filler.textGuard.cover = { $0.contains(#""passages""#) ? $0.replacingOccurrences(of: "opens on Friday", with: "[blacked out]") : $0 }
        let reply = try await filler.fill("# Kickoff\nask Tom", passages: [FillInPassage(title: "Box", words: "The box opens on Friday", note: "Box.md"), FillInPassage(title: "Lab", words: "The lab opens on Monday", note: "Lab.md")])
        #expect(reply.additions.flatMap(\.sentences).map(\.text) == ["The lab opens on Monday."])
    }

    @Test func nothingPrivateGoes() async throws {
        let fake = FillFake(text: answer), filler = filler(fake), seen = fake.seen
        await #expect(throws: AIActionError.privateNote) { try await filler.fill(kickoff + "\n#private") }
        await #expect(throws: AIActionError.clientData) { try await filler.fill(kickoff) { AIActionError.clientData } }
        #expect(seen.bodies.isEmpty)
        await #expect(throws: AIActionError.privateNote) { try await filler.fill(kickoff) { seen.bodies.isEmpty ? nil : AIActionError.privateNote } }
        #expect(seen.bodies.count == 1)
        // One passage that is private stays behind.
        _ = try await filler.fill(kickoff, passages: [FillInPassage(title: "Diary", words: "secret plan #private", note: "Diary.md")])
        #expect(!String(describing: seen.bodies.last).contains("secret plan"))
    }

    @Test func withoutLinesOrSourcesNothingIsAsked() async throws {
        let fake = FillFake(), filler = filler(fake)
        await #expect(throws: FillInError.noLines) { try await filler.fill("# Title\n\n## Transcript\n[00:01] Tom: One.") }
        await #expect(throws: FillInError.noSources) { try await filler.fill("# Title\nask Tom") }
        await #expect(throws: FillInError.noLines) { try await filler.fill(kickoff, added: Set(FillInPage(kickoff).rough.map(\.text))) }
        await #expect(throws: FillInError.tooLong) { try await filler.fill(kickoff, maxTokens: 900, fake: fake) }
        #expect(fake.seen.bodies.isEmpty)
        await #expect(throws: FillInError.nothingMissing) { try await filler.fill(kickoff) }
        await #expect(throws: FillInError.unusable) { try await self.filler(FillFake(text: "Sorry")).fill(kickoff) }
    }

    @Test func aLongCallIsCutToWhatBelongsToTheLines() async throws {
        let talk = (3...900).map { "[\($0 / 60):\(String(format: "%02d", $0 % 60)):00] Ada: Some more about the weather and the garden, part \($0) of it." }
        let note = kickoff + "\n" + talk.joined(separator: "\n")
        let fake = FillFake(text: answer)
        _ = try? await filler(fake, maxTokens: 9_000).fill(note)
        let sent = try #require((fake.seen.bodies.first?["messages"] as? [[String: Any]])?.last?["content"] as? String)
        #expect(sent.count < 24_000)
        #expect(sent.contains("The jump box is mine") && sent.contains("Nothing before eight"))
    }
}

private extension NoteFiller {
    func fill(_ note: String, maxTokens: Int, fake: FillFake) async throws -> FillInReply {
        var next = self
        next.maxTokens = maxTokens
        return try await next.fill(note)
    }
}

private struct FillDice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}
