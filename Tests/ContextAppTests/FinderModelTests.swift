import AppKit
@testable import ContextApp
import ContextDomain
import ContextIndex
import Foundation
import Testing

/// Waits for a condition, long, because the machines are busy. It gives up only
/// after many looks too: on a full machine a minute can pass between two.
@MainActor
func finderWait(_ limit: Duration = .seconds(300), _ condition: () -> Bool) async -> Bool {
    let end = ContinuousClock.now.advanced(by: limit)
    var looks = 0
    while !condition() {
        guard ContinuousClock.now < end || looks < 1_000 else { return false }
        looks += 1
        try? await Task.sleep(for: .milliseconds(2))
    }
    return true
}

func finderHit(_ path: String, title: String? = nil, kind: DocumentKind = .note, daysAgo: Double = 0, snippet: String = "", isPrivate: Bool = false, aiKind: AIFileKind? = nil) -> SearchHit {
    let words = snippet.isEmpty ? [] : FoundWords(["jump box"]).ranges(in: snippet).map { SnippetMatch(location: $0.location, length: $0.length) }
    return SearchHit(
        item: IndexedItem(
            path: path, kind: kind.rawValue, title: title ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension,
            modified: Date().addingTimeInterval(-daysAgo * 86_400), isHiddenFromAI: isPrivate, size: 1_000, aiKind: aiKind),
        snippet: snippet, matches: words)
}

/// Answers when the test says so, in any order, even after being cancelled.
@MainActor
private final class SlowSearch {
    struct Question {
        let text: String
        let project: String?
        let forMyAIs: Bool
        let reply: CheckedContinuation<PersonAnswer, any Error>
    }

    var waiting: [Question] = []
    var asked = 0

    func ask(_ text: String, _ project: String?, _ forMyAIs: Bool) async throws -> (answer: PersonAnswer, notice: String?) {
        asked += 1
        return (try await withCheckedThrowingContinuation { waiting.append(Question(text: text, project: project, forMyAIs: forMyAIs, reply: $0)) }, nil)
    }

    /// Every path names the question, so a row tells what it answers.
    static func answer(_ text: String, _ project: String?, _ forMyAIs: Bool = false) -> PersonAnswer {
        let count = abs(text.utf8.reduce(7) { ($0 &* 31 &+ Int($1)) % 1_009 }) % 6
        return PersonAnswer(hits: (0..<count).map { finderHit("\(project ?? "")|\(forMyAIs ? "ai" : "")|\(text)|\($0).md") }, terms: text.isEmpty ? [] : [text])
    }

    func reply(_ index: Int) {
        let question = waiting.remove(at: index)
        question.reply.resume(returning: Self.answer(question.text, question.project, question.forMyAIs))
    }

    func model() -> FinderModel {
        FinderModel(search: { [self] in try await ask($0, $1, $2) }, load: { item, _ in
            FinderPreview(path: item.path, title: item.name, detail: "", body: .facts(""))
        })
    }
}

/// A window the field can have its cursor in. It needn't be on the screen.
@MainActor
func finderHost(_ view: FinderView) -> NSWindow {
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.makeFirstResponder(view.field)
    return window
}

@MainActor
private func fixed(_ hits: @escaping (String, String?, Bool) -> [SearchHit]) -> FinderModel {
    FinderModel(search: { text, project, forMyAIs in (PersonAnswer(hits: hits(text, project, forMyAIs), terms: text.isEmpty ? [] : [text]), nil) }, load: { item, _ in
        FinderPreview(path: item.path, title: item.name, detail: "", body: .facts(""))
    })
}

@MainActor
@Suite(.serialized) struct FinderModelTests {
    private func paths(_ model: FinderModel) -> [String] { model.rows.compactMap(\.item?.path) }

    @Test func theEmptyListIsByDay() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        // A Thursday, 12:00.
        let now = Date(timeIntervalSince1970: 1_750_334_400)
        let answer = PersonAnswer(hits: [0, 1, 2, 30, 400].map { days in
            SearchHit(item: IndexedItem(path: "\(days).md", kind: "note", title: "\(days)", modified: now.addingTimeInterval(-Double(days) * 86_400)))
        })
        let rows = await FinderModel.rows(for: answer, calendar: calendar, now: now)
        let names = rows.compactMap { if case .day(let name) = $0 { name } else { nil } }
        #expect(names == ["Today", "Yesterday", "This week", "May 2025", "May 2024"])
        let items = rows.compactMap(\.item)
        try #require(items.count == 5)
        #expect(items[1].day == items[0].day && items[1].spokenDay == "Yesterday \(items[1].day)")
        #expect(items[2].day == "Tuesday" && items[4].day.contains("2024") && !items[3].day.contains("2025"))
        // With words there are no days, and "Yesterday" is said in the row.
        let found = await FinderModel.rows(for: PersonAnswer(hits: answer.hits, terms: ["x"]), calendar: calendar, now: now)
        #expect(found.count == 5 && found[1].item?.day == "Yesterday")
    }

    @Test func rowsSayTitleKindDayAndWords() async throws {
        let hits = [
            finderHit("a/Offer.pdf", kind: .pdf, daysAgo: 400, snippet: "one jump box in the 🐦 DMZ", isPrivate: true),
            finderHit("b.bin", kind: .other, isPrivate: true),
            finderHit("c.md", title: "Plan", snippet: "and more"),
            finderHit("d.md", title: "Plan", snippet: "the jump box"),
        ]
        let items = await FinderModel.rows(for: PersonAnswer(hits: hits, terms: ["jump box"])).compactMap(\.item)
        try #require(items.count == 4)
        #expect(items[0].spoken == "Offer.pdf, PDF, private, \(items[0].day), one jump box in the 🐦 DMZ")
        #expect(items[0].found == [NSRange(location: 4, length: 8)])
        #expect(!items[1].isPrivate, "nobody marked an unknown file")
        #expect(items[2].name == "Plan" && items[2].snippet == "and more")
        #expect(items[3].snippet == "the jump box" && items[3].found == [NSRange(location: 4, length: 8)])
    }

    /// A whiteboard's sign says what it is. The search has left the title out
    /// already, so words like it are the text's own.
    @Test func namesAreShort() async throws {
        let hits = [
            finderHit("a/Larkspur network.excalidraw", kind: .board),
            finderHit("a/Plan.excalidraw.md", kind: .board),
            finderHit("a/hosts.sqlite", kind: .table),
            finderHit("jump.md", title: "jump box", snippet: "jump box access ends Friday, ask Tom."),
            finderHit("p.md", title: "Plan", snippet: "Planning the jump box"),
        ]
        let items = await FinderModel.rows(for: PersonAnswer(hits: hits, terms: ["jump box"])).compactMap(\.item)
        #expect(items.map(\.name) == ["Larkspur network", "Plan", "hosts.sqlite", "jump box", "Plan"])
        #expect(items[3].snippet == "jump box access ends Friday, ask Tom." && items[3].found == [NSRange(location: 0, length: 8)])
        #expect(items[4].snippet == "Planning the jump box" && items[4].found == [NSRange(location: 13, length: 8)])
    }

    /// Two boards that would show the same keep their endings, by day and by words.
    @Test func boardsOfOneNameInAFolderShowTheirWholeNames() async throws {
        let hits = [finderHit("a/Plan.excalidraw", kind: .board), finderHit("a/Plan.excalidraw.md", kind: .board), finderHit("b/Plan.excalidraw", kind: .board)]
        for terms in [[], ["plan"]] {
            let answer = PersonAnswer(hits: hits, terms: terms, twins: ["a/Plan.excalidraw", "a/Plan.excalidraw.md"])
            let items = await FinderModel.rows(for: answer).compactMap(\.item)
            #expect(items.map(\.name).sorted() == ["Plan", "Plan.excalidraw", "Plan.excalidraw.md"])
            for item in items { #expect(item.spoken.hasPrefix(item.name + ", Board, "), "\(item.spoken)") }
        }
    }

    @Test func aSkillSaysWhatBringsItAlongOnlyAmongTheThingsForAIs() async throws {
        var skill = finderHit("Skills/s/SKILL.md", title: "s", snippet: "the jump box", aiKind: .skill)
        skill.comesWith = ["#report", "Clients/"]
        let plain = finderHit("Skills/t/SKILL.md", title: "t", snippet: "the jump box", aiKind: .skill)
        for terms in [[], ["jump box"]] {
            let answer = PersonAnswer(hits: [skill, plain], terms: terms)
            let mine = await FinderModel.rows(for: answer, forMyAIs: true).compactMap(\.item)
            #expect(mine.map(\.snippet) == ["comes with #report, Clients/", "the jump box"] && mine[0].found.isEmpty)
            let all = await FinderModel.rows(for: answer).compactMap(\.item)
            #expect(all.map(\.snippet) == ["the jump box", "the jump box"])
        }
    }

    @Test func oldRowsStayUntilTheNewOnesAndLateAnswersAreDropped() async throws {
        let slow = SlowSearch()
        let model = slow.model()
        model.begin(project: nil)
        #expect(await finderWait { slow.waiting.count == 1 })
        slow.reply(0)
        #expect(await finderWait { model.shown?.text == "" })
        let before = model.rows
        model.type("a")
        model.type("ab")
        #expect(await finderWait { slow.waiting.count == 2 })
        #expect(model.rows == before)
        slow.reply(1)
        #expect(await finderWait { model.shown?.text == "ab" })
        let rows = model.rows
        slow.reply(0) // the answer to "a"
        for _ in 0..<50 { await Task.yield() }
        #expect(model.rows == rows && model.shown?.text == "ab")
        #expect(slow.asked == 3, "one question a letter")
        model.end()
    }

    @Test func theMarkStaysUnderTheHand() async throws {
        var order = ["1.md", "2.md", "3.md"]
        let model = fixed { text, _, _ in (text == "none" ? [] : order).map { finderHit($0, title: text + $0) } }
        model.begin(text: "x", project: nil)
        #expect(await finderWait { model.rows.count == 3 })
        #expect(model.marked == 0)
        model.move(1)
        #expect(model.markedItem?.path == "2.md")
        order = ["0.md", "1.md", "2.md", "3.md"]
        model.refresh()
        #expect(await finderWait { model.rows.count == 4 })
        #expect(model.markedItem?.path == "2.md")
        order = ["0.md", "1.md", "3.md"]
        model.refresh()
        #expect(await finderWait { model.rows.count == 3 })
        #expect(model.markedItem?.path == "3.md", "the next one, if its item is gone")
        // Typing starts at the best again.
        model.type("xy")
        #expect(await finderWait { model.shown?.text == "xy" })
        #expect(model.marked == 0)
        model.move(-1)
        #expect(model.marked == 0)
        model.moveToEnd(true)
        model.move(1)
        #expect(model.marked == 2)
        model.type("none")
        #expect(await finderWait { model.rows.isEmpty })
        #expect(model.marked == nil && model.message == "Nothing found.")
        model.move(1)
        model.end()
    }

    @Test func aProjectIsSearchedFirstAndOneKeyWidens() async throws {
        let model = fixed { _, project, _ in project == nil ? [finderHit("all.md")] : [] }
        let view = FinderView(model: model, actions: FinderActions(open: { _, _ in }))
        model.begin(project: "Marsh")
        view.reset()
        #expect(await finderWait { model.message == "Nothing in Marsh." })
        #expect(!view.chip.isHidden && view.chip.title == "Marsh ×" && !view.message.isHidden)
        #expect(view.handle(#selector(NSResponder.deleteBackward(_:))))
        #expect(await finderWait { model.rows.compactMap(\.item).count == 1 })
        #expect(view.chip.isHidden)
        #expect(!view.handle(#selector(NSResponder.deleteBackward(_:))), "now it is only a key")
        model.begin(text: "x", project: "Marsh")
        view.reset()
        #expect(await finderWait { model.message != nil })
        #expect(!view.handle(#selector(NSResponder.deleteBackward(_:))), "there is text to delete")
        #expect(view.handle(#selector(NSResponder.insertNewline(_:))))
        #expect(await finderWait { model.project == nil && model.rows.count == 1 })
        model.end()
    }

    @Test func trashAndUndo() async throws {
        let model = fixed { _, _, _ in [finderHit("1.md"), finderHit("2.md"), finderHit("3.md", daysAgo: 1)] }
        var inTrash: [String] = []
        var actions = FinderActions(open: { _, _ in })
        actions.trash = { item in
            inTrash.append(item.path)
            return { inTrash.removeAll { $0 == item.path } }
        }
        let view = FinderView(model: model, actions: actions)
        let window = finderHost(view)
        model.begin(project: nil)
        #expect(await finderWait { model.rows.count == 5 })
        model.moveToEnd(true)
        view.commandDelete(isRepeat: false)
        #expect(inTrash == ["3.md"] && model.rows.count == 3, "the day goes with its last item")
        #expect(model.markedItem?.path == "2.md")
        // The index may still have it.
        model.refresh()
        try await Task.sleep(for: .milliseconds(20))
        #expect(paths(model) == ["1.md", "2.md"])
        model.undoLastTrash()
        #expect(await finderWait { model.rows.count == 5 })
        #expect(inTrash.isEmpty && !model.canUndoTrash)
        model.end()
        window.contentView = nil
    }

    /// The list of last time is there at once, then the new one.
    @Test func opensWithTheListItHad() async throws {
        let slow = SlowSearch()
        let model = slow.model()
        model.begin(project: nil)
        #expect(await finderWait { slow.waiting.count == 1 })
        slow.reply(0)
        #expect(await finderWait { !model.rows.isEmpty })
        let home = model.rows
        model.type("a")
        #expect(await finderWait { slow.waiting.count == 1 })
        slow.reply(0)
        #expect(await finderWait { model.shown?.text == "a" })
        model.end()
        model.begin(project: nil)
        #expect(model.rows == home && model.marked == 1)
        model.begin(project: "P")
        #expect(model.rows.isEmpty, "another list")
        model.forget()
        model.begin(project: nil)
        #expect(model.rows.isEmpty)
        #expect(await finderWait { slow.waiting.count == 3 })
        while !slow.waiting.isEmpty { slow.reply(0) }
        model.end()
    }

    /// ↵ before the answer waits for it. Anything else done meanwhile, and
    /// nothing opens.
    @Test func returnWaitsForItsOwnAnswer() async throws {
        let old = finderHit("old.md")
        func open(_ key: Selector, answer: [SearchHit], _ meanwhile: (FinderView) -> Void = { _ in }) async -> [String] {
            var reply: [CheckedContinuation<PersonAnswer, any Error>] = []
            let model = FinderModel(search: { text, _, _ in
                if text.isEmpty { return (PersonAnswer(hits: [old]), nil) }
                return (try await withCheckedThrowingContinuation { reply.append($0) }, nil)
            }, load: { item, _ in FinderPreview(path: item.path, title: "", detail: "", body: .facts("")) })
            var actions = FinderActions(open: { _, _ in })
            actions.openBeside = { _, _ in }
            actions.trash = { _ in { Issue.record("not to be undone") } }
            actions.rename = { _ in Issue.record("renamed") }
            let view = FinderView(model: model, actions: actions)
            var opened: [String] = []
            view.onOpen = { opened.append($0.path + ($1 ? " beside" : "")) }
            model.begin(project: nil)
            #expect(await finderWait { model.markedItem != nil })
            model.type("zebra")
            #expect(await finderWait { reply.count == 1 })
            #expect(model.markedItem?.path == "old.md" && !model.isCurrent)
            // The old list is for looking at only.
            let menu = NSMenu()
            view.menuNeedsUpdate(menu)
            #expect(menu.items.isEmpty)
            view.commandDelete(isRepeat: false)
            #expect(model.rows.count == 2)
            #expect(view.handle(key) && opened.isEmpty)
            meanwhile(view)
            reply.forEach { $0.resume(returning: PersonAnswer(hits: answer, terms: ["zebra"])) }
            #expect(await finderWait { model.shown?.text == "zebra" })
            for _ in 0..<50 { await Task.yield() }
            model.end()
            return opened
        }
        let enter = #selector(NSResponder.insertNewline(_:))
        let zebra = [finderHit("zebra.md"), finderHit("zebra 2.md")]
        #expect(await open(enter, answer: zebra) == ["zebra.md"])
        #expect(await open(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), answer: zebra) == ["zebra.md beside"])
        #expect(await open(enter, answer: []) == [])
        #expect(await open(enter, answer: zebra) { _ = $0.handle(#selector(NSResponder.moveDown(_:))) } == [])
        #expect(await open(enter, answer: zebra) { _ = $0.handle(#selector(NSResponder.moveLeft(_:))) } == [])
        #expect(await open(enter, answer: zebra) { $0.model.dropPress() } == [], "a click")
    }

    /// Esc, or closing in another way, and a letter more.
    @Test func closingOrTypingDropsTheReturn() async throws {
        let slow = SlowSearch()
        let model = slow.model()
        let view = FinderView(model: model, actions: FinderActions(open: { _, _ in }))
        view.onOpen = { item, _ in Issue.record("opened \(item.path)") }
        model.begin(text: "ab", project: nil)
        #expect(await finderWait { slow.waiting.count == 1 })
        _ = view.handle(#selector(NSResponder.insertNewline(_:)))
        model.type("abc")
        #expect(await finderWait { slow.waiting.count == 2 })
        slow.reply(1)
        slow.reply(0)
        #expect(await finderWait { model.shown?.text == "abc" })
        model.type("ab")
        #expect(await finderWait { slow.waiting.count == 1 })
        _ = view.handle(#selector(NSResponder.insertNewline(_:)))
        model.end()
        slow.reply(0)
        for _ in 0..<50 { await Task.yield() }
        #expect(model.rows.isEmpty && model.shown == nil)
    }

    @Test func aFileThatIsGoneIsLeftAloneAndSaidSo() async throws {
        let model = fixed { _, _, _ in [finderHit("1.md"), finderHit("2.md")] }
        var actions = FinderActions(open: { _, _ in })
        actions.openBeside = { _, _ in }
        actions.trash = { _ in
            Issue.record("trashed")
            return nil
        }
        for path in [\FinderActions.rename, \.move, \.reveal] { actions[keyPath: path] = { _ in Issue.record("acted") } }
        let view = FinderView(model: model, actions: actions)
        let window = finderHost(view)
        defer { window.contentView = nil }
        view.onOpen = { _, _ in Issue.record("opened") }
        var asked: [String] = []
        view.isThere = { asked.append($0.path); return false }
        model.begin(project: nil)
        #expect(await finderWait { model.markedItem != nil })
        let menu = NSMenu()
        view.fill(menu, for: try #require(model.markedItem))
        let acts = menu.items.filter { !$0.isSeparatorItem }.map { item in { _ = item.target?.perform(item.action, with: item) } }
        #expect(acts.count == 6)
        for act in acts + [{ _ = view.handle(#selector(NSResponder.insertNewline(_:))) }, { view.commandDelete(isRepeat: false) }] {
            asked = []
            act()
            #expect(asked == ["1.md"] && view.notice.stringValue == "That file was moved, renamed or deleted.")
            #expect(model.rows.count == 3)
            model.moveToEnd(true)
            #expect(view.notice.stringValue.isEmpty)
            model.moveToEnd(false)
        }
        model.end()
    }

    @Test func anErrorIsSaidInWords() async throws {
        let model = FinderModel(search: { _, _, _ in throw IndexError.vaultUnavailable }, load: { item, _ in
            FinderPreview(path: item.path, title: "", detail: "", body: .facts(""))
        })
        model.begin(project: nil)
        #expect(await finderWait { model.message == IndexError.vaultUnavailable.message })
        model.end()
    }

    /// Typing, deleting, arrows, ↵ and changed files in any order, with
    /// answers that come late and mixed up.
    @Test(arguments: 1...25) func anyOrder(seed: UInt64) async throws {
        var state = seed
        func random(_ below: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(below))
        }
        let slow = SlowSearch()
        let model = slow.model()
        var opened: String?
        var waitingFor: (text: String, project: String?, forMyAIs: Bool)?
        var isPressing = false
        let view = FinderView(model: model, actions: FinderActions(open: { _, _ in }))
        view.onOpen = { item, _ in
            opened = item.path
            guard !isPressing else { return }
            // Later than the key: only what that key waited for.
            #expect(waitingFor != nil && waitingFor?.text == model.text && waitingFor?.forMyAIs == model.forMyAIs)
            #expect(item.path == waitingFor.flatMap { SlowSearch.answer($0.text, $0.project, $0.forMyAIs).hits.first?.path })
            waitingFor = nil
        }
        func check() {
            guard let shown = model.shown else { return }
            // What is on the screen is one whole answer, to the text it says.
            let wanted = SlowSearch.answer(shown.text, shown.project, shown.forMyAIs).hits.map(\.path)
            #expect(paths(model) == wanted)
            #expect(view.table.numberOfRows == model.rows.count)
            #expect(model.marked == nil ? wanted.isEmpty : model.markedItem != nil)
            #expect(view.table.selectedRow == model.marked ?? -1)
        }
        model.begin(project: seed % 3 == 0 ? "P" : nil)
        view.reset()
        for _ in 0..<150 {
            switch random(12) {
            case 0, 1, 2: view.field.stringValue += ["a", "b", "ü", " "][random(4)]
            case 3: view.field.stringValue = String(view.field.stringValue.dropLast())
            case 4:
                waitingFor = nil
                _ = view.handle(random(2) == 0 ? #selector(NSResponder.moveDown(_:)) : #selector(NSResponder.moveUp(_:)))
            case 5:
                let isCurrent = model.isCurrent
                let marked = isCurrent && view.table.selectedRow >= 0 ? model.rows[view.table.selectedRow].item?.path : nil
                opened = nil
                if marked != nil || model.message == nil {
                    isPressing = true
                    _ = view.handle(#selector(NSResponder.insertNewline(_:)))
                    isPressing = false
                }
                #expect(opened == marked)
                waitingFor = isCurrent ? nil : (model.text, model.project, model.forMyAIs)
            case 6, 7: if !slow.waiting.isEmpty { slow.reply(random(slow.waiting.count)) }
            case 8: model.refresh()
            case 9:
                model.setForMyAIs(!model.forMyAIs)
                waitingFor = nil
            case 10:
                // ⌫ at the start clears a filter; otherwise widen the project.
                if view.field.stringValue.isEmpty {
                    _ = view.handle(#selector(NSResponder.deleteBackward(_:)))
                    waitingFor = nil
                } else {
                    // With no project it does nothing, and ↵ goes on waiting.
                    if model.project != nil { waitingFor = nil }
                    model.widen()
                }
            default:
                // Esc and reopening: through `end`/`begin` it opens unfiltered.
                model.end()
                waitingFor = nil
                model.begin(project: seed % 3 == 0 ? "P" : nil)
                view.reset()
                #expect(model.forMyAIs == false, "reopening starts unfiltered")
            }
            view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            if waitingFor?.text != model.text || waitingFor?.forMyAIs != model.forMyAIs || waitingFor?.project != model.project { waitingFor = nil }
            for _ in 0..<random(8) { await Task.yield() }
            check()
        }
        #expect(await finderWait {
            while !slow.waiting.isEmpty { slow.reply(random(slow.waiting.count)) }
            return model.shown?.text == view.field.stringValue && model.shown?.text == model.text
        })
        check()
        model.end()
        while !slow.waiting.isEmpty { slow.reply(0) }
    }
}
