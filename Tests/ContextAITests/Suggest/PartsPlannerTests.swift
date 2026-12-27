@testable import ContextAI
import Foundation
import Testing

/// Choosing what goes along with a suggestion. The clients are made up.
@Suite struct PartsPlannerTests {
    private static let now = Date(timeIntervalSince1970: 1_797_000_000) // December 2026
    private static var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    /// Words nobody else has, so that a test can find them in a request.
    private static func prose(_ word: String, _ count: Int = 200) -> String {
        stride(from: 0, to: count, by: 10).map { "The \(word)\($0) held up well and we wrote it down." }.joined(separator: " ")
    }

    /// What an AI wrote: other words in another order, all the way.
    private static func robotProse(_ count: Int) -> String {
        stride(from: 0, to: count, by: 10).map { "Our robot\($0) parts keep their shape for a whole year." }.joined(separator: " ")
    }

    private func page(_ text: String = "We spent two weeks on it.", title: String = "What we found", tags: [String] = ["report"]) -> PartsPage {
        var page = PartsPage(id: "Work/Now.md", title: title, text: text)
        page.tags = tags
        return page
    }

    private func source(_ id: String, _ kind: PartsSource.Kind = .page, _ text: String? = nil, tags: [String] = ["report"], daysAgo: Double = 30) -> PartsSource {
        let text = text ?? Self.prose(id.lowercased().filter(\.isLetter))
        var one = PartsSource(id: id, kind: kind, title: id, text: text)
        one.tags = tags
        one.modified = Self.now.addingTimeInterval(-daysAgo * 86_400)
        return one
    }

    private var rules: PartsRules {
        var rules = PartsRules()
        (rules.learnFrom, rules.neverFrom) = (["#report", "#blog"], ["#private"])
        return rules
    }

    private func plan(_ page: PartsPage, _ sources: [PartsSource], clients: [String] = [], rules: PartsRules? = nil, marks: Set<UInt64> = [], out: Set<String> = []) -> PartsPlan {
        PartsPlanner.plan(page: page, sources: sources, clients: clients, rules: rules ?? self.rules, aiMarks: marks, takenOut: out, now: Self.now, calendar: Self.calendar)
    }

    /// The person waits for a new choice after each ×, so what takes long is
    /// done once, before: whom each page names and how much an AI wrote.
    @Test func choosingAgainDoesNotGoThroughEveryPageAgain() {
        let clients = (0..<150).map { "Client\($0) Shipping" }
        let sources = (0..<24).map { source("Report \($0)", .page, Self.prose("word\($0)x", 3_000), daysAgo: Double($0)) }
        let clock = ContinuousClock(), marks = AIWords.marks(of: Self.robotProse(500))
        var reading: PartsReading?
        let once = clock.measure { reading = PartsReading(page: page(), sources: sources, clients: clients, aiMarks: marks) }
        guard let reading else { return }
        var again: PartsPlan?
        let each = (0..<3).map { _ in clock.measure { again = PartsPlanner.plan(reading, rules: rules, takenOut: ["Report 0"], now: Self.now, calendar: Self.calendar) } }.min() ?? .zero
        #expect(again == plan(page(), sources, clients: clients, marks: marks, out: ["Report 0"]))
        #expect(again?.picks.isEmpty == false && again?.picks.contains { $0.id == "Report 0" } == false)
        #expect(each * 2 < once, "\(each) each time, \(once) once")
        print("CHOOSING \(each) each time, \(once) once")
    }

    // MARK: Whose it is

    @Test func twoClientsNeverMeet() {
        var report = page("Larkspur asked us to look at the portal.")
        report.clients = ["Larkspur Logistics"]
        var own = source("Own")
        own.clients = ["Larkspur Logistics"]
        var other = source("Declared")
        other.clients = ["Halden Shipping"]
        let sources = [
            own, other,
            source("In the text", .page, Self.prose("quiet") + " Halden's portal was worse."),
            source("In the title of Halden"),
            source("Squeezed", .page, Self.prose("loud") + " See haldenshipping.example for it."),
            source("Work/Halden Shipping/Letter.md"),
            source("Linked", .fact, "The Halden portal runs 4.2."),
            source("How I write", .voice, "Short. As in the letter to Halden."),
            source("halden-report", .skill, "Say Halden first."),
        ]
        let plan = plan(report, sources, clients: ["Larkspur Logistics", "Halden Shipping"])
        #expect(plan.picks.map(\.id) == ["Own"])
        #expect(!plan.parts.systemText.lowercased().contains("halden"))
        #expect(plan.leftOut.count == 8 && plan.leftOut.allSatisfy { $0.why == "it’s about Halden Shipping" }, "\(plan.leftOut)")
        // The other way round, and by hand too.
        var theirs = page("x")
        theirs.clients = ["Halden Shipping"]
        var asked = own
        asked.isAdded = true
        let back = self.plan(theirs, [asked, other], clients: ["Larkspur Logistics", "Halden Shipping"])
        #expect(back.picks.map(\.id) == ["Declared"] && back.leftOut.map(\.why) == ["it’s about Larkspur Logistics"])
    }

    @Test func thePageSaysItsClientByItsTitleOrItsTextOrNobodys() {
        let clients = ["Larkspur Logistics", "Halden Shipping"]
        var about = source("About")
        about.clients = ["Larkspur Logistics"]
        #expect(plan(page(title: "What we found at Larkspur"), [about], clients: clients).picks.count == 1)
        #expect(plan(page("The Larkspur portal."), [about], clients: clients).picks.count == 1)
        // Two in the text, or none: then no client's page goes along.
        #expect(plan(page("Larkspur and Halden."), [about], clients: clients).picks.isEmpty)
        let nobody = plan(page("A quiet week."), [about, source("Plain")], clients: clients)
        #expect(nobody.picks.map(\.id) == ["Plain"] && nobody.leftOut.map(\.why) == ["it’s about Larkspur Logistics"])
    }

    @Test func aNameIsFoundHoweverItIsWritten() {
        let names = ClientNames(["Nordlys Åpen", "Acme", "Orion", "[[Clients/Blue Heron|Heron]]", "AB"])
        #expect(names.all == ["Nordlys Åpen", "Acme", "Orion", "Blue Heron", "AB"])
        for text in ["nordlys apen", "NordlysÅpen", "#nordlys-apen", "the Nordlys report"] { #expect(names.found(in: text) == ["Nordlys Åpen"], "\(text)") }
        #expect(names.found(in: "Acme's, and two Acmes") == ["Acme"])
        #expect(names.found(in: "blue-heron.example") == ["Blue Heron"] && names.found(in: "the myblueheron app") == ["Blue Heron"])
        // Not a part of another word, not across two words, not a common first word.
        #expect(names.found(in: "an orionid, acmeist, blue sky, Blue, tab lets").isEmpty)
        #expect(ClientNames(["Larkin Sound"]).found(in: "a dark insound").isEmpty)
    }

    /// People write "Halden", whatever the client is called in full and
    /// however the tag or the folder spells it.
    @Test(arguments: [
        ("halden shipping", "Halden"), ("halden-shipping", "Halden"), ("Halden Shipping", "halden"), ("The Halden Group", "Halden"), ("Acme Corp", "Acme"),
        ("acme corp", "ACME"), ("Acme Logistics", "Acme"), ("EY", "EY"), ("ey", "EY"), ("H&M", "H&M"), ("BP plc", "BP"), ("Nord Lys AS", "Nord Lys"),
        ("Target Corp", "Target"), ("Halden Shipping", "haldenvpn.example"), ("3M", "3M"),
    ]) func anotherClientsShortNameKeepsAPageOut(_ client: String, _ written: String) {
        var report = page("The Larkspur portal.")
        report.clients = ["Larkspur Logistics"]
        let plan = plan(report, [source("Theirs", .page, Self.prose("quiet") + " \(written) had it worse."), source("Mine")], clients: ["Larkspur Logistics", client])
        #expect(plan.picks.map(\.id) == ["Mine"] && plan.leftOut.map(\.why) == ["it’s about \(client)"], "\(client): \(plan.leftOut)")
        #expect(!plan.parts.systemText.lowercased().contains(written.lowercased()))
    }

    @Test func anOrdinaryWordIsNoClient() {
        let names = ClientNames(["EY", "Target Corp", "United Inc", "New Horizons", "IT Partners", "Shell plc", "Northern Lights Group"])
        let text = "They hit the target, eyed a shell, and united the company. New rules for IT. Northern winds."
        #expect(names.found(in: text).isEmpty, "\(names.found(in: text))")
        #expect(names.found(in: "the northern lights") == ["Northern Lights Group"])
    }

    @Test func aClientWrittenInTwoWaysIsOne() {
        var report = page("The Larkspur portal.")
        report.clients = ["Larkspur"]
        var long = source("Long", .page, Self.prose("long") + " Larkspur did well.")
        long.clients = ["Larkspur Logistics AS"]
        let short = source("Short", .page, Self.prose("short") + " Larkspur did well.")
        #expect(Set(plan(report, [long, short], clients: ["Larkspur", "Larkspur Logistics AS"]).picks.map(\.id)) == ["Long", "Short"])
        report.clients = ["Larkspur Logistics"]
        #expect(plan(report, [long, short], clients: ["larkspur", "Larkspur Logistics AS"]).picks.count == 2)
        // Two of that name, so nobody can say which one it is.
        let two = plan(report, [long, short], clients: ["Larkspur", "Larkspur Logistics AS", "Larkspur Foods"])
        #expect(two.picks.isEmpty && two.leftOut.count == 2)
        let names = ClientNames(["Halden", "Halden Shipping", "Target", "Target Foods"])
        #expect(names.id("Halden") == names.id("the Halden Shipping Ltd") && names.id("Target") != names.id("Target Foods"))
    }

    /// The page became another client's after its parts were chosen.
    @Test func aPageThatChangesItsClientIsSeen() {
        let clients = ["Larkspur Logistics", "Halden Shipping"], then = page("The Larkspur portal.")
        #expect(PartsPlanner.isForSameClients(page("The Larkspur portal. It held."), as: then, sources: [], clients: clients))
        #expect(!PartsPlanner.isForSameClients(page("The Larkspur portal. Halden."), as: then, sources: [], clients: clients))
        var theirs = then
        theirs.clients = ["Halden Shipping"]
        #expect(!PartsPlanner.isForSameClients(theirs, as: then, sources: [], clients: clients))
    }

    // MARK: Whose words they are

    @Test func aPageAnAIWroteMoreThanAFifthOfStaysOut() {
        let mine = Self.prose("mine", 300), theirs = Self.robotProse(100)
        let marks = AIWords.marks(of: theirs)
        #expect(plan(page(), [source("A", .page, theirs)], marks: marks).leftOut.map(\.why) == ["an AI wrote most of it"])
        #expect(plan(page(), [source("A", .page, mine + "\n\n" + theirs)], marks: marks).leftOut.first?.why.hasPrefix("an AI wrote 2") == true)
        // At a sixth the page goes, and the AI's paragraph does not.
        let long = Self.prose("mine", 600)
        let some = plan(page(), [source("A", .page, theirs + "\n\n" + long)], marks: marks)
        #expect(some.picks.count == 1 && !some.parts.samples.contains("robot") && some.parts.samples.contains("mine0"))
        var made = source("B")
        made.madeBy = "Servitor"
        #expect(plan(page(), [made]).leftOut.map(\.why) == ["an AI made it"])
        // Case, marks and lines don't hide it; a reworded text is the person's.
        #expect(AIWords.share(of: theirs.uppercased().replacingOccurrences(of: ".", with: "\n"), writtenByAI: marks) > 0.9)
        #expect(AIWords.share(of: mine, writtenByAI: marks) < 0.2)
        #expect(AIWords.marks(of: "only three words").isEmpty)
    }

    @Test func theFifthIsTheLimit() {
        // 40 words: 8 of an AI's are 20% and may stay, 9 may not.
        func words(_ name: String, _ count: Int) -> String { (0..<count).map { "\(name)\($0)" }.joined(separator: " ") }
        let marks = AIWords.marks(of: words("x", 9))
        #expect(AIWords.share(of: words("x", 8) + " " + words("a", 32), writtenByAI: marks) == 0.2)
        for (ai, goes) in [(8, true), (9, false)] {
            var one = source("A", .page, words("a", 40 - ai) + ". " + words("x", ai) + ".")
            one.isAdded = true
            let plan = plan(page(), [one], marks: marks)
            #expect(plan.leftOut.isEmpty == goes, "\(ai): \(plan.leftOut)")
        }
    }

    // MARK: Tags

    @Test func aTagInNeverFromWinsOverEverything() {
        var asked = source("A", tags: ["report", "Private/health"])
        asked.isAdded = true
        let plan = plan(page(), [asked, source("B", .fact, "x is 1", tags: ["private"]), source("C")])
        #expect(plan.picks.map(\.id) == ["C"])
        #expect(plan.leftOut.map(\.why) == ["it’s tagged #private", "it’s tagged #private"])
    }

    @Test func onlyTaggedPagesAreLearnedFromUnlessThePersonAsks() {
        var asked = source("Asked", tags: [])
        asked.isAdded = true
        var typed = source("Typed", tags: [])
        typed.type = "Report"
        let plan = plan(page(), [source("Plain", tags: ["todo"]), asked, typed])
        #expect(plan.picks.map(\.id) == ["Asked", "Typed"] && plan.leftOut.isEmpty)
        #expect(plan.picks.map(\.why) == ["you added it, November", "same kind of page, November"])
        var none = rules
        none.learnFrom = []
        #expect(self.plan(page(), [typed], rules: none).picks.isEmpty)
    }

    @Test func theNearestAndNewestGoFirstAndTheMonthSaysWhen() {
        var page = page(tags: ["report", "vpn"])
        page.type = "letter"
        var same = source("Same type", tags: ["report"], daysAgo: 300)
        same.type = "letter"
        let plan = plan(page, [
            source("Old", daysAgo: 800), source("Blog", tags: ["blog"], daysAgo: 1), same, source("Vpn", tags: ["report", "vpn"]),
            source("Shared", tags: ["blog", "vpn"], daysAgo: 60),
        ])
        #expect(plan.picks.map(\.id) == ["Same type", "Vpn", "Old"])
        #expect(plan.picks.map(\.why) == ["same kind of page, February", "same kind of page, November", "same kind of page, October 2024"], "\(plan.picks.map(\.why))")
        #expect(self.plan(page, [source("Shared", tags: ["blog", "vpn"])]).picks.first?.why == "also tagged #vpn, November")
    }

    // MARK: What of a page

    @Test func aPassageIsRunningTextInARow() throws {
        let body = "# Title\n\n#report #vpn\n\n- a list\n- of things\n\n| a | b |\n|---|---|\n\n" + Self.prose("first", 100) + "\n\n## Next\n\n" + Self.prose("second", 100)
            + "\n\n```\nlet x = 1\n```\n\n> a quote\n\n" + Self.prose("third", 400)
        let text = try #require(Passage.pick(from: body, least: 60, mostTokens: 2_000, aiMarks: []))
        #expect(text.contains("first0") && text.contains("second0"))
        for word in ["Title", "#report", "a list", "|", "let x", "quote", "third"] { #expect(!text.contains(word), "\(word)") }
        #expect((150...400).contains(Passage.count(text)))
        // A paragraph too long for the room is cut at a sentence.
        let cut = try #require(Passage.pick(from: Self.prose("long", 900), least: 60, mostTokens: 200, aiMarks: []))
        #expect(cut.hasSuffix(".") && Passage.tokens(cut) <= 200 && cut.hasPrefix("The long0"))
        #expect(Passage.pick(from: "- only\n- a list", least: 1, mostTokens: 200, aiMarks: []) == nil)
        #expect(Passage.pick(from: "Two words.", least: 60, mostTokens: 200, aiMarks: []) == nil)
    }

    /// The room is for the person's own writing, so what is left is used.
    @Test func passagesGrowIntoTheRoomThatIsLeft() {
        func long(_ id: String) -> PartsSource { source(id, .page, (0..<40).map { Self.prose("\(id.lowercased())\($0)x", 60) }.joined(separator: "\n\n")) }
        let two = plan(page(), [long("A"), long("B")])
        #expect(two.picks.count == 2 && (1_700...2_000).contains(Passage.tokens(two.parts.samples)), "\(two.picks.map(\.tokens))")
        for pick in two.picks { #expect((150...Passage.mostWords).contains(Passage.count(pick.text))) }
        #expect(plan(page(), [long("A"), long("B"), long("C"), long("D")]).picks.count == 3)
    }

    // MARK: Skills, the voice note and facts

    @Test func aHeadingThatSaysTheSameIsNotSentTwice() {
        let plan = plan(page(), [
            source("Mine", .voice, "# How I write\n\nShort words.", tags: []), source("Portal", .fact, "# portal\n\nIt runs 9.1.", tags: []),
            source("Notes", .fact, "# The VPN\n\nIt runs too.", tags: []),
        ])
        #expect(plan.parts.voice == "Short words." && plan.parts.facts == "Portal\nIt runs 9.1.\n\nNotes\n# The VPN\n\nIt runs too.")
    }

    @Test func threeSkillsGoWithTheirTextAndTheRestByName() {
        let skills = ["a", "b", "c", "d"].map { name -> PartsSource in
            var one = source(name, .skill, "Rule of \(name).", tags: [])
            one.why = "because this page is tagged #report"
            return one
        }
        let plan = plan(page(), skills + [source("How I write", .voice, "Short words.", tags: [])])
        #expect(plan.parts.skills == "a\nRule of a.\n\nb\nRule of b.\n\nc\nRule of c.\n\nd (by name only)")
        #expect(plan.picks.last?.why == "because this page is tagged #report, by name only")
        #expect(plan.parts.voice == "Short words." && plan.picks.first?.kind == .voice)
    }

    @Test func aTableIsItsOpenRows() {
        func row(_ id: String, _ text: String, _ client: String? = nil) -> PartsSource {
            var row = source(id, .fact, "- \(id): \(text)", tags: [])
            row.clients = [client].compactMap(\.self)
            return row
        }
        var table = source("Findings.base", .fact, "", tags: [])
        var hidden = row("R4", "secret")
        hidden.blocked = "it’s private"
        table.rows = [row("R1", "old build"), row("R2", "Halden's link", "Halden Shipping"), row("R3", "reset link", "Larkspur"), hidden]
        var page = page()
        page.clients = ["Larkspur"]
        let plan = plan(page, [table], clients: ["Larkspur", "Halden Shipping"])
        #expect(plan.picks.map(\.why) == ["two of four rows in the table"] && plan.picks.map(\.files) == [["R1", "R3"]])
        #expect(plan.parts.facts == "Findings.base\n- R1: old build\n- R3: reset link")
        #expect(plan.leftOut.map { "\($0.title), \($0.why)" } == ["R2, it’s about Halden Shipping", "R4, it’s private"], "what is missing can be seen")
        let without = self.plan(page, [table], clients: [], out: ["R3"])
        #expect(without.parts.facts == "Findings.base\n- R1: old build" && without.leftOut.contains { $0.id == "R3" && $0.isByHand })
        // The page itself is no row, and many of a kind are one line.
        table.rows = [row("Work/Now.md", "this"), row("R1", "old build")] + (5..<9).map { row("R\($0)", "x", "Halden Shipping") }
        let many = self.plan(page, [table], clients: ["Larkspur", "Halden Shipping"])
        #expect(many.picks.map(\.files) == [["R1"]] && many.leftOut.map { "\($0.title), \($0.why)" } == ["4 rows of Findings.base, it’s about Halden Shipping"], "\(many.leftOut)")
    }

    @Test func rowsSayAllTheyHaveWhereThereIsRoom() {
        func row(_ id: String, _ words: Int) -> PartsSource {
            var row = source(id, .fact, "- \(id): short", tags: [])
            row.whole = "- \(id): short; " + Self.prose(id.lowercased(), words)
            return row
        }
        var table = source("Findings", .fact, "", tags: [])
        table.rows = [row("Ra", 50), row("Rb", 50)]
        let all = plan(page(), [table])
        #expect(all.picks.map(\.why) == ["two rows in the table"] && all.parts.facts.contains("rb40 held") && all.parts.facts.split(separator: "\n").count == 3)
        table.rows = [row("Ra", 3_000), row("Rb", 3_000)]
        let cut = plan(page(), [table])
        #expect(cut.parts.facts.contains("ra0") && cut.parts.facts.contains("rb0") && Passage.tokens(cut.parts.facts) <= 800 && cut.parts.facts.hasSuffix("."))
    }

    // MARK: Room

    @Test(arguments: [500, 1_000, 4_000, 10_000]) func itAllFitsTheRoomAndAddsUp(_ room: Int) {
        var rules = rules
        rules.roomTokens = room
        for words in [0, 40, 700, 6_000] {
            let text = Self.prose("page", words)
            let sources = (0..<5).map { source("Page \($0)", .page, Self.prose("p\($0)x", 2_000)) } + [
                source("How I write", .voice, Self.prose("voice", 2_000), tags: []), source("skill", .skill, Self.prose("skill", 2_000), tags: []),
                source("Fact", .fact, Self.prose("fact", 3_000), tags: []), source("Fact 2", .fact, Self.prose("more", 3_000), tags: []),
            ]
            let plan = plan(page(text), sources, rules: rules), system = plan.parts.systemText
            let sent = plan.parts.fitting(String(text.suffix(room)), limit: max(500, room))
            #expect(PartsPlan.tokens(system: system, page: sent) <= max(room, 500) + 1 || sent.count <= SuggestParts.leastPage, "room \(room), page \(words): \(PartsPlan.tokens(system: system, page: sent))")
            // Each cost is its part of the start; what is left is what is always told.
            let picked = plan.picks.reduce(0) { $0 + $1.tokens }, all = Passage.tokens(system)
            let always = Passage.tokens(SuggestParts.original + SuggestParts.fixed)
            #expect(picked < all + plan.picks.count * 2 && all - picked < always + 40, "room \(room): \(picked) of \(all)")
            for pick in plan.picks { #expect(system.contains(pick.text), "\(pick.id) is not in the request as listed") }
            if room >= 4_000, words <= 700 { #expect(Set(plan.picks.map(\.kind)) == [.voice, .skill, .fact, .page]) }
        }
    }

    @Test func whatIsTakenOutIsGoneAndCanBeSeen() {
        let sources = [source("A"), source("B"), source("How I write", .voice, "Short.", tags: [])]
        let before = plan(page(), sources), after = plan(page(), sources, out: ["A", "How I write"])
        #expect(before.parts.systemText.contains("The a0") && !after.parts.systemText.contains("The a0"))
        #expect(after.parts.voice.isEmpty && after.parts.samples == before.parts.samples.components(separatedBy: "\n\n").filter { $0.contains("b0") }.joined().replacingOccurrences(of: "Passage 2", with: "Passage 1"))
        #expect(after.leftOut.count { $0.isByHand } == 2 && after.leftOut.allSatisfy { $0.why == "you took it out" })
    }

    @Test func theSameInputGivesTheSameStart() {
        let sources = (0..<20).map { source("P\($0)", daysAgo: 5) }
        let first = plan(page(), sources).parts.systemText
        #expect(plan(page(), sources.reversed()).parts.systemText == first)
        #expect(!first.contains("P0") && first.contains("Passage 1\n"), "a title says what a page is about, not how it is written")
    }

    @Test func onlyOneNoteAndNothingTwice() {
        #expect(plan(page(), []).parts.systemText == SuggestParts().systemText)
        let both = plan(page(), [source("A", .fact), source("A"), source("Work/Now.md")])
        #expect(both.picks.map(\.kind) == [.fact] && both.leftOut.isEmpty, "the page itself and a page that goes already")
        var asked = source("A")
        asked.isAdded = true
        #expect(plan(page(), [source("A", .fact), asked]).picks.map(\.kind) == [.page])
    }
}
