import AppKit
@testable import ContextApp
import ContextDomain
import ContextIndex
import Foundation
import Testing

/// Answers when the test says so, keyed by what was asked, filter included.
@MainActor
private final class SlowAISearch {
    struct Question {
        let text: String
        let forMyAIs: Bool
        let reply: CheckedContinuation<PersonAnswer, any Error>
    }

    var waiting: [Question] = []

    func ask(_ text: String, _ project: String?, _ forMyAIs: Bool) async throws -> (answer: PersonAnswer, notice: String?) {
        (try await withCheckedThrowingContinuation { waiting.append(Question(text: text, forMyAIs: forMyAIs, reply: $0)) }, nil)
    }

    static func answer(_ text: String, _ forMyAIs: Bool) -> PersonAnswer {
        let where_ = forMyAIs ? "ai" : "plain"
        return PersonAnswer(hits: [finderHit("\(where_)-\(text)-first.md"), finderHit("\(where_)-\(text)-second.md")], terms: text.isEmpty ? [] : [text])
    }

    func reply(_ index: Int) {
        let question = waiting.remove(at: index)
        question.reply.resume(returning: Self.answer(question.text, question.forMyAIs))
    }

    func model() -> FinderModel {
        FinderModel(search: { [self] in try await ask($0, $1, $2) }, load: { item, _ in
            FinderPreview(path: item.path, title: item.name, detail: "", body: .facts(""))
        })
    }
}

@MainActor
@Suite(.serialized) struct FinderForMyAIsTests {
    private func paths(_ model: FinderModel) -> [String] { model.rows.compactMap(\.item?.path) }

    private func aiHits() -> [SearchHit] {
        [
            finderHit("Notes/quokka-prompt.md", title: "Ask for evidence", aiKind: .prompt),
            finderHit("Skills/client-report/SKILL.md", title: "client-report", daysAgo: 1, aiKind: .skill),
            finderHit("Notes/how-i-write.md", title: "How I write", daysAgo: 2, aiKind: .voice),
            finderHit("Notes/larkspur-pack.md", title: "Larkspur", daysAgo: 3, aiKind: .pack),
            finderHit("AGENTS.md", title: "AGENTS", daysAgo: 4, aiKind: .rules),
        ]
    }

    @Test func filterShowsOnlyAIKindsNewestFirstAndSaysEachKind() async throws {
        var asked: [Bool] = []
        let model = FinderModel(search: { text, _, forMyAIs in
            asked.append(forMyAIs)
            let hits = forMyAIs ? [finderHit("Notes/quokka-prompt.md", title: "Ask for evidence", daysAgo: 0, aiKind: .prompt),
                                   finderHit("Skills/client-report/SKILL.md", title: "client-report", daysAgo: 1, snippet: "quokka report", aiKind: .skill)]
                : [finderHit("plain.md", title: "Plain quokka"), finderHit("Skills/client-report/SKILL.md", title: "client-report", daysAgo: 1, aiKind: .skill)]
            return (PersonAnswer(hits: hits, terms: text.isEmpty ? [] : [text]), nil)
        }, load: { item, _ in FinderPreview(path: item.path, title: item.name, detail: "", body: .facts("")) })
        model.begin(project: nil)
        #expect(await finderWait { self.paths(model).contains("plain.md") })
        #expect(model.rows.compactMap(\.item).map(\.kindName) == ["Note", "Skill"])

        model.setForMyAIs(true)
        #expect(await finderWait { model.shown?.forMyAIs == true })
        #expect(paths(model) == ["Notes/quokka-prompt.md", "Skills/client-report/SKILL.md"])
        #expect(asked.last == true)
        let items = model.rows.compactMap(\.item)
        #expect(items.map(\.aiKind) == [.prompt, .skill])
        #expect(items.map(\.kindName) == ["Prompt", "Skill"])
        #expect(items[1].spoken.hasPrefix("client-report, Skill,"))
        #expect(!items[1].spoken.contains("Note"))

        // Off again: the ordinary list, words kept.
        model.type("quokka")
        #expect(await finderWait { model.shown?.text == "quokka" })
        model.setForMyAIs(false)
        #expect(await finderWait { model.shown?.forMyAIs == false && model.shown?.text == "quokka" })
        #expect(paths(model).contains("plain.md") && model.text == "quokka")
        model.end()
    }

    @Test func emptyStateSaysWhatWouldAppearHere() async throws {
        let model = FinderModel(search: { text, _, forMyAIs in
            (PersonAnswer(hits: forMyAIs ? [] : [finderHit("plain.md")], terms: text.isEmpty ? [] : [text]), nil)
        }, load: { item, _ in FinderPreview(path: item.path, title: item.name, detail: "", body: .facts("")) })
        let view = FinderView(model: model, actions: FinderActions(open: { _, _ in }))
        model.begin(project: nil)
        view.reset()
        #expect(await finderWait { model.message == nil })

        model.setForMyAIs(true)
        #expect(await finderWait { model.message == "No skills, prompts, voices, packs or rules yet." })
        #expect(view.aiChip.title == "For my AIs ×" && !view.aiChip.isHidden)
        #expect(view.aiChip.isOn)
        // Another test may just have changed the theme; the finder follows it.
        #expect(await finderWait { view.aiChip.contentTintColor == ContextTheme.ink })
        #expect(view.aiChip.accessibilityLabel() == "For my AIs, on. Search everything.")
        #expect(view.message.stringValue == "No skills, prompts, voices, packs or rules yet.")

        model.type("ghost")
        #expect(await finderWait { model.message == "Nothing found for your AIs." })
        model.setForMyAIs(false)
        #expect(await finderWait { model.shown?.forMyAIs == false && model.message == nil })
        #expect(view.aiChip.title == "For my AIs")
        #expect(!view.aiChip.isOn && view.aiChip.isHidden, "off, it is no chip: the boards draw it only while it filters")
        #expect(view.aiChip.accessibilityLabel() == "For my AIs, off. Show only skills, prompts, voices, packs and rules.")
        model.end()
    }

    /// The finder is made once and shown again and again: a new theme has to
    /// reach it, also while it is open.
    @Test func aNewThemeRepaintsTheFinder() async throws {
        let model = FinderModel(search: { _, _, _ in (PersonAnswer(hits: [finderHit("plain.md")]), nil) },
                                load: { item, _ in FinderPreview(path: item.path, title: item.name, detail: "", body: .facts("")) })
        let view = FinderView(model: model, actions: FinderActions(open: { _, _ in }))
        let saved = ContextSettings.shared.colorTheme
        defer { ContextSettings.shared.colorTheme = saved; ContextTheme.themeChanged() }
        (view.aiChip.contentTintColor, view.field.textColor) = (.red, .red)
        ContextSettings.shared.colorTheme = saved == .navy ? .paper : .navy
        ContextTheme.themeChanged()
        #expect(await finderWait { view.aiChip.contentTintColor == ContextTheme.ink && view.field.textColor == ContextTheme.ink })
    }

    @Test func turningTheFilterOffAndOnKeepsWordsAndCursor() async throws {
        let model = FinderModel(search: { text, _, forMyAIs in
            (PersonAnswer(hits: forMyAIs ? [finderHit("Skills/s/SKILL.md", title: "s", aiKind: .skill)] : [finderHit("plain.md")], terms: text.isEmpty ? [] : [text]), nil)
        }, load: { item, _ in FinderPreview(path: item.path, title: item.name, detail: "", body: .facts("")) })
        let view = FinderView(model: model, actions: FinderActions(open: { _, _ in }))
        let window = finderHost(view)
        defer { window.contentView = nil }
        model.begin(project: nil)
        view.reset()
        #expect(await finderWait { model.markedItem != nil })

        view.field.stringValue = "zeb"
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        #expect(await finderWait { model.shown?.text == "zeb" })
        let editor = try #require(view.field.currentEditor() as? NSTextView)
        editor.selectedRange = NSRange(location: 2, length: 0)

        view.aiChip.performClick(nil)
        #expect(await finderWait { model.shown?.forMyAIs == true })
        #expect(view.field.stringValue == "zeb" && model.text == "zeb")
        #expect(editor.selectedRange().location == 2)
        #expect(window.firstResponder === view.field.currentEditor())

        view.aiChip.performClick(nil)
        #expect(await finderWait { model.shown?.forMyAIs == false })
        #expect(view.field.stringValue == "zeb" && editor.selectedRange().location == 2)
        #expect(paths(model) == ["plain.md"])
        model.end()
    }

    @Test func returnTypedFastAcrossAFilterChangeOpensOnlyItsOwnAnswer() async throws {
        let slow = SlowAISearch()
        let model = slow.model()
        let view = FinderView(model: model, actions: FinderActions(open: { _, _ in }))
        var opened: [String] = []
        view.onOpen = { item, _ in opened.append(item.path) }
        model.begin(project: nil)
        #expect(await finderWait { slow.waiting.count == 1 })
        slow.reply(0)
        #expect(await finderWait { model.shown?.text == "" })

        // Letters fast, the filter turned mid-typing, then Return before
        // any answer is back.
        model.type("ze")
        model.setForMyAIs(true)
        model.type("zebra")
        #expect(await finderWait { slow.waiting.count == 3 })
        #expect(view.handle(#selector(NSResponder.insertNewline(_:))))
        #expect(opened.isEmpty && !model.isCurrent)

        // The stale answers come back first, out of order. Nothing opens.
        slow.reply(0)
        slow.reply(0)
        for _ in 0..<50 { await Task.yield() }
        #expect(opened.isEmpty)
        #expect(model.shown?.text == "" && model.shown?.forMyAIs == false)

        // Its own answer: the AI filter's first result for "zebra".
        slow.reply(0)
        #expect(await finderWait { model.shown?.text == "zebra" && model.shown?.forMyAIs == true })
        #expect(await finderWait { !opened.isEmpty })
        #expect(opened == ["ai-zebra-first.md"])
        model.end()
    }

    /// ↵ pressed just after switching the filter: it waits for the new
    /// filter's answer and opens only that answer's first row.
    @Test func returnJustAfterSwitchingTheFilterWaitsForTheNewAnswer() async throws {
        let slow = SlowAISearch()
        let model = slow.model()
        let view = FinderView(model: model, actions: FinderActions(open: { _, _ in }))
        var opened: [String] = []
        view.onOpen = { item, _ in opened.append(item.path) }
        model.begin(project: nil)
        #expect(await finderWait { slow.waiting.count == 1 })
        slow.reply(0)
        #expect(await finderWait { model.shown?.text == "" })

        model.type("zebra")
        model.setForMyAIs(true)
        #expect(await finderWait { slow.waiting.count == 2 })
        #expect(view.handle(#selector(NSResponder.insertNewline(_:))))
        #expect(opened.isEmpty && !model.isCurrent)

        slow.reply(0)
        for _ in 0..<50 { await Task.yield() }
        #expect(opened.isEmpty, "the unfiltered answer must not open")
        slow.reply(0)
        #expect(await finderWait { !opened.isEmpty })
        #expect(opened == ["ai-zebra-first.md"])
        model.end()
    }

    @Test func turningTheFilterWhileReturnWaitsDropsTheReturn() async throws {
        let slow = SlowAISearch()
        let model = slow.model()
        let view = FinderView(model: model, actions: FinderActions(open: { _, _ in }))
        var opened: [String] = []
        view.onOpen = { item, _ in opened.append(item.path) }
        model.begin(project: nil)
        #expect(await finderWait { slow.waiting.count == 1 })
        slow.reply(0)
        #expect(await finderWait { model.shown?.text == "" })

        model.type("zebra")
        #expect(await finderWait { slow.waiting.count == 1 })
        #expect(view.handle(#selector(NSResponder.insertNewline(_:))))
        model.setForMyAIs(true)
        #expect(await finderWait { slow.waiting.count == 2 })
        while !slow.waiting.isEmpty { slow.reply(0) }
        #expect(await finderWait { model.shown?.forMyAIs == true })
        for _ in 0..<50 { await Task.yield() }
        #expect(opened.isEmpty, "the Return was for the unfiltered answer")
        model.end()
    }

    /// At a narrow width the ⌥⌘A hint goes first, whole, never cut in half;
    /// the hints before it stay. With a project filter too, as on screen.
    @Test func theHintLineHasNoHintForTheAIKey() async throws {
        let model = FinderModel(search: { _, _, _ in
            (PersonAnswer(hits: [finderHit("Skills/s/SKILL.md", title: "s", aiKind: .skill)], terms: ["quokka"]), nil)
        }, load: { item, _ in FinderPreview(path: item.path, title: item.name, detail: "", body: .facts("")) })
        var actions = FinderActions(open: { _, _ in })
        actions.openBeside = { _, _ in }
        actions.trash = { _ in {} }
        actions.ask = { _ in }
        let view = FinderView(model: model, actions: actions)
        let window = finderHost(view)
        defer { window.contentView = nil }
        model.begin(text: "quokka", project: "HeronAtelier", forMyAIs: true)
        view.reset()
        #expect(await finderWait { model.markedItem != nil })
        let editor = try #require(view.field.currentEditor() as? NSTextView)
        editor.selectedRange = NSRange(location: 0, length: 0)
        NotificationCenter.default.post(name: NSTextView.didChangeSelectionNotification, object: editor)
        // The boards' foot line has no hint for the key; the key itself works.
        #expect(!view.keys.stringValue.contains("⌥⌘A") && view.keys.stringValue.contains("⌘⌫ move to trash"))

        view.frame.size.width = 460
        view.layoutSubtreeIfNeeded()
        #expect(view.keys.stringValue.contains("⇥ ask") && view.keys.stringValue.contains("⌘⌫ move to trash"),
            "the hints stay: \(view.keys.stringValue)")
        model.end()
    }

    /// Trash while filtered, undo while filtered; and undo still works
    /// after the filter is turned off in between, as with the project chip.
    @Test func trashAndUndoWhileFiltered() async throws {
        let skill = finderHit("Skills/s/SKILL.md", title: "s", aiKind: .skill)
        let prompt = finderHit("Notes/p.md", title: "p", daysAgo: 1, aiKind: .prompt)
        let model = FinderModel(search: { text, _, forMyAIs in
            (PersonAnswer(hits: forMyAIs ? [skill, prompt] : [finderHit("plain.md"), skill, prompt], terms: text.isEmpty ? [] : [text]), nil)
        }, load: { item, _ in FinderPreview(path: item.path, title: item.name, detail: "", body: .facts("")) })
        model.begin(project: nil, forMyAIs: true)
        #expect(await finderWait { model.shown?.forMyAIs == true && self.paths(model).count == 2 })

        var undone: [String] = []
        let first = try #require(model.rows.compactMap(\.item).first)
        model.didTrash(first) { undone.append(first.path) }
        #expect(self.paths(model) == ["Notes/p.md"] && model.canUndoTrash)
        model.undoLastTrash()
        #expect(undone == [first.path])
        #expect(await finderWait { self.paths(model).count == 2 && model.shown?.forMyAIs == true })

        model.didTrash(first) { undone.append(first.path) }
        model.setForMyAIs(false)
        #expect(await finderWait { model.shown?.forMyAIs == false })
        #expect(model.canUndoTrash, "turning the filter off does not lose the undo, like widening a project")
        #expect(!self.paths(model).contains(first.path))
        model.undoLastTrash()
        #expect(await finderWait { self.paths(model).contains(first.path) && model.shown?.forMyAIs == false })
        model.end()
    }

    /// A long private AI name, and a right-to-left one, in a narrow row:
    /// the kind word and the lock have their room, nothing is drawn
    /// outside the row (the 400-wide snapshot pins this in the table,
    /// where a spill would reach the preview), and VoiceOver still
    /// says the kind once.
    @Test func longPrivateAndRightToLeftNamesDrawInANarrowRow() throws {
        func item(_ name: String) -> FinderRow {
            .item(FinderItem(path: "Notes/\(name).md", kind: .note, name: name, day: "Yesterday", spokenDay: "Yesterday 9:40 AM",
                             snippet: "quokka words", found: [], isPrivate: true, modified: Date(), size: 1, aiKind: .prompt))
        }
        for name in ["a-very-long-client-name-for-the-quarterly-evidence-report", "تقرير طويل جدا عن العمل الشهري"] {
            for width in [220 as CGFloat, 180, 140, 90] {
                let cell = FinderCell()
                cell.show(item(name))
                cell.frame = NSRect(x: 0, y: 0, width: width, height: 38)
                cell.layoutSubtreeIfNeeded()
                let rep = try #require(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
                cell.cacheDisplay(in: cell.bounds, to: rep)
                #expect(cell.accessibilityLabel()?.contains(", Prompt, private") == true)
            }
        }
    }

    @Test func voiceOverSaysTheKindInOneWord() async throws {
        let model = FinderModel(search: { text, _, forMyAIs in
            (PersonAnswer(hits: forMyAIs ? self.aiHits() : [finderHit("plain.md")], terms: text.isEmpty ? [] : [text]), nil)
        }, load: { item, _ in FinderPreview(path: item.path, title: item.name, detail: "", body: .facts("")) })
        let view = FinderView(model: model, actions: FinderActions(open: { _, _ in }))
        model.begin(text: "quokka", project: nil, forMyAIs: true)
        view.reset()
        #expect(await finderWait { model.markedItem != nil })
        let cell = try #require(view.table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        let label = try #require(cell.accessibilityLabel())
        #expect(label.hasPrefix("Ask for evidence, Prompt,"))
        for (index, word) in ["Prompt", "Skill", "Voice", "Pack", "Rules"].enumerated() {
            #expect(model.rows[index].item?.spoken.contains(", \(word),") == true)
        }
        model.end()
    }

    /// A vault and its index in a temporary folder, for the real search.
    @MainActor private final class AIVault {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-ai-finder-\(UUID().uuidString)", isDirectory: true)
        var root: URL { folder.appendingPathComponent("vault", isDirectory: true) }
        var database: URL { folder.appendingPathComponent("support/index.sqlite") }
        private(set) lazy var index = AppIndex(databaseURL: database, registry: .standard)

        init() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        func write(_ path: String, _ text: String, daysAgo: Double = 0) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-daysAgo * 86_400)], ofItemAtPath: url.path)
        }

        func until(_ condition: () async throws -> Bool) async -> Bool {
            let end = ContinuousClock.now.advanced(by: .seconds(300))
            var looks = 0
            while ContinuousClock.now < end || looks < 100 {
                if (try? await condition()) == true { return true }
                looks += 1
                try? await Task.sleep(for: .milliseconds(20))
            }
            return false
        }

        func start() async {
            index.start(vaultRoot: root)
            #expect(await until { try await self.index.find("", inProject: nil).notice == nil })
        }

        func finish() {
            index.closeForQuit(waitingAtMost: .seconds(30))
            try? FileManager.default.removeItem(at: folder)
        }

        func fill() throws {
            try write("Skills/client-report/SKILL.md", "---\nname: client-report\ndescription: Write quokka reports.\n---\n# Report\n\nquokka words here\n", daysAgo: 1)
            try write("Notes/prompt.md", "---\ntype: prompt\nprivate: true\n---\nquokka words here\n", daysAgo: 0.1)
            try write("Notes/voice.md", "---\ntype: voice\n---\nquokka words here\n", daysAgo: 2)
            try write("Notes/pack.md", "---\ntype: pack\n---\nquokka words here\n", daysAgo: 3)
            try write("AGENTS.md", "# Rules\n\nquokka words here\n", daysAgo: 4)
            try write("plain.md", "# Quokka\n\nquokka words here\n", daysAgo: 0)
        }
    }

    @Test func theRealIndexFiltersIncludingPrivateOnes() async throws {
        let vault = try AIVault()
        defer { vault.finish() }
        try vault.fill()
        await vault.start()

        let listed = try await vault.index.find("", inProject: nil, forMyAIs: true)
        #expect(listed.answer.hits.map(\.path) == ["Notes/prompt.md", "Skills/client-report/SKILL.md", "Notes/voice.md", "Notes/pack.md", "AGENTS.md"])
        #expect(listed.answer.hits.allSatisfy { $0.aiKind != nil })
        #expect(listed.answer.hits.first { $0.path == "Notes/prompt.md" }?.item.isHiddenFromAI == true, "Matt sees his own private prompt")

        let typed = try await vault.index.find("quokka", inProject: nil, forMyAIs: true)
        #expect(Set(typed.answer.hits.map(\.path)) == ["Notes/prompt.md", "Skills/client-report/SKILL.md", "Notes/voice.md", "Notes/pack.md", "AGENTS.md"])
        let ordinary = try await vault.index.find("quokka", inProject: nil)
        #expect(ordinary.answer.hits.contains { $0.path == "plain.md" })
    }

    /// Project and AI filter together, on the real index: both must hold.
    @Test func theRealIndexFiltersByProjectAndAIsTogether() async throws {
        let vault = try AIVault()
        defer { vault.finish() }
        try vault.fill()
        try vault.write("Projects/HeronAtelier/brief.md", "---\ntype: prompt\n---\nquokka words here\n", daysAgo: 0.2)
        try vault.write("Projects/HeronAtelier/plain.md", "# HeronAtelier plain\n\nquokka words here\n", daysAgo: 0.1)
        await vault.start()

        let both = try await vault.index.find("quokka", inProject: "HeronAtelier", forMyAIs: true)
        #expect(both.answer.hits.map(\.path) == ["Projects/HeronAtelier/brief.md"])
        let listed = try await vault.index.find("", inProject: "HeronAtelier", forMyAIs: true)
        #expect(listed.answer.hits.map(\.path) == ["Projects/HeronAtelier/brief.md"])
        let projectOnly = try await vault.index.find("quokka", inProject: "HeronAtelier")
        #expect(Set(projectOnly.answer.hits.map(\.path)) == ["Projects/HeronAtelier/brief.md", "Projects/HeronAtelier/plain.md"])
    }

    @Test func keyboardOnlyFromToggleToOpen() async throws {
        let vault = try AIVault()
        defer { vault.finish() }
        try vault.fill()
        await vault.start()
        var opened: [String] = []
        let finder = FinderController(index: vault.index, actions: FinderActions(open: { item, _ in opened.append(item.path) }))
        finder.panel.delegate = nil
        let page = NSPanel(contentRect: NSRect(x: 200, y: 200, width: 900, height: 600), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        page.isReleasedWhenClosed = false
        page.orderFront(nil)
        defer { page.orderOut(nil) }

        func press(_ modifiers: NSEvent.ModifierFlags, _ characters: String, _ ignoring: String, _ keyCode: UInt16, isRepeat: Bool = false) throws -> Bool {
            let key = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: finder.panel.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: ignoring, isARepeat: isRepeat, keyCode: keyCode))
            return finder.panel.performKeyEquivalent(with: key)
        }

        finder.show(over: page)
        #expect(await finderWait { finder.model.markedItem != nil })
        // Command-A alone is not the toggle.
        _ = try press(.command, "a", "a", 0)
        for _ in 0..<20 { await Task.yield() }
        #expect(finder.model.forMyAIs == false)

        #expect(try press([.command, .option], "å", "a", 0))
        #expect(await finderWait { finder.model.shown?.forMyAIs == true })
        #expect(finder.model.rows.compactMap(\.item).allSatisfy { $0.aiKind != nil })
        // Held down, the repeat must not flicker it back off.
        #expect(try press([.command, .option], "å", "a", 0, isRepeat: true))
        #expect(try press([.command, .option], "å", "a", 0, isRepeat: true))
        for _ in 0..<20 { await Task.yield() }
        #expect(finder.model.forMyAIs == true)
        // Caps Lock: the characters come as "A", the key is still A.
        #expect(try press([.command, .option, .capsLock], "Å", "A", 0))
        #expect(await finderWait { finder.model.shown?.forMyAIs == false })
        #expect(try press([.command, .option, .capsLock], "Å", "A", 0))
        #expect(await finderWait { finder.model.shown?.forMyAIs == true })

        // While an input method composes (Japanese), ⌥⌘A is not ours.
        let editor = try #require(finder.view.field.currentEditor() as? NSTextView)
        editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.hasMarkedText())
        let handled = try press([.command, .option], "å", "a", 0)
        #expect(!handled, "the key goes to the input method")
        #expect(finder.model.forMyAIs == true && editor.hasMarkedText())
        editor.unmarkText()
        #expect(try press([.command, .option], "å", "a", 0))
        #expect(await finderWait { finder.model.shown?.forMyAIs == false })
        #expect(try press([.command, .option], "å", "a", 0))
        #expect(await finderWait { finder.model.shown?.forMyAIs == true })

        finder.view.field.stringValue = "quokka"
        finder.view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        #expect(await finderWait { finder.model.shown?.text == "quokka" && finder.model.shown?.forMyAIs == true })
        #expect(finder.model.markedItem?.aiKind != nil)
        #expect(finder.view.handle(#selector(NSResponder.moveDown(_:))))
        #expect(finder.view.handle(#selector(NSResponder.moveUp(_:))))
        let marked = try #require(finder.model.markedItem?.path)
        #expect(finder.view.handle(#selector(NSResponder.insertNewline(_:))))
        #expect(opened == [marked])

        // Reopened, the filter is off; toggling by the same keys on and
        // off brings the ordinary newest result back.
        finder.show(over: page)
        #expect(await finderWait { finder.model.markedItem != nil })
        #expect(finder.model.forMyAIs == false, "a fresh opening starts unfiltered")
        #expect(try press([.command, .option], "å", "a", 0))
        #expect(await finderWait { finder.model.shown?.forMyAIs == true })
        #expect(try press([.command, .option], "å", "a", 0))
        #expect(await finderWait { finder.model.shown?.forMyAIs == false })
        finder.view.field.stringValue = "quokka"
        finder.view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        #expect(await finderWait { finder.model.shown?.text == "quokka" && finder.model.shown?.forMyAIs == false })
        #expect(finder.view.handle(#selector(NSResponder.insertNewline(_:))))
        #expect(opened.last == "plain.md")
        finder.close()
    }

    @Test func notesWithoutAnIndexAreFilteredToo() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-ai-finder-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("vault", isDirectory: true)
        func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try write("Skills/client-report/SKILL.md", "---\nname: client-report\ndescription: quokka reports\n---\n# R\n\nbody\n")
        try write("prompt.md", "---\ntype: prompt\nprivate: true\n---\nquokka words\n")
        try write("plain.md", "# Plain\n\nquokka words\n")
        let files = NoteFiles(vaultRoot: root, databaseURL: folder.appendingPathComponent("index.sqlite"))
        let listed = try await files.find("", aiKinds: AIFileKind.all)
        #expect(Set(listed.hits.map(\.path)) == ["Skills/client-report/SKILL.md", "prompt.md"])
        #expect(listed.hits.first { $0.path == "prompt.md" }?.item.isHiddenFromAI == true)
        let skilled = try await files.find("quokka", aiKinds: [.skill])
        #expect(skilled.hits.map(\.path) == ["Skills/client-report/SKILL.md"])
    }
}
