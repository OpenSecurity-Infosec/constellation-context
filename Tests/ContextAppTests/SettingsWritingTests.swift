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

    @Test func theSwitchStopsTheWriterOnThePage() async throws {
        let w = try WriterDesk(page)
        defer { w.close() }
        let model = panel(w.settings)
        await w.until("shown") { w.shown != nil }
        step(model) { model.setBool("writing.on", false) }
        let sent = w.transport.bodies.count
        w.desk.type(" It held.", into: w.tv)
        #expect(w.ext.suggester == nil && w.ext.ghost.isHidden)
        w.desk.pump(0.2)
        #expect(w.transport.bodies.count == sent, "nothing is sent while it is off")
        step(model) { model.setBool("writing.on", true) }
        w.desk.type(" Again.", into: w.tv)
        await w.until("on again") { w.shown != nil }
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
        // A change of settings lets go of what showed; the next one has the new keys.
        w.desk.type(" It held.", into: w.tv)
        await w.until("with the new keys") { w.shown != nil }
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
