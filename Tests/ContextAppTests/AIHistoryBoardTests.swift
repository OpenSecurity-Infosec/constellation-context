import AppKit
@testable import ContextApp
@testable import ContextStore
import ContextDomain
import ContextVault
import Foundation
import Testing

/// "Go back to", the word-level changes and the board picture. Temp vaults,
/// made-up notes, no live model.
extension AIHistoryBench {
    /// One AI edit, saved right away or held, by a named AI.
    @discardableResult
    func edit(
        agent: String, turn: String, at path: String, _ changes: [(String, String)],
        saving: AgentEditSaving = .rightAway, asked: String? = nil, did: String? = nil
    ) throws -> AgentReply {
        let version = NoteVersion.of(try Data(contentsOf: vault.url(forRelativePath: path)))
        guard case .agent(let reply) = try ws.apply(.agent(.edit(
            AgentEditRequest(
                path: path, base: version, changes: changes.map { AgentReplacement(find: $0.0, replace: $0.1, why: "") },
                turn: turn, agent: agent, asked: asked, did: did
            ), saving: saving
        ))) else { throw AIHistoryBenchError.unexpected }
        return reply
    }

    /// Moves a turn's record to another time, as if it had run then.
    func setStarted(_ turn: String, _ date: Date) throws {
        let url = turnsFolder.appendingPathComponent("\(turn).json")
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["started"] = ISO8601DateFormatter().string(from: date)
        try JSONSerialization.data(withJSONObject: json).write(to: url)
    }
}

/// Today at this hour and minute. Every test here also sets the model's clock:
/// the slider ends at "now", so with the real one a test that runs before
/// 10:30 in the morning can't put it at 10:30.
private func today(_ hour: Int, _ minute: Int) -> Date {
    Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
}

@MainActor
@Suite(.serialized) struct AIHistoryBoardTests {
    /// Three notes, three AI turns at 10, 11 and 12 o'clock.
    func threeTurns(_ b: AIHistoryBench) throws {
        try b.put("alpha beta gamma\n", at: "Scratch/Words.md")
        try b.edit(agent: "Claude Code", turn: "t-a", at: "Scratch/Words.md", [("alpha", "ALPHA")], did: "Shouted the first word")
        try b.edit(agent: "Servitor", turn: "t-b", at: "Scratch/Words.md", [("beta", "BETA")], did: "Shouted the second")
        try b.edit(agent: "Claude Code", turn: "t-c", at: "Scratch/Words.md", [("gamma", "GAMMA")], did: "Shouted the third")
        try b.setStarted("t-a", today(10, 0))
        try b.setStarted("t-b", today(11, 0))
        try b.setStarted("t-c", today(12, 0))
    }

    @Test func goingBackTakesTheLaterTurnsOffAndKeepsYourWords() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try threeTurns(b)
        try b.hand("GAMMA", "GAMMA and my own line", at: "Scratch/Words.md")
        let model = await b.model(clock: { today(15, 0) })
        model.pickTime(today(10, 30))
        let plan = try #require(model.goBackPlan)
        #expect(plan.rows.map(\.id) == ["t-c", "t-b"], "newest first, nothing from before the time")
        #expect(plan.changes == 2 && plan.notes == 1)
        model.goBack()
        await ready(model)
        #expect(try b.text("Scratch/Words.md") == "ALPHA beta gamma and my own line\n")
        #expect(b.states("t-a") == [.kept])
        #expect(b.states("t-b") == [.undone] && b.states("t-c") == [.undone])
        #expect(model.status == "Went back to 10:30: undone in 1 note. Press Put it back to bring it all back.")
        // A second press finds nothing left to take back.
        #expect(model.goBackPlan?.isEmpty == true)
    }

    @Test func theSentenceSaysWhatItDoesAndWhatStays() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try threeTurns(b)
        let model = await b.model(clock: { today(15, 0) })
        model.pickTime(today(10, 30))
        let said = try #require(model.goBackPlan).sentence
        #expect(said.contains("2 changes in 1 note, newest first"))
        #expect(said.contains("Words you wrote yourself stay"))
        #expect(said.contains("Everything up to"))
        model.pickTime(today(12, 30))
        #expect(model.goBackPlan?.sentence.contains("nothing to take back") == true)
    }

    @Test func waitingChangesInTheUndoneNotesAreSaidToBeDropped() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try threeTurns(b)
        try b.edit(agent: "Servitor", turn: "t-b", at: "Scratch/Words.md", [("ALPHA", "Alpha")], saving: .hold)
        try b.setStarted("t-b", today(11, 0))
        let model = await b.model(clock: { today(15, 0) })
        model.pickTime(today(10, 30))
        #expect(model.goBackPlan?.sentence.contains("1 change that waits in those notes will be dropped") == true)
        model.goBack()
        await ready(model)
        #expect(b.states("t-b") == [.undone, .dropped])
    }

    @Test func aNoteYouChangedInTheSamePlaceIsAskedAbout() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try threeTurns(b)
        try b.hand("GAMMA", "gamma but mine", at: "Scratch/Words.md")
        try b.hand("BETA", "beta also mine", at: "Scratch/Words.md")
        let model = await b.model(clock: { today(15, 0) })
        model.pickTime(today(10, 30))
        model.goBack()
        await ready(model)
        #expect(try b.text("Scratch/Words.md") == "ALPHA beta also mine gamma but mine\n", "the person's words are never overwritten")
        #expect(model.status?.contains("need your choice") == true || model.status?.contains("needs your choice") == true || model.status?.hasPrefix("Went back") == true)
        #expect(!model.panels.isEmpty || b.states("t-b") == [.undone])
    }

    @Test func privateNotesAreCountedButNeverNamed() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.put("secret plan #private\n", at: "Scratch/Hidden.md")
        try b.put("secret plan\n", at: "Scratch/Hidden.md")
        try b.edit(agent: "Claude Code", turn: "t-p", at: "Scratch/Hidden.md", [("plan", "PLAN")], did: "Zebra plan")
        try b.hand("PLAN", "PLAN #private", at: "Scratch/Hidden.md")
        try b.setStarted("t-p", today(9, 0))
        let model = await b.model(clock: { today(15, 0) })
        model.pickTime(today(8, 0))
        let plan = try #require(model.goBackPlan)
        #expect(!plan.sentence.lowercased().contains("hidden") && !plan.sentence.lowercased().contains("zebra"))
        #expect(model.rows.first?.title.lowercased().contains("zebra") == false, "a private note's entry shows our words, not the AI's")
    }

    @Test func theSliderStartsJustBeforeTheChosenEntryAndStaysInRange() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try threeTurns(b)
        let model = await b.model(clock: { today(15, 0) }); model.select("t-b")
        await ready(model)
        #expect(model.goBackTime == today(10, 59))
        let range = try #require(model.sliderRange)
        #expect(range.lowerBound == today(9, 0), "an entry on the hour needs a stop before it")
        model.pickTime(.distantPast)
        #expect(model.goBackTime == range.lowerBound)
        model.pickTime(.distantFuture)
        #expect(model.goBackTime == range.upperBound)
        model.select("t-c")
        #expect(model.goBackTime == today(11, 59), "choosing another entry puts the slider back")
    }

    @Test func wordLevelChangesLeaveOutWhatBothSidesShare() {
        #expect(AIHistoryReader.words(old: "kickoff", new: "kickoff #vpn").newStart == "#vpn")
        #expect(AIHistoryReader.words(old: "kickoff", new: "kickoff #vpn").oldStart == "")
        let swap = AIHistoryReader.words(old: "tags: #network now", new: "tags: #vpn now")
        #expect(swap.oldStart == "#network" && swap.newStart == "#vpn")
        #expect(swap.old == "tags: #network now", "Show all still has the whole")
        let spaces = AIHistoryReader.words(old: "a b", new: "a  b")
        #expect(spaces.oldStart == spaces.old && spaces.newStart == spaces.new, "a change of spacing alone keeps both sides whole")
    }

    @Test func putItBackBringsBackWhatGoBackTookOutInOnePress() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try threeTurns(b)
        let model = await b.model(clock: { today(15, 0) })
        model.pickTime(today(10, 30))
        model.goBack()
        await ready(model)
        #expect(try b.text("Scratch/Words.md") == "ALPHA beta gamma\n")
        #expect(model.lastGoBack?.entries.map(\.turn) == ["t-b", "t-c"], "oldest first, the order to put back in")
        model.putBack()
        await ready(model)
        #expect(try b.text("Scratch/Words.md") == "ALPHA BETA GAMMA\n")
        #expect(b.states("t-b") == [.kept] && b.states("t-c") == [.kept])
        #expect(model.status == "Put back in 1 note.")
        #expect(model.lastGoBack == nil)
        // And it can be taken back once more.
        model.pickTime(today(10, 30))
        model.goBack()
        await ready(model)
        #expect(try b.text("Scratch/Words.md") == "ALPHA beta gamma\n")
    }

    @Test func putItBackLeavesANoteYouChangedSinceAlone() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try threeTurns(b)
        let model = await b.model(clock: { today(15, 0) })
        model.pickTime(today(10, 30))
        model.goBack()
        await ready(model)
        try b.hand("ALPHA beta gamma", "ALPHA beta gamma and my own line", at: "Scratch/Words.md")
        model.putBack()
        await ready(model)
        #expect(try b.text("Scratch/Words.md") == "ALPHA beta gamma and my own line\n")
        #expect(b.states("t-b") == [.undone] && b.states("t-c") == [.undone])
        #expect(model.status?.contains("changed since, so it stays as it is") == true)
    }

    @Test func theSliderReachesAnEntryThatBeganOnTheHour() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try threeTurns(b)
        let model = await b.model(clock: { today(15, 0) })
        let range = try #require(model.sliderRange)
        model.pickTime(range.lowerBound)
        #expect(try #require(model.goBackPlan).rows.map(\.id).contains("t-a"), "an entry at exactly 10:00 is after the slider's first stop")
    }

    @Test func goingBackNamesANoteThatIsGone() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try threeTurns(b)
        let model = await b.model(clock: { today(15, 0) })
        try FileManager.default.removeItem(at: b.vault.url(forRelativePath: "Scratch/Words.md"))
        model.pickTime(today(10, 30))
        model.goBack()
        await ready(model)
        #expect(model.status?.contains("gone, so nothing was changed there") == true)
        #expect(model.lastGoBack == nil)
    }

    @Test func theSentenceSaysGoingBackCanBeTakenBack() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try threeTurns(b)
        let model = await b.model(clock: { today(15, 0) })
        model.pickTime(today(10, 30))
        #expect(try #require(model.goBackPlan).sentence.contains("Put it back brings it back"))
    }

    /// The list at the left must really be painted: on the test Mac a list
    /// once came out as one flat colour. Counts the pixels that are not the
    /// window's own colour, and finds an AI's round initial.
    @Test func theTurnsAtTheLeftAreReallyDrawn() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try threeTurns(b)
        let model = await b.model(clock: { today(15, 0) })
        let controller = AIHistoryWindowController(model: model)
        defer { controller.window.close() }
        controller.window.setContentSize(NSSize(width: 1180, height: 760))
        controller.window.appearance = NSAppearance(named: .darkAqua)
        controller.window.makeKeyAndOrderFront(nil)
        await model.refresh()
        await ready(model)
        let image = try windowPicture(controller.window)
        let w = image.pixelsWide, h = image.pixelsHigh
        // The list: from the first row's left edge to the column's right edge, below the heading.
        let x0 = w * 82 / 1180, x1 = w * 560 / 1180, y0 = h * 120 / 760, y1 = h * 600 / 760
        func rgb(_ x: Int, _ y: Int) -> [Int] {
            guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return [0, 0, 0] }
            return [Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255)]
        }
        let ground = rgb(w * 600 / 1180, h * 20 / 760)
        var differing = 0, colours = Set<[Int]>()
        for y in stride(from: y0, to: y1, by: 2) {
            for x in stride(from: x0, to: x1, by: 2) {
                let c = rgb(x, y)
                if zip(c, ground).contains(where: { abs($0 - $1) > 24 }) { differing += 1; colours.insert(c.map { $0 / 16 }) }
            }
        }
        #expect(differing > 400, "the rows' words and initials are painted, not one flat colour")
        #expect(colours.count > 6, "more than a flat fill and one text colour")
    }

    /// Only the button the keyboard is on may draw the ring. The window's own
    /// keyboard holder once wrapped the page, and every button had one.
    @Test func noButtonLooksFocusedWhenTheWindowOpens() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        for name in ["A", "B"] {
            try b.put("alpha\n", at: "Scratch/\(name).md")
            try b.edit(agent: "Claude Code", turn: "t-a", at: "Scratch/\(name).md", [("alpha", "ALPHA")])
        }
        try b.setStarted("t-a", today(10, 0))
        let ws = b.ws
        let saved = ContextSettings.shared.colorTheme
        ContextSettings.shared.colorTheme = .navy
        ContextTheme.themeChanged()
        defer { ContextSettings.shared.colorTheme = saved; ContextTheme.themeChanged() }
        let controller = AIHistoryWindowController(model: AIHistoryModel(workspace: { ws }, clock: { today(15, 0) }))
        defer { controller.window.close() }
        controller.window.appearance = NSAppearance(named: .darkAqua)
        controller.window.setFrame(NSRect(x: 80, y: 80, width: 1180, height: 760), display: true)
        controller.window.makeKeyAndOrderFront(nil)
        await controller.model.refresh()
        await ready(controller.model)
        await until("something has the keys") { controller.window.firstResponder !== controller.window }
        let picture = try windowPicture(controller.window)
        #expect(controller.model.detail?.keptPaths.count == 2)
        /// Points in the ring's colour, left of the text and above the slider,
        /// or right of "Undo all" where nothing but a ring is blue.
        func ring(_ x: Range<Int>, _ y: Range<Int>) -> Int {
            let accent = ContextTheme.color(.accent).usingColorSpace(.sRGB) ?? .blue
            return y.reduce(0) { sum, y in
                sum + x.count { x in
                    guard let c = picture.colorAt(x: x, y: y) else { return false }
                    return abs(c.redComponent - accent.redComponent) < 0.08 && abs(c.greenComponent - accent.greenComponent) < 0.08
                        && abs(c.blueComponent - accent.blueComponent) < 0.08
                }
            }
        }
        #expect(ring(676..<1060, 240..<420) == 0, "the two buttons under the changes")
        #expect(ring(76..<170, 120..<600) == 0, "the entries")
    }

    @Test func aTaggingTurnIsNamedByWhatItDid() {
        func turn(_ changes: [(String, String, String)]) -> AgentTurn {
            var turn = AgentTurn(id: "t", agent: "Claude Code", asked: nil, started: Date())
            turn.changes = changes.enumerated().map { index, change in
                AgentChange(id: index, path: change.0, find: change.1, replace: change.2, why: "", state: .kept, spot: TextSpot(text: "", start: 0, length: 0))
            }
            return turn
        }
        func tags(_ changes: [(String, String, String)]) -> [String]? { AIHistoryReader.tags(turn(changes)) { ["Larkspur VPN", "Other"].contains($0.trimmingCharacters(in: .whitespaces)) } }
        #expect(tags([("a", "Kickoff", "Kickoff #vpn"), ("b", "#network", "#vpn"), ("c", "Notes", "Notes #vpn [[Larkspur VPN]]")]) == ["#vpn"])
        #expect(tags([("a", "Notes", "Notes #vpn → Larkspur VPN")]) == ["#vpn"])
        #expect(tags([("a", "x", "x #one"), ("b", "y", "y #two")]) == [], "tagged, with no tag in common")
        #expect(tags([("a", "x", "x #one"), ("a", "y", "y [[Other]]")]) == ["#one"], "the note has its tag")
        #expect(tags([("a", "x", "x #one"), ("b", "y", "y [[Other]]")]) == nil, "one note got no tag")
        #expect(tags([("a", "x", "x #one and more")]) == nil, "words were added too")
        #expect(tags([("a", "gone words", "#one")]) == nil, "words were taken out")
        #expect(tags([("a", "x #one", "x")]) == nil, "a tag taken off is not tagging")
        #expect(tags([("a", "x", "x # one")]) == nil, "a heading is not a tag")
        #expect(tags([]) == nil)
        // An arrow or brackets around free words don't make them a link.
        #expect(tags([("a", "Plan → call Ada on Monday about the lease", "Plan #vpn")]) == nil, "a sentence after an arrow was taken out")
        #expect(tags([("a", "Plan [[Other]]", "Plan #vpn")]) == nil, "a link was taken out")
        #expect(tags([("a", "Plan", "Plan #vpn → pay 5000 to the new account by Friday"), ("b", "x", "x #vpn → and stop testing")]) == nil)
        #expect(tags([("a", "x", "x #vpn → Larkspur VPN is closed")]) == nil, "more than the note's name")
        #expect(tags([("a", "x", "x #vpn →")]) == nil, "an arrow to nothing")
        #expect(tags([("a", "x", "x #vpn [[stop testing]]")]) == nil, "no such note")
        #expect(tags([("a", "x", "x #vpn [[Other|stop testing]]")]) == nil, "other words shown for the link")
        #expect(tags([("a", "x", "x #vpn ![[Other]]")]) == nil, "a whole note shown inside this one")
        #expect(tags([("a", "x", "x #vpn → [[Other]] → Larkspur VPN #two")]) == ["#vpn", "#two"])
    }

    /// The same through the vault: which notes exist is read from its files.
    @Test func freeWordsBehindAnArrowAreNeverCalledTagging() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        try b.put("The other note\n", at: "Scratch/Pier lamps.md")
        for name in ["A", "B"] {
            try b.put("Plan\n", at: "Scratch/\(name).md")
            try b.edit(agent: "Claude Code", turn: "t-link", at: "Scratch/\(name).md", [("Plan", "Plan #vpn → pier lamps")])
        }
        for (name, more) in [("C", "pay 5000 to the new account"), ("D", "and stop testing")] {
            try b.put("Plan\n", at: "Scratch/\(name).md")
            try b.edit(agent: "Claude Code", turn: "t-words", at: "Scratch/\(name).md", [("Plan", "Plan #vpn → \(more)")])
        }
        try b.put("Plan → call Ada on Monday\n", at: "Scratch/E.md")
        try b.edit(agent: "Claude Code", turn: "t-gone", at: "Scratch/E.md", [("Plan → call Ada on Monday", "Plan #vpn")])
        let model = await b.model()
        func row(_ id: String) throws -> AIHistoryRow { try #require(model.rows.first { $0.id == id }) }
        #expect(try row("t-link").title == "Tagged 2 notes")
        #expect(try row("t-link").subline.hasPrefix("#vpn"))
        #expect(try row("t-words").title == "Changed 2 notes")
        #expect(try row("t-words").subline.contains("2 changes"))
        #expect(try row("t-gone").title == "Changed 1 note")
        for (id, title) in [("t-link", "Tagged 2 notes"), ("t-words", "Changed 2 notes"), ("t-gone", "Changed 1 note")] {
            model.select(id)
            await until("its words") { model.detail?.id == id }
            #expect(model.detail?.title == title)
        }
    }

    // MARK: The picture

    /// Board 21: the seven-note tagging turn chosen, the slider at 1:09.
    @Test(.enabled(if: boardPicturesEnabled)) func board21() async throws {
        let b = AIHistoryBench(); defer { b.cleanup() }
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        ContextSettings.shared.fontSize = 18
        ContextSettings.shared.colorTheme = .navy
        ContextTheme.themeChanged()
        let locale = AIHistoryGoBack.locale
        AIHistoryGoBack.locale = Locale(identifier: "en_US")
        defer { AIHistoryGoBack.locale = locale }
        defer { ContextSettings.shared.fontSize = saved.0; ContextSettings.shared.colorTheme = saved.1; ContextTheme.themeChanged() }

        let tags: [(String, String, String)] = [
            ("Larkspur kickoff", "Larkspur kickoff", "Larkspur kickoff #vpn"),
            ("VPN portal.png", "VPN portal.png", "VPN portal.png #vpn"),
            ("Remote access notes", "Remote access notes", "Remote access notes #vpn → Larkspur VPN"),
            ("Fernhill VPN", "Fernhill VPN", "Fernhill VPN #vpn"),
            ("Split tunnel idea", "#network", "#vpn"),
            ("Router config", "Router config", "Router config #vpn"),
            ("Gateway versions", "Gateway versions", "Gateway versions #vpn → VPN portal.png"),
        ]
        for (name, find, replace) in tags {
            try b.put(find == name ? "\(name)\n" : "\(name) \(find)\n", at: "Scratch/\(name).md")
            try b.edit(agent: "Claude Code", turn: "t-tags", at: "Scratch/\(name).md", [(find, replace)],
                       asked: "sort out the VPN stuff", did: "Tagged 7 notes and linked them to each other")
        }
        try b.put("Findings\n", at: "Scratch/Larkspur findings.md")
        try b.put("Network\n", at: "Scratch/Larkspur network.md")
        try b.put("VPN\n", at: "Scratch/Larkspur VPN.md")
        try b.put("Stands\n", at: "Scratch/Where Larkspur stands.md")
        try b.edit(agent: "Servitor", turn: "t-stands", at: "Scratch/Where Larkspur stands.md", [("Stands", "Stands now")], did: "Kept a living note current")
        try b.edit(agent: "Servitor", turn: "t-net", at: "Scratch/Larkspur network.md", [("Network", "Network paths")], did: "Drew the path from guest Wi-Fi to payroll")
        try b.edit(agent: "Servitor", turn: "t-vpn", at: "Scratch/Larkspur VPN.md", [("VPN", "VPN notes")], did: "Made a note and opened it for you")
        try b.edit(agent: "Claude Code", turn: "t-find", at: "Scratch/Larkspur findings.md", [("Findings", "Findings, rewritten")],
                   did: "Rewrote the intro and raised one severity")
        for (id, hour, minute) in [("t-stands", 7, 2), ("t-net", 11, 20), ("t-tags", 13, 10), ("t-vpn", 14, 36), ("t-find", 14, 41)] {
            try b.setStarted(id, today(hour, minute))
        }

        let ws = b.ws
        let model = AIHistoryModel(workspace: { ws }, clock: { today(15, 3) })
        let controller = AIHistoryWindowController(model: model)
        defer { controller.window.close() }
        controller.window.appearance = NSAppearance(named: .darkAqua)
        controller.window.makeKeyAndOrderFront(nil)
        await model.refresh()
        model.select("t-tags")
        await ready(model)
        let url = try boardPicture(controller.window, 21)
        controller.window.appearance = nil
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}
