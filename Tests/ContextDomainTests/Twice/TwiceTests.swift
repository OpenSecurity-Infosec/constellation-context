@testable import ContextDomain
import Foundation
import Testing

/// A page on which lines are changed by hand, and what is offered after that.
struct TwiceSheet {
    var lines: [String]
    var changed: [(line: Int, before: String)] = []

    init(_ page: String) { lines = page.components(separatedBy: "\n") }

    var page: String { lines.joined(separator: "\n") }

    mutating func change(_ before: String, _ after: String) {
        let index = lines.firstIndex(of: before)!
        lines[index] = after
        changed.append((index, before))
    }

    var changes: [LineChange] {
        changed.reversed().map { change in
            LineChange(start: lines[..<change.line].reduce(0) { $0 + $1.utf16.count + 1 }, before: change.before, after: lines[change.line])
        }
    }

    var offer: TwiceOffer? {
        let changes = changes
        return Twice.rules(in: changes).lazy.compactMap { Twice.offer($0, after: changes, in: page) }.first
    }

    /// The page if the person says yes.
    func taken(_ offer: TwiceOffer) -> String {
        let text = NSMutableString(string: page)
        for place in offer.places.reversed() { text.replaceCharacters(in: place.range, with: place.new) }
        return text as String
    }

    func words(_ ranges: [NSRange]) -> [String] { ranges.map { (page as NSString).substring(with: $0) } }
}

private func offer(_ page: String, _ changes: (String, String)...) -> (TwiceSheet, TwiceOffer?) {
    var sheet = TwiceSheet(page)
    for (before, after) in changes { sheet.change(before, after) }
    return (sheet, sheet.offer)
}

@Suite struct TwiceTests {
    // MARK: - Words

    @Test func aRenameIsOfferedForTheRest() throws {
        let page = "# Plan\nthe client wants a report\nask the client about access\ntell the client\na client, and the client’s own team\nclients pay late\n"
        let (sheet, found) = offer(page, ("the client wants a report", "the customer wants a report"), ("ask the client about access", "ask the customer about access"))
        let it = try #require(found)
        #expect(it.rule == .words(old: Array("client".utf16), new: Array("customer".utf16)))
        #expect(it.done.count == 2 && sheet.words(it.done.map(\.range)) == ["customer", "customer"] && it.done.map(\.old) == ["client", "client"])
        #expect(it.places.count == 3 && it.unsure.isEmpty)
        #expect(sheet.taken(it) == "# Plan\nthe customer wants a report\nask the customer about access\ntell the customer\na customer, and the customer’s own team\nclients pay late\n")
    }

    @Test func severalWordsAreOneChange() throws {
        let (_, found) = offer(
            "the jump box is old\nlog in to the jump box first\na jump box and a jump cable\njump box again",
            ("the jump box is old", "the bastion host is old"), ("log in to the jump box first", "log in to the bastion host first"))
        let it = try #require(found)
        #expect(it.rule == .words(old: Array("jump box".utf16), new: Array("bastion host".utf16)))
        #expect(it.places.map(\.old) == ["jump box", "jump box"])
    }

    @Test func twiceInOneLineIsTwice() throws {
        let (_, found) = offer("ask Halden or Halden Labs\nHalden\nsee Halden", ("ask Halden or Halden Labs", "ask Larkspur or Larkspur Labs"))
        #expect(found?.done.count == 2 && found?.places.count == 2)
    }

    @Test func whatIsUnclearIsLeftAndSaid() throws {
        let page = """
        ---
        owner: client
        ---
        tell the client now
        and the client later
        Client meeting
        the client-side code
        `client` and [the client](https://client.example/a) and [[client]]
        see https://client.example/b
        ```
        client = 1
        ```
        a client here
        a client there
        """
        let (sheet, found) = offer(page, ("tell the client now", "tell the customer now"), ("and the client later", "and the customer later"))
        let it = try #require(found)
        #expect(sheet.words(it.places.map(\.range)) == ["client", "client", "client"])
        #expect(it.unsure.map(\.why) == [.inProperties, .otherCase, .partOfName, .inCode, .inLink, .inLink, .inLink, .inCode])
        #expect(sheet.taken(it).hasSuffix("a customer here\na customer there"))
        #expect(sheet.taken(it).contains("[the customer](https://client.example/a)"))
    }

    @Test(arguments: [
        // Common words, endings, how things stand, numbers, one letter.
        ("so their plan is", "so there plan is", "and their team", "and there team", "their"),
        ("the test runs", "the tests runs", "a test here", "a tests here", "test"),
        ("we call them", "we called them", "they call us", "they called us", "call"),
        ("- it is open - see", "- it is closed - see", "- still open now", "- still closed now", "open"),
        ("about 2025 it was", "about 2026 it was", "in 2025 and on", "in 2026 and on", "2025"),
        ("- owner: Priya", "- owner: Dana", "- lead: Priya", "- lead: Dana", "Priya"),
        ("| Login | Priya |", "| Login | Dana |", "| VPN | Priya |", "| VPN | Dana |", "Priya"),
        ("- [ ] call Tom", "- [x] call Tom", "- [ ] ask Ada", "- [x] ask Ada", "- [ ] more"),
        ("- one: a", "  - one: a", "- two: b", "  - two: b", "- three: c"),
        ("- one: a", "- ~~one: a~~", "- two: b", "- ~~two: b~~", "- three: c"),
        ("TODO: write it", "write it", "TODO: send it", "send it", "TODO: pay"),
        ("a plan", "a really good plan", "the plan", "the really good plan", "plan"),
    ])
    func whenInDoubtNothingIsSaid(_ one: String, _ one2: String, _ two: String, _ two2: String, _ more: String) {
        let (_, found) = offer(([one, two] + (0..<6).map { "\(more) \($0)" }).joined(separator: "\n"), (one, one2), (two, two2))
        #expect(found == nil, "\(String(describing: found?.places.map(\.new)))")
    }

    @Test func oneChangeOrTooFewPlacesIsNoOffer() {
        let page = "the client a\nthe client b\nthe client c\nthe client d"
        #expect(offer(page, ("the client a", "the customer a")).1 == nil)
        #expect(offer(page, ("the client a", "the customer a"), ("the client b", "the customer b")).1?.places.count == 2)
        #expect(offer(page, ("the client a", "the customer a"), ("the client b", "the customer b"), ("the client c", "the customer c")).1 == nil)
        #expect(offer(page, ("the client a", "the customer a"), ("the client b", "the buyer b")).1 == nil)
    }

    @Test func aPlaceThatSaysItAlreadyIsLeftAlone() throws {
        let page = "ask vpn team\nthe vpn is down\nVPN is a word\nold vpn\nnew vpn here"
        let (_, found) = offer(page, ("ask vpn team", "ask VPN team"), ("the vpn is down", "the VPN is down"))
        #expect(found?.places.count == 2 && found?.unsure.isEmpty == true)
    }

    // MARK: - Marks

    @Test func aMarkGoesRoundWordsOfOneKind() throws {
        let page = "open notes.swift first\nthen main.swift\nand `done.swift` too\nthen [a.swift](a.swift)\nlast.swift is last\nand first.py\nno files here. None."
        let (sheet, found) = offer(page, ("open notes.swift first", "open `notes.swift` first"), ("then main.swift", "then `main.swift`"))
        let it = try #require(found)
        #expect(it.rule == .mark(open: [0x60], close: [0x60], round: .kind(.file)))
        #expect(it.places.map(\.old) == ["last.swift", "first.py"] && it.places.map(\.new) == ["`last.swift`", "`first.py`"])
        #expect(sheet.words(it.done.map(\.range)) == ["`notes.swift`", "`main.swift`"])
    }

    @Test func aMarkGoesRoundTheSameWord() throws {
        let page = "Halden pays\nask Halden\n**Halden** is bold\nHalden again\n**all of Halden here**\nand Halden\nHALDEN"
        let (_, found) = offer(page, ("Halden pays", "**Halden** pays"), ("ask Halden", "ask **Halden**"))
        let it = try #require(found)
        #expect(it.places.count == 2 && it.places.allSatisfy { $0.new == "**Halden**" })
        #expect(it.unsure.map(\.why) == [.otherCase])
        // Two words that have nothing in common say nothing.
        #expect(offer("ask Tom\nask Ada\nask Sam\nask Dana", ("ask Tom", "ask **Tom**"), ("ask Ada", "ask **Ada**")).1 == nil)
        #expect(offer("- ask Tom\n- ask Ada\n- ask Sam\n- ask Dana", ("- ask Tom", "- ask **Tom**"), ("- ask Ada", "- ask **Ada**")).1 == nil)
        #expect(offer("ask Tom\nmeet Ada\nask Sam\nmeet Dana", ("ask Tom", "ask **Tom**"), ("meet Ada", "meet **Ada**")).1 == nil)
    }

    // MARK: - Dates

    @Test func datesAreWrittenOut() throws {
        let page = "- 3/14 kickoff\n- 3/20 access\n- 4/2 retest\n- 12/1 report\n- 13/45 what\n- 24/7 support\n- add 1/2 cup\n- 2026-04-02 stays\n- see 4/2/2026\n- on 1/2 we start"
        let (_, found) = offer(page, ("- 3/14 kickoff", "- March 14 kickoff"), ("- 3/20 access", "- March 20 access"))
        let it = try #require(found)
        #expect(it.places.map(\.old) == ["4/2", "12/1", "1/2"])
        #expect(it.places.map(\.new) == ["April 2", "December 1", "January 2"])
        #expect(it.unsure.map(\.why) == [.noSuchDate, .noSuchDate, .maybeNoDate])
    }

    @Test func theDayFirstWhenThePersonHasItFirst() throws {
        let (_, found) = offer("14/3 a\n2/4 b\n5/6 c\n7/8 d", ("14/3 a", "14 Mar a"), ("2/4 b", "2 Apr b"))
        #expect(found?.places.map(\.new) == ["5 Jun", "7 Aug"])
    }

    /// In May the short and the long name are one word, and 5/5 is the same
    /// both ways round.
    @Test func whatTheTwoDontSayIsNotGuessed() throws {
        #expect(offer("5/14 a\n5/20 b\n3/1 c\n4/2 d", ("5/14 a", "May 14 a"), ("5/20 b", "May 20 b")).1 == nil)
        let (_, may) = offer("5/14 a\n5/20 b\n5/1 c\n5/22 d\n4/2 e", ("5/14 a", "May 14 a"), ("5/20 b", "May 20 b"))
        #expect(may?.places.map(\.new) == ["May 1", "May 22"] && may?.unsure.map(\.why) == [.twoWays])
        let (_, same) = offer("5/5 a\n4/4 b\n3/1 c\n4/2 d\n6/6 e\n7/7 f", ("5/5 a", "2026-05-05 a"), ("4/4 b", "2026-04-04 b"))
        #expect(same == nil, "nobody said which year")
        let (_, other) = offer("8/8 a\n4/4 b\n3/1 c\n6/6 e\n7/7 f", ("8/8 a", "August 8 a"), ("4/4 b", "April 4 b"))
        #expect(other?.places.map(\.new) == ["June 6", "July 7"] && other?.unsure.map(\.why) == [.twoWays])
    }

    @Test func aYearIsNeverLost() throws {
        let page = "3/14/2026 a\n3/20/2026 b\n4/2/2026 c\n4/5/2026 d\n5/6/2025 e"
        let (_, found) = offer(page, ("3/14/2026 a", "March 14 a"), ("3/20/2026 b", "March 20 b"))
        #expect(found?.places.map(\.new) == ["April 2", "April 5"] && found?.unsure.map(\.why) == [.otherYear])
        let (_, iso) = offer(page, ("3/14/2026 a", "2026-03-14 a"), ("5/6/2025 e", "2025-05-06 e"))
        #expect(iso?.places.map(\.new) == ["2026-03-20", "2026-04-02", "2026-04-05"])
    }

    // MARK: - Lines

    @Test func aLineOfAListGetsAnotherShape() throws {
        let page = "# Setup\n- owner: Priya Nair\n- due: Friday\n- next step: call Tom, then write\n- where: Oslo\n- **done** already\n- just a line\n\n# Other\n- rule: never"
        let (sheet, found) = offer(page, ("- owner: Priya Nair", "- **owner** Priya Nair"), ("- due: Friday", "- **due** Friday"))
        let it = try #require(found)
        #expect(it.rule.isAboutLines && it.unsure.isEmpty)
        #expect(it.places.map(\.new) == ["- **next step** call Tom, then write", "- **where** Oslo"])
        #expect(sheet.taken(it).hasSuffix("# Other\n- rule: never"))
    }

    /// Board 28, as far as the lines themselves say what they become.
    @Test func theNotesOfTheBoard() throws {
        let page = "Call notes\ncall priya dec 3 kickoff\ncall tom dec 9 VPN\ncall ada dec 10 retest\ncall sam dec 11 the jump box\ncall jo or jun dec 16 lab\ncall dana dec 17 budget\n\nbring the badge"
        let (sheet, found) = offer(page, ("call priya dec 3 kickoff", "Dec 3, Priya, kickoff"), ("call tom dec 9 VPN", "Dec 9, Tom, VPN"))
        let it = try #require(found)
        #expect(it.places.map(\.new) == ["Dec 10, Ada, retest", "Dec 11, Sam, the jump box", "Dec 17, Dana, budget"])
        #expect(sheet.words(it.unsure.map(\.range)) == ["call jo or jun dec 16 lab"] && it.unsure.map(\.why) == [.otherShape])
    }

    @Test func wordsThatWouldGoAreNoShape() {
        // The person left something out of each; those words are not for a rule to drop.
        #expect(offer("- a: x (old)\n- b: y (late)\n- c: z (mine)\n- d: w (yours)", ("- a: x (old)", "- a, x"), ("- b: y (late)", "- b, y")).1 == nil)
        // The same shape by chance: nothing but words.
        #expect(offer("priya nair\ntom reyes\nbudget talks\nada lin", ("priya nair", "Nair, Priya"), ("tom reyes", "Reyes, Tom")).1 == nil)
    }

    /// "- [ ] call: Tom" stays a task, whatever is done to its words.
    @Test(arguments: [("- **owner** Priya", "- **due** Friday"), ("- Priya (owner)", "- Friday (due)"), ("- owner, Priya", "- due, Friday")])
    func whatStandsBeforeTheWordsStays(_ one: String, _ two: String) throws {
        let others = ["- [ ] call: Tom", "- [x] ask: Ada", "1. first: call", "> said: no", "when: June"]
        let page = (["- owner: Priya", "- due: Friday"] + others + ["  - where: Oslo", "* what: all of it"]).joined(separator: "\n")
        let (sheet, found) = offer(page, ("- owner: Priya", one), ("- due: Friday", two))
        let it = try #require(found)
        #expect(it.places.map(\.old) == ["  - where: Oslo", "* what: all of it"])
        #expect(sheet.words(it.unsure.map(\.range)) == others && it.unsure.allSatisfy { $0.why == .otherKindOfLine })
        #expect(it.places.allSatisfy { $0.new.hasPrefix($0.old.hasPrefix("*") ? "* " : "  - ") })
        // Two of different kinds say that all such lines of those kinds change.
        let (_, both) = offer(page, ("- owner: Priya", one), ("when: June", String(two.dropFirst(2)).replacingOccurrences(of: "Friday", with: "June").replacingOccurrences(of: "due", with: "when")))
        #expect(both?.places.map(\.old) == ["- due: Friday", "  - where: Oslo", "* what: all of it"])
    }

    @Test func aNewHeadGoesToLinesWithTheOldOne() throws {
        let (_, found) = offer("* owner: Priya\n* due: Friday\n* who: Tom\n  * when: June\n- where: Oslo\n* [ ] call: Ada", ("* owner: Priya", "- owner – Priya"), ("* due: Friday", "- due – Friday"))
        #expect(found?.places.map(\.new) == ["- who – Tom", "  - when – June"])
        // A line that has the new head, or no words at all, is not spoken of.
        let (_, listed) = offer("Tom - lab\nAda - badge\nSam - script\nJun - report\n---\n\n- Zoe - budget", ("Tom - lab", "- Tom - lab"), ("Ada - badge", "- Ada - badge"))
        #expect(listed?.places.map(\.new) == ["- Sam - script", "- Jun - report"] && listed?.unsure.isEmpty == true)
        // No bullet, but a checkbox or another sign in front of the words.
        let (sheet, plain) = offer("owner: Priya\ndue: Friday\n[ ] call: Tom\n\u{2022} ask: Ada\nwho: Sam\nwhere: Oslo", ("owner: Priya", "**owner** Priya"), ("due: Friday", "**due** Friday"))
        #expect(plain?.places.map(\.new) == ["**who** Sam", "**where** Oslo"])
        #expect(sheet.words((plain?.unsure ?? []).map(\.range)) == ["[ ] call: Tom", "\u{2022} ask: Ada"])
    }

    @Test func aLinkOrCodeIsNeverCutInTwo() throws {
        let cut = ["- [[Plan: Q3]] next", "- [docs: setup](https://a.example/x) here", "- `port: 80` open", "- ![shot: one](a.png)", "- [a: b][ref] it", "- <a title=\"x: y\">z</a>", "- say (only: once) more", "- the \"big: one\" here"]
        let page = (["- owner: Priya", "- due: Friday"] + cut + ["- where: see [[Plan: Q3]]", "- run: `make: all` twice", "- `vpn`: soon"]).joined(separator: "\n")
        let (sheet, found) = offer(page, ("- owner: Priya", "- **owner** Priya"), ("- due: Friday", "- **due** Friday"))
        let it = try #require(found)
        #expect(sheet.words(it.unsure.map(\.range)) == cut)
        #expect(it.unsure.map(\.why) == [.inLink, .inLink, .inCode, .inLink, .inLink, .inCode, .otherShape, .otherShape])
        // Whole in one part, it goes over as it is.
        #expect(it.places.map(\.new) == ["- **where** see [[Plan: Q3]]", "- **run** `make: all` twice", "- **`vpn`** soon"])
    }

    // MARK: - Places that only look right

    /// Counts, ratings and shares are written as days are.
    @Test func twoNumbersAreADayOnlyWhereADayStands() throws {
        let page = "# Plan\n- 3/14 kickoff\n- 3/20 access\n- 4/2 retest\n- starts on 5/6\n- due 6/7, or 6/9\n- 7/8 lab\n\n# Report\ntests: 9/12 passed\nrated 4/5 by users\nstep 3/7\n10/10 would do again\nscore 6/10\n- 2/3 of them\nfell by 2/3\n24/7\n| When | How well |\n| --- | --- |\n| 4/9 | 9/10 |"
        let (sheet, found) = offer(page, ("- 3/14 kickoff", "- March 14 kickoff"), ("- 3/20 access", "- March 20 access"))
        let it = try #require(found)
        #expect(it.places.map(\.old) == ["4/2", "5/6", "6/7", "6/9", "7/8"])
        #expect(sheet.words(it.unsure.map(\.range)) == ["9/12", "4/5", "3/7", "10/10", "6/10", "2/3", "2/3", "24/7", "4/9", "9/10"])
        #expect(it.unsure.allSatisfy { $0.why == .maybeNoDate || $0.why == .noSuchDate })
        // In a table it is the column that says it.
        let (_, cells) = offer("| When | How well |\n| --- | --- |\n| 3/14 | 4/9 |\n| 3/20 | 5/9 |\n| 1/2 | 6/9 |\n| 4/9 | 9/10 |", ("| 3/14 | 4/9 |", "| March 14 | 4/9 |"), ("| 3/20 | 5/9 |", "| March 20 | 5/9 |"))
        #expect(cells?.places.map(\.old) == ["1/2", "4/9"] && cells?.unsure.count == 4)
        // The same word in front.
        let (_, word) = offer("kickoff 3/14\nkickoff 3/20\nthe kickoff 4/9\nkickoff 5/9\npassed 6/9", ("kickoff 3/14", "kickoff March 14"), ("kickoff 3/20", "kickoff March 20"))
        #expect(word?.places.map(\.old) == ["4/9", "5/9"] && word?.unsure.count == 1)
    }

    @Test func mayAndMarchAreAlsoWords() throws {
        let page = "March 14 kickoff\nMay 20 access\nWe may 3 times a day\nthey march 12 miles\nApril 3 retest\nafter June 5 it ends"
        let (_, found) = offer(page, ("March 14 kickoff", "3/14 kickoff"), ("May 20 access", "5/20 access"))
        #expect(found?.places.map(\.new) == ["4/3", "6/5"] && found?.unsure.isEmpty == true)
        let (sheet, small) = offer("march 14 kickoff\napr 20 access\nwe may 3 times a day\nmay 3 lab\nmar 5 end\ndue may 9", ("march 14 kickoff", "3/14 kickoff"), ("apr 20 access", "4/20 access"))
        #expect(small == nil || sheet.words((small?.places ?? []).map(\.range)).contains("may 3") == false)
    }

    @Test func aBarInACellIsLeftAlone() throws {
        let page = "read/write for us\nread/write for them\nread/write for all\nread/write for none\n\n| Who | May |\n| --- | --- |\n| x | read/write |\n| y | read/write |"
        let (sheet, found) = offer(page, ("read/write for us", "read|write for us"), ("read/write for them", "read|write for them"))
        let it = try #require(found)
        #expect(it.places.count == 2 && it.unsure.map(\.why) == [.inTable, .inTable])
        #expect(sheet.taken(it).hasSuffix("| x | read/write |\n| y | read/write |"))
    }

    @Test func tagsAndCodeBySpacesAreCode() throws {
        let page = "the client a\nthe client b\nthe client c\n\n    let client = 2\n    print(client)\n\n<a class=\"client\" href=\"x\">the client</a>\n- one\n\n    more on the client\n"
        let (sheet, found) = offer(page, ("the client a", "the customer a"), ("the client b", "the customer b"))
        let it = try #require(found)
        #expect(it.unsure.map(\.why) == [.inCode, .inCode, .inCode])
        #expect(sheet.taken(it) == "the customer a\nthe customer b\nthe customer c\n\n    let client = 2\n    print(client)\n\n<a class=\"client\" href=\"x\">the customer</a>\n- one\n\n    more on the customer\n")
    }

    @Test func numbersNeedTheSameLetters() throws {
        let page = "see OPS-12 now\nand OPS-13\nthen OPS-14\nin UTF-8 and SHA-256\nCOVID-19\nCVE-2026-1234\nlast OPS-15"
        let (_, found) = offer(page, ("see OPS-12 now", "see `OPS-12` now"), ("and OPS-13", "and `OPS-13`"))
        #expect(found?.places.map(\.old) == ["OPS-14", "OPS-15"])
        #expect(offer(page, ("see OPS-12 now", "see `OPS-12` now"), ("COVID-19", "`COVID-19`")).1 == nil)
        let (_, cve) = offer("CVE-2026-1 is none\nCVE-2026-1234\nCVE-2026-1235\nCVE-2025-99999\nCVE-2024-1111\nOPS-1", ("CVE-2026-1234", "`CVE-2026-1234`"), ("CVE-2026-1235", "`CVE-2026-1235`"))
        #expect(cve?.places.count == 2)
    }

    // MARK: - What a look may cost

    /// Counted in steps, so a slow machine gives the same answer.
    @Test func aPageThatIsTooMuchIsLeftAlone() throws {
        let words = (0..<28).map { "w\($0)" }.joined(separator: ", ")
        var lines = ["- one, two, three, four, five, six!", "- red, blue, green, pink, grey, black!"] + (0..<4_000).map { "- \($0), \(words)" }
        let before = Array(lines[..<2])
        for index in 0..<2 { lines[index] = lines[index].replacingOccurrences(of: ",", with: " /") }
        let changes = [1, 0].map { LineChange(start: $0 == 0 ? 0 : lines[0].utf16.count + 1, before: before[$0], after: lines[$0]) }
        let rules = Twice.rules(in: changes)
        #expect(!rules.isEmpty)
        for rule in rules {
            let page = TwicePage(lines.joined(separator: "\n"))
            _ = Twice.offer(rule, after: changes, in: page)
            #expect(page.effort.spent < TwiceEffort.most + 1_000_000, "it stops soon after the limit")
        }
        // A long page of the usual kind is nowhere near it.
        let usual = (["- **owner** Priya", "- **due** Friday"] + (0..<3_000).map { "- step \($0): call Tom, then write to Ada about the badge" } + (0..<9_000).map { "A line \($0) of words, with nothing to do" }).joined(separator: "\n")
        let mine = [LineChange(start: 18, before: "- due: Friday", after: "- **due** Friday"), LineChange(start: 0, before: "- owner: Priya", after: "- **owner** Priya")]
        let page = TwicePage(usual), rule = try #require(Twice.rules(in: mine).first)
        #expect(Twice.offer(rule, after: mine, in: page)?.places.count == 3_000 && page.effort.spent * 3 < TwiceEffort.most, "\(page.effort.spent)")
    }

    @Test func nobodyWaitingMeansNoWork() async {
        let page = (["the customer a", "the customer b"] + (0..<4_000).map { "the client \($0)" }).joined(separator: "\n")
        let changes = [LineChange(start: 15, before: "the client b", after: "the customer b"), LineChange(start: 0, before: "the client a", after: "the customer a")]
        let spent = await Task { () -> Int in
            withUnsafeCurrentTask { $0?.cancel() }
            let page = TwicePage(page)
            #expect(Twice.offer(.words(old: Array("client".utf16), new: Array("customer".utf16)), after: changes, in: page) == nil)
            return page.effort.spent
        }.value
        #expect(spent == 0)
    }

    /// Ticks that never close: every one of them once looked through the rest
    /// of the line. What counts is what is found, and that it is right.
    @Test func ticksArePairedAsMarkdownDoes() {
        func code(_ line: String) -> [String] { TwicePage.spans(Array(line.utf16)).filter { $0.zone == .code }.map { TwiceText.string($0.words) } }
        #expect(code("a `b` c ``d ` e`` f") == ["`b`", "``d ` e``"])
        #expect(code("a `b c") == [] && code("`` a ` b") == [] && code("``` a `b` ``") == ["`b`"])
        #expect(code("`[[a]]` [[b]]") == ["`[[a]]`"] && TwicePage.spans(Array("`[[a]]` [[b]]".utf16)).count == 2)
    }

    // MARK: - The rest

    @Test func sameWordsTwiceOnThePageAreTwoPlaces() throws {
        let (sheet, found) = offer("# A\nthe client\n# A\nthe client\nthe client\nask the client x\nask the client y", ("ask the client x", "ask the customer x"), ("ask the client y", "ask the customer y"))
        #expect(found?.places.count == 3)
        #expect(sheet.taken(try #require(found)).contains("client") == false)
    }

    @Test func notNowIsRememberedByWhatWasOffered() throws {
        let a = offer("3/14 a\n3/20 b\n4/2 c\n4/5 d", ("3/14 a", "March 14 a"), ("3/20 b", "March 20 b")).1?.rule
        let b = offer("3/14 a\n3/20 b\n4/2 c\n4/5 d", ("3/14 a", "Mar 14 a"), ("4/2 c", "Apr 2 c")).1?.rule
        #expect(try #require(a).key == #require(b).key)
    }

    /// One more change by hand often makes a wider rule out of the same wish.
    @Test func aWiderRuleIsStillTheOneSentAway() throws {
        let page = "call tom dec 3 kickoff\ncall tom dec 9 access\ncall priya dec 10 retest\ncall ada dec 11 script\ncall tom dec 13 b\ncall tom dec 14 c\n- owner: Priya\n- due: Friday\n- who: Tom\n- where: Oslo"
        var sheet = TwiceSheet(page)
        sheet.change("call tom dec 3 kickoff", "Dec 3, Tom, kickoff")
        sheet.change("call tom dec 9 access", "Dec 9, Tom, access")
        let first = try #require(sheet.offer?.rule), refusal = TwiceRefusal(first, after: sheet.changes)
        sheet.change("call priya dec 10 retest", "Dec 10, Priya, retest")
        let wider = Twice.rules(in: sheet.changes)
        #expect(!wider.isEmpty && !wider.contains { $0.key == first.key })
        #expect(wider.contains { refusal.covers($0, after: sheet.changes) })
        // On another page, where only Priya is called.
        let (other, there) = offer("call priya dec 1 a\ncall priya dec 2 b\ncall priya dec 4 c\ncall priya dec 5 d", ("call priya dec 1 a", "Dec 1, Priya, a"), ("call priya dec 2 b", "Dec 2, Priya, b"))
        #expect(refusal.covers(try #require(there?.rule), after: other.changes))
        // Something else is another question.
        sheet.change("- owner: Priya", "- **owner** Priya")
        sheet.change("- due: Friday", "- **due** Friday")
        let bold = try #require(sheet.offer?.rule)
        #expect(bold.isAboutLines && !Twice.rules(in: sheet.changes).contains { refusal.covers($0, after: sheet.changes) })
    }
}
