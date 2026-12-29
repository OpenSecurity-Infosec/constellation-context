@testable import ContextDomain
import Foundation
import Testing

/// What a yes must leave alone. Each case is a page, two changes by hand, and
/// the lines a sensible person would not want changed. `TwiceSheet` is in
/// TwiceTests.swift.
@Suite struct TwiceLeaveAloneTests {
    struct Case: CustomTestStringConvertible, Sendable {
        var name: String, page: String, one: [String], two: [String], leave: [String]
        /// What still is offered, so that saying nothing at all is no way out.
        var takes: [String] = []
        var testDescription: String { name }
    }

    /// News about two things: how they stand, when, who.
    static let news = [
        Case(name: "priority", page: "- P2 login form\n- P2 crash on save\n- P2 dark theme\n- P2 icons", one: ["- P2 login form", "- P1 login form"], two: ["- P2 crash on save", "- P1 crash on save"], leave: ["- P2 dark theme", "- P2 icons"]),
        Case(name: "estimate", page: "- login form 2h\n- crash on save 2h\n- dark theme 2h\n- icons 2h", one: ["- login form 2h", "- login form 3h"], two: ["- crash on save 2h", "- crash on save 3h"], leave: ["- dark theme 2h", "- icons 2h"]),
        Case(name: "hour", page: "Mon 10am sync with Tom\nTue 10am lab\nWed 10am review\nThu 10am retro", one: ["Mon 10am sync with Tom", "Mon 11am sync with Tom"], two: ["Tue 10am lab", "Tue 11am lab"], leave: ["Wed 10am review", "Thu 10am retro"]),
        Case(name: "month", page: "- kickoff in March\n- access in March\n- retest in March\n- report in March", one: ["- kickoff in March", "- kickoff in April"], two: ["- access in March", "- access in April"], leave: ["- retest in March", "- report in March"]),
        Case(name: "day", page: "- login by Dec 3\n- mail by Dec 3\n- files by Dec 3\n- backup by Dec 3", one: ["- login by Dec 3", "- login by Jan 9"], two: ["- mail by Dec 3", "- mail by Jan 9"], leave: ["- files by Dec 3", "- backup by Dec 3"]),
        Case(name: "done, a tick", page: "- call Tom\n- call Ada\n- call Sam\n- call Jun", one: ["- call Tom", "- call Tom ✅"], two: ["- call Ada", "- call Ada ✅"], leave: ["- call Sam", "- call Jun"]),
        Case(name: "done, a tick after a full stop", page: "- [ ] Fix the login form.\n- [ ] Ask Tom about the badge.\n- [ ] Pay the invoice.\n- [ ] Book the lab.", one: ["- [ ] Fix the login form.", "- [ ] Fix the login form. ✅"], two: ["- [ ] Ask Tom about the badge.", "- [ ] Ask Tom about the badge. ✅"], leave: ["- [ ] Pay the invoice.", "- [ ] Book the lab."]),
        Case(name: "waiting becomes done", page: "- ⏳ Login limit\n- ⏳ Mail relay\n- ⏳ Files\n- ⏳ Backup", one: ["- ⏳ Login limit", "- ✅ Login limit"], two: ["- ⏳ Mail relay", "- ✅ Mail relay"], leave: ["- ⏳ Files", "- ⏳ Backup"]),
        Case(name: "given to somebody else", page: "- [ ] login form @dana\n- [ ] crash @dana\n- [ ] icons @dana\n- [x] mail @dana", one: ["- [ ] login form @dana", "- [ ] login form @sam"], two: ["- [ ] crash @dana", "- [ ] crash @sam"], leave: ["- [ ] icons @dana", "- [x] mail @dana"]),
        Case(name: "a tag on two", page: "- call Tom\n- call Ada\n- call Sam\n- call Jun", one: ["- call Tom", "- call Tom #urgent"], two: ["- call Ada", "- call Ada #urgent"], leave: ["- call Sam", "- call Jun"]),
        Case(name: "nobody answered", page: "- call Tom.\n- call Ada.\n- call Sam.\n- call Jun.", one: ["- call Tom.", "- call Tom (no answer)."], two: ["- call Ada.", "- call Ada (no answer)."], leave: ["- call Sam.", "- call Jun."]),
        Case(name: "coloured dots", page: "- 🔴 Login: limit\n- 🔴 Mail: relay\n- 🔴 Files: x\n- 🔴 Backup: y", one: ["- 🔴 Login: limit", "- 🟢 Login: limit"], two: ["- 🔴 Mail: relay", "- 🟢 Mail: relay"], leave: ["- 🔴 Files: x", "- 🔴 Backup: y"]),
        Case(name: "somebody in brackets", page: "- login (Dana)\n- crash (Dana)\n- icons (Dana)\n- mail (Dana)", one: ["- login (Dana)", "- login (Sam)"], two: ["- crash (Dana)", "- crash (Sam)"], leave: ["- icons (Dana)", "- mail (Dana)"]),
        Case(name: "quarter", page: "- login in Q3\n- access in Q3\n- Q3 was good\n- report for Q3", one: ["- login in Q3", "- login in Q4"], two: ["- access in Q3", "- access in Q4"], leave: ["- Q3 was good", "- report for Q3"]),
        Case(name: "hours become minutes", page: "- login 2h\n- crash 2h\n- icons 2h\n- mail 2h", one: ["- login 2h", "- login 90m"], two: ["- crash 2h", "- crash 90m"], leave: ["- icons 2h", "- mail 2h"]),
    ]

    /// The rule reads a line as something it isn't.
    static let misread = [
        Case(name: "calls and other calls", page: "call priya monday kickoff\ncall tom friday access\ncall ada about invoices\ncall the vendor again\ncall jo tuesday lab\ncall sam monday budget", one: ["call priya monday kickoff", "Monday, Priya, kickoff"], two: ["call tom friday access", "Friday, Tom, access"], leave: ["call ada about invoices", "call the vendor again"], takes: ["Tuesday, Jo, lab", "Monday, Sam, budget"]),
        Case(name: "calls with other months", page: "call priya dec 3 kickoff\ncall tom jan 9 access\ncall ada about 3 invoices\ncall jo feb 4 lab\ncall sam feb 5 lab", one: ["call priya dec 3 kickoff", "Dec 3, Priya, kickoff"], two: ["call tom jan 9 access", "Jan 9, Tom, access"], leave: ["call ada about 3 invoices"], takes: ["Feb 4, Jo, lab", "Feb 5, Sam, lab"]),
        Case(name: "a comma in a sentence", page: "- Priya, lead\n- Tom, tester\n- Ada, writer\n- Sam, driver\n- if it rains, we stay in\n- yes, but later", one: ["- Priya, lead", "- lead: Priya"], two: ["- Tom, tester", "- tester: Tom"], leave: ["- if it rains, we stay in", "- yes, but later"], takes: ["- writer: Ada", "- driver: Sam"]),
        Case(name: "more than one", page: "Read the policy first\nSend the policy to Tom\nThe policy says no\na policy is a rule", one: ["Read the policy first", "Read the policies first"], two: ["Send the policy to Tom", "Send the policies to Tom"], leave: ["The policy says no", "a policy is a rule"]),
        Case(name: "days in a row", page: "- 3 March kickoff\n- 9 March access\n- 14–16 March workshop\n- 14 to 16 March lab\n- 14 and 16 March lab\n- 20 March end\n- 21 March end", one: ["- 3 March kickoff", "- March 3 kickoff"], two: ["- 9 March access", "- March 9 access"], leave: ["- 14–16 March workshop", "- 14 to 16 March lab", "- 14 and 16 March lab"], takes: ["- March 20 end", "- March 21 end"]),
        Case(name: "counts at the start of an item", page: "- 3/14 kickoff\n- 3/20 access\n- 7/9 hosts scanned\n- 3/4 servers patched\n- 4/2 retest\n- 4/5 report", one: ["- 3/14 kickoff", "- March 14 kickoff"], two: ["- 3/20 access", "- March 20 access"], leave: ["- 7/9 hosts scanned", "- 3/4 servers patched"], takes: ["- April 2 retest", "- April 5 report"]),
        Case(name: "a year without a comma", page: "- Dec 3 kickoff\n- Dec 9 access\n- Dec 20 2026 end\n- Dec 11 x\n- Dec 12 y", one: ["- Dec 3 kickoff", "- 12/3 kickoff"], two: ["- Dec 9 access", "- 12/9 access"], leave: ["- Dec 20 2026 end"], takes: ["- 12/11 x", "- 12/12 y"]),
        Case(name: "from one to the other", page: "- login works in v1\n- mail works in v1\n- files work in v1\n- icons work in v1\n- we go from v1 to v2 in May", one: ["- login works in v1", "- login works in v2"], two: ["- mail works in v1", "- mail works in v2"], leave: ["- we go from v1 to v2 in May"]),
        Case(name: "from one word to the other", page: "ask the client\ntell the client\nwe say customer and not client now\na client\nthe client", one: ["ask the client", "ask the customer"], two: ["tell the client", "tell the customer"], leave: ["we say customer and not client now"], takes: ["a customer", "the customer"]),
        Case(name: "write and wrote", page: "- write the report\n- write to Ada\n- we write mail on Monday\n- please write it", one: ["- write the report", "- wrote the report"], two: ["- write to Ada", "- wrote to Ada"], leave: ["- we write mail on Monday", "- please write it"]),
        Case(name: "plan and planning", page: "plan the lab\nplan the call\nwe plan it\na plan", one: ["plan the lab", "planning the lab"], two: ["plan the call", "planning the call"], leave: ["we plan it", "a plan"]),
        Case(name: "nobody is called Back", page: "- call priya\n- call tom\n- call back\n- call again\n- call ada\n- call jun", one: ["- call priya", "- Priya: call"], two: ["- call tom", "- Tom: call"], leave: ["- call back", "- call again"], takes: ["- Ada: call", "- Jun: call"]),
        Case(name: "days behind a date", page: "- Dec 3 kickoff\n- Dec 9 access\n- Dec 10-12 workshop\n- Dec 13 and 14 lab\n- Dec 15, 16 and 17 lab\n- Dec 20, Dec 21\n- Dec 22, 10:30 call", one: ["- Dec 3 kickoff", "- 12/3 kickoff"], two: ["- Dec 9 access", "- 12/9 access"], leave: ["- Dec 10-12 workshop", "- Dec 13 and 14 lab", "- Dec 15, 16 and 17 lab"], takes: ["- 12/20, 12/21", "- 12/22, 10:30 call"]),
        Case(name: "rooms", page: "- 3 March kickoff\n- 9 March access\n- Room 5 March meeting\n- 20 March end\n- on 21 March", one: ["- 3 March kickoff", "- March 3 kickoff"], two: ["- 9 March access", "- March 9 access"], leave: ["- Room 5 March meeting"], takes: ["- March 20 end", "- on March 21"]),
        Case(name: "versions", page: "at 10.0.0.12 first\nthen 10.0.0.13\nversion 2.4.1.0 is out\nand 10.0.0.14\nlast 10.0.0.15", one: ["at 10.0.0.12 first", "at `10.0.0.12` first"], two: ["then 10.0.0.13", "then `10.0.0.13`"], leave: ["version 2.4.1.0 is out"], takes: ["and `10.0.0.14`", "last `10.0.0.15`"]),
        Case(name: "product names", page: "open notes.swift first\nthen report.pdf\nwe use Node.js here\nand Next.js\nsee plan.md\nsee draft.md", one: ["open notes.swift first", "open `notes.swift` first"], two: ["then report.pdf", "then `report.pdf`"], leave: ["we use Node.js here", "and Next.js"], takes: ["see `plan.md`", "see `draft.md`"]),
    ]

    static let rename = (["tell the client now", "tell the customer now"], ["and the client later", "and the customer later"])
    static let link = (["tell the client now", "tell the [[client]] now"], ["and the client later", "and the [[client]] later"])
    private static func names(_ name: String, _ part: String, _ leave: [String], _ how: ([String], [String]) = rename) -> Case {
        Case(name: name, page: "tell the client now\nand the client later\nthe client pays\na client here\n\n" + part, one: how.0, two: how.1, leave: leave, takes: how.1[1].contains("[[") ? ["the [[client]] pays", "a [[client]] here"] : how.1[1].contains("**") ? ["the **client** pays"] : ["the customer pays", "a customer here"])
    }

    /// Code, links and their other ends.
    static let whole = [
        names("code in a list item", "- install\n    ```sh\n    npm run client\n    ```\n- done", ["    npm run client"]),
        names("code in a list item, by a tab", "- install\n\t```sh\n\tnpm run client\n\t```\n- done", ["\tnpm run client"]),
        names("code deeper in a list", "1. first\n   - then\n     ~~~\n     client = 1\n     ~~~", ["     client = 1"]),
        names("code in a quote", "> ```\n> run client\n> ```", ["> run client"]),
        names("a link by its name", "see [our page][client]\n\n[client]: https://a.example", ["see [our page][client]", "[client]: https://a.example"]),
        names("a footnote", "Paid late.[^client]\n\n[^client]: Said on the phone.", ["Paid late.[^client]", "[^client]: Said on the phone."]),
        names("a block's name", "The bill is open. ^client\nSee [[#^client]].", ["The bill is open. ^client"]),
        names("a link in a link", "see [ask the client here](https://a.example)", ["see [ask the client here](https://a.example)"], link),
        names("code on the line of a bullet", "- ```sh\n  npm run client\n  ```\n1. ~~~\n   client\n   ~~~", ["  npm run client", "   client"]),
        names("code shown in code", "```\n- x\n    ```sh\n    client\n    ```\nclient\n```", ["    client", "client"]),
        names("code in a quote that just ends", "> ```\n> run client\nthe client again", ["> run client"]),
        names("a link by one name", "see [Client] and [client][]\n\n[client]: https://a.example", ["see [Client] and [client][]"]),
        names("math", "$client$ and $$client + 1$$", ["$client$ and $$client + 1$$"]),
        names("a field", "- client:: Halden\n(client:: Halden)", ["- client:: Halden", "(client:: Halden)"]),
        names("a picture", "![the client here](a.png)", ["![the client here](a.png)"], (["tell the client now", "tell the **client** now"], ["and the client later", "and the **client** later"])),
    ]

    private func check(_ it: Case) {
        var sheet = TwiceSheet(it.page)
        sheet.change(it.one[0], it.one[1])
        sheet.change(it.two[0], it.two[1])
        guard let offer = sheet.offer else {
            #expect(it.takes.isEmpty, "nothing is offered")
            return
        }
        let taken = sheet.taken(offer).components(separatedBy: "\n")
        for line in it.takes { #expect(taken.contains(line), "\(line.debugDescription) is missing") }
        for line in it.leave { #expect(taken.contains(line), "\(line.debugDescription) became \(zip(sheet.lines, taken).first { $0.0 == line }?.1.debugDescription ?? "?")") }
    }

    @Test(arguments: news) func newsIsNotForTheOthers(_ it: Case) { check(it) }
    @Test(arguments: misread) func aLineIsNotMisread(_ it: Case) { check(it) }
    @Test(arguments: whole) func codeAndLinksStayWhole(_ it: Case) { check(it) }

    /// "Not now" for lower case, then the same words with a capital.
    @Test func noIsNoForTheOtherCapitals() throws {
        var sheet = TwiceSheet("the client a\nthe client b\nthe client c\nthe client d\nClient a\nClient b\nClient c\nClient d")
        sheet.change("the client a", "the customer a")
        sheet.change("the client b", "the customer b")
        let refusal = TwiceRefusal(try #require(sheet.offer?.rule), after: sheet.changes)
        sheet.change("Client a", "Customer a")
        sheet.change("Client b", "Customer b")
        #expect(Twice.rules(in: sheet.changes).contains { refusal.covers($0, after: sheet.changes) })
    }

    /// The words round code go on as before: only the code is left out.
    @Test func aListGoesOnBehindItsCode() throws {
        var sheet = TwiceSheet("- owner: Priya\n- due: Friday\n- run it\n    ```sh\n    where: x\n    ```\n\n    and more\n- where: Oslo\n- who: Tom\n\n```\nwhen: x\n```\n- what: y")
        sheet.change("- owner: Priya", "- **owner** Priya")
        sheet.change("- due: Friday", "- **due** Friday")
        #expect(sheet.offer?.places.map(\.new) == ["- **where** Oslo", "- **who** Tom"])
        #expect(TwicePage("- a\n\n    ```\n    x\n    ```\n\n    y").lines.map(\.isPlain) == [true, true, false, false, false, true, true])
        // Four spaces without a list are code, whatever is on the line.
        #expect(TwicePage("a\n\n    ```\n\nb").lines.map(\.isPlain) == [true, true, false, true, true])
        #expect(TwicePage("> a\n>\n>     x\n>\n> b").lines.map(\.isPlain) == [true, true, false, true, true])
    }

    /// Days that other apps read: a task's, and a field's.
    @Test func aDayInAFieldStays() throws {
        var sheet = TwiceSheet("Kickoff 2026-03-14\nAccess 2026-03-20\n- [ ] pay 📅 2026-04-01\n- due:: 2026-04-02\nEnd 2026-04-05\nParty 2026-04-06")
        sheet.change("Kickoff 2026-03-14", "Kickoff March 14, 2026")
        sheet.change("Access 2026-03-20", "Access March 20, 2026")
        #expect(sheet.offer?.places.map(\.new) == ["April 5, 2026", "April 6, 2026"])
    }

    /// Being careful with news must not make it deaf to shapes.
    @Test(arguments: [
        (["\u{25CF} owner: Priya", "\u{25CF} due: Friday", "\u{25CF} where: Oslo", "\u{25CF} who: Tom"], ["- owner: Priya", "- due: Friday", "- where: Oslo", "- who: Tom"]),
        (["- ask Tom", "- ask Ada", "- ask Sam", "- ask Jun"], ["- ask Tom.", "- ask Ada.", "- ask Sam.", "- ask Jun."]),
        (["- start: Monday", "- due: Friday", "- where: Oslo", "- why: it is late"], ["- **start** Monday", "- **due** Friday", "- **where** Oslo", "- **why** it is late"]),
        (["- open: Tom", "- done: Ada", "- where: Sam", "- no: Jun"], ["- Tom (open)", "- Ada (done)", "- Sam (where)", "- Jun (no)"]),
        (["call tom dec 3 lab", "call ada dec 9 lab", "call sam dec 10 lab", "call jun dec 11 lab"], ["Dec 3, Tom, lab", "Dec 9, Ada, lab", "Dec 10, Sam, lab", "Dec 11, Jun, lab"]),
        (["see a.png", "see b.png", "see c.png", "see d.png"], ["![](files/a.png)", "![](files/b.png)", "![](files/c.png)", "![](files/d.png)"]),
    ])
    func aShapeIsStillAShape(_ old: [String], _ new: [String]) {
        var sheet = TwiceSheet(old.joined(separator: "\n"))
        sheet.change(old[0], new[0])
        sheet.change(old[1], new[1])
        #expect(sheet.offer?.places.map(\.new) == Array(new[2...]))
    }

    /// Lower case after a no to capitals is another wish.
    @Test func theOtherWayRoundIsAnotherQuestion() {
        func change(_ old: String, _ new: String) -> LineChange { LineChange(start: 0, before: old, after: new) }
        let refusal = TwiceRefusal(.words(old: Array("vpn".utf16), new: Array("VPN".utf16)), after: [change("a vpn", "a VPN")])
        #expect(!refusal.covers(.words(old: Array("VPN".utf16), new: Array("vpn".utf16)), after: [change("a VPN", "a vpn")]))
        #expect(!refusal.covers(.words(old: Array("vpn".utf16), new: Array("tunnel".utf16)), after: [change("a vpn", "a tunnel")]))
    }
}
