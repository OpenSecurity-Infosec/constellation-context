import AppKit
@testable import ContextApp
import ContextDomain
import ContextIndex
import Foundation
import Testing

/// Waits for a condition, long, because the machines are busy.
@MainActor
func finderWait(_ limit: Duration = .seconds(60), _ condition: () -> Bool) async -> Bool {
    let end = ContinuousClock.now.advanced(by: limit)
    while !condition() {
        guard ContinuousClock.now < end else { return false }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return true
}

func finderHit(_ path: String, title: String? = nil, kind: DocumentKind = .note, daysAgo: Double = 0, snippet: String = "", isPrivate: Bool = false) -> SearchHit {
    let words = snippet.isEmpty ? [] : FoundWords(["jump box"]).ranges(in: snippet).map { SnippetMatch(location: $0.location, length: $0.length) }
    return SearchHit(
        item: IndexedItem(
            path: path, kind: kind.rawValue, title: title ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension,
            modified: Date().addingTimeInterval(-daysAgo * 86_400), isHiddenFromAI: isPrivate, size: 1_000),
        snippet: snippet, matches: words)
}

/// Answers when the test says so, in any order, even after being cancelled.
@MainActor
private final class SlowSearch {
    struct Question {
        let text: String
        let project: String?
        let reply: CheckedContinuation<PersonAnswer, any Error>
    }

    var waiting: [Question] = []
    var asked = 0

    func ask(_ text: String, _ project: String?) async throws -> (answer: PersonAnswer, notice: String?) {
        asked += 1
        return (try await withCheckedThrowingContinuation { waiting.append(Question(text: text, project: project, reply: $0)) }, nil)
    }

    /// Every path names the question, so a row tells what it answers.
    static func answer(_ text: String, _ project: String?) -> PersonAnswer {
        let count = abs(text.utf8.reduce(7) { ($0 &* 31 &+ Int($1)) % 1_009 }) % 6
        return PersonAnswer(hits: (0..<count).map { finderHit("\(project ?? "")|\(text)|\($0).md") }, terms: text.isEmpty ? [] : [text])
    }

    func reply(_ index: Int) {
        let question = waiting.remove(at: index)
        question.reply.resume(returning: Self.answer(question.text, question.project))
    }

    func model() -> FinderModel {
        FinderModel(search: { [self] in try await ask($0, $1) }, load: { item, _ in
            FinderPreview(path: item.path, title: item.name, detail: "", body: .facts(""))
        })
    }
}

@MainActor
private func fixed(_ hits: @escaping (String, String?) -> [SearchHit]) -> FinderModel {
    FinderModel(search: { text, project in (PersonAnswer(hits: hits(text, project), terms: text.isEmpty ? [] : [text]), nil) }, load: { item, _ in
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
            finderHit("c.md", title: "Plan", snippet: "# Plan and more"),
            finderHit("d.md", title: "Plan", snippet: "# Plan the jump box"),
        ]
        let items = await FinderModel.rows(for: PersonAnswer(hits: hits, terms: ["jump box"])).compactMap(\.item)
        #expect(items[0].spoken == "Offer.pdf, PDF, private, \(items[0].day), one jump box in the 🐦 DMZ")
        #expect(items[0].found == [NSRange(location: 4, length: 8)])
        #expect(!items[1].isPrivate, "nobody marked an unknown file")
        #expect(items[2].name == "Plan" && items[2].snippet == "and more")
        #expect(items[3].snippet == "the jump box" && items[3].found == [NSRange(location: 4, length: 8)])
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
        let model = fixed { text, _ in (text == "none" ? [] : order).map { finderHit($0, title: text + $0) } }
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
        let model = fixed { _, project in project == nil ? [finderHit("all.md")] : [] }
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
        let model = fixed { _, _ in [finderHit("1.md"), finderHit("2.md"), finderHit("3.md", daysAgo: 1)] }
        var inTrash: [String] = []
        var actions = FinderActions(open: { _, _ in })
        actions.trash = { item in
            inTrash.append(item.path)
            return { inTrash.removeAll { $0 == item.path } }
        }
        let view = FinderView(model: model, actions: actions)
        model.begin(project: nil)
        #expect(await finderWait { model.rows.count == 5 })
        model.moveToEnd(true)
        #expect(view.handle(#selector(NSResponder.deleteToBeginningOfLine(_:))))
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

    @Test func anErrorIsSaidInWords() async throws {
        let model = FinderModel(search: { _, _ in throw IndexError.vaultUnavailable }, load: { item, _ in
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
        let view = FinderView(model: model, actions: FinderActions(open: { _, _ in }))
        view.onOpen = { item, _ in opened = item.path }
        func check() {
            guard let shown = model.shown else { return }
            // What is on the screen is one whole answer, to the text it says.
            let wanted = SlowSearch.answer(shown.text, shown.project).hits.map(\.path)
            #expect(paths(model) == wanted)
            #expect(view.table.numberOfRows == model.rows.count)
            #expect(model.marked == nil ? wanted.isEmpty : model.markedItem != nil)
            #expect(view.table.selectedRow == model.marked ?? -1)
        }
        model.begin(project: seed % 3 == 0 ? "P" : nil)
        view.reset()
        for _ in 0..<150 {
            switch random(9) {
            case 0, 1, 2: view.field.stringValue += ["a", "b", "ü", " "][random(4)]
            case 3: view.field.stringValue = String(view.field.stringValue.dropLast())
            case 4: _ = view.handle(random(2) == 0 ? #selector(NSResponder.moveDown(_:)) : #selector(NSResponder.moveUp(_:)))
            case 5:
                let marked = view.table.selectedRow >= 0 ? model.rows[view.table.selectedRow].item?.path : nil
                opened = nil
                if marked != nil || model.message == nil { _ = view.handle(#selector(NSResponder.insertNewline(_:))) }
                #expect(opened == marked)
            case 6, 7: if !slow.waiting.isEmpty { slow.reply(random(slow.waiting.count)) }
            default: model.refresh()
            }
            view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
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
