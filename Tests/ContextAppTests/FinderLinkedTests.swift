import AppKit
@testable import ContextApp
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import Foundation
import os
import Testing

/// Linked vaults that answer when a test says so.
@MainActor
final class ToldVaults {
    struct Question {
        let text: String
        let asked: [SourceCard]
        let events: AsyncStream<SourceAsker.Event>.Continuation
    }

    var cards: [SourceCard]
    private(set) var questions: [Question] = []
    /// Not yet heard by the vaults Context knew of.
    var unknown: [SourceCard] = []

    init(_ cards: [SourceCard]) { self.cards = cards }

    static func card(_ name: String, _ kind: VaultKind = .obsidian) -> SourceCard { SourceCard(id: name.lowercased(), name: name, kind: kind) }

    var linked: FinderModel.Linked {
        .init(known: { [self] text in cards.filter { $0.skip(text) == nil } }, ask: { [self] text in
            let asked = (cards + unknown).filter { $0.skip(text) == nil }
            let (stream, events) = AsyncStream<SourceAsker.Event>.makeStream()
            questions.append(Question(text: text, asked: asked, events: events))
            return (asked, stream)
        }, rest: {}, skipped: { [self] text in cards.filter { [.paused, .noTag].contains($0.skip(text)) } })
    }

    /// To the last question, or an earlier one.
    func say(_ event: SourceAsker.Event, to question: Int? = nil) { questions[question ?? questions.count - 1].events.yield(event) }

    static func answer(_ id: String, _ hits: [SearchHit], unread: Int = 0) -> SourceAsker.Event { .answered(id, SourceAnswer(hits: hits, terms: ["x"], unread: unread), took: .milliseconds(1)) }
}

@MainActor
private func finder(_ vaults: ToldVaults, _ base: @escaping (String) async throws -> [SearchHit]) -> FinderModel {
    FinderModel(search: { text, project, forMyAIs in (PersonAnswer(hits: try await base(text), terms: text.isEmpty ? [] : [text]), nil) }, load: { item, _ in
        FinderPreview(path: item.path, title: item.name, detail: "", body: .facts(""), source: item.source?.id)
    }, linked: vaults.linked)
}

@MainActor
@Suite(.serialized) struct FinderLinkedTests {
    /// Headings, "path" for the Context vault's, "vault/path" for others, and
    /// "vault?" for one that is waited for.
    private func rows(_ model: FinderModel) -> [String] {
        model.rows.map {
            switch $0 {
            case .day(let name): "[\(name)]"
            case .item(let item): (item.source.map { $0.id + "/" } ?? "") + item.path
            case .waiting(let card): card.id + "?"
            }
        }
    }

    @Test func whatIsFoundElsewhereComesInUnderneath() async throws {
        let vaults = ToldVaults([ToldVaults.card("Main"), ToldVaults.card("Team", .anytype)])
        let model = finder(vaults) { _ in [finderHit("a.md"), finderHit("b.md")] }
        var changes: [FinderModel.Change] = []
        model.onChange = { changes.append($0) }
        model.begin(text: "x", project: nil)
        #expect(await finderWait { model.isCurrent && vaults.questions.count == 1 })
        #expect(rows(model) == ["[In your notes]", "a.md", "b.md", "[Still answering]", "main?", "team?"])
        #expect(model.marked == 1)
        model.mark(2)
        changes = []
        vaults.say(ToldVaults.answer("team", [finderHit("t", title: "Kickoff", snippet: "the jump box")]))
        #expect(await finderWait { rows(model).contains("team/t") })
        #expect(rows(model) == ["[In your notes]", "a.md", "b.md", "[Asked just now]", "team/t", "[Still answering]", "main?"])
        vaults.say(ToldVaults.answer("main", [finderHit("a.md"), finderHit("c.md")]))
        #expect(await finderWait { rows(model).contains("main/c.md") })
        #expect(rows(model) == ["[In your notes]", "a.md", "b.md", "[Asked just now]", "team/t", "main/a.md", "main/c.md"], "the first to come stays first")
        #expect(model.marked == 2 && changes.allSatisfy { $0 == .more }, "nothing else was touched")
        #expect(model.notice == nil && model.message == nil)
        // Each says where it is, and the found words are still marked.
        let item = try #require(model.rows[4].item)
        #expect(item.snippet == "Team: the jump box" && item.found == [NSRange(location: 10, length: 8)])
        #expect(item.source?.kind == .anytype)
        // Over the headings, and to the end.
        model.move(1)
        #expect(model.marked == 4)
        model.moveToEnd(true)
        #expect(model.marked == 6)
        model.end()
        #expect(model.rows.isEmpty)
    }

    @Test func typingOnDropsWhatComesLate() async throws {
        let vaults = ToldVaults([ToldVaults.card("Main")])
        let model = finder(vaults) { [finderHit($0 + ".md")] }
        model.begin(text: "a", project: nil)
        #expect(await finderWait { vaults.questions.count == 1 && model.isCurrent })
        model.type("ab")
        #expect(await finderWait { vaults.questions.count == 2 && model.isCurrent })
        vaults.say(ToldVaults.answer("main", [finderHit("old.md")]), to: 0)
        vaults.say(.failed("main", "Old trouble."), to: 0)
        vaults.say(ToldVaults.answer("main", [finderHit("new.md")]), to: 1)
        #expect(await finderWait { rows(model).contains("main/new.md") })
        #expect(rows(model) == ["[In your notes]", "ab.md", "[Asked just now]", "main/new.md"] && model.notice == nil)
        // Closed, and nothing comes in any more.
        model.type("abc")
        model.end()
        #expect(model.rows.isEmpty)
        vaults.say(ToldVaults.answer("main", [finderHit("later.md")]), to: 1)
        for _ in 0..<50 { await Task.yield() }
        #expect(model.rows.isEmpty)
    }

    /// A vault that says nothing never looks like one with nothing in it.
    @Test func aSilentVaultIsNamed() async throws {
        let vaults = ToldVaults([ToldVaults.card("Main"), ToldVaults.card("Team", .anytype)])
        var found: [SearchHit] = []
        let model = finder(vaults) { _ in found }
        model.begin(text: "x", project: nil)
        #expect(await finderWait { model.isCurrent && vaults.questions.count == 1 })
        #expect(rows(model) == ["[Still answering]", "main?", "team?"] && model.message == nil, "nobody knows yet")
        vaults.say(.late("team"))
        vaults.say(ToldVaults.answer("main", []))
        #expect(await finderWait { model.message != nil })
        #expect(model.message == "Nothing found.\nNo answer from Team yet." && model.notice == nil)
        model.refresh()
        #expect(await finderWait { model.message == "Nothing found.\nNo answer from Team yet." })
        // It was only slow, and has nothing.
        vaults.say(ToldVaults.answer("team", []))
        #expect(await finderWait { model.message == "Nothing found." })
        #expect(model.notice == nil)

        found = [finderHit("a.md")]
        model.type("xy")
        #expect(await finderWait { model.isCurrent && vaults.questions.count == 2 })
        vaults.say(.failed("team", "Anytype isn't running."))
        #expect(await finderWait { model.notice != nil })
        #expect(model.notice == "No answer from Team. Anytype isn't running." && model.message == nil)
        vaults.say(ToldVaults.answer("main", [finderHit("b.md")], unread: 2))
        #expect(await finderWait { rows(model).contains("main/b.md") })
        #expect(model.notice == "No answer, or not all of it, from Team and Main.")
        // Not said of the next question.
        model.type("xyz")
        #expect(await finderWait { model.isCurrent && vaults.questions.count == 3 })
        #expect(model.notice == nil)
        vaults.say(.late("main"))
        #expect(await finderWait { model.notice == "No answer from Main yet." })
        vaults.say(.late("team"))
        #expect(await finderWait { model.notice == "No answer from Main and Team yet." })
        vaults.say(.failed("team", "Anytype isn't running."))
        #expect(await finderWait { model.notice == "No answer from Main and Team." })
        vaults.say(ToldVaults.answer("team", []))
        vaults.say(ToldVaults.answer("main", []))
        #expect(await finderWait { model.notice == nil })
        model.end()
    }

    @Test func onlyWordsInEverythingAreAskedElsewhere() async throws {
        let vaults = ToldVaults([ToldVaults.card("Main")])
        let model = finder(vaults) { [finderHit($0 + ".md")] }
        func settled() async -> Bool { await finderWait { model.isCurrent } }
        model.begin(project: nil)
        #expect(await settled())
        model.type("  ")
        #expect(await settled())
        #expect(vaults.questions.isEmpty)
        model.begin(text: "x", project: "Marsh")
        #expect(await settled())
        #expect(rows(model) == ["x.md"] && vaults.questions.isEmpty)
        model.widen()
        #expect(await finderWait { vaults.questions.count == 1 })
        model.setForMyAIs(true)
        #expect(await settled())
        #expect(rows(model) == ["x.md"], "what is for the AIs is in the Context vault")
        #expect(vaults.questions.count == 1)
        model.setForMyAIs(false)
        #expect(await finderWait { vaults.questions.count == 2 })
        model.end()
    }

    /// A vault that was linked a moment ago is asked without another ⌘K.
    @Test func oneThatWasJustLinkedIsAsked() async throws {
        let vaults = ToldVaults([])
        vaults.unknown = [ToldVaults.card("New")]
        let model = finder(vaults) { _ in [finderHit("a.md")] }
        model.begin(text: "x", project: nil)
        #expect(await finderWait { rows(model).contains("new?") })
        vaults.say(ToldVaults.answer("new", [finderHit("n.md")]))
        #expect(await finderWait { rows(model).last == "new/n.md" })
        model.end()
    }

    @Test func aChangeInTheContextVaultKeepsTheAnswersAndTheMark() async throws {
        let vaults = ToldVaults([ToldVaults.card("Main")])
        var found = [finderHit("a.md")]
        let model = finder(vaults) { _ in found }
        model.begin(text: "x", project: nil)
        #expect(await finderWait { model.isCurrent && vaults.questions.count == 1 })
        vaults.say(ToldVaults.answer("main", [finderHit("a.md"), finderHit("b.md")]))
        #expect(await finderWait { rows(model).count == 5 })
        model.mark(3)
        #expect(model.markedItem?.source?.id == "main")
        found = [finderHit("new.md"), finderHit("a.md")]
        model.refresh()
        #expect(await finderWait { rows(model).contains("new.md") })
        #expect(rows(model) == ["[In your notes]", "new.md", "a.md", "[Asked just now]", "main/a.md", "main/b.md"])
        #expect(model.marked == 4 && model.markedItem?.source?.id == "main", "the same path in two vaults is two notes")
        #expect(vaults.questions.count == 1, "the question is the same")
        found = []
        model.refresh()
        #expect(await finderWait { !rows(model).contains("a.md") })
        #expect(model.markedItem?.id == .init(source: "main", path: "a.md"))
        model.end()
    }

    @Test func nothingOfALinkedVaultIsMovedOrDeletedFromHere() async throws {
        let vaults = ToldVaults([ToldVaults.card("Main"), ToldVaults.card("Team", .anytype)])
        let model = finder(vaults) { _ in [] }
        var actions = FinderActions(open: { _, _ in }), touched: [String] = []
        actions.trash = { touched.append($0.path); return {} }
        actions.rename = { touched.append($0.path) }
        actions.move = { touched.append($0.path) }
        actions.reveal = { _ in }
        let view = FinderView(model: model, actions: actions), window = finderHost(view)
        model.begin(text: "x", project: nil)
        view.reset()
        #expect(await finderWait { vaults.questions.count == 1 })
        vaults.say(ToldVaults.answer("main", [finderHit("a.md")]))
        vaults.say(ToldVaults.answer("team", [finderHit("t")]))
        #expect(await finderWait { rows(model) == ["[Asked just now]", "main/a.md", "team/t"] })
        (view.field.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: 0, length: 0))
        view.commandDelete(isRepeat: false)
        #expect(touched.isEmpty && rows(model).count == 3)
        func titles(_ row: Int) throws -> [String] {
            let menu = NSMenu()
            view.fill(menu, for: try #require(model.rows[row].item))
            return menu.items.map(\.title).filter { !$0.isEmpty }
        }
        #expect(try titles(1) == ["Open", "Show in Finder"])
        #expect(try titles(2) == ["Open"], "there is no file of it")
        model.end()
        window.contentView = nil
    }

    /// Its heading comes with the question, or not at all: on a refresh it would
    /// push down the marked row.
    @Test func noHeadingComesInWithARefresh() async throws {
        let vaults = ToldVaults([])
        vaults.unknown = [ToldVaults.card("New")]
        let model = finder(vaults) { _ in [finderHit("a.md"), finderHit("b.md")] }
        model.begin(text: "x", project: nil)
        #expect(await finderWait { rows(model).contains("new?") })
        vaults.say(ToldVaults.answer("new", [finderHit("n.md")]))
        #expect(await finderWait { rows(model).last == "new/n.md" })
        let before = rows(model), asked = vaults.questions.count
        #expect(before.first == "a.md" && model.marked == 0)
        (vaults.cards, vaults.unknown) = (vaults.unknown, [])
        var isAnswered = false
        model.onChange = { if $0 == .list { isAnswered = true } }
        model.refresh()
        #expect(await finderWait { isAnswered })
        #expect(rows(model) == before && model.marked == 0)
        // The next question is another list.
        model.type("xy")
        #expect(await finderWait { vaults.questions.count == asked + 1 && model.isCurrent })
        #expect(rows(model) == ["[In your notes]", "a.md", "b.md", "[Still answering]", "new?"])
        model.end()
    }

    /// ↵ before the only vault that has the note: it opens when it comes, as an
    /// own note does, and only if nothing else was done meanwhile.
    @Test func returnWaitsForALinkedVault() async throws {
        let vaults = ToldVaults([ToldVaults.card("Main"), ToldVaults.card("Team", .anytype)])
        let model = finder(vaults) { $0 == "own" ? [finderHit("own.md")] : [] }
        let view = FinderView(model: model, actions: FinderActions(open: { _, _ in })), window = finderHost(view)
        var opened: [FinderItem.ID] = []
        view.onOpen = { item, _ in opened.append(item.id) }
        func ask(_ text: String) async {
            let count = vaults.questions.count
            model.type(text)
            #expect(await finderWait { vaults.questions.count == count + 1 && model.isCurrent })
        }
        func press(_ selector: Selector) { _ = view.handle(selector) }
        let enter = #selector(NSResponder.insertNewline(_:))
        model.begin(project: nil)
        await ask("a")
        press(enter)
        #expect(opened.isEmpty)
        vaults.say(ToldVaults.answer("main", []))
        vaults.say(ToldVaults.answer("team", [finderHit("t"), finderHit("u")]))
        #expect(await finderWait { opened == [.init(source: "team", path: "t")] })
        // Another key, and it is only shown.
        await ask("ab")
        press(enter)
        press(#selector(NSResponder.moveDown(_:)))
        vaults.say(ToldVaults.answer("main", [finderHit("m.md")]))
        #expect(await finderWait { rows(model).contains("main/m.md") })
        #expect(opened.count == 1)
        // Late is late: nobody still waits for a page to open by itself.
        await ask("abc")
        press(enter)
        vaults.say(ToldVaults.answer("main", []))
        vaults.say(.late("team"))
        #expect(await finderWait { model.message != nil })
        vaults.say(ToldVaults.answer("team", [finderHit("t")]))
        #expect(await finderWait { rows(model).contains("team/t") })
        #expect(opened.count == 1)
        // An own note doesn't wait for anybody.
        await ask("own")
        press(enter)
        #expect(opened.last == .init(source: nil, path: "own.md"))
        model.end()
        window.contentView = nil
    }

    @Test func whomItDidNotAskIsSaidInTheFoot() async throws {
        var paused = ToldVaults.card("Old")
        paused.isPaused = true
        let vaults = ToldVaults([ToldVaults.card("Main"), paused])
        let model = finder(vaults) { _ in [finderHit("a.md")] }
        let view = FinderView(model: model, actions: FinderActions(open: { _, _ in })), window = finderHost(view)
        model.begin(project: nil)
        view.reset()
        #expect(await finderWait { model.isCurrent })
        #expect(model.skipped == nil, "nothing was asked")
        model.type("x")
        #expect(await finderWait { vaults.questions.count == 1 && model.isCurrent })
        view.layoutSubtreeIfNeeded()
        #expect(view.keys.stringValue.hasPrefix("Didn’t ask Old.") && view.keys.stringValue.hasSuffix("↵ open"))
        vaults.say(.late("main"))
        #expect(await finderWait { model.isMissingSome })
        #expect(view.notice.textColor == ContextTheme.color(.warn))
        // The keys go first where there is little room.
        window.setContentSize(NSSize(width: 330, height: 400))
        view.layoutSubtreeIfNeeded()
        #expect(view.keys.stringValue.hasPrefix("↵ open"))
        model.setForMyAIs(true)
        #expect(await finderWait { model.isCurrent })
        #expect(model.skipped == nil && !model.isMissingSome)
        model.end()
        window.contentView = nil
    }

    /// Drawn: where the list was scrolled to, it stays, and so does the mark.
    @Test func theListDoesNotJump() async throws {
        let vaults = ToldVaults([ToldVaults.card("Main"), ToldVaults.card("Team", .anytype)])
        let model = finder(vaults) { _ in (0..<30).map { finderHit("\($0).md") } }
        let view = FinderView(model: model, actions: FinderActions(open: { _, _ in }))
        let window = finderHost(view)
        model.begin(text: "x", project: nil)
        #expect(await finderWait { model.isCurrent && vaults.questions.count == 1 })
        view.layoutSubtreeIfNeeded()
        model.mark(12)
        view.table.scroll(NSPoint(x: 0, y: 500))
        let place = view.table.visibleRect, marked = view.table.rect(ofRow: 12)
        #expect(place.minY > 0)
        vaults.say(ToldVaults.answer("team", [finderHit("t"), finderHit("u")]))
        #expect(await finderWait { rows(model).contains("team/u") })
        vaults.say(ToldVaults.answer("main", (0..<20).map { finderHit("m\($0).md", snippet: "the jump box") }))
        #expect(await finderWait { rows(model).contains("main/m19.md") })
        #expect(view.table.numberOfRows == model.rows.count)
        #expect(view.table.visibleRect.origin == place.origin && view.table.selectedRow == 12 && view.table.rect(ofRow: 12) == marked)
        #expect(view.tableView(view.table, heightOfRow: model.rows.count - 1) == 58, "with its line")
        #expect(!view.tableView(view.table, shouldSelectRow: 31), "a heading")
        model.end()
        window.contentView = nil
    }

    /// Letters, answers, delays, troubles, arrows and files that change, in any
    /// order. The rules are those a person would name.
    @Test(arguments: 1...40) func anyOrder(seed: UInt64) async throws {
        var chance = SplitMix(seed)
        let ids = ["main", "team", "old"]
        let vaults = ToldVaults([ToldVaults.card("Main"), ToldVaults.card("Team", .anytype), ToldVaults.card("Old")])
        var version = 0
        func base(_ text: String) -> [String] { (0..<(text.count * 7 + version) % 4).map { "\(text)-\($0)-\(version % 2).md" } }
        let model = finder(vaults) { text in base(text).map { finderHit($0) } }
        func isSettled() -> Bool { model.isCurrent && model.rows.compactMap(\.item).filter { $0.source == nil }.map(\.path) == base(text) }
        /// What was said to the question that is asked now.
        var said: [String: String] = [:]
        var text = "x"
        model.begin(text: text, project: nil)
        #expect(await finderWait { isSettled() && vaults.questions.count == 1 })
        /// Each vault is found in the list, waited for, or named; or it said
        /// that it has nothing.
        func fits(_ id: String) -> Bool {
            let card = vaults.cards.first { $0.id == id }, words = (model.notice ?? "") + (model.message ?? "")
            let isWaiting = model.rows.contains { if case .waiting(let other) = $0 { other.id == id } else { false } }
            let isFound = model.rows.contains { $0.item?.source?.id == id }, isNamed = words.contains(card?.name ?? "?")
            return switch said[id] {
            case nil: isWaiting && !isFound && !isNamed
            case "late", "failed": !isWaiting && !isFound && isNamed
            case "found": !isWaiting && isFound && !isNamed
            default: !isWaiting && !isFound && !isNamed
            }
        }
        func items() -> [String] { model.rows.compactMap { $0.item.map { ($0.source?.id ?? "") + "/" + $0.path } } }
        for step in 0..<30 {
            let note: Comment = "seed \(seed), step \(step)"
            let mark = model.markedItem?.id, place = model.marked, before = model.rows
            switch chance.below(10) {
            case 0, 1:
                text = chance.below(3) == 0 ? "x" : text + "y"
                let count = vaults.questions.count, isNew = text != model.text
                model.type(text)
                if isNew {
                    said = [:]
                    #expect(await finderWait { vaults.questions.count == count + 1 && isSettled() }, note)
                }
            case 2:
                model.move(chance.below(2) == 0 ? 1 : -1)
            case 3:
                version += 1
                model.refresh()
                #expect(await finderWait { isSettled() }, note)
                if let mark, model.rows.contains(where: { $0.item?.id == mark }) { #expect(model.markedItem?.id == mark, note) }
            case 4 where vaults.questions.count > 1:
                // To a question from before.
                vaults.say(ToldVaults.answer(ids[chance.below(3)], [finderHit("stale.md")]), to: chance.below(vaults.questions.count - 1))
                for _ in 0..<20 { await Task.yield() }
                #expect(model.rows == before && model.marked == place, note)
            default:
                let id = ids[chance.below(3)]
                guard said[id] == nil || said[id] == "late" else { continue }
                let what = chance.below(4)
                switch what {
                case 0 where said[id] == nil: said[id] = "late"; vaults.say(.late(id))
                case 1: said[id] = "failed"; vaults.say(.failed(id, "Trouble."))
                case 2: said[id] = "nothing"; vaults.say(ToldVaults.answer(id, []))
                default: said[id] = "found"; vaults.say(ToldVaults.answer(id, (0...chance.below(3)).map { finderHit("\(id)-\(text)-\($0).md") }))
                }
                #expect(await finderWait { fits(id) }, note)
                // What was there is where it was, and so is the mark.
                for (row, old) in before.enumerated() where old.item != nil { #expect(model.rows[row] == old, note) }
                if mark != nil { #expect(model.markedItem?.id == mark && model.marked == place, note) }
            }
            // Only answers to what is typed.
            #expect(items().allSatisfy { $0.contains(text + "-") }, note)
            #expect(Set(items()).count == items().count, note)
            #expect(ids.allSatisfy(fits), note)
            #expect((model.marked == nil) == items().isEmpty, note)
        }
        model.end()
    }

    private struct SplitMix {
        private var state: UInt64
        init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }
        mutating func below(_ count: Int) -> Int {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Int((z ^ (z >> 31)) % UInt64(count))
        }
    }
}

/// ⌘K in the app's own window, with a folder linked for real.
@MainActor
@Suite(.serialized) struct FinderLinkedWiringTests {
    @MainActor private final class Bench {
        let search: SearchDesk
        let main = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-main-\(UUID().uuidString)", isDirectory: true)
        let id: String

        init() throws {
            search = try SearchDesk("First\n")
            try FileManager.default.createDirectory(at: main.appendingPathComponent("Clients"), withIntermediateDirectories: true)
            let registry = try #require(search.controller.libraryRegistry)
            id = try registry.linkObsidian(folder: main).id
            try write("Clients/Larkspur Health.md", "---\nstage: signed\n---\nThe kingfisher contract is signed.\n")
        }

        func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: main.appendingPathComponent(path), options: .atomic) }

        func files(_ root: URL) throws -> [String: Data] {
            var out: [String: Data] = [:]
            for name in try FileManager.default.subpathsOfDirectory(atPath: root.path) where !name.hasPrefix(".context") {
                out[name] = (try? Data(contentsOf: root.appendingPathComponent(name))) ?? Data()
            }
            return out
        }

        func open(_ text: String) async throws -> FinderController {
            search.controller.toggleFinder()
            let finder = try #require(search.controller.finder)
            finder.panel.delegate = nil
            finder.view.field.stringValue = text
            finder.model.type(text)
            return finder
        }

        func close() {
            search.close()
            try? FileManager.default.removeItem(at: main)
        }
    }

    @Test func returnOpensItWhereItIs() async throws {
        let bench = try Bench()
        defer { bench.close() }
        await bench.search.start()
        let (main, base) = (try bench.files(bench.main), try bench.files(bench.search.desk.vault.root))
        let finder = try await bench.open("kingfisher")
        #expect(await finderWait { finder.model.markedItem != nil })
        let item = try #require(finder.model.markedItem)
        #expect(item.id == .init(source: bench.id, path: "Clients/Larkspur Health.md") && item.name == "Larkspur Health")
        #expect(await finderWait { finder.model.preview?.id == item.id })
        let preview = try #require(finder.model.preview)
        #expect(preview.detail.hasPrefix("\(bench.main.lastPathComponent), asked at ") && preview.detail.hasSuffix("·  changed today"))
        #expect(preview.properties == [.init(name: "Stage", value: "signed")])
        if case .note(let pieces) = preview.body { #expect(pieces.map(\.text).joined().contains("contract is signed")) } else { Issue.record("no text") }
        bench.search.press(finder)
        #expect(!finder.isOpen)
        let library = try #require(bench.search.controller.library.model)
        let ref = VaultNoteRef(vaultID: bench.id, noteID: "Clients/Larkspur Health.md")
        #expect(library.selection == .linked(ref))
        #expect(await finderWait { library.text.contains("kingfisher contract") })
        // Looked at and opened: not one byte changed, and nothing was copied.
        #expect(try bench.files(bench.main) == main)
        #expect(try bench.files(bench.search.desk.vault.root) == base)
        let state = FileManager.default.enumerator(at: bench.search.desk.vault.state, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        #expect(state.allSatisfy { (try? String(contentsOf: $0, encoding: .utf8))?.contains("kingfisher") != true })
    }

    @Test func aPauseCountsFromTheNextLetter() async throws {
        let bench = try Bench()
        defer { bench.close() }
        await bench.search.start()
        let finder = try await bench.open("kingfisher")
        #expect(await finderWait { finder.model.markedItem != nil })
        let registry = try #require(bench.search.controller.libraryRegistry)
        var vault = try #require(try registry.read().first)
        vault.isPaused = true
        try registry.put(vault, at: nil)
        finder.model.type("kingfisher ")
        #expect(await finderWait { finder.model.isCurrent && finder.model.message == "Nothing found." })
        vault.isPaused = nil
        (vault.tags, vault.onlyForTags) = (["#client"], true)
        try registry.put(vault, at: nil)
        finder.model.type("kingfisher")
        #expect(await finderWait { finder.model.isCurrent && finder.model.message == "Nothing found." })
        try bench.write("Clients/Tagged.md", "a kingfisher #client\n")
        finder.model.type("kingfisher #client")
        #expect(await finderWait { finder.model.markedItem?.path == "Clients/Tagged.md" })
        // The tag says whom to ask. A note there need not have it.
        #expect(finder.model.rows.contains { $0.item?.path == "Clients/Larkspur Health.md" })
        #expect(finder.model.skipped == nil)
        finder.model.type("kingfisher")
        #expect(finder.model.skipped == "Didn’t ask \(bench.main.lastPathComponent).")
    }

    /// A server that is gone holds up a thread, not an answer: the disk doesn't
    /// come back from the first question about the folder.
    @Test func aDriveThatHangsHoldsUpNobodyElse() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-hang-\(UUID().uuidString)", isDirectory: true)
        let drive = DispatchSemaphore(value: 0), isLate = OSAllocatedUnfairLock(initialState: false)
        defer {
            for _ in 0..<20 { drive.signal() }
            try? FileManager.default.removeItem(at: folder)
        }
        for name in ["Gone", "Here"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
            try Data("a heron".utf8).write(to: folder.appendingPathComponent("\(name)/bird.md"))
        }
        let registry = LinkedVaultRegistry(fileURL: folder.appendingPathComponent("vaults.json"))
        try registry.save(["Gone", "Here"].map { LinkedVault(id: $0, kind: .obsidian, name: $0, path: folder.appendingPathComponent($0).path) })
        let base = BaseVault(root: folder.appendingPathComponent("Context"), hiddenList: .onlyPrivate)
        let sources = LinkedSources(
            registry: { registry }, base: { base },
            asker: SourceAsker(wait: { _ in while !isLate.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(2)) } }),
            resolve: { url in
                if url.lastPathComponent == "Gone" { drive.wait() }
                return url.path
            }, connect: { Connectors.make($0, secrets: MemorySecretStore()) })
        var heard: [String] = []
        let asking = Task {
            // Again and again, as when somebody types.
            for _ in 0..<3 { _ = await sources.ask("her") }
            for await event in await sources.ask("heron").events {
                switch event {
                case .answered(let id, let answer, _): heard.append("\(id) \(answer.hits.count)")
                case .late(let id): heard.append("\(id) late")
                case .failed(let id, _): heard.append("\(id) failed")
                }
            }
        }
        #expect(await finderWait { heard == ["Here 1"] })
        isLate.withLock { $0 = true }
        #expect(await finderWait { heard == ["Here 1", "Gone late"] })
        // The server is back, and so is its answer.
        for _ in 0..<20 { drive.signal() }
        #expect(await finderWait { heard == ["Here 1", "Gone late", "Gone 1"] })
        await asking.value
    }

    /// What a note says of itself, and not what is there for a program.
    @Test func theTableOfANoteIsForAPerson() {
        let note = MarkdownDocument(parsing: """
            ---
            title: Larkspur Health
            stage: Contract signed
            came_from: "October webinar"
            owner:
              - Dana Cho
              - Sam
            tags: [client]
            linked: bafyreigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi
            cssclasses: wide
            empty:
            ---
            Text
            """)
        #expect(FinderPreview.properties(of: note).map { "\($0.name): \($0.value)" } == ["Stage: Contract signed", "Came from: October webinar", "Owner: Dana Cho, Sam"])
        #expect(FinderPreview.properties(of: note, most: 1).count == 1 && FinderPreview.properties(of: MarkdownDocument(parsing: "stage: x")).isEmpty)
        #expect(FinderType.table(of: []).length == 0)
        #expect(FinderType.table(of: [.init(name: "Stage", value: "Signed")]).string == "Stage\nSigned\n\n")
    }

    @Test func aDriveThatIsGoneIsSaidToBeGone() async throws {
        let bench = try Bench()
        defer { bench.close() }
        await bench.search.start()
        try FileManager.default.removeItem(at: bench.main)
        let finder = try await bench.open("kingfisher")
        #expect(await finderWait { finder.model.message?.contains("Its folder isn't there.") == true })
        #expect(finder.model.message?.hasPrefix("Nothing found.\nNo answer from \(bench.main.lastPathComponent).") == true)
        #expect(finder.model.message?.contains("/") == false)
    }
}
