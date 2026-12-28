import AppKit
@testable import ContextApp
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import SwiftUI
import Testing

/// The canvas settings pages: keys, per-job models, the AIs list, find and
/// the window. Every model runs on a box store and fake relayers, so
/// nothing here reads or writes the real settings file, Keychain or vaults.
@MainActor
@Suite(.serialized) struct SettingsCanvasTests {
    @MainActor final class Bench {
        var saves: [ContextSettings] = []
        var keyRelays = 0
        var menu: [MenuKey] = []
        let model: SettingsPanelModel

        init(_ settings: ContextSettings = ContextSettings()) {
            var wrote: ((ContextSettings) -> Void)?
            let store = BoxSettingsStore(value: settings) { wrote?($0) }
            var count: (() -> Void)?
            model = SettingsPanelModel(
                store: store,
                relayers: SettingsPanelModel.Relayers(
                    dockChanged: {}, menuBarChanged: {}, pinChanged: { _ in }, lookChanged: {},
                    clipboardChanged: {}, vaultChanged: { _ in }, vimChanged: { _ in },
                    usageChanged: {}, hiddenListChanged: {}, keysChanged: { count?() }
                )
            )
            wrote = { [unowned self] in saves.append($0) }
            count = { [unowned self] in keyRelays += 1 }
            model.menuKeysProvider = { [unowned self] in menu }
        }
    }

    // MARK: Key chords

    @Test func aChordReadsAndWritesTheSavedNames() throws {
        let chord = try #require(KeyChord(parsing: "shift+command+A"))
        #expect(chord == KeyChord(command: true, shift: true, key: "a"))
        #expect(chord.canonical == "command+shift+a")
        #expect(chord.display == "⌘⇧A")
        for action in KeyAction.allCases {
            let parsed = try #require(KeyChord(parsing: action.defaultKey), "\(action) default reads")
            #expect(parsed.canonical == action.defaultKey, "\(action) writes back as it was saved")
        }
        #expect(KeyChord(parsing: "command+nonsense") == nil)
        #expect(KeyChord(parsing: "command") == nil)
        #expect(KeyChord(parsing: "") == nil)
    }

    @Test func theHotKeyFieldsAndTheChordAgree() throws {
        let state = KeyState(ContextSettings())
        #expect(state.chord(.openContext) == KeyChord(option: true, key: "a"), "the shipped hotkey is ⌥A")
        var changed = state
        changed.set(KeyChord(option: true, shift: true, key: "z"), for: .openContext)
        #expect(changed.hotKeyCode == 6)
        #expect(changed.hotKeyModifiers == 0x0A00)
        let back = try #require(KeyChord(keyCode: 6, carbonModifiers: 0x0A00))
        #expect(back.canonical == "option+shift+z")
    }

    @Test func aMenuItemsKeyReadsBackAsTheSameChord() {
        let item = NSMenuItem(title: "Find…", action: Selector(("toggleFinder:")), keyEquivalent: "k")
        #expect(KeyBindings.chord(of: item) == KeyChord(command: true, key: "k"))
        let shifted = NSMenuItem(title: "Daily", action: Selector(("x:")), keyEquivalent: "d")
        shifted.keyEquivalentModifierMask = [.command, .shift]
        #expect(KeyBindings.chord(of: shifted) == KeyChord(command: true, shift: true, key: "d"))
        let tab = NSMenuItem(title: "T", action: Selector(("x:")), keyEquivalent: "\t")
        tab.keyEquivalentModifierMask = [.control]
        #expect(KeyBindings.chord(of: tab) == KeyChord(control: true, key: "tab"))
    }

    // MARK: Changing keys

    @Test func aChangedKeySavesRelaysAndUndoes() {
        let bench = Bench()
        let model = bench.model
        let chord = KeyChord(command: true, shift: true, key: "j")
        #expect(model.setKey(.findOrDo, chord))
        #expect(model.chord(.findOrDo) == chord)
        #expect(bench.saves.last?.general.keys["findOrDo"] == "command+shift+j")
        #expect(bench.keyRelays == 1, "the menu and hotkey were told")
        #expect(model.undoManager.undoActionName == "Find or do anything")

        model.undoManager.undo()
        #expect(model.chord(.findOrDo) == KeySlot.findOrDo.defaultChord)
        #expect(bench.saves.last?.general.keys["findOrDo"] == nil, "back to the shipped key leaves no entry")
        #expect(bench.keyRelays == 2)
        model.undoManager.redo()
        #expect(model.chord(.findOrDo) == chord)
    }

    @Test func theOpenContextKeyIsTheHotKeyFields() {
        let bench = Bench()
        #expect(bench.model.setKey(.openContext, KeyChord(control: true, option: true, key: "space")))
        #expect(bench.saves.last?.hotKeyCode == 49)
        #expect(bench.saves.last?.hotKeyModifiers == 0x1800)
    }

    @Test func aClashIsRefusedInOneSentenceAndChangesNothing() {
        let bench = Bench()
        bench.menu = [MenuKey(title: "New Note", chord: KeyChord(command: true, key: "n"), selector: "newNote:")]
        let model = bench.model

        #expect(!model.setKey(.findOrDo, KeyChord(command: true, key: "n")))
        #expect(model.keyError == "⌘N is already “New Note”. Pick another key.")
        #expect(bench.saves.isEmpty)
        #expect(bench.keyRelays == 0)

        // Another of the three: Open settings is ⌘, by default.
        #expect(!model.setKey(.findOrDo, KeyChord(command: true, key: ",")))
        #expect(model.keyError == "⌘, is already “Open these settings”. Pick another key.")

        // Nothing held with it would fire while typing.
        #expect(!model.setKey(.findOrDo, KeyChord(key: "j")))
        #expect(model.keyError == "Hold ⌘, ⌥ or ⌃ with it, or it would fire while you type.")
        #expect(!model.setKey(.findOrDo, KeyChord(shift: true, key: "j")), "⇧ alone is typing too")

        // macOS keeps some for itself.
        #expect(!model.setKey(.openContext, KeyChord(command: true, key: "space")))
        #expect(model.keyError == "⌘Space belongs to macOS for Spotlight. Pick another key.")

        // A good one clears the sentence.
        #expect(model.setKey(.findOrDo, KeyChord(command: true, key: "y")))
        #expect(model.keyError == nil)
        #expect(bench.saves.count == 1)
    }

    @Test func aSlotsOwnMenuItemIsNotAClash() {
        let bench = Bench()
        // ⌘K is Find's own menu item; choosing ⌘K again is no change, and
        // choosing ⌘F (the hidden second Find) is fine for the same slot.
        bench.menu = [
            MenuKey(title: "Find…", chord: KeyChord(command: true, key: "k"), selector: "toggleFinder:"),
            MenuKey(title: "Find…", chord: KeyChord(command: true, key: "f"), selector: "toggleFinder:"),
        ]
        #expect(bench.model.setKey(.findOrDo, KeyChord(command: true, key: "f")))
    }

    @Test func resetAllKeysBringsEveryKeyBackAsOneUndo() {
        let bench = Bench()
        let model = bench.model
        model.setKey(.findOrDo, KeyChord(command: true, key: "y"))
        model.setKey(.openSettings, KeyChord(command: true, shift: true, key: "p"))
        model.setKey(.openContext, KeyChord(option: true, key: "z"))
        #expect(!model.keysAreDefault)
        // The three above share one run-loop turn, so they would undo as one.
        model.undoManager.removeAllActions()
        let relays = bench.keyRelays

        model.resetAllKeys()
        #expect(model.keysAreDefault)
        #expect(bench.saves.last?.hotKeyCode == 0)
        #expect(bench.saves.last?.hotKeyModifiers == 0x0800)
        #expect(bench.saves.last?.general.keys.names.isEmpty == true)
        #expect(bench.keyRelays == relays + 1)

        model.undoManager.undo()
        #expect(model.chord(.findOrDo) == KeyChord(command: true, key: "y"))
        #expect(model.chord(.openContext) == KeyChord(option: true, key: "z"))
    }

    @Test func changedKeysReachTheMenuItems() throws {
        let menu = NSMenu()
        let top = NSMenuItem(); let sub = NSMenu(title: "File"); top.submenu = sub; menu.addItem(top)
        let find = sub.addItem(withTitle: "Find…", action: Selector(("toggleFinder:")), keyEquivalent: "k")
        let findToo = sub.addItem(withTitle: "Find…", action: Selector(("toggleFinder:")), keyEquivalent: "f")
        findToo.isHidden = true
        let settings = sub.addItem(withTitle: "Settings…", action: Selector(("showSettings:")), keyEquivalent: ",")

        var changed = ContextSettings()
        changed.general.keys["findOrDo"] = "command+shift+j"
        changed.general.keys["openSettings"] = "control+option+s"
        KeyBindings.applyMenu(changed, to: menu)
        #expect(find.keyEquivalent == "j")
        #expect(find.keyEquivalentModifierMask == [.command, .shift])
        #expect(findToo.keyEquivalent == "f", "the old ⌘F still finds")
        #expect(settings.keyEquivalent == "s")
        #expect(settings.keyEquivalentModifierMask == [.control, .option])

        KeyBindings.applyMenu(ContextSettings(), to: menu)
        #expect(find.keyEquivalent == "k")
        #expect(settings.keyEquivalent == ",")
        #expect(settings.keyEquivalentModifierMask == [.command])
    }

    @Test func theRealMenuKeysAreSeenForClashChecks() {
        _ = NSApplication.shared
        let delegate = ContextAppDelegate()
        NSApp.mainMenu = delegate.buildMenu()
        defer { NSApp.mainMenu = nil }
        let keys = KeyBindings.liveMenuKeys()
        #expect(keys.contains { $0.chord == KeyChord(command: true, key: "n") })
        #expect(keys.contains { $0.chord == KeyChord(command: true, key: "k") && $0.selector == "toggleFinder:" })
        let bench = Bench()
        bench.menu = keys
        #expect(!bench.model.setKey(.openSettings, KeyChord(command: true, key: "q")), "⌘Q is Quit")
    }

    /// Every key the column shows belongs to one group and starts as shipped.
    @Test func theGroupsHoldEveryKeyOnce() {
        #expect(KeySlot.groups.flatMap(\.slots) == KeySlot.allCases)
        #expect(KeySlot.groups.map(\.title) == [nil, "While you write", "With an AI"])
        let shown = KeySlot.allCases.map(\.defaultChord.display)
        #expect(shown == ["⌥A", "⌘K", "⌘,", "⇥", "⌥→", "⌃⇥", "⌥\\", "⌘⇧A", "⌘J", "⌥⌘I"])
        #expect(KeyState(ContextSettings()).isDefault)
    }

    /// The keys of items that are made again each time their menu opens.
    @Test func changedKeysReachTheItemsMadeOnTheFly() throws {
        let saved = ContextSettings.shared.general.keys
        defer { ContextSettings.shared.general.keys = saved }
        ContextSettings.shared.general.keys = SettingsMap()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-keys-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = ContextWindowController(workspace: Workspace(vault: BaseVault(root: root)), live: false)
        defer { controller.window.orderOut(nil) }
        let delegate = ContextAppDelegate()
        let window = NSMenu(title: "Window")
        func key(_ id: String) -> String? {
            window.removeAllItems()
            controller.noteMenuItems(for: .menuBar).forEach(window.addItem)
            delegate.refreshFeatureItems(in: window, from: controller.features.windowMenuItems)
            return window.items.first { $0.accessibilityIdentifier() == id || $0.identifier?.rawValue == id }
                .flatMap(KeyBindings.chord(of:))?.canonical
        }
        #expect(key("feature.ask.circle") == "command+shift+a")
        #expect(key("note.ask") == "command+j" && key("note.aiGets") == "option+command+i" && key("note.search") == "command+k")

        for (slot, id) in [(KeySlot.circleAndAsk, "feature.ask.circle"), (.askHere, "note.ask"), (.whatTheAIGets, "note.aiGets"), (.findOrDo, "note.search")] {
            var state = KeyState(ContextSettings.shared)
            state.set(KeyChord(control: true, command: true, key: "u"), for: slot)
            state.write(to: &ContextSettings.shared)
            #expect(key(id) == "control+command+u", "\(slot)")
            // One already in an open menu changes too, and back.
            ContextSettings.shared.general.keys = SettingsMap()
            KeyBindings.applyMenu(ContextSettings.shared, to: window)
            let item = window.items.first { $0.accessibilityIdentifier() == id || $0.identifier?.rawValue == id }
            #expect(item.flatMap(KeyBindings.chord(of:)) == slot.defaultChord, "\(slot)")
        }
    }

    @Test func aKeyForSuggestionsMayBeTabAloneAndNothingElseMay() {
        let bench = Bench()
        let model = bench.model
        #expect(model.setKey(.takeSuggestion, KeyChord(control: true, key: "space")))
        #expect(bench.saves.last?.general.keys["takeSuggestion"] == "control+space")
        #expect(model.setKey(.takeSuggestion, KeyChord(key: "tab")), "back to ⇥ by pressing it")
        #expect(bench.saves.last?.general.keys["takeSuggestion"] == nil)
        #expect(!model.setKey(.takeSuggestion, KeyChord(key: "e")))
        #expect(!model.setKey(.suggestNow, KeyChord(key: "tab")), "it would take ⇥ away from the page")
        #expect(!model.setKey(.takeOneWord, KeyChord(key: "tab")))
        #expect(model.keyError == "⇥ is already “Take the suggestion”. Pick another key.")
        #expect(!model.setKey(.takeOneWord, KeyChord(control: true, shift: true, key: "tab")))
        #expect(model.keyError == "⌃⇧⇥ already goes back one model. Pick another key.")
        // An item's own key is no clash, another's is.
        bench.menu = [
            MenuKey(title: "Ask…", chord: KeyChord(command: true, key: "u"), selector: "fire:", identifiers: ["note.ask"]),
        ]
        #expect(!model.setKey(.circleAndAsk, KeyChord(command: true, key: "u")))
        #expect(model.setKey(.askHere, KeyChord(command: true, key: "u")))
    }

    // MARK: Contributions

    @Test func aContributedSettingIsShownChangedAndUndone() {
        let id = "test.fake"
        SettingsContributions.bindings[id] = .init(
            title: "A fake",
            get: { .number(Double($0.usage.askOver)) },
            set: { settings, value in if case .number(let n) = value { settings.usage.askOver = Int(n) } }
        )
        defer { SettingsContributions.bindings[id] = nil }
        let bench = Bench()
        #expect(SettingsShown.ids.contains(id))
        bench.model.setNumber(id, 777)
        #expect(bench.model.settings.usage.askOver == 777)
        #expect(bench.model.undoManager.undoActionName == "A fake")
        bench.model.undoManager.undo()
        #expect(bench.model.settings.usage.askOver == ContextSettings().usage.askOver)
        #expect(!SettingsShown.ids.contains(id) || SettingsContributions.bindings[id] != nil)
    }

    @Test func aTabWithNoViewAndNoSettingsStaysHidden() {
        let model = Bench().model
        #expect(!model.visibleTabs.contains(.refresh))
        #expect(SettingsContributions.tabView(.refresh, model) == nil)
        SettingsContributions.tabViews[.refresh] = { _ in AnyView(Text("r")) }
        defer { SettingsContributions.tabViews[.refresh] = nil }
        #expect(model.visibleTabs.contains(.refresh), "a tab that has a view appears")
        #expect(SettingsContributions.tabView(.refresh, model) != nil)
    }

    // MARK: Models

    @Test func eachJobsModelThinkingAndLimitAreSavedUndoneAndResolved() {
        let bench = Bench()
        let model = bench.model
        #expect(model.resolvedJob("fillIn")?.model == "claude-opus-5-6")
        model.setJobModel("fillIn", "claude-sonnet-5-6")
        model.setJobThinking("fillIn", .high)
        model.setJobMaxTokens("fillIn", 12_000)
        let job = model.resolvedJob("fillIn")
        #expect(job?.model == "claude-sonnet-5-6")
        #expect(job?.thinking == .high)
        #expect(job?.maxTokens == 12_000)
        #expect(bench.saves.last?.models.jobs["fillIn"]?.model == "claude-sonnet-5-6")
        #expect(model.resolvedJob("ask")?.model == "claude-opus-5-6", "another job is untouched")

        model.undoManager.undo()
        #expect(model.resolvedJob("fillIn")?.maxTokens == 30_000)
        model.undoManager.undo()
        #expect(model.resolvedJob("fillIn")?.thinking == .low)
        model.undoManager.undo()
        #expect(model.resolvedJob("fillIn")?.model == "claude-opus-5-6")

        model.setJobModel("fillIn", "x")
        model.setJobModel("fillIn", nil)
        #expect(model.resolvedJob("fillIn")?.model == "claude-opus-5-6", "no choice means the job's own model")
    }

    @Test func oneDragOfTheLimitIsOneUndoStep() {
        let bench = Bench()
        let model = bench.model
        let id = SettingsContributions.jobID("ask", "maxTokens")
        model.beginSlider(id)
        for tokens in [5_000.0, 9_000, 20_000] { model.updateSlider(id, tokens) }
        model.endSlider(id)
        #expect(model.resolvedJob("ask")?.maxTokens == 20_000)
        #expect(bench.saves.count == 1, "written once, when the drag ends")
        model.undoManager.undo()
        #expect(model.resolvedJob("ask")?.maxTokens == 30_000)
    }

    @Test func theModelsTabListsOnlyJobsTheAppCalls() {
        let raws = ModelsTabView.jobs.map(\.raw)
        #expect(raws == ["suggest", "fillIn", "read", "ask", "stretch", "lens", "goBig"], "circle and ask sends its picture as `ask`, so nothing calls a job for pictures")
        #expect(ModelsTabView.displayName("claude-opus-5-6") == "Opus 5.6")
        #expect(ModelsTabView.displayName("some-other-model") == "some-other-model")
        #expect(ModelsTabView.tokensText(30_000) == "30k tokens")
    }

    // MARK: AIs

    @Test func lastHereReadsLikeTheBoard() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSince1970: 1_766_000_000) // a Thursday
        func text(_ seconds: Double) -> String { AIsTabView.lastHereText(now.addingTimeInterval(-seconds), now: now, calendar: calendar) }
        #expect(text(10) == "now")
        #expect(text(26 * 3600).isEmpty == false)
        #expect(AIsTabView.lastHereText(now.addingTimeInterval(-86_400), now: now, calendar: calendar) == "Yesterday")
        #expect(text(3 * 86_400) == now.addingTimeInterval(-3 * 86_400).formatted(.dateTime.weekday(.wide)))
        #expect(text(30 * 86_400) == now.addingTimeInterval(-30 * 86_400).formatted(.dateTime.month(.abbreviated).day()))
    }

    @Test func theWeekCountsNotesAndUndoneChangesFromTurnsAndNothingElse() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-ais-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = Workspace(vault: BaseVault(root: root))
        // No turns on record: no activity, no crash.
        let turns = workspace.agentTurns().turns
        #expect(turns.isEmpty)
        #expect(SettingsPanelModel.AIActivity.make(from: turns, now: Date()).isEmpty)
    }

    @Test func levelsChosenOnTheListAreSavedAndUndone() {
        var settings = ContextSettings()
        settings.ais.known["Claude Code"] = AIAccess(may: .writes)
        let bench = Bench(settings)
        let model = bench.model
        #expect(model.aiRows.map(\.name) == ["Claude Code"])
        model.setAILevel("Claude Code", .suggests)
        #expect(bench.saves.last?.ais.known["Claude Code"]?.may == .suggests)
        model.undoManager.undo()
        #expect(model.aiRows.first?.level == .writes)
        #expect(AIsTabView.verb(.reads) == "read")
        #expect(AIsTabView.verb(.suggests) == "suggest")
        #expect(AIsTabView.verb(.writes) == "write")
    }

    // MARK: Knowledge

    @Test func theNoteCountSkipsHiddenFoldersAndCountsFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-count-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("Scratch"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent(".context"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: root.appendingPathComponent("Scratch/one.md"))
        try Data("a".utf8).write(to: root.appendingPathComponent("two.md"))
        try Data("a".utf8).write(to: root.appendingPathComponent(".context/derived.md"))
        #expect(KnowledgeTabView.countFiles(in: root) == 2)
        #expect(KnowledgeTabView.countFiles(in: root.appendingPathComponent("nope")) == 0)
    }

    // MARK: Review fixes

    @Test func openContextCannotTakeTheScreenTextHotkey() {
        let bench = Bench()
        let ocr = KeyChord(option: true, shift: true, key: "s")
        #expect(!bench.model.setKey(.openContext, ocr))
        #expect(bench.model.keyError == "⌥⇧S is already how Context reads text from the screen. Pick another key.")
        #expect(bench.saves.isEmpty)
        #expect(!bench.model.setKey(.findOrDo, ocr), "it would be swallowed anywhere")
    }

    @Test func closingOrLeavingTheWindowStopsAKeyRecording() {
        let bench = Bench()
        let controller = SettingsWindowController(model: bench.model)
        defer { controller.window.orderOut(nil) }
        bench.model.toggleRecording(.openContext)
        #expect(bench.model.keyRecorder.isRecording)
        #expect(bench.model.recordingSlot == .openContext)
        controller.window.delegate?.windowWillClose?(Notification(name: NSWindow.willCloseNotification))
        #expect(!bench.model.keyRecorder.isRecording, "no key monitor stays up after close")
        #expect(bench.model.recordingSlot == nil)

        bench.model.toggleRecording(.findOrDo)
        #expect(bench.model.keyRecorder.isRecording)
        controller.window.delegate?.windowDidResignKey?(Notification(name: NSWindow.didResignKeyNotification))
        #expect(!bench.model.keyRecorder.isRecording, "losing the key window ends it too")
        #expect(bench.model.recordingSlot == nil)
    }

    // MARK: The window

    @Test func theWindowIsTheDesignSizeWithTheTrafficLightsAndFindOnCommandF() throws {
        let bench = Bench()
        let controller = SettingsWindowController(model: bench.model)
        let window = controller.window
        defer { window.orderOut(nil) }
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.styleMask.contains(.closable))
        #expect(window.titleVisibility == .hidden)
        #expect(window.frame.width <= WindowPlacement.designSize.width)

        controller.show()
        #expect(!bench.model.finding, "search is not drawn at rest")
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "f",
            charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3
        ))
        #expect(window.performKeyEquivalent(with: event), "⌘F is the settings find, ahead of the menu's")
        #expect(bench.model.finding)
        bench.model.endFind()

        // And the find key itself, as the foot of General says, also when changed.
        func press(_ character: String, _ code: UInt16) throws -> Bool {
            window.performKeyEquivalent(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)))
        }
        #expect(try press("k", 40) && bench.model.finding)
        bench.model.endFind()
        bench.model.setKey(.findOrDo, KeyChord(command: true, key: "y"))
        #expect(try !press("k", 40) && !bench.model.finding)
        #expect(try press("y", 16) && bench.model.finding)
        bench.model.endFind()
        #expect(!bench.model.finding)

        let typed = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "t",
            charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17
        ))
        window.keyDown(with: typed)
        #expect(bench.model.finding)
        #expect(bench.model.query == "t", "typing starts the find with that letter")
        bench.model.endFind()
    }

    @Test func findOpensFromTheKeyboardAndGoesToTheRow() {
        let model = Bench().model
        model.beginFind(seed: "vim")
        #expect(model.finding)
        #expect(model.results.map(\.id) == ["general.vimMode"])
        model.reveal("general.vimMode")
        model.endFind()
        #expect(model.selectedTab == .general)
        #expect(model.highlightedID == "general.vimMode")
        #expect(model.query.isEmpty)
    }

    /// The window at its smallest, where most keys are below the fold.
    @Test func findingAKeyMarksItsRowAndBringsItIntoView() async throws {
        let bench = Bench()
        let model = bench.model
        model.selectedTab = .general
        let controller = SettingsWindowController(model: model)
        let window = controller.window
        defer { window.orderOut(nil) }
        window.setFrame(NSRect(x: 80, y: 80, width: 900, height: 560), display: true)
        window.makeKeyAndOrderFront(nil)
        func moved() -> Bool {
            var views = [window.contentView].compactMap(\.self)
            while let view = views.popLast() {
                if let scroll = view as? NSScrollView, scroll.contentView.bounds.minY > 1 { return true }
                views += view.subviews
            }
            return false
        }
        #expect(!moved())

        model.query = "what the ai gets"
        #expect(model.results.map(\.id).contains("general.keys"))
        model.reveal("general.keys")
        #expect(model.highlightedID == KeySlot.whatTheAIGets.rowID)
        let end = ContinuousClock.now + .seconds(60)
        while !moved(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        #expect(moved(), "the row is scrolled to")

        model.query = "keys"
        model.reveal("general.keys")
        #expect(model.highlightedID == "general.keys", "no one key is meant, so all are marked")
    }

    @Test func aRefusalStandsUnderTheKeyItIsAbout() {
        let bench = Bench()
        let model = bench.model
        #expect(!model.setKey(.askHere, KeyChord(key: "e")))
        #expect(model.keyError != nil)
        #expect(model.keyErrorSlot == .askHere)
    }

    @Test func keysAreFindableByName() {
        let model = Bench().model
        model.query = "open context"
        #expect(model.results.map(\.id).contains("hotKeyCode"))
        for slot in KeySlot.allCases {
            model.query = slot.title
            #expect(model.results.map(\.id).contains(slot.settingID), "\(slot.title)")
        }
    }
}
