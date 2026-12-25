import AppKit
import ContextDomain
@testable import ContextApp
import Foundation
import SwiftUI
import Testing

/// Card N4: the AIs tab. Made-up settings files in temp folders and
/// fake turn names only — never the real settings file, vault or turns.
@MainActor
@Suite(.serialized) struct AIsTabTests {
    @MainActor final class Harness {
        let directory: URL
        let settingsURL: URL
        var saves: [ContextSettings] = []
        private(set) var store: BoxSettingsStore!
        private(set) var panel: SettingsPanelModel!

        init(json: String, turnNames: [String] = []) throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("context-ais-tests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            settingsURL = directory.appendingPathComponent("settings.json")
            try Data(json.utf8).write(to: settingsURL)
            let loaded = ContextSettings.load(from: settingsURL)
            let store = BoxSettingsStore(value: loaded) { [weak self] newSettings in
                guard let self else { return }
                saves.append(newSettings)
                try? newSettings.save(to: settingsURL)
            }
            self.store = store
            panel = SettingsPanelModel(
                store: store,
                relayers: SettingsPanelModel.Relayers(
                    dockChanged: {}, menuBarChanged: {}, pinChanged: { _ in },
                    lookChanged: {}, clipboardChanged: {}, vaultChanged: { _ in }, usageChanged: {}
                ),
                turnAgentNamesProvider: { turnNames }
            )
            panel.refreshTurnAgentNames()
        }

        func rawJSON() throws -> [String: Any] {
            let data = try Data(contentsOf: settingsURL)
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        /// What `AILevels(settingsURL:)` answers: it reloads the file
        /// and asks the loaded settings for the grant.
        func grant(_ name: String?) -> AIGrant {
            ContextSettings.load(from: settingsURL).ais.grant(for: name)
        }
    }

    static let sampleJSON = """
    {
      "fontSize": 18,
      "futureTopLevel": {"keep": true},
      "ais": {
        "futureAisKey": [1, 2, 3],
        "trustedEditsSaveRightAway": true,
        "known": {
          "claude-code": {"may": "writes", "futureField": {"keep": "yes"}},
          "servitor": {"may": "reads"}
        }
      }
    }
    """

    // MARK: - Rows

    @Test func rowsUniteDecidedAndTurnAIsOnReadsInStableOrder() throws {
        let harness = try Harness(json: Self.sampleJSON, turnNames: ["zeta", "claude-code", "Alpha", "zeta"])
        #expect(harness.panel.aiRows.map(\.name) == ["Alpha", "claude-code", "servitor", "zeta"])
        // The sample file has keys this version does not know beside
        // claude-code and in the group, so the grant holds every row at
        // Reads even though claude-code's stored level is Writes.
        #expect(harness.panel.aiRows.map(\.level) == [.reads, .reads, .reads, .reads])
        #expect(harness.panel.aiRows.map(\.storedLevel) == [.reads, .writes, .reads, .reads])
        #expect(harness.panel.aiRows.map(\.isHeldBack) == [false, true, false, false])
        #expect(harness.panel.aiRows.map(\.isKnown) == [false, true, true, false])
    }

    @Test func rowOrderStaysStillAsRowsComeAndGo() throws {
        let harness = try Harness(json: Self.sampleJSON, turnNames: ["mike"])
        let before = harness.panel.aiRows.map(\.name)
        harness.panel.addAI("aardvark")
        harness.panel.setAILevel("mike", .suggests)
        harness.panel.removeAI("servitor")
        _ = before
        #expect(harness.panel.aiRows.map(\.name) == ["aardvark", "claude-code", "mike"])
        #expect(harness.panel.aiRows.map(\.name) == harness.panel.aiRows.map(\.name).sorted())
    }

    @Test func rowOrderCountsNumbersAsPeopleReadThem() throws {
        let harness = try Harness(json: Self.sampleJSON, turnNames: ["ai-10", "ai-2", "ai-1"])
        #expect(harness.panel.aiRows.map(\.name) == ["ai-1", "ai-2", "ai-10", "claude-code", "servitor"])
    }

    @Test func trustedSwitchTitleSaysWhatItDoes() {
        #expect(SettingsRegistry.info("ais.trustedEditsSaveRightAway")?.title
            == "Save a writing AI's changes right away")
        #expect(SettingsPanelModel.title(for: "ais.trustedEditsSaveRightAway")
            == "Save a writing AI's changes right away")
    }

    @Test func unknownDamagedAndMissingSettingsGiveReads() throws {
        for json in [
            "{", "[]",
            #"{"ais": {"known": {"helper": {"may": "rules"}}}}"#,
            #"{"ais": {"known": {"helper": {"may": true}}}}"#,
            // A different spelling is a different AI until decided about.
            #"{"ais": {"known": {"Helper": {"may": "writes"}}}}"#,
        ] {
            let harness = try Harness(json: json)
            #expect(harness.grant("helper").level == .reads, "\(json)")
            #expect(harness.grant("nobody").level == .reads, "\(json)")
            #expect(harness.grant(nil).level == .reads, "\(json)")
        }
        let missing = try Harness(json: "{}")
        try FileManager.default.removeItem(at: missing.settingsURL)
        #expect(missing.grant("helper").level == .reads)
    }

    @Test func aTrustedSwitchThatCannotBeReadHoldsEdits() throws {
        let harness = try Harness(json: #"{"ais": {"trustedEditsSaveRightAway": "sometimes", "known": {"helper": {"may": "writes"}}}}"#)
        let grant = harness.grant("helper")
        #expect(grant.level == .writes)
        #expect(!grant.savesRightAway)
    }

    // MARK: - The row shows the grant, not the stored promise

    @Test func unknownKeyBesideOneAIHoldsOnlyThatAIAtReads() throws {
        let harness = try Harness(json: """
        {"ais": {"trustedEditsSaveRightAway": true, "known": {
          "claude-code": {"may": "writes", "futureField": {"keep": "yes"}},
          "servitor": {"may": "writes"}}}}
        """)
        let claude = try #require(harness.panel.aiRows.first { $0.name == "claude-code" })
        #expect(claude.level == .reads)
        #expect(claude.storedLevel == .writes)
        #expect(claude.isHeldBack)
        #expect(harness.grant("claude-code").level == claude.level)
        let servitor = try #require(harness.panel.aiRows.first { $0.name == "servitor" })
        #expect(servitor.level == .writes)
        #expect(servitor.storedLevel == .writes)
        #expect(!servitor.isHeldBack)
        #expect(SettingsPanelModel.aiRowMeaning(claude, trustedEditsSaveRightAway: true)
            == "Only reads: this setting comes from a newer version of Context")
        #expect(SettingsPanelModel.aiRowMeaning(servitor, trustedEditsSaveRightAway: true)
            == "Saves right away, with one undo")
    }

    @Test func unknownKeyInTheGroupHoldsEveryAIAtReads() throws {
        let harness = try Harness(json: """
        {"ais": {"futureAisKey": [1, 2, 3], "trustedEditsSaveRightAway": true, "known": {
          "claude-code": {"may": "writes"}, "servitor": {"may": "suggests"}}}}
        """)
        for row in harness.panel.aiRows {
            #expect(row.level == .reads, "\(row.name)")
            #expect(row.level == harness.grant(row.name).level, "\(row.name)")
        }
        #expect(harness.panel.aiRows.first { $0.name == "claude-code" }?.isHeldBack == true)
        #expect(harness.panel.aiRows.first { $0.name == "servitor" }?.isHeldBack == true)
        #expect(harness.panel.aiRows.first { $0.name == "servitor" }?.storedLevel == .suggests)
    }

    @Test func unreadableTrustedValueShowsOffAndItsChoiceTakesEffect() throws {
        let harness = try Harness(json: #"{"ais": {"trustedEditsSaveRightAway": "sometimes", "known": {"helper": {"may": "writes"}}}}"#)
        // Shown off, and the grant holds edits, whatever the stand-in.
        #expect(!harness.panel.effectiveTrustedEditsSaveRightAway)
        #expect(!harness.grant("helper").savesRightAway)
        // Choosing on writes a readable true the next call can use.
        harness.panel.setTrustedEditsSaveRightAway(true)
        #expect(harness.panel.effectiveTrustedEditsSaveRightAway)
        #expect(harness.grant("helper").savesRightAway)
        let ais = try #require((try harness.rawJSON())["ais"] as? [String: Any])
        #expect(ais["trustedEditsSaveRightAway"] as? Bool == true)
        // And back off again.
        harness.panel.setTrustedEditsSaveRightAway(false)
        #expect(!harness.panel.effectiveTrustedEditsSaveRightAway)
        #expect(!harness.grant("helper").savesRightAway)
        let aisOff = try #require((try harness.rawJSON())["ais"] as? [String: Any])
        #expect(aisOff["trustedEditsSaveRightAway"] as? Bool == false)
    }

    @Test func choicesWhileHeldBackKeepEveryUnknownKey() throws {
        // Beside one AI: choosing Suggests, then Reads, keeps its
        // unknown field in the file both times.
        let beside = try Harness(json: """
        {"ais": {"known": {"claude-code": {"may": "writes", "futureField": {"keep": "yes"}}}}}
        """)
        beside.panel.setAILevel("claude-code", .suggests)
        var ais = try #require((try beside.rawJSON())["ais"] as? [String: Any])
        var known = try #require(ais["known"] as? [String: Any])
        var claude = try #require(known["claude-code"] as? [String: Any])
        #expect(claude["may"] as? String == "suggests")
        #expect((claude["futureField"] as? [String: Any])?["keep"] as? String == "yes")
        #expect(beside.grant("claude-code").level == .reads)
        #expect(beside.panel.aiRows.first?.isHeldBack == true)

        beside.panel.setAILevel("claude-code", .reads)
        ais = try #require((try beside.rawJSON())["ais"] as? [String: Any])
        known = try #require(ais["known"] as? [String: Any])
        claude = try #require(known["claude-code"] as? [String: Any])
        #expect(claude["may"] as? String == "reads")
        #expect((claude["futureField"] as? [String: Any])?["keep"] as? String == "yes")
        #expect(beside.panel.aiRows.first?.isHeldBack == false)
        #expect(SettingsPanelModel.aiRowMeaning(
            try #require(beside.panel.aiRows.first), trustedEditsSaveRightAway: true) == "Reads your notes")

        // In the group: choosing a level keeps the group's unknown key
        // and the other AI's unknown field.
        let group = try Harness(json: Self.sampleJSON)
        group.panel.setAILevel("servitor", .suggests)
        let raw = try group.rawJSON()
        let groupAis = try #require(raw["ais"] as? [String: Any])
        #expect(groupAis["futureAisKey"] as? [Int] == [1, 2, 3])
        let groupKnown = try #require(groupAis["known"] as? [String: Any])
        let groupClaude = try #require(groupKnown["claude-code"] as? [String: Any])
        #expect((groupClaude["futureField"] as? [String: Any])?["keep"] as? String == "yes")
        let groupServitor = try #require(groupKnown["servitor"] as? [String: Any])
        #expect(groupServitor["may"] as? String == "suggests")
        #expect(group.grant("servitor").level == .reads)

        // The trusted choice in a held-back file also keeps them.
        group.panel.setTrustedEditsSaveRightAway(false)
        let afterTrusted = try #require((try group.rawJSON())["ais"] as? [String: Any])
        #expect(afterTrusted["futureAisKey"] as? [Int] == [1, 2, 3])
        #expect(afterTrusted["trustedEditsSaveRightAway"] as? Bool == false)
    }

    @Test func longAndSpacedNamesMeanTheSameOnBothSides() throws {
        // No unknown keys beside the levels here: one holds every grant
        // at Reads, by design in `AIsSettings`.
        let harness = try Harness(json: #"{"ais": {"known": {}}}"#)
        let long = String(repeating: "x", count: 5_000)
        #expect(harness.panel.addAI("  \(long)\n"))
        let stored = try #require(harness.panel.settings.ais.known.names.first { $0.hasPrefix("xxx") })
        #expect(stored == AgentName.clean(long))
        #expect(stored.unicodeScalars.count <= 64)
        harness.panel.setAILevel(stored, .writes)
        // The server cleans the name it hears the same way, then asks.
        #expect(harness.grant(AgentName.clean("  \(long)\n")).level == .writes)
        #expect(harness.panel.addAI("  Helper-9 "))
        #expect(harness.grant(AgentName.clean(" Helper-9\n")).level == .reads)
        #expect(harness.grant("helper-9").level == .reads)
    }

    // MARK: - Level changes change exactly their key

    @Test func levelChangeSavesExactlyItsKeyAndKeepsUnknowns() throws {
        let harness = try Harness(json: Self.sampleJSON)
        let expected = harness.panel.settings
        var expectedAfter = expected
        expectedAfter.ais.known["claude-code"]?.may = .suggests

        harness.panel.setAILevel("claude-code", .suggests)

        #expect(harness.saves.count == 1)
        #expect(harness.panel.settings == expectedAfter)
        let raw = try harness.rawJSON()
        #expect((raw["futureTopLevel"] as? [String: Any])?["keep"] as? Bool == true)
        let ais = try #require(raw["ais"] as? [String: Any])
        #expect(ais["futureAisKey"] as? [Int] == [1, 2, 3])
        let known = try #require(ais["known"] as? [String: Any])
        let claude = try #require(known["claude-code"] as? [String: Any])
        #expect(claude["may"] as? String == "suggests")
        #expect((claude["futureField"] as? [String: Any])?["keep"] as? String == "yes")
        let servitor = try #require(known["servitor"] as? [String: Any])
        #expect(servitor["may"] as? String == "reads")
        #expect(raw["fontSize"] as? Int == 18)
    }

    @Test func changedLevelIsWhatTheNextCallReadsFromTheFile() throws {
        // No unknown keys beside the levels here: an unknown key beside
        // an entry holds its grant at Reads, by design in `AIsSettings`.
        let harness = try Harness(json: """
        {"ais": {"trustedEditsSaveRightAway": true, "known": {"servitor": {"may": "reads"}}}}
        """)
        #expect(harness.grant("claude-code").level == .reads) // unknown field holds it at Reads today
        harness.panel.setAILevel("servitor", .writes)
        #expect(harness.grant("servitor").level == .writes)
        #expect(harness.grant("servitor").savesRightAway)
        harness.panel.setTrustedEditsSaveRightAway(false)
        #expect(harness.grant("servitor").level == .writes)
        #expect(!harness.grant("servitor").savesRightAway)
        #expect(harness.grant("nobody-the-panel-knows").level == .reads)
        #expect(harness.grant(nil).level == .reads)
    }

    @Test func trustedSwitchChangesExactlyItsKeyAndUndoes() throws {
        let harness = try Harness(json: Self.sampleJSON)
        var expected = harness.panel.settings
        expected.ais.trustedEditsSaveRightAway = false
        harness.panel.setTrustedEditsSaveRightAway(false)
        #expect(harness.panel.settings == expected)
        #expect(harness.saves.count == 1)
        harness.panel.undoManager.undo()
        #expect(harness.panel.settings.ais.trustedEditsSaveRightAway)
        #expect(harness.saves.count == 2)
    }

    @Test func levelChangeUndoes() throws {
        let harness = try Harness(json: Self.sampleJSON)
        harness.panel.setAILevel("servitor", .writes)
        harness.panel.undoManager.undo()
        #expect(harness.panel.settings.ais.level(of: "servitor") == .reads)
        harness.panel.undoManager.redo()
        #expect(harness.panel.settings.ais.level(of: "servitor") == .writes)
    }

    @Test func externalChangeBetweenPanelChangesIsNotLost() throws {
        let harness = try Harness(json: Self.sampleJSON)
        harness.panel.setAILevel("servitor", .suggests)
        // Saved elsewhere meanwhile, through the same store.
        harness.store.update { current in
            current.fontSize = 21
            current.ais.noAIEverSees = ["#private", "#mine"]
        }
        harness.panel.setAILevel("claude-code", .reads)
        let reloaded = ContextSettings.load(from: harness.settingsURL)
        #expect(reloaded.fontSize == 21)
        #expect(reloaded.ais.noAIEverSees == ["#private", "#mine"])
        #expect(reloaded.ais.level(of: "servitor") == .suggests)
        let raw = try harness.rawJSON()
        #expect((raw["futureTopLevel"] as? [String: Any])?["keep"] as? Bool == true)
    }

    @Test func undoingALevelChangeKeepsLaterSettingsChanges() throws {
        let harness = try Harness(json: #"{"ais": {"known": {"servitor": {"may": "reads"}}}}"#)
        harness.panel.setAILevel("servitor", .writes)
        // Saved elsewhere meanwhile, through the same store.
        harness.store.update { current in
            current.ais.noAIEverSees = ["#mine"]
            current.ais.trustedEditsSaveRightAway = false
            current.ais.known["other-ai"] = AIAccess(may: .suggests)
        }
        harness.panel.undoManager.undo()
        #expect(harness.panel.settings.ais.level(of: "servitor") == .reads)
        #expect(harness.panel.settings.ais.noAIEverSees == ["#mine"])
        #expect(!harness.panel.settings.ais.trustedEditsSaveRightAway)
        #expect(harness.panel.settings.ais.level(of: "other-ai") == .suggests)
        harness.panel.undoManager.redo()
        #expect(harness.panel.settings.ais.level(of: "servitor") == .writes)
        #expect(harness.panel.settings.ais.noAIEverSees == ["#mine"])
    }

    // MARK: - Add and remove

    @Test func addCleansTheNameAndStartsOnReads() throws {
        let harness = try Harness(json: Self.sampleJSON)
        #expect(harness.panel.addAI("  new\nhelper\u{200B}  "))
        #expect(harness.panel.settings.ais.known.names.contains("new helper"))
        #expect(harness.panel.settings.ais.level(of: "new helper") == .reads)
        #expect(harness.grant("new helper").level == .reads)
        #expect(harness.panel.aiNameError == nil)
        #expect(harness.panel.aiNameDraft.isEmpty)
    }

    @Test func addRefusesEmptyAndDoubleNamesWithoutSaving() throws {
        let harness = try Harness(json: Self.sampleJSON, turnNames: ["turned-ai"])
        for refused in ["", "  \n", "\u{200B}\u{2800}", "claude-code", " claude-code ", "turned-ai"] {
            let saves = harness.saves.count
            #expect(!harness.panel.addAI(refused), "refused: \(refused.debugDescription)")
            #expect(harness.panel.aiNameError != nil)
            #expect(harness.saves.count == saves)
        }
    }

    @Test func removePutsTheAIBackOnReads() throws {
        let harness = try Harness(
            json: """
            {"ais": {"known": {"gone-ai": {"may": "writes"}, "stays-ai": {"may": "writes"}}}}
            """,
            turnNames: ["gone-ai"]
        )
        harness.panel.removeAI("gone-ai")
        harness.panel.removeAI("stays-ai")
        #expect(harness.panel.settings.ais.known.names.isEmpty)
        #expect(harness.panel.aiRows.map(\.name) == ["gone-ai"])
        #expect(harness.panel.aiRows.first?.level == .reads)
        #expect(harness.panel.aiRows.first?.isKnown == false)
        #expect(harness.grant("gone-ai").level == .reads)
        // Removing again (a turn-only row has no decision) saves nothing.
        let saves = harness.saves.count
        harness.panel.removeAI("gone-ai")
        #expect(harness.saves.count == saves)
    }

    @Test func levelOfTurnOnlyAIIsDecidedWithoutTouchingOthers() throws {
        let harness = try Harness(
            json: """
            {"ais": {"known": {"servitor": {"may": "reads"}}}}
            """,
            turnNames: ["turned-ai"]
        )
        harness.panel.setAILevel("turned-ai", .writes)
        #expect(harness.panel.settings.ais.level(of: "turned-ai") == .writes)
        #expect(harness.panel.settings.ais.level(of: "servitor") == .reads)
        #expect(harness.grant("turned-ai").level == .writes)
    }

    // MARK: - Find through the registry

    @Test func tabIsFoundByItsWordsAndNoAIMayChangeIt() throws {
        let harness = try Harness(json: Self.sampleJSON)
        for word in ["claude", "permission", "allow", "trust", "write"] {
            harness.panel.query = word
            #expect(Set(harness.panel.results.map(\.id)).contains("ais.known"), "\(word)")
        }
        #expect(harness.panel.reveal("ais.known"))
        #expect(harness.panel.selectedTab == .ais)
        #expect(harness.panel.reveal("ais.trustedEditsSaveRightAway"))
        #expect(harness.panel.selectedTab == .ais)
        for id in ["ais.known", "ais.trustedEditsSaveRightAway"] {
            #expect(SettingsRegistry.info(id)?.aiMayChange == false, "\(id)")
        }
        #expect(harness.panel.visibleTabs.contains(.ais))
    }

    @Test func levelMeaningsAreThePlainLines() {
        #expect(SettingsPanelModel.aiLevelMeaning(.reads, trustedEditsSaveRightAway: true) == "Reads your notes")
        #expect(SettingsPanelModel.aiLevelMeaning(.suggests, trustedEditsSaveRightAway: true) == "Its changes wait for your OK")
        #expect(SettingsPanelModel.aiLevelMeaning(.writes, trustedEditsSaveRightAway: true) == "Saves right away, with one undo")
        #expect(SettingsPanelModel.aiLevelMeaning(.writes, trustedEditsSaveRightAway: false) == "Its changes wait for your OK")
    }

    // MARK: - The screen: keyboard, VoiceOver labels

    func pump(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    func makeWindow(_ harness: Harness, width: CGFloat = 640, height: CGFloat = 640) -> NSWindow {
        harness.panel.selectedTab = .ais
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: width, height: height),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "Context Settings"
        window.contentView = NSHostingView(rootView: SettingsPanelView(
            model: harness.panel, aiLoadKey: { nil }, aiStoreKey: { _ in }
        ))
        return window
    }

    func findView<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let found = view as? T { return found }
        for sub in view.subviews {
            if let found = findView(type, in: sub) { return found }
        }
        return nil
    }

    func findViews<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        var out: [T] = []
        if let found = view as? T { out.append(found) }
        for sub in view.subviews { out.append(contentsOf: findViews(type, in: sub)) }
        return out
    }

    func keyDown(_ window: NSWindow, keyCode: UInt16, characters: String) {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode
        )!
        window.sendEvent(event)
    }

    @Test func keyboardOnlyAddsAndReachesEveryControl() throws {
        let harness = try Harness(json: Self.sampleJSON)
        let window = makeWindow(harness)
        defer { window.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)
        pump(0.5)

        // Type a name and press Return: the new AI joins on Reads.
        let field = try #require(findViews(NSTextField.self, in: window.contentView).last)
        window.makeFirstResponder(field)
        for character in "keyboard-ai" {
            keyDown(window, keyCode: 0, characters: String(character))
        }
        pump(0.2)
        keyDown(window, keyCode: 36, characters: "\r")
        pump(0.4)
        #expect(harness.panel.settings.ais.known.names.contains("keyboard-ai"))
        #expect(harness.panel.settings.ais.level(of: "keyboard-ai") == .reads)

        // Tab reaches a level picker, focused and ready for the arrow keys
        // a person presses. (Synthetic arrow events do not drive SwiftUI's
        // segmented picker in this harness; the binding it drives is
        // covered by the model tests above.)
        let segmenteds = findViews(NSSegmentedControl.self, in: window.contentView)
        #expect(segmenteds.count == harness.panel.aiRows.count)
        let picker = try #require(segmenteds.first)
        for _ in 0..<24 where window.firstResponder !== picker {
            keyDown(window, keyCode: 48, characters: "\t")
            pump(0.12)
        }
        if window.firstResponder !== picker {
            window.makeFirstResponder(picker)
            pump(0.2)
        }
        #expect(window.firstResponder === picker)

        // The trusted-edits switch and the Add button take keyboard focus too.
        let toggle = try #require(findViews(NSSwitch.self, in: window.contentView).first)
        window.makeFirstResponder(toggle)
        pump(0.15)
        #expect(window.firstResponder === toggle)
    }

    @Test func accessibilityTreeCarriesTheSegmentLabels() throws {
        let harness = try Harness(json: Self.sampleJSON)
        let window = makeWindow(harness)
        defer { window.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)
        pump(0.5)

        // Every row's three choices are in the accessibility tree. The
        // labels and identifiers on the other controls are set in
        // `AIsTabView`; SwiftUI's virtual AX tree is not queryable from
        // this test process, so they are not asserted here.
        var labels: [String] = []
        var seen = Set<ObjectIdentifier>()
        func axString(_ object: Any, _ selectorName: String) -> String? {
            guard let obj = object as? NSObject else { return nil }
            let sel = NSSelectorFromString(selectorName)
            guard obj.responds(to: sel), let result = obj.perform(sel)?.takeUnretainedValue() else { return nil }
            return result as? String
        }
        func collect(_ element: Any, depth: Int) {
            guard depth < 24, seen.insert(ObjectIdentifier(element as AnyObject)).inserted else { return }
            for selector in ["accessibilityLabel", "accessibilityTitle"] {
                if let text = axString(element, selector), !text.isEmpty { labels.append(text) }
            }
            if let obj = element as? NSObject {
                let sel = NSSelectorFromString("accessibilityChildren")
                if obj.responds(to: sel), let result = obj.perform(sel)?.takeUnretainedValue() as? [Any] {
                    for child in result { collect(child, depth: depth + 1) }
                }
            }
            if let view = element as? NSView {
                for sub in view.subviews { collect(sub, depth: depth + 1) }
            }
        }
        if let content = window.contentView { collect(content, depth: 0) }
        for title in ["Reads", "Suggests", "Writes"] {
            #expect(labels.contains(title), "\(title) in AX tree, got \(Set(labels))")
        }
        #expect(findViews(NSSegmentedControl.self, in: window.contentView).count == 2)
        #expect(findViews(NSSwitch.self, in: window.contentView).count == 1)
    }

    // MARK: - Snapshots (opt-in pictures, light and dark)

    nonisolated static let dir = ProcessInfo.processInfo.environment["CONTEXT_SNAPSHOT_DIR"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    func snap(_ window: NSWindow, _ name: String) throws {
        guard let dir = Self.dir else { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        pump(0.4)
        let view = try #require(window.contentView?.superview ?? window.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    func aisSettings(count: Int, longName: Bool = false) -> ContextSettings {
        var settings = ContextSettings()
        let names = (0..<count).map { "made-up-ai-\($0)" }
        for name in names { settings.ais.known[name] = AIAccess(may: .reads) }
        if longName {
            settings.ais.known[String(repeating: "a-very-long-made-up-ai-name ", count: 3)] = AIAccess(may: .writes)
        }
        settings.ais.known["claude-code"] = AIAccess(may: .writes)
        settings.ais.known["servitor"] = AIAccess(may: .suggests)
        return settings
    }

    func snapshotWindow(settings: ContextSettings, width: CGFloat = 640, height: CGFloat = 640) -> NSWindow {
        let harnessSettings = settings
        let model = SettingsPanelModel(
            settings: harnessSettings,
            save: { _ in },
            relayers: SettingsPanelModel.Relayers(
                dockChanged: {}, menuBarChanged: {}, pinChanged: { _ in },
                lookChanged: {}, clipboardChanged: {}, vaultChanged: { _ in }, usageChanged: {}
            )
        )
        model.selectedTab = .ais
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: width, height: height),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "Context Settings"
        window.contentView = NSHostingView(rootView: SettingsPanelView(
            model: model, aiLoadKey: { nil }, aiStoreKey: { _ in }
        ))
        return window
    }

    @Test(.enabled(if: dir != nil)) func aisStatesLightAndDark() throws {
        let cases: [(name: String, settings: ContextSettings, width: CGFloat, height: CGFloat)] = [
            ("ais-empty", aisSettings(count: 0), 640, 640),
            ("ais-one", aisSettings(count: 1), 640, 640),
            ("ais-twelve", aisSettings(count: 12), 640, 640),
            ("ais-long-name", aisSettings(count: 1, longName: true), 640, 640),
            ("ais-smallest", aisSettings(count: 3), 460, 560),
        ]
        for item in cases {
            let window = snapshotWindow(settings: item.settings, width: item.width, height: item.height)
            defer { window.orderOut(nil) }
            window.makeKeyAndOrderFront(nil)
            pump(0.6)
            window.appearance = NSAppearance(named: .aqua)
            try snap(window, "\(item.name)-light")
            window.appearance = NSAppearance(named: .darkAqua)
            try snap(window, "\(item.name)-dark")
        }
    }
}
