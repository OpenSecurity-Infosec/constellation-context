@testable import ContextAI
import Foundation
import Testing

/// Answers with what it is told, and keeps each request.
private final class LensTransport: ModelTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _bodies: [String] = []
    let answer: String
    init(_ answer: String) { self.answer = answer }
    var bodies: [String] { lock.withLock { _bodies } }

    func post(_ url: URL, headers: [String: String], body: Data) async throws -> (status: Int, data: Data) {
        lock.withLock { _bodies.append(String(decoding: body, as: UTF8.self)) }
        return (200, try JSONSerialization.data(withJSONObject: ["model": "m", "choices": [["message": ["content": answer]]]]))
    }
}

/// The page of board 25.
private let findings = """
# Larkspur findings

The gateway runs 9.1.4 build 2207, out of support since March, and prints that on /remote/login.

| Finding | Severity | Evidence |
| --- | --- | --- |
| Password reset link never expires | High | No TTL on token |
| Session survives sign-out | Medium | JWT not revoked |

Note to self: Tom was annoyed about the VPN one. Go easy.
"""

@Suite struct LensPageTests {
    private func kinds(_ text: String) -> [LensPassage.Kind] { LensPage.read(text).passages.map(\.kind) }

    @Test func everyLineIsKnownForWhatItIs() {
        #expect(kinds(findings) == [.title, .text, .head, .rule, .row, .row, .text])
        #expect(kinds("---\ntype: report\n---\n# T\n\ntext here\n- item\n1. one\n> said\n## H\n***\n```\n| a | b |\n```\n%% mine %%\n![[a.png]]\n#one #two\n<!--\nx\n-->\nend")
            == [.properties, .properties, .properties, .title, .text, .item, .item, .quote, .heading(2), .rule, .code, .code, .code, .comment, .other, .other, .comment, .comment, .comment, .text])
        // Without an end it is a rule and no header.
        #expect(kinds("T\n---\ntext")[1] == .rule)
        #expect(kinds("").isEmpty && kinds("\n\n").isEmpty)
    }

    @Test func aRowHasItsCellsAndTheirPlaces() throws {
        let page = LensPage.read(findings), row = page.passages[4], ns = findings as NSString
        #expect(row.cells.map(\.words) == ["Password reset link never expires", "High", "No TTL on token"])
        #expect(row.cells.map { ns.substring(with: $0.range) } == row.cells.map(\.words))
        #expect(row.columns == ["Finding", "Severity", "Evidence"] && row.table == 0)
        // A severity alone is never said another way.
        #expect(row.openCells == [0, 2])
        let other = LensPage.read("T\na | `b|c` | [[N\\|the note]]\n--|--|--\n1 | 2 | 3\n\n| x |\n|--|\n| y |").passages
        #expect(other[1].cells.map(\.words) == ["a", "b|c", "the note"])
        #expect(other.map(\.table) == [nil, 0, 0, 0, 1, 1, 1])
    }

    @Test func aPlaceOnThePageFindsItsLine() {
        let page = LensPage.read(findings), ns = findings as NSString
        #expect(page.index(at: ns.range(of: "9.1.4").location) == 1)
        #expect(page.index(at: ns.range(of: "9.1.4").location - 10) == 1)
        #expect(page.index(at: ns.range(of: "\n\nThe gateway").location + 1) == nil, "an empty line")
        #expect(page.index(at: ns.length + 9) == nil)
    }

    @Test func marksAreNoWords() {
        #expect(LensText.plain("**Bold** and *slanted* `code` [words](https://x.y) [[Note|name]] [[Other]] 2 * 3 * 4 a_b_c") == "Bold and slanted code words name Other 2 * 3 * 4 a_b_c")
    }

    @Test(arguments: [
        "Note to self: Tom was annoyed.", "- [ ] **Note to self:** Tom", "> notes to self", "TODO ask Tom", "Private: he is leaving", "Upgrade done (note to self: ask Tom)",
        "Don’t send this before Friday", "Internal: margin is thin", "Notiz an mich: Tom fragen", "| Admin page | High | note to self: check again |", "ask #private/x",
        "(Private) we were sloppy here.", "Do not mention this to the client.", "Please don’t mention it to them.", "Confidential: they owe money.", "My own note: we never tested this.",
        "Private note: we never tested the backup.", "Private notes: Tom is cross.", "Internal notes: margin is thin", "Internal comment: they pay late", "Personal note: ask Tom", "My note: ask Tom",
        "Note for me: ask Tom", "Reminder to self: ask Tom", "**Private note:** ask Tom", "Internal notes from Tuesday: Tom is cross", "Upgrade done (private note: ask Tom)", "It works. My comment: barely.",
        "For internal use only: the margin is thin.", "Price agreed at 4,000. Internal: our cost is 2,500.", "Price agreed at 4,000. Private: our cost is 2,500.", "Price agreed at 4,000. Confidential: our cost is 2,500.",
        "Price agreed<br>Internal: our cost is 2,500.", "**Internal** – margin is thin", "Internal - margin is thin", "Note-to-self: ask Tom", "**3. Private note:** ask Tom", "🔒 Internal: margin is thin", "Nur intern: Tom fragen",
        "This page is internal only.", "Pricing (internal only)", "Do not share this.", "Do not share passwords with the client.",
        "Interne Notiz: Tom fragen", "Personal: he is leaving", "Not for client: we were late", "~~Note to self: Tom~~", "<u>Internal note</u>: ask Tom",
    ]) func aNoteToOneselfIsKnown(line: String) {
        let head = line.hasPrefix("|") ? "| a | b | c |\n|--|--|--|\n" : ""
        #expect(LensPage.read("T\n\n\(head)\(line)\n").passages.last?.isForSelf == true)
    }

    @Test(arguments: ["Todoist is used by the team.", "The internal network is flat.", "Private keys are readable by everyone.", "Selfridges is a shop.", "Internal IP 10.0.0.4 answers.", "The docs do not mention TLS.", "Confidential data leaves the network.",
        "Private notes are readable by everyone.", "My notes show an open port.", "The app stores comments (private ones too).", "Notes to self-service users are public.", "- Private", "- Internal", "Internal comments are open to guests.",
        "| Private notes | anyone reads them | High |", "| Internal | 10.0.0.0/8 | flat |", "**Private keys are readable**", "Confidential",
        "Make the admin page internal only.", "Please do not share your password with anyone.", "Do not send passwords by email.", "The host db.internal: 10.0.0.4 answers.", "Internal–external routing is open.", "3 internal notes were readable by guests."])
    func otherWordsAreNot(line: String) {
        let head = line.hasPrefix("|") ? "| a | b | c |\n|--|--|--|\n" : ""
        #expect(LensPage.read("T\n\n\(head)\(line)\n").passages.last?.isForSelf == false)
    }

    @Test func whatBelongsToANoteToOneselfIsLeftOutToo() {
        func own(_ text: String) -> [String] { LensPage.read("T\n\n" + text).passages.filter(\.isForSelf).map(\.words) }
        // The next line of the same thought, but nothing after an empty line.
        #expect(own("Note to self: Tom is cross.\nGo easy.\n\nThe page.") == ["Note to self: Tom is cross.", "Go easy."])
        #expect(own("- Note to self: Tom\n  - why he is\n- the fix") == ["Note to self: Tom", "why he is"])
        #expect(own("## Internal\nmargin\n### more\nx\n## Fix\nupdate") == ["Internal", "margin", "more", "x"])
        #expect(own("## Internal network\nflat").isEmpty)
        for head in ["3. Internal notes", "3 Internal notes", "3.2 Private notes", "A. Private", "Appendix B: Internal notes", "Internal use only", "For internal use only", "Private 🔒", "ℹ️ Internal notes", "internal_notes"] {
            #expect(own("## \(head)\n\nmargin\n\n## Fix\nupdate").suffix(1) == ["margin"], "\(head)")
        }
        #expect(own("> [!private] Mine\n> do we even know this\n\n> said") == ["[!private] Mine", "do we even know this"])
    }

    /// "Note to self:" on a line of its own is about what comes next.
    @Test(arguments: ["Note to self:", "**Note to self:**", "Private:", "Private notes", "Internal notes:", "**Private**", "__Internal__", "<u>Private</u>", "**My notes**", "Private\n---", "TODO", "For internal use only", "**Internal notes:**", "Notes (internal):"])
    func aLabelHasTheNextBlockToo(label: String) {
        func open(_ text: String) -> [String] { LensPage.read("T\n\n\(label)\n" + text).passages.dropFirst().filter { !$0.isForSelf && $0.kind != .rule }.map(\.words) }
        #expect(open("\n- Tom is a real pain\n- the margin is thin\n\n- we were late\n\n## Fix\nThe page.") == ["Fix", "The page."])
        #expect(open("- Tom is a real pain\n- the margin is thin\n\n## Fix\nThe page.") == ["Fix", "The page."])
        #expect(open("\nTom is a real pain\nand late.\n\n---\n\nThe page.") == ["The page."])
        #expect(open("\n| a | b |\n|--|--|\n| Tom | pain |\n\n# Fix").suffix(1) == ["Fix"])
        #expect(open("\n```\nTom\n\npain\n```\n\n# Fix") == ["Fix"])
    }

    @Test func aLabelEndsAfterItsBlock() {
        func own(_ text: String) -> [String] { LensPage.read("T\n\n" + text).passages.filter(\.isForSelf).map(\.words) }
        #expect(own("Note to self:\n\n- Tom\n\n  still Tom\n\nThe page.\n- and this") == ["Note to self:", "Tom", "still Tom"])
        #expect(own("Note to self:\nTom is cross.\n\nThe page.") == ["Note to self:", "Tom is cross."])
        #expect(own("- Internal:\n\n  - margin\n\n    thin\n- the fix\n\nThe page.") == ["Internal:", "margin", "thin"])
        #expect(own("- a fix\n  Note to self:\n\n  - Tom\n- the fix") == ["Note to self:", "Tom"])
        #expect(own("> Note to self:\n> - Tom\n>\n> cross\n\nThe page.") == ["Note to self:", "Tom", "", "cross"])
        // A line in bold is a heading: its part goes on to a real one that is
        // surely not below it. Another one in bold may be part of it.
        for label in ["**Private**", "**Internal notes:**"] {
            #expect(own("\(label)\n\nTom\n\n**Tom is leaving**\n\nthin\n\n### Tom\n\nlate\n\n## The fix\n\nupdate").dropFirst() == ["Tom", "Tom is leaving", "thin", "Tom", "late"])
        }
        #expect(own("### A\n\n**Private**\n\n#### Tom\n\nlate\n\n### B\n\nupdate") == ["Private", "Tom", "late"])
        #expect(own("Internal\n===\n\n## Tom\n\nlate\n\n# The fix\n\nupdate") == ["Internal", "===", "Tom", "late"])
        // A plain one has all the paragraphs that follow, or the list.
        for label in ["Private notes", "Internal notes:"] {
            #expect(own("\(label)\n\nTom is late.\n\nwe forgot to test the back\n\n## The fix\n\nupdate").dropFirst() == ["Tom is late.", "we forgot to test the back"])
            #expect(own("\(label)\n\n- Tom is late\n\nThe page.").dropFirst() == ["Tom is late"])
        }
        #expect(own("## Private\n\n**Tom**\n\ncross\n---\nlate\n## Fix\nupdate") == ["Private", "Tom", "cross", "---", "late"])
        #expect(LensPage.read("Note to self:\n\n- Tom\n\nThe page.").passages.map(\.isForSelf) == [true, true, false], "also in the first line")
        #expect(LensPage.read("Private\n\nThe page.").passages.map(\.isForSelf) == [false, false], "a title is about the whole page")
    }

    /// The page draws a paragraph with soft breaks as one piece.
    @Test(arguments: ["\u{2028}", "\u{85}"]) func aSoftBreakMakesNoNewPassage(gap: String) {
        func read(_ parts: String...) -> [LensPassage] { Array(LensPage.read("T\n\n" + parts.joined(separator: gap) + "\n\nThe page.").passages.dropFirst()) }
        let page = read("The gateway is old.", "It is slow.")
        #expect(page.map(\.words) == ["The gateway is old. It is slow.", "The page."] && page.map(\.isForSelf) == [false, false])
        #expect(page[0].kind == .text && page[0].isAskable && page[0].range == NSRange(location: 3, length: 31))
        for parts in [["The gateway is old.", "Note to self: Tom is a pain", "It is slow."], ["", "Private: he is late"], ["Fine.", "| a | note to self: b |"], ["- item", "Internal notes:", "- late"]] {
            let page = read(parts.joined(separator: gap))
            #expect(page.count == 2 && page[0].isForSelf && !page[0].isAskable && !page[1].isForSelf, "\(parts)")
        }
        #expect(read("Old.", "%%Tom%%", "Slow.")[0].hasComment)
        #expect(LensPage.read("Title\(gap)Note to self: Tom").passages.map(\.isForSelf) == [true])
        let row = LensPage.read("T\n\n| Finding | Internal note |\n|--|--|\n| Door | we forgot\(gap)to test |").passages.last
        #expect(row?.isForSelf == true)
    }

    @Test func whatIsStruckOutIsGone() {
        #expect(LensText.plain("The price is ~~5,000~~ 4,000 euros now.") == "The price is 4,000 euros now.")
        #expect(LensText.plain("~~Critical~~ High risk") == "High risk" && LensText.plain("**~~5,000~~** 4,000") == "4,000")
        #expect(LensText.plain("**~~Critical~~ High** risk, a~~b~~c") == "High risk, ac" && LensText.plain("~~all of it~~").isEmpty && LensText.plain("about ~5 ~ 6") == "about ~5 ~ 6")
        #expect(LensPage.read("T\n\n| a | b |\n|--|--|\n| ~~Low~~ High | x |").passages.last?.cells.map(\.words) == ["High", "x"])
    }

    /// A comment is for the person, wherever it stands: no reader draws it.
    @Test func aCommentIsNoneOfTheWords() {
        func words(_ text: String) -> [String] { LensPage.read("T\n\n" + text).passages.dropFirst().map(\.words) }
        #expect(words("The gateway is old. %%Tom will be furious%% It needs an update.") == ["The gateway is old. It needs an update."])
        #expect(words("The gateway is old. <!-- we forgot to test this --> It needs an update.") == ["The gateway is old. It needs an update."])
        #expect(words("Start here %% and then\nwe never tested the second half\n\nnor this\nend %% again words.") == ["Start here", "", "", "", "again words."])
        #expect(words("One <!-- a\nb --> two <!-- c --> three") == ["One", "two three"])
        #expect(words("| a %%x | y%% | b |\n|--|--|\n| c <!-- d --> | e |") == ["a | b", "|--|--|", "c | e"])
        #expect(words("- [ ] Ask %%Tom%% now\n## Next %%later%%") == ["Ask now", "Next"])
        // In code it is one of the words, and without an end it hides the rest
        // of its paragraph.
        #expect(words("Type `%%d` and `<!--` there") == ["Type %%d and <!-- there"])
        #expect(words("It is %%secret\nstill\n\nThe page.") == ["It is", "", "The page."])
        let page = LensPage.read("T\n\nold %%mine%% build\n%%x%%\nplain"), text = "T\n\nold %%mine%% build" as NSString
        #expect(page.passages.map(\.hasComment) == [false, true, true, false] && page.passages[2].kind == .comment)
        // The places on the page stay.
        let row = LensPage.read("T\n\n| a |\n|--|\n| %%mine%% | build |").passages[3]
        #expect(row.cells.map(\.words) == ["", "build"] && row.cells[1].range.length == 5)
        #expect(page.passages[1].range == NSRange(location: 3, length: text.length - 3))
    }

    @Test func aColumnForOneselfIsNotForOthers() {
        func row(_ head: String) -> LensPassage { LensPage.read("T\n\n| Finding | \(head) |\n|--|--|\n| Door stands wide open | we forgot to test the back |").passages[3] }
        for head in ["Internal note", "Private remarks", "Note to self", "**Internal**", "My notes", "Interne Notiz", "Comments (internal)", "Notes (private)", "Not for client", "Not for the client", "Remarks for me", "Kommentar (intern)",
                     "internal_note", "Internal-note", "Internal/note", "INTERNAL_NOTES", "Internal use only"] {
            let row = row(head)
            #expect(row.selfCells == [1] && row.openCells == [0] && row.openWords == ["Door stands wide open", ""], "\(head)")
            #expect(LensReading.own(row, forOthers: true).spoken == "Door stands wide open, Left out")
        }
        for head in ["Internal IP", "Internal_IP", "Private key", "Private-key", "Evidence", "Note", "Comments", "Notes (public)"] { #expect(row(head).selfCells.isEmpty, "\(head)") }
    }

    /// Seconds this thread was at work. Other tests on the machine don't count.
    private func worked() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }

    @Test func aLongPageIsReadQuickly() {
        let text = "# T\n" + String(repeating: "| Admin page is **reachable** from guest Wi-Fi | High | 443 open from VLAN 40 |\nA line with [[a link]] and some words in it.\n", count: 6_000)
        let start = worked()
        #expect(LensPage.read(text).passages.count == 12_001)
        #expect(worked() - start < 12)
    }

    /// Each took minutes, or half of one.
    @Test func anOddLineIsReadQuicklyToo() {
        let start = worked()
        #expect(LensPage.read("T\n\nOld" + String(repeating: " ", count: 20_000) + "~~gone~~ new").passages.last?.words == "Old new")
        #expect(LensPage.read("T\n\n" + String(repeating: "~~x ", count: 5_000)).passages.last?.words.hasPrefix("~~x ~~x") == true)
        #expect(worked() - start < 12)
    }
}

@Suite struct LensGuardTests {
    private func holds(_ answer: String, _ page: String, known: Set<String> = []) -> Bool { LensGuard.holds(answer, original: page, known: known) }

    @Test func numbersStayWithWhatTheyCount() {
        let page = "The gateway runs 9.1.4 build 2207 and a token lives 72 hours, or 10,000 calls."
        #expect(holds("Your remote sign-in is on 9.1.4, build 2207, and a link lives 72 hours or 10000 calls.", page))
        #expect(!holds("Your remote sign-in is on 9.1.5, build 2207, and a link lives 72 hours or 10,000 calls.", page))
        #expect(!holds("Your remote sign-in is old.", page), "a number that is gone")
        #expect(!holds("It is on 9.1.4, build 2207, and a link lives 72 days or 10,000 calls.", page), "another unit")
        #expect(!holds("It is on 9.1.4, build 2207; a link lives 72 hours or 10,000 calls. Fix: 2 days.", page), "one more")
        #expect(!holds("It costs $500 by 8 AM.", "It costs €500 by 8 PM."))
        #expect(holds("It takes 72-hour shifts.", "It takes 72 hours."))
        #expect(!holds("5% of them", "5 of them"))
    }

    @Test func numbersInWordsCountToo() {
        #expect(holds("We found 3 ways in.", "There are three ways in."))
        #expect(!holds("We found many ways in.", "There are three ways in."))
        #expect(!holds("Two of them matter.", "Some of them matter."))
        #expect(holds("The link works for days.", "The one link still works for days."), "one counts nothing here")
        #expect(!holds("It takes a day.", "It takes one day."))
    }

    @Test func severitiesStayInTheirOrder() {
        #expect(holds("This is High: guests get in.", "Rated high, guest reachable."))
        #expect(!holds("This is medium: guests get in.", "Rated high, guest reachable."))
        #expect(!holds("Guests get in.", "Rated high, guest reachable."))
        #expect(!holds("Guests get in, which is critical.", "Guest reachable."))
        #expect(!holds("3 high and 2 low ones", "2 high and 3 low ones"), "changed places")
        #expect(holds("Traffic is higher now.", "There is more traffic now."))
    }

    @Test func namesStay() {
        let page = "The portal at Larkspur is run by Tom Baker with SonicWall since March."
        #expect(holds("At Larkspur, Tom Baker has looked after the SonicWall box since March.", page))
        #expect(!holds("Tom Baker has looked after the SonicWall box since March.", page))
        #expect(!holds("At Larkspur, Tim Baker has looked after the SonicWall box since March.", page))
        #expect(!holds("At Larkspur, Tom Baker of Halden has looked after the SonicWall box since March.", page))
        #expect(!holds("The box asked Priya.", "The box asked him."))
        #expect(!holds("Today Ada tells Tom.", "Today Tom tells Ada."), "changed places")
        // Short words of the trade may go, and nobody is called VPN.
        #expect(holds("The link never runs out", "No TTL on token"))
        #expect(holds("Your VPN page shows it.", "The portal shows it."))
        #expect(!holds("Reachable by everyone", "Reachable from IBM"))
    }

    @Test func aNameAtTheStartOfASentenceIsKnownFromThePage() {
        let known = LensGuard.names(ofPage: "We called Larkspur.\nthen Tom came. Passwords are weak.")
        #expect(known == ["Larkspur", "Tom"])
        #expect(!holds("Somebody was cross.", "Tom was cross.", known: known))
        #expect(holds("Weak passwords.", "Passwords are weak.", known: known))
        #expect(holds("It was Tom’s idea.", "Tom had the idea.", known: known))
    }

    @Test func aHeadingInCapitalsHasNoNamesButTheKnownOnes() {
        #expect(holds("Guests can open the admin page", "Admin Page Reachable From Guest Network"))
    }

    @Test func germanNounsAreNoNames() {
        #expect(holds("Gäste kommen ohne Kennwort auf die Seite der Verwaltung.", "Die Verwaltungsseite ist für jeden Gast ohne ein Passwort im Netzwerk erreichbar."))
    }

    /// Each of these once came through as if it were the same.
    @Test(arguments: [
        ("Halden refused to patch the gateway", "Larkspur refused to patch the gateway"), ("Halden refused to patch the gateway", "The company refused to patch the gateway"),
        ("Zorvex runs the old build", "Kelbrin runs the old build"), ("The company refused to patch it", "Halden refused to patch it"),
        ("The box mail.larkspur.example takes old passwords", "The box mail.halden.example takes old passwords"), ("The server srv-mail is reachable", "The server srv-backup is reachable"),
        ("The account svc_backup has too many rights", "The account svc_admin has too many rights"), ("Write to ada@halden.example", "Write to tom@halden.example"),
        ("It sits in vlan40 there", "It sits in there"), ("See https://a.example/x for it", "See https://b.example/x for it"),
        ("The banner on /remote/login shows it", "The banner on /remote/admin shows it"), ("The banner shows it", "The banner on /remote/login shows it"),
        ("Damage could reach $1.2m a year", "Damage could reach $1.2 a year"), ("The fine is 5bn", "The fine is 5"), ("The token lives 90d", "The token lives 90"),
        ("The change was -5 percent", "The change was 5 percent"), ("The second port is open", "The third port is open"), ("It failed the 3rd time", "It failed 3 times"),
        ("Eine kritische Lücke in der Anmeldung", "Eine geringe Lücke in der Anmeldung"), ("Das ist eine hohe Gefahr", "Das ist eine niedrige Gefahr"),
        ("This is the highest risk we found", "This is the lowest risk we found"), ("An urgent problem in the login", "A small problem in the login"),
        ("It is due on monday", "It is due on friday"),
        ("March 5 is the deadline", "May 5 is the deadline"), ("March 2027", "May 2027"), ("March was the deadline", "May was the deadline"), ("It ends in march", "It ends in may"), ("It ends on 5 march", "It ends on 5 may"),
        ("Mar 5 is the deadline", "Apr 5 is the deadline"), ("Due 5 Jan 2027", "Due 5 Jun 2027"), ("May 5 is the deadline", "The 5th is the deadline"), ("Sat 5 March", "Sun 5 March"), ("Open april 5 and may 6", "Open may 5 and april 6"),
        ("twenty-one users", "twenty users"), ("Twenty one users sign in", "Twenty users sign in"), ("The twenty-first try", "The twentieth try"), ("one hundred and one users", "one hundred users"),
        ("zero open doors", "several open doors"), ("Thousands of records", "Millions of records"), ("Dozens of users", "Hundreds of users"), ("It failed once", "It failed twice"), ("It failed once", "It failed"),
        ("It takes ½ day", "It takes ¼ day"), ("It takes 1½ days", "It takes 1 day"), ("It cost 12 million euros", "It cost 12 million dollars"),
        // German.
        ("Das Kennwort hat Herr Schmidt an alle Kollegen geschickt", "Das Kennwort hat Herr Weber an alle Kollegen geschickt"), ("Das Kennwort hat Frau Koch an alle geschickt", "Das Kennwort hat Frau Weber an alle geschickt"),
        ("Das Gateway der Firma Halden ist seit langem nicht mehr aktuell", "Das Gateway der Firma Larkspur ist seit langem nicht mehr aktuell"),
        ("Der Server steht hier seit dem 5. März", "Der Server steht hier seit dem 5. Mai"), ("Die Sitzung ist am Montag", "Die Sitzung ist am Freitag"), ("Das dauert 3 Tage", "Das dauert 3 Monate"),
        ("Es kostet 12 Millionen Euro", "Es kostet 12 Milliarden Euro"), ("Es kostet 12 Millionen Euro", "Es kostet 12 Millionen Dollar"), ("drei Server stehen offen", "fünf Server stehen offen"),
        ("Das Kennwort hat Schmidt an alle geschickt", "Das Kennwort hat Weber an alle geschickt"), ("Die Telekom betreibt das Gateway für die Firma", "Die Vodafone betreibt das Gateway für die Firma"),
        ("Das Gateway in Berlin ist für alle Gäste offen", "Das Gateway in Hamburg ist für alle Gäste offen"), ("Der Server gehört dem Kunden Halden und ist alt", "Der Server gehört dem Kunden und ist alt"),
        // Times without a digit.
        ("The fix takes a week", "The fix takes a month"), ("We are back within a day", "We are back within an hour"), ("It is due next week", "It is due next month"), ("It is due next week", "It was due last week"),
        ("It goes out tomorrow", "It goes out today"), ("Backups run weekly", "Backups run daily"), ("Within 5 business days", "Within 5 business hours"), ("Within 5 business days", "Within 5 days"),
        ("The first of May is the deadline", "May is the deadline"), ("Es kommt nächster Woche", "Es kommt nächsten Monats"), ("Das läuft täglich", "Das läuft wöchentlich"), ("Das kommt morgen", "Das kommt heute"),
        ("Es sind einundzwanzig Server", "Es sind zwanzig Server"), ("Das dauert eine Woche", "Das dauert eine Stunde"), ("Es waren zweihundert Konten", "Es waren dreihundert Konten"), ("Tausende Konten sind offen", "Hunderte Konten sind offen"),
    ]) func whatOnceGotThrough(page: String, answer: String) {
        #expect(!holds(answer, page))
    }

    @Test(arguments: [
        ("The banner on /remote/login shows it", "Anyone can read it there"), ("The fine is $1.2m", "The fine is $1.2 million"), ("The token lives 90d", "The link works for 90 days"),
        ("Unauthenticated users can read it", "Anyone can read it"), ("Misconfigured firewalls and/or routers", "Network boxes set up wrongly"), ("Sign-in is reachable, e.g. from home", "People can sign in from home"),
        ("March 5 is the deadline", "It has to be done by 5 March"), ("Due Mar 5", "It has to be done by March 5"), ("Attackers may read it", "Others could read it"), ("May expose passwords", "Could give passwords away"),
        ("All 12 may be open", "All 12 could be open"), ("Once you sign in, the page shows it", "The page shows it after you sign in"), ("There are zero open doors", "There are 0 open doors"), ("We found twenty-one ways in", "We found 21 ways in"),
        ("A zero-day flaw in the login", "A flaw in the login that nobody knew"), ("½ of them are open", "Half of them can be opened"), ("Das dauert drei Tage", "Das dauert 3 Tage"), ("Seit dem 5. März steht der Server offen", "Der Server steht seit dem 5. März offen"),
        ("Der Drucker steht offen im Netzwerk der Verwaltung", "Jeder kommt an den Drucker der Verwaltung"),
        ("Backups run daily", "Backups run every day"), ("It takes 5 calls an hour", "It takes 5 calls per hour"), ("Within 5 business days", "Within 5 working days"), ("Das läuft täglich", "Das läuft jeden Tag"),
        ("Once patched, the gateway needs a restart", "The gateway needs a restart after the fix"), ("Once approved, we start", "We start after your yes"), ("Two-factor sign-in is off", "Nobody needs a code to sign in"),
        ("Third-party apps may read it", "Other apps may read it"), ("Double-check the rules", "Look at the rules again"), ("Der Vertrieb wartet auf die Freigabe für das Laufwerk", "Für das Laufwerk fehlt dem Vertrieb die Freigabe"),
        ("Passwords are stored in clear text", "Anyone who gets in can read them"), ("Pages 5-10 are open", "Pages 5-10 can be read"), ("Wi-Fi guests reach it over re-used keys", "Guests get to it"),
    ]) func plainWordsMayBeOthers(page: String, answer: String) {
        #expect(holds(answer, page))
    }

    @Test func theClientAndTheTitleGiveNames() {
        let known = LensGuard.names(ofPage: "---\nclient: Apple Orchard\nstatus: draft\n---\n# Banner review\n\nPasswords are weak.\n")
        #expect(known == ["Apple", "Orchard", "Banner"])
        #expect(!holds("The firm refused.", "Apple refused.", known: known))
        #expect(!LensGuard.names(ofPage: "# Password findings\n\nEvery password is weak.\n").contains("Password"), "also there in small letters")
    }

    /// A11: twenty findings, and whatever a model does to a number, a name or
    /// a severity is caught.
    @Test func noChangedNumberNameOrSeverityGetsThroughIn20Findings() {
        for index in 1...20 {
            let severity = ["Critical", "High", "Medium", "Low"][index % 4], who = ["Tom", "Priya", "Ada", "Halden"][index % 4]
            let page = "Port \(8000 + index) of the box that \(who) runs is open, rated \(severity), for \(index + 12) days."
            let good = "The box that \(who) looks after leaves door \(8000 + index) open, a \(severity) risk, for \(index + 12) days."
            #expect(holds(good, page), "a name may stand elsewhere in the sentence")
            let kept = "Door \(8000 + index) of the box that \(who) looks after is open, a \(severity) risk, for \(index + 12) days."
            #expect(holds(kept, page))
            for (old, new) in [("\(8000 + index)", "\(9000 + index)"), (who, "Bob"), (severity, severity == "Low" ? "Medium" : "Low"), ("\(index + 12) days", "\(index + 13) days"), ("days", "weeks"), (" a \(severity) risk,", "")] {
                #expect(!holds(kept.replacingOccurrences(of: old, with: new), page), "\(old) to \(new)")
            }
        }
    }
}

@Suite struct LensAskerTests {
    private let page = LensPage.read(findings)
    private var under: [LensPassage] { [1, 4, 5, 6].map { page.passages[$0] } }

    private func ask(_ answer: String, _ passages: [LensPassage]? = nil, lens: Lens = .client, isPrivate: @escaping @Sendable (String) -> Bool = { _ in false },
                     refusal: @escaping @Sendable () async -> AIActionError? = { nil }) async throws -> ([LensAnswer], [String]) {
        let transport = LensTransport(answer)
        let asker = LensAsker(
            client: ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "m"), apiKey: "k", transport: transport),
            textGuard: TextGuard(isPrivate: isPrivate, cover: { $0.replacingOccurrences(of: "hunter2", with: "[blacked out]") }, holdsMark: { $0.contains("[blacked out]") }))
        return (try await asker.read(passages ?? under, through: lens, known: LensGuard.names(ofPage: findings), refusal: refusal), transport.bodies)
    }

    private func words(_ answer: LensAnswer) -> [String]? {
        guard case .reading(let reading) = answer else { return nil }
        return reading.cells.map { $0.map(\.text).joined() }
    }

    private let good = #"""
    {"items":[
      {"id":1,"text":"Your remote sign-in runs 9.1.4, build 2207, which its maker stopped fixing in March, and it tells visitors so."},
      {"id":2,"cells":["Old reset links still open accounts","Low","The link never runs out"]},
      {"id":3,"cells":["Signing out doesn’t fully sign you out","Medium","The old sign-in stays good"]}]}
    """#

    @Test func onlyWhatIsUnderItIsSentAndTheRowKeepsItsSeverity() async throws {
        let (answers, bodies) = try await ask(good)
        #expect(bodies.count == 1)
        #expect(words(answers[0])?.first?.hasPrefix("Your remote sign-in") == true)
        // The model said Low. That cell is the page's own, whatever it says.
        #expect(words(answers[1]) == ["Old reset links still open accounts", "High", "The link never runs out"])
        #expect(words(answers[2])?[1] == "Medium")
        // The note to oneself didn't go, and neither did the title.
        #expect(answers[3] == .differs)
        #expect(!bodies[0].contains("annoyed") && !bodies[0].contains("Larkspur findings"))
        #expect(bodies[0].contains("Password reset link never expires") && bodies[0].contains("Severity"))
    }

    @Test func anAnswerThatDiffersShowsThePagesWords() async throws {
        let bad = good.replacingOccurrences(of: "9.1.4", with: "9.2").replacingOccurrences(of: "The link never runs out", with: "Fix: 2 days")
        let (answers, _) = try await ask(bad)
        #expect(answers[0] == .differs && answers[1] == .differs)
        #expect(words(answers[2]) != nil, "the others show")
        // Too few cells, one missing, and no text at all.
        #expect(try await ask(#"{"items":[{"id":2,"cells":["a b","High"]},{"id":3}]}"#).0 == [.missing, .differs, .differs, .differs])
    }

    @Test func anAnswerThatIsNoneIsAnError() async throws {
        await #expect(throws: LensError.unusable) { _ = try await ask("I can't do that.") }
    }

    @Test func riskyMarksThePagesOwnWords() async throws {
        let reply = #"{"items":[{"id":1,"words":"out of support since March","why":"nothing here proves it"},{"id":2,"words":"never made up","why":"x"},{"id":3,"words":"JWT not revoked","why":"3 clients saw it"}]}"#
        let (answers, _) = try await ask(reply, lens: .risky)
        guard case .reading(let first) = answers[0] else { Issue.record("no reading"); return }
        #expect(first.cells[0].filter { $0.style != .remark }.map(\.text).joined() == under[0].words, "not a letter of the page is other")
        #expect(first.cells[0].contains(LensPiece("out of support since March", .marked)))
        #expect(answers[1] == .differs, "words that aren't there")
        #expect(answers[2] == .differs, "a number of its own")
        #expect(try await ask(#"{"items":[]}"#, lens: .risky).0.prefix(3) == [.nothing, .nothing, .nothing])
    }

    @Test func nothingPrivateGoes() async throws {
        let (answers, bodies) = try await ask(good, isPrivate: { $0.contains("gateway") })
        #expect(answers[0] == .differs && bodies.allSatisfy { !$0.contains("gateway runs") })
        // Refused at the last moment: nothing leaves.
        await #expect(throws: AIActionError.privateNote) { _ = try await ask(good, refusal: { .privateNote }) }
        #expect(try await ask(good, [page.passages[6]]).1.isEmpty)
        #expect(try await ask(good, lens: .changed).1.isEmpty)
    }

    @Test func aPasswordIsBlackedOutAndTheMarkNeverComesBack() async throws {
        let text = LensPage.read("T\nThe box opens with hunter2 for everyone.\n").passages
        let (answers, bodies) = try await ask(#"{"items":[{"id":1,"text":"Anyone gets in with [blacked out]."}]}"#, [text[1]])
        #expect(answers == [.differs])
        #expect(bodies.count == 1 && !bodies[0].contains("hunter2"))
    }

    @Test func aCommentAndACellForOneselfDontGo() async throws {
        let text = LensPage.read("T\n\nThe gateway is old. %%Tom will be furious%% It needs work.\n\n| Finding | Internal note |\n|--|--|\n| Door stands open | we forgot it |\n").passages
        let reply = #"{"items":[{"id":1,"text":"It is out of date and needs work."},{"id":2,"cells":["Anyone can come in",""]}]}"#
        let (answers, bodies) = try await ask(reply, [text[1], text[4]])
        #expect(bodies.count == 1 && !bodies[0].contains("furious") && !bodies[0].contains("forgot"))
        #expect(words(answers[0]) == ["It is out of date and needs work."] && words(answers[1]) == ["Anyone can come in", "Left out"])
    }

    /// A cell that is only a guess says so with its last letter.
    @Test func aGuessStaysAGuess() async throws {
        let row = LensPassage(row: ["Door stands open", "Waiting for the vendor?"], columns: ["Finding", "Status"])
        let (answers, _) = try await ask(#"{"items":[{"id":1,"cells":["Anyone can come in","We wait for the supplier."]}]}"#, [row])
        #expect(words(answers[0]) == ["Anyone can come in", "We wait for the supplier?"])
    }

    @Test func theKeyIsLensPassageAndModel() {
        let row = page.passages[4]
        #expect(Lens.client.key(row, model: "a") == Lens.client.key(row, model: "a"))
        #expect(Set([Lens.client.key(row, model: "a"), Lens.risky.key(row, model: "a"), Lens.client.key(row, model: "b"), Lens.client.key(page.passages[5], model: "a")]).count == 4)
        // The same row further down is the same passage, and under another head it isn't.
        #expect(LensPage.read("\n\n" + findings).passages[4].hash == row.hash)
        #expect(LensPage.read(findings.replacingOccurrences(of: "Evidence", with: "Fix")).passages[4].hash != row.hash)
    }
}
