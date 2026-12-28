import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
import Foundation
import Testing

/// The Writing tab, the writer's row on Models and its keys, up to the writer
/// itself: a change in the panel is a change in what the page does. Settings
/// in memory, a fake model, a vault in a temp folder.
@MainActor
@Suite(.serialized) struct SettingsWritingTests {
    /// The panel on the settings the writer reads.
    @MainActor final class SharedBox: SettingsStore {
        let box: SettingsBox
        init(_ box: SettingsBox) { self.box = box }
        func get() -> ContextSettings { box.value }
        func update(_ mutate: (inout ContextSettings) -> Void) { mutate(&box.value) }
        func write() {}
    }

    private func panel(_ box: SettingsBox) -> SettingsPanelModel {
        let model = SettingsPanelModel(
            store: SharedBox(box),
            relayers: SettingsPanelModel.Relayers(
                dockChanged: {}, menuBarChanged: {}, pinChanged: { _ in }, lookChanged: {}, clipboardChanged: {}, vaultChanged: { _ in },
                vimChanged: { _ in }, usageChanged: {}, hiddenListChanged: {}, keysChanged: {}))
        model.menuKeysProvider = { [] }
        model.undoManager.groupsByEvent = false
        return model
    }

    private func step(_ model: SettingsPanelModel, _ body: () -> Void) {
        model.undoManager.beginUndoGrouping()
        body()
        model.undoManager.endUndoGrouping()
    }

    private func model(in body: String?) -> String? {
        body.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }?["model"] as? String
    }

    private let page = "What we found at Larkspur\nMost of it held up. The team patches fast."

    @Test func everyRowIsSavedAndUndone() {
        let box = SettingsBox()
        let before = ContextSettings().writing
        box.value.writing = before
        let model = panel(box)
        let changes: [(String, SettingsPanelModel.Value, (WritingSettings) -> Bool)] = [
            ("writing.on", .bool(false), { !$0.on }),
            ("writing.atSentenceEnd", .bool(false), { !$0.atSentenceEnd }),
            ("writing.midSentence", .bool(false), { !$0.midSentence }),
            ("writing.onEmptyLine", .bool(true), { $0.onEmptyLine }),
            ("writing.onlyWhenAsked", .bool(true), { $0.onlyWhenAsked }),
            ("writing.waitMS", .number(300), { $0.waitMS == 300 }),
            ("writing.quietAfterPasses", .number(0), { $0.quietAfterPasses == 0 }),
            ("writing.length", .text("paragraph"), { $0.length == .paragraph }),
            ("writing.models", .text("a\nb"), { $0.models == ["a", "b"] }),
            ("writing.roomTokens", .number(6_000), { $0.roomTokens == 6_000 }),
            ("writing.learnFrom", .text("#report\n#letter"), { $0.learnFrom == ["#report", "#letter"] }),
            ("writing.neverFrom", .text("#private\n#draft"), { $0.neverFrom == ["#private", "#draft"] }),
            ("writing.askOthers", .text("everyTime"), { $0.askOthers == .everyTime }),
            ("writing.instructions", .text("Be brief."), { $0.instructions == "Be brief." }),
        ]
        #expect(Set(changes.map(\.0)) == Set(SettingsShown.base.filter { $0.hasPrefix("writing.") }), "every row the tab shows")
        for (id, value, isSet) in changes {
            step(model) {
                switch value {
                case .bool(let v): model.setBool(id, v)
                case .number(let v): model.setNumber(id, v)
                case .text(let v): model.setText(id, v)
                }
            }
            #expect(isSet(box.value.writing), "\(id)")
            model.undoManager.undo()
            #expect(box.value.writing == before, "\(id)")
        }
    }

    @Test func theOrderOfModelsHoldsEachOnceAndNeverNone() {
        let box = SettingsBox()
        let model = panel(box)
        step(model) {
            #expect(model.writerModels == ["muse-ember-1.1", "claude-opus-5-6", "gpt-6.1-terra"])
            model.setWriterModel(at: 0, "claude-opus-5-6")
            #expect(box.value.writing.models == ["claude-opus-5-6", "muse-ember-1.1", "gpt-6.1-terra"], "they change places")
            model.setWriterModel(at: 2, "mine")
            model.removeWriterModel(at: 1)
            #expect(box.value.writing.models == ["claude-opus-5-6", "mine"])
            model.addWriterModel("mine")
            model.addWriterModel("gpt-6.1-terra")
            #expect(box.value.writing.models == ["claude-opus-5-6", "mine", "gpt-6.1-terra"])
            for _ in 0..<5 { model.removeWriterModel(at: 0) }
            #expect(box.value.writing.models == ["gpt-6.1-terra"])
        }
    }

    @Test func theModelsRowAndTheWriterNameTheSameModelAndThinking() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        let model = panel(w.settings)
        await w.until("shown") { w.shown != nil }
        #expect(self.model(in: w.transport.bodies.last) == model.resolvedJob("suggest")?.model)

        step(model) { model.setJobModel("suggest", "claude-sonnet-5-6") }
        #expect(model.resolvedJob("suggest")?.model == "claude-sonnet-5-6")
        let sent = w.transport.bodies.count
        w.desk.type(" It held.", into: w.tv)
        await w.until("asked again") { w.transport.bodies.count > sent }
        #expect(self.model(in: w.transport.bodies.last) == "claude-sonnet-5-6")

        step(model) { model.setJobModel("suggest", nil) }
        #expect(model.resolvedJob("suggest")?.model == "muse-ember-1.1", "the usual one")

        // The thinking level goes into the client the writer is given.
        step(model) { model.setJobThinking("suggest", .medium) }
        #expect(AIConfig.jobConfig(for: .suggest, settings: w.settings.value).config.reasoningEffort == "medium")
        // Also with an endpoint of the person's own.
        step(model) { model.setAIBaseURL("https://example.com/v1"); model.setJobModel("suggest", "claude-opus-5-6") }
        #expect(model.resolvedJob("suggest")?.thinking == .medium)
        #expect(AIConfig.jobConfig(for: .suggest, settings: w.settings.value).config.reasoningEffort == "medium")
    }

    /// Thinking counts as output and takes time: without room for both, a
    /// model that thinks would never have a suggestion to show.
    @Test func aModelThatThinksGetsRoomAndTime() {
        let writing = WritingSettings()
        let usual = WriterSettingsMap.suggest(from: writing)
        #expect(usual.thinkingTokens == 0 && usual == WriterSettingsMap.suggest(from: writing, effort: "instant"))
        var last = usual
        for effort in ["low", "medium", "high"] {
            let now = WriterSettingsMap.suggest(from: writing, effort: effort)
            #expect(now.thinkingTokens > last.thinkingTokens && now.answerWithinMilliseconds > last.answerWithinMilliseconds)
            #expect(now.maxOfferCharacters == usual.maxOfferCharacters, "the suggestion is as long as before")
            last = now
        }
    }

    /// Turned off, the words go and nothing leaves, with no key in between.
    @Test func theSwitchStopsTheWriterOnThePageAtOnce() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        let model = panel(w.settings)
        await w.until("shown") { w.shown != nil && !w.ext.ghost.isHidden }
        step(model) { model.setBool("writing.on", false) }
        #expect(w.ext.suggester == nil && w.ext.ghost.isHidden && w.ext.ghost.text.isEmpty)

        // Turning it on again asks for nothing until there is a key.
        let sent = w.transport.bodies.count
        step(model) { model.setBool("writing.on", true) }
        #expect(w.ext.suggester != nil)
        await w.quiet()
        w.desk.type(" Again.", into: w.tv)
        await w.until("on again") { w.shown != nil }
        #expect(w.transport.bodies.dropFirst(sent).allSatisfy { $0.contains("Again.") })
    }

    @Test func turnedOffDuringTheWaitNothingIsSent() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        let model = panel(w.settings)
        await w.until("shown") { w.shown != nil }
        await w.quiet()
        let sent = w.transport.bodies.count
        w.desk.type(" It held.", into: w.tv)
        let waiting = try #require(w.ext.suggester)
        #expect(waiting.unfinishedTasks > 0, "it is waiting to ask")
        step(model) { model.setBool("writing.on", false) }
        await w.until("the wait is over") { waiting.unfinishedTasks == 0 }
        #expect(w.transport.bodies.count == sent)
        #expect(w.ext.ghost.isHidden)
    }

    /// Off by a way that tells nobody: the last look before sending sees it.
    @Test func whateverTurnsItOffNothingLeavesAfter() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        await w.until("shown") { w.shown != nil }
        await w.quiet()
        let sent = w.transport.bodies.count
        w.desk.type(" It held.", into: w.tv)
        w.settings.value.writing.on = false
        let suggester = try #require(w.ext.suggester)
        suggester.askByHand()
        #expect(suggester.unfinishedTasks > 1)
        // At most its answer limit is left: the request has ended. None at all
        // when another test's change of the settings closed the writer too.
        await w.until("asked") { suggester.unfinishedTasks <= 1 }
        #expect(w.transport.bodies.count == sent)
    }

    /// The other rows count at once too: what the old ones started ends.
    @Test func anotherRowChangedDropsWhatTheOldOneAskedFor() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        let model = panel(w.settings)
        await w.until("shown") { w.shown != nil }
        let sent = w.transport.bodies.count
        step(model) { model.setText("writing.length", "words") }
        #expect(w.shown == nil && w.ext.ghost.isHidden)
        #expect(w.ext.suggester?.settings.maxOfferCharacters == 40)
        await w.quiet()
        #expect(w.transport.bodies.count == sent, "a click in Settings asks for nothing")
    }

    /// Quitting closes no window, so it saves what is typed itself.
    @Test func quittingSavesWhatIsTypedAndNotDone() {
        let box = SettingsBox()
        let model = panel(box)
        let center = NotificationCenter()
        let delegate = SettingsWindowDelegate(model: model, center: center)
        step(model) {
            model.instructionsDraft = "Never use the word synergy."
            model.endpointText = "https://example.com/v1"
            withExtendedLifetime(delegate) { center.post(name: NSApplication.willTerminateNotification, object: nil) }
        }
        #expect(box.value.writing.instructions == "Never use the word synergy.")
        #expect(box.value.aiBaseURL == "https://example.com/v1")

        // Nothing typed: what was saved elsewhere since stays.
        box.value.aiBaseURL = "https://elsewhere.example/v1"
        box.value.aiModel = "elsewhere"
        withExtendedLifetime(delegate) { center.post(name: NSApplication.willTerminateNotification, object: nil) }
        #expect(box.value.aiBaseURL == "https://elsewhere.example/v1" && box.value.aiModel == "elsewhere")
    }

    /// The words that show stay, the new key takes them, and the strip names it.
    @Test func aKeyChangedWhileWordsShowTakesThem() async throws {
        let w = try WriterDesk(page, models: ["muse-ember-1.1", "claude-opus-5-6"])
        defer { w.close() }
        let model = panel(w.settings)
        await w.until("shown") { w.shown != nil }
        w.tv.keyDown(with: w.key(48, "\t", flags: .control))
        await w.until("the strip") { !w.ext.strip.isHidden }
        #expect(w.ext.strip.keyTitles == ["⇥  Take it", "⌃⇥  Next model"])
        let offer = try #require(w.shown)
        step(model) {
            #expect(model.setKey(.takeSuggestion, KeyChord(control: true, key: "y")))
            #expect(model.setKey(.nextModel, KeyChord(control: true, key: "n")))
        }
        #expect(w.shown == offer && !w.ext.ghost.isHidden)
        #expect(w.ext.strip.keyTitles == ["⌃Y  Take it", "⌃N  Next model"])
        w.tv.keyDown(with: w.key(16, "y", flags: .control))
        #expect(w.tv.string == page + offer)
    }

    @Test func aTooltipNamesTheKeyAsItIsSet() {
        let hints = KeyHints.shared, before = hints.state
        defer { hints.state = before }
        var settings = ContextSettings()
        hints.state = KeyState(settings)
        #expect(LibraryAccessory.aiReading.tooltip == "What the AI reads (⌥⌘I)")
        settings.general.keys["whatTheAIReads"] = "control+g"
        hints.state = KeyState(settings)
        #expect(LibraryAccessory.aiReading.tooltip == "What the AI reads (⌃G)")
    }

    @Test func tagsAreCleanedAndHeldOnce() {
        let box = SettingsBox(), model = panel(box)
        step(model) { #expect(model.addWriterTag(" Letter ", to: "writing.learnFrom")) }
        #expect(box.value.writing.learnFrom == ["#report", "#blog", "#letter"])
        #expect(model.addWriterTag("#LETTER", to: "writing.learnFrom") && box.value.writing.learnFrom.count == 3)
        for bad in ["", "#", "two words", "a,b", "2026"] { #expect(!model.addWriterTag(bad, to: "writing.neverFrom"), "\(bad)") }
        step(model) { model.removeWriterTag("#blog", from: "writing.learnFrom") }
        #expect(box.value.writing.learnFrom == ["#report", "#letter"])
        step(model) { for tag in box.value.writing.learnFrom { model.removeWriterTag(tag, from: "writing.learnFrom") } }
        #expect(box.value.writing.learnFrom.isEmpty)
        model.undoManager.undo()
        #expect(box.value.writing.learnFrom == ["#report", "#letter"])
    }

    /// The original, opened and closed again, is still the original.
    @Test func theOriginalIsNotSavedAsThePersonsOwn() {
        let box = SettingsBox(), model = panel(box)
        model.instructionsDraft = SuggestParts.original
        model.commitInstructions()
        #expect(box.value.writing.instructions == nil && !model.undoManager.canUndo)
    }

    @Test func tryItOnAPageAsksThereOrSaysWhyNot() async throws {
        let w = try WriterDesk("# Now\n\nIt held up well and")
        defer { w.close() }
        await w.quiet()
        let sent = w.transport.bodies.count
        #expect(w.ext.askNow() == nil)
        await w.until("a request") { w.transport.bodies.count > sent }
        w.tv.setSelectedRange(NSRange(location: 2, length: 3))
        #expect(w.ext.askNow()?.contains("caret") == true)
        w.settings.value.writing.on = false
        #expect(w.ext.askNow() == "Suggestions are off.")
        let locked = try WriterDesk("# Now #private\n\nIt held up.")
        defer { locked.close() }
        #expect(locked.ext.askNow()?.contains("private") == true && locked.transport.bodies.isEmpty)
    }

    @Test func whatItIsToldGoesAlong() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        let model = panel(w.settings)
        step(model) {
            model.instructionsDraft = "  Never use the word synergy.\n"
            model.commitAIFields()
        }
        #expect(w.settings.value.writing.instructions == "Never use the word synergy." && model.instructionsDraft == nil)
        w.desk.type(" It held.", into: w.tv)
        await w.until("told") { w.transport.bodies.last?.contains("Never use the word synergy.") == true }
        step(model) {
            model.instructionsDraft = " \n"
            model.commitInstructions()
        }
        #expect(w.settings.value.writing.instructions == nil)
    }

    /// Each of the four keys, changed in the column, does its work on the page.
    @Test func aChangedKeyWorksOnThePageAtOnce() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        let model = panel(w.settings)
        await w.until("shown") { w.shown != nil }
        step(model) {
            #expect(model.setKey(.takeSuggestion, KeyChord(control: true, key: "y")))
            #expect(model.setKey(.takeOneWord, KeyChord(control: true, key: "w")))
            #expect(model.setKey(.suggestNow, KeyChord(control: true, key: "g")))
        }
        let typed = w.tv.string, shown = try #require(w.shown)
        w.tab()
        #expect(!w.tv.string.hasPrefix(typed + shown), "⇥ no longer takes it")
        w.desk.type(" It held.", into: w.tv)
        await w.until("shown again") { w.shown != nil }
        let start = w.tv.string, all = try #require(w.shown)
        w.tv.keyDown(with: w.key(13, "w", flags: .control))
        #expect(w.tv.string != start && (start + all).hasPrefix(w.tv.string))
        await w.until("the next one") { w.shown != nil }
        let before = w.tv.string, rest = try #require(w.shown)
        w.tv.keyDown(with: w.key(16, "y", flags: .control))
        #expect(w.tv.string == before + rest)
        await w.quiet()
        let sent = w.transport.bodies.count
        w.tv.keyDown(with: w.key(5, "g", flags: .control))
        await w.until("asked by hand") { w.transport.bodies.count > sent }
    }

    @Test func quietReadsAsWords() {
        #expect(WritingTabView.quietText(4) == "4 in a row, until the next paragraph")
        #expect(WritingTabView.quietText(1) == "1, until the next paragraph")
        #expect(WritingTabView.quietText(0) == "never")
    }
}
