import ContextDomain
import ContextIndex
import ContextVault
import Foundation

/// One thing the finder found, ready to be shown.
struct FinderItem: Equatable, Sendable {
    /// Relative to the base vault, which is how every action names it.
    let path: String
    let kind: DocumentKind
    /// A note's title. Other files go by their name.
    let name: String
    /// "9:40 AM", "Yesterday", "Tuesday", "Mar 4"
    let day: String
    let spokenDay: String
    let snippet: String
    /// The found words in `snippet`.
    let found: [NSRange]
    let isPrivate: Bool
    let modified: Date
    let size: Int64
    /// What the file is for the person's AIs, if anything.
    let aiKind: AIFileKind?
    /// The linked vault it is in. Nil in the base vault.
    var source: Source? = nil

    struct Source: Equatable, Sendable {
        let id: String
        let name: String
        let kind: VaultKind?
        let askedAt: Date
    }

    /// Two vaults can have a file at the same path.
    struct ID: Hashable, Sendable {
        let source: String?
        let path: String
    }

    var id: ID { ID(source: source?.id, path: path) }

    var kindName: String {
        if let aiKind {
            return switch aiKind {
            case .skill: "Skill"
            case .prompt: "Prompt"
            case .voice: "Voice"
            case .pack: "Pack"
            case .rules: "Rules"
            }
        }
        return switch kind {
        case .note: "Note"
        case .text: "Text"
        case .code: "Code"
        case .image: "Image"
        case .pdf: "PDF"
        case .word: "Word file"
        case .table: "Table"
        case .board: "Board"
        case .other: "File"
        }
    }

    /// What VoiceOver reads.
    var spoken: String {
        [name, kindName + (isPrivate ? ", private" : ""), spokenDay, snippet].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

enum FinderRow: Equatable, Sendable {
    /// A day, or where what is under it was found.
    case day(String)
    case item(FinderItem)
    /// A linked vault that hasn't answered yet.
    case waiting(SourceCard)

    var item: FinderItem? {
        if case .item(let item) = self { item } else { nil }
    }
}

/// What the finder shows and what the keys do to it. Knows no window, disk or
/// index: those come in as closures.
@MainActor
final class FinderModel {
    typealias Search = @MainActor (_ text: String, _ project: String?, _ forMyAIs: Bool) async throws -> (answer: PersonAnswer, notice: String?)
    typealias Load = @MainActor (_ item: FinderItem, _ terms: [String]) async -> FinderPreview
    /// In how many other apps each of these skills is, by name.
    typealias Apps = @MainActor (_ skills: [String]) async -> [String: Int]
    /// `more`: something came in under the list, or left there. Nothing above moved.
    enum Change { case list, more, selection, preview }

    /// The linked vaults. `known` are those that would be asked, as far as
    /// Context knows without looking. `ask` looks again.
    struct Linked {
        var known: @MainActor (_ text: String) -> [SourceCard]
        var ask: @MainActor (_ text: String) async -> (asked: [SourceCard], events: AsyncStream<SourceAsker.Event>)
        /// They are asked when no letter was typed for this long.
        var rest: @MainActor () async throws -> Void = { try await Task.sleep(for: .milliseconds(180)) }
        /// Those that are left out of this question: paused, or not one of
        /// their tags in it.
        var skipped: @MainActor (_ text: String) -> [SourceCard] = { _ in [] }
    }

    static let ownNotes = "In your notes", justAsked = "Asked just now", stillAnswering = "Still answering"

    private(set) var text = ""
    /// The project it searches in, or nil for everything.
    private(set) var project: String?
    /// Only files that are for the person's AIs, when on.
    private(set) var forMyAIs = false
    private(set) var rows: [FinderRow] = []
    /// What `rows` answers. Behind `text` only while an answer is on its way.
    private(set) var shown: (text: String, project: String?, forMyAIs: Bool)?
    /// The marked row.
    private(set) var marked: Int?
    /// Instead of an empty list.
    private(set) var message: String?
    /// Why only notes are searched, and which linked vault didn't answer.
    var notice: String? {
        // In place of a list all of this is said already.
        let all = [message == nil ? ownTrouble : nil, message == nil ? silence : nil, baseNotice].compactMap { $0 }
        return all.isEmpty ? nil : all.joined(separator: " ")
    }
    /// What is found may not be all: a linked vault is silent.
    var isMissingSome: Bool { warning == nil && message == nil && silence != nil }
    /// "Didn't ask Team notes." Few words, because it is so for many searches.
    var skipped: String? {
        guard isForEverything, let all = linked?.skipped(text), !all.isEmpty else { return nil }
        return all.count > 2 ? "Didn’t ask \(all.count) vaults." : "Didn’t ask \(all.map(\.name).joined(separator: " and "))."
    }
    /// Why the last key did nothing. Gone at the next one.
    private(set) var warning: String?
    private(set) var preview: FinderPreview?
    var onChange: (Change) -> Void = { _ in }
    /// The answer that ↵ was waiting for.
    var onReady: (_ first: FinderItem, _ beside: Bool) -> Void = { _, _ in }

    private let search: Search
    private let load: Load
    private let apps: Apps
    private let linked: Linked?
    /// What was found in the base vault.
    private var own: [FinderRow] = []
    private var ownMessage: String?
    private var baseNotice: String?
    /// The base vault itself couldn't be searched.
    private var ownTrouble: String?
    private var hasSections = false
    /// What the linked vaults say to the question in the field.
    private var answers = Answers()
    private var question = 0
    private var asking: Task<Void, Never>?
    private var number = 0
    private var searching: Task<Void, Never>?
    private var previewing: Task<Void, Never>?
    private var previewKey: PreviewKey?
    private var terms: [String] = []
    /// The person moved the mark since the last letter, so it stays there.
    private var isChosen = false
    /// The last list by day, to open with.
    private var home: (project: String?, forMyAIs: Bool, rows: [FinderRow])?
    /// In the trash already, but maybe still in the index.
    private var trashed: Set<String> = []
    /// ↵ came before the answer. True for ⌥↵.
    private var pressed: Bool?
    private var undoTrash: (path: String, undo: () -> Void)?

    private struct PreviewKey: Equatable {
        let id: FinderItem.ID
        let modified: Date
        let terms: [String]
    }

    private struct Answers {
        var waiting: [SourceCard] = []
        /// In the order they came, so that a later one never pushes in above.
        var found: [(source: String, items: [FinderItem])] = []
        /// Those that gave no answer, or not the whole one, and why.
        var silent: [(card: SourceCard, why: Why)] = []

        enum Why { case late, trouble(String), unread(Int) }

        var isEmpty: Bool { waiting.isEmpty && found.isEmpty && silent.isEmpty }
    }

    init(search: @escaping Search, load: @escaping Load, apps: @escaping Apps = { _ in [:] }, linked: Linked? = nil) {
        self.search = search
        self.load = load
        self.apps = apps
        self.linked = linked
    }

    /// `rows` answer what is in the field now.
    var isCurrent: Bool { shown.map { $0.text == text && $0.project == project && $0.forMyAIs == forMyAIs } ?? false }

    var markedItem: FinderItem? { marked.flatMap { rows[$0].item } }

    // MARK: - Searching

    /// The finder opens, at once with the list it had last time, if that fits.
    func begin(text: String = "", project: String?, forMyAIs: Bool = false) {
        (self.text, self.project, self.forMyAIs) = (text, project, forMyAIs)
        (trashed, undoTrash, isChosen, pressed, warning) = ([], nil, false, nil, nil)
        if text.isEmpty, let home, home.project == project, home.forMyAIs == forMyAIs {
            (shown, terms) = ((text, project, forMyAIs), [])
            (own, ownMessage, ownTrouble, hasSections) = (home.rows, nil, nil, false)
            set(home.rows, message: nil, marked: Self.nearest(0, in: home.rows))
        } else {
            shown = nil
            clear()
        }
        baseNotice = nil
        askLinked()
        ask()
    }

    /// The finder closes. No text of a note is kept.
    func end() {
        number += 1
        pressed = nil
        searching?.cancel()
        dropLinked()
        (shown, terms) = (nil, [])
        clear()
    }

    private func clear() {
        (own, ownMessage, ownTrouble) = ([], nil, nil)
        set([], message: nil)
    }

    /// Another vault: nothing of the old one is shown again.
    func forget() { home = nil }

    /// Nothing is marked yet, but a linked vault may still bring something.
    var isStillComing: Bool { isCurrent && marked == nil && !answers.waiting.isEmpty }

    /// Opens the first result once the answer to what is in the field is here.
    func openWhenReady(beside: Bool) { pressed = beside }

    /// Any other key or click.
    func dropPress() { pressed = nil }

    func warn(_ text: String) {
        warning = text
        onChange(.list)
        refresh()
    }

    func type(_ text: String) {
        guard text != self.text else { return }
        self.text = text
        (isChosen, undoTrash, pressed, warning) = (false, nil, nil, nil)
        askLinked()
        ask()
    }

    /// From the project to everything.
    func widen() {
        guard project != nil else { return }
        project = nil
        (isChosen, pressed, warning) = (false, nil, nil)
        askLinked()
        ask()
    }

    /// Only files that are for the person's AIs, or everything again. The
    /// typed words stay; a ↵ waiting for the old answer opens nothing.
    /// An undo for the trash survives, as it does when a project widens.
    func setForMyAIs(_ on: Bool) {
        guard on != forMyAIs else { return }
        forMyAIs = on
        (isChosen, pressed, warning) = (false, nil, nil)
        askLinked()
        ask()
    }

    /// The files of the base vault changed. The mark stays on its item, and
    /// what the linked vaults said stays too.
    func refresh() { ask() }

    /// Asks at once: an answer takes a few milliseconds, and the question
    /// before is stopped. An answer that comes too late is dropped.
    private func ask() {
        searching?.cancel()
        number += 1
        let (current, text, project, forMyAIs) = (number, text, project, forMyAIs)
        searching = Task { [search, apps] in
            do {
                let found = try await search(text, project, forMyAIs)
                let skills = forMyAIs ? found.answer.hits.compactMap { SkillFeature.folder(of: $0.path) } : []
                let rows = await Self.rows(for: found.answer, forMyAIs: forMyAIs, apps: skills.isEmpty ? [:] : apps(skills))
                guard current == number else { return }
                terms = found.answer.terms
                baseNotice = found.notice
                show(rows, unknown: found.answer.unknownFilter, for: text, project, forMyAIs)
            } catch is CancellationError {
                return
            } catch {
                guard current == number else { return }
                (baseNotice, pressed) = (nil, nil)
                shown = (text, project, forMyAIs)
                (own, hasSections, terms) = ([], false, [])
                ownMessage = (error as? IndexError)?.message ?? "Context couldn't search. Try again."
                ownTrouble = ownMessage
                let all = joined()
                set(all.rows, message: all.message, marked: Self.nearest(0, in: all.rows))
            }
        }
    }

    private func show(_ all: [FinderRow], unknown: String?, for text: String, _ project: String?, _ forMyAIs: Bool) {
        let isSame = shown.map { $0.text == text && $0.project == project && $0.forMyAIs == forMyAIs } ?? false
        // A heading that came with a refresh would push down the marked row.
        let keepsHeading = isSame && own.contains { $0.item != nil }
        let (old, oldRow) = (markedItem?.id, marked)
        shown = (text, project, forMyAIs)
        own = trashed.isEmpty ? all : Self.without(trashed, all)
        if text.isEmpty { home = (project, forMyAIs, own) }
        (ownMessage, ownTrouble) = (nil, nil)
        if own.isEmpty {
            ownMessage = unknown.map { "Nothing has \($0)." }
                ?? (forMyAIs ? (text.isEmpty ? "No skills, prompts, voices, packs or rules yet." : "Nothing found for your AIs.") : nil)
                ?? project.map { "Nothing in \($0)." }
                ?? (text.isEmpty ? "Nothing here yet." : "Nothing found.")
        }
        if !keepsHeading { hasSections = !answers.isEmpty || !asked(text).isEmpty }
        let (rows, message) = joined()
        var row = rows.firstIndex { $0.item != nil }
        if pressed == nil, isSame || isChosen, let old {
            if let same = rows.firstIndex(where: { $0.item?.id == old }) {
                row = same
            } else if isSame, let oldRow {
                row = Self.nearest(oldRow, in: rows)
            }
        }
        set(rows, message: message, marked: row)
        openIfPressed()
    }

    /// ↵ waits for as long as something may still come, and no longer: not for
    /// a vault that is late.
    private func openIfPressed() {
        guard let beside = pressed else { return }
        if let first = markedItem {
            pressed = nil
            onReady(first, beside)
        } else if !isStillComing { pressed = nil }
    }

    // MARK: - Linked vaults

    /// Only words are looked for elsewhere, and a project and the files for
    /// the AIs are the base vault's own.
    private var isForEverything: Bool { !text.allSatisfy(\.isWhitespace) && project == nil && !forMyAIs }
    private func asked(_ text: String) -> [SourceCard] { isForEverything ? linked?.known(text) ?? [] : [] }

    private func dropLinked() {
        question += 1
        asking?.cancel()
        (asking, answers) = (nil, Answers())
    }

    /// A new question: what is still on its way to the last one is dropped.
    private func askLinked() {
        dropLinked()
        guard let linked, isForEverything else { return }
        answers.waiting = linked.known(text)
        let (current, text) = (question, text)
        asking = Task { [weak self] in
            guard (try? await linked.rest()) != nil, self?.question == current else { return }
            // Your own notes first, on a busy Mac too.
            await self?.searching?.value
            guard self?.question == current else { return }
            let (asked, events) = await linked.ask(text)
            guard let self, question == current else { return }
            if answers.waiting != asked {
                answers.waiting = asked
                showMore()
            }
            for await event in events {
                guard question == current, let card = asked.first(where: { $0.id == event.source }) else { break }
                await hear(event, from: card, current)
            }
        }
    }

    private func hear(_ event: SourceAsker.Event, from card: SourceCard, _ current: Int) async {
        var items: [FinderItem] = []
        if case .answered(_, let answer, _) = event { items = await Self.items(for: answer, from: card) }
        guard question == current else { return }
        answers.waiting.removeAll { $0.id == card.id }
        // It was late, and here it is after all.
        answers.silent.removeAll { $0.card.id == card.id }
        switch event {
        case .answered(_, let answer, _):
            if !items.isEmpty { answers.found.append((card.id, items)) }
            if answer.unread > 0 { answers.silent.append((card, .unread(answer.unread))) }
        case .failed(_, let why): answers.silent.append((card, .trouble(why)))
        case .late: answers.silent.append((card, .late))
        }
        showMore()
    }

    /// Under the list, which stays as it is. While the base vault itself is
    /// still looking, this waits for it.
    private func showMore() {
        guard isCurrent else { return }
        let old = markedItem?.id, all = joined()
        let row = old.flatMap { id in all.rows.firstIndex { $0.item?.id == id } } ?? Self.nearest(0, in: all.rows)
        (rows, message, marked) = (all.rows, all.message, row)
        onChange(.more)
        updatePreview()
        openIfPressed()
    }

    /// The whole list, and what is said in place of an empty one.
    private func joined() -> (rows: [FinderRow], message: String?) {
        var rows: [FinderRow] = []
        // A list by day has its own headings.
        if hasSections, own.first?.item != nil { rows.append(.day(Self.ownNotes)) }
        rows += own
        if !answers.found.isEmpty { rows += [.day(Self.justAsked)] + answers.found.flatMap(\.items).map(FinderRow.item) }
        if !answers.waiting.isEmpty { rows += [.day(Self.stillAnswering)] + answers.waiting.map(FinderRow.waiting) }
        guard rows.isEmpty, let ownMessage else { return (rows, nil) }
        // Nobody can say that there is nothing where nobody looked.
        return (rows, silence.map { ownMessage + "\n" + $0 } ?? ownMessage)
    }

    /// Which linked vaults are missing from the list, in one line.
    private var silence: String? {
        let silent = answers.silent
        guard let first = silent.first else { return nil }
        let names = silent.map(\.card.name).formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        if silent.count > 1 {
            if silent.allSatisfy({ if case .late = $0.why { true } else { false } }) { return "No answer from \(names) yet." }
            let isPart = silent.contains { if case .unread = $0.why { true } else { false } }
            return isPart ? "No answer, or not all of it, from \(names)." : "No answer from \(names)."
        }
        return switch first.why {
        case .late: "No answer from \(names) yet."
        case .trouble(let why): "No answer from \(names). \(why)"
        case .unread(let count): count == 1 ? "\(names): one note or folder couldn’t be read." : "\(names): \(count) notes or folders couldn’t be read."
        }
    }

    private func set(_ rows: [FinderRow], message: String?, marked: Int? = nil) {
        (self.rows, self.message, self.marked) = (rows, message, marked)
        onChange(.list)
        updatePreview()
    }

    // MARK: - The mark

    func move(_ step: Int) {
        guard let marked else { return }
        var row = marked + step
        while rows.indices.contains(row), rows[row].item == nil { row += step }
        mark(row)
    }

    func moveToEnd(_ last: Bool) {
        if let row = last ? rows.lastIndex(where: { $0.item != nil }) : rows.firstIndex(where: { $0.item != nil }) { mark(row) }
    }

    func mark(_ row: Int) {
        guard rows.indices.contains(row), rows[row].item != nil else { return }
        isChosen = true
        if warning != nil {
            warning = nil
            onChange(.list)
        }
        guard row != marked else { return }
        marked = row
        onChange(.selection)
        updatePreview()
    }

    private static func nearest(_ row: Int, in rows: [FinderRow]) -> Int? {
        rows.indices.first { $0 >= row && rows[$0].item != nil } ?? rows.lastIndex { $0.item != nil }
    }

    // MARK: - Trash

    /// Takes the row away at once; the index follows.
    func didTrash(_ item: FinderItem, undo: @escaping () -> Void) {
        trashed.insert(item.path)
        undoTrash = (item.path, undo)
        (isChosen, warning) = (true, nil)
        own = Self.without([item.path], own)
        ownMessage = own.isEmpty ? "Nothing left here." : nil
        let (rows, message) = joined()
        let row = marked.flatMap { Self.nearest(min($0, rows.count - 1), in: rows) }
        set(rows, message: message, marked: row)
    }

    var canUndoTrash: Bool { undoTrash != nil }

    func undoLastTrash() {
        guard let last = undoTrash else { return }
        undoTrash = nil
        last.undo()
        trashed.remove(last.path)
        ask()
    }

    private static func without(_ paths: Set<String>, _ rows: [FinderRow]) -> [FinderRow] {
        var out: [FinderRow] = []
        for row in rows {
            if let item = row.item {
                if !paths.contains(item.path) { out.append(row) }
            } else {
                // A day with nothing left in it goes too.
                if let last = out.last, last.item == nil { out.removeLast() }
                out.append(row)
            }
        }
        if let last = out.last, last.item == nil { out.removeLast() }
        return out
    }

    // MARK: - Preview

    /// After the mark has rested a moment, so running down the list with an
    /// arrow key reads no files. The old preview stays until the new is there.
    private func updatePreview() {
        let key = markedItem.map { PreviewKey(id: $0.id, modified: $0.modified, terms: terms) }
        guard key != previewKey else { return }
        previewKey = key
        previewing?.cancel()
        guard let item = markedItem, let key else {
            preview = nil
            onChange(.preview)
            return
        }
        previewing = Task { [load] in
            guard (try? await Task.sleep(for: .milliseconds(40))) != nil else { return }
            let loaded = await load(item, key.terms)
            guard previewKey == key else { return }
            preview = loaded
            onChange(.preview)
        }
    }

    // MARK: - Rows

    /// Off the main thread: dates in words are slow to make.
    nonisolated static func rows(for answer: PersonAnswer, forMyAIs: Bool = false, apps: [String: Int] = [:], calendar: Calendar = .current, now: Date = Date()) async -> [FinderRow] {
        let days = DayNames(calendar: calendar, now: now)
        // Without words it is a list by day; with them, the best comes first.
        guard answer.terms.isEmpty else { return answer.hits.map { .item(item($0, days, isUnderDay: false, forMyAIs, apps, answer.twins)) } }
        let hits = Dictionary(answer.hits.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        return RecentSection.byDay(answer.hits.map(\.item), date: \.lastTouched, calendar: calendar, now: now).flatMap { section in
            [.day(section.name)] + section.items.map { .item(item(hits[$0.path] ?? SearchHit(item: $0), days, isUnderDay: true, forMyAIs, apps, answer.twins)) }
        }
    }

    /// The rows of a linked vault: the best first, and each says where it is.
    nonisolated static func items(for answer: SourceAnswer, from card: SourceCard, calendar: Calendar = .current, now: Date = Date()) async -> [FinderItem] {
        let days = DayNames(calendar: calendar, now: now), start = card.name + ": "
        return answer.hits.map { hit in
            let item = item(hit, days, isUnderDay: false, false, [:])
            let isDated = hit.item.modified > .distantPast, at = (start as NSString).length
            return FinderItem(
                path: item.path, kind: item.kind, name: item.name, day: isDated ? item.day : "", spokenDay: isDated ? item.spokenDay : "",
                snippet: item.snippet.isEmpty ? card.name : start + item.snippet,
                found: item.found.map { NSRange(location: $0.location + at, length: $0.length) },
                isPrivate: item.isPrivate, modified: item.modified, size: item.size, aiKind: nil,
                source: .init(id: card.id, name: card.name, kind: card.kind, askedAt: now))
        }
    }

    private nonisolated static func item(_ hit: SearchHit, _ days: DayNames, isUnderDay: Bool, _ forMyAIs: Bool, _ apps: [String: Int], _ twins: Set<String> = []) -> FinderItem {
        let kind = DocumentKind(rawValue: hit.item.kind) ?? .other
        let (short, spoken) = days.name(of: hit.item.lastTouched, isUnderDay: isUnderDay)
        var snippet = hit.snippet, matches = hit.matches
        // Among the things for the AIs, what brings a skill along says more
        // than its words do.
        if forMyAIs, !hit.comesWith.isEmpty {
            (snippet, matches) = ("comes with " + hit.comesWith.joined(separator: ", "), [])
            if let count = SkillFeature.folder(of: hit.path).flatMap({ apps[$0] }), count > 0 { snippet += ", in \(count) app\(count == 1 ? "" : "s")" }
        }
        let found = matches.map { match in
            let lower = snippet.index(snippet.startIndex, offsetBy: match.location)
            return NSRange(lower..<snippet.index(lower, offsetBy: match.length), in: snippet)
        }
        let isNote = kind == .note
        return FinderItem(
            path: hit.path, kind: kind,
            name: isNote ? (hit.title.isEmpty ? "Untitled" : hit.title) : Self.name(ofFile: hit.path, kind, hasTwin: twins.contains(hit.path)),
            day: short, spokenDay: spoken, snippet: snippet, found: found,
            // Every file of an unknown kind is kept from an AI. Nobody chose that.
            isPrivate: hit.item.isHiddenFromAI && kind != .other,
            modified: hit.item.modified, size: hit.item.size, aiKind: hit.aiKind)
    }

    /// With its ending, but for a whiteboard: the sign beside it says that.
    /// One of two that would show the same keeps it.
    private nonisolated static func name(ofFile path: String, _ kind: DocumentKind, hasTwin: Bool) -> String {
        let name = (path as NSString).lastPathComponent
        return kind == .board && !hasTwin ? FileNames.shown(name) : name
    }
}

struct DayNames {
    private let calendar: Calendar
    private let today: Date
    private let formats: [String: DateFormatter]

    init(calendar: Calendar, now: Date) {
        self.calendar = calendar
        today = calendar.startOfDay(for: now)
        formats = Dictionary(uniqueKeysWithValues: ["jmm", "EEEE", "MMMd", "yMMMd"].map { template in
            let format = DateFormatter()
            format.calendar = calendar
            format.timeZone = calendar.timeZone
            format.setLocalizedDateFormatFromTemplate(template)
            return (template, format)
        })
    }

    /// "Today", "Yesterday", "Tuesday", "Mar 4": no time.
    func word(of date: Date) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day ?? 0
        return days <= 0 ? "Today" : name(of: date, isUnderDay: false).shown
    }

    /// Under "Today" and "Yesterday" the time is enough to see, not to hear.
    func name(of date: Date, isUnderDay: Bool) -> (shown: String, spoken: String) {
        func text(_ template: String) -> String { formats[template]?.string(from: date) ?? "" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day ?? 0
        let time = text("jmm")
        if days <= 0 { return (time, "Today \(time)") }
        if days == 1 { return (isUnderDay ? time : "Yesterday", "Yesterday \(time)") }
        let day = days < 7 ? text("EEEE") : calendar.isDate(date, equalTo: today, toGranularity: .year) ? text("MMMd") : text("yMMMd")
        return (day, day)
    }
}
