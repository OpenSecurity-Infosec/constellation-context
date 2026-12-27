import ContextDomain
import ContextIndex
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
    case day(String)
    case item(FinderItem)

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
    enum Change { case list, selection, preview }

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
    /// Why only notes are searched.
    private(set) var notice: String?
    /// Why the last key did nothing. Gone at the next one.
    private(set) var warning: String?
    private(set) var preview: FinderPreview?
    var onChange: (Change) -> Void = { _ in }
    /// The answer that ↵ was waiting for.
    var onReady: (_ first: FinderItem, _ beside: Bool) -> Void = { _, _ in }

    private let search: Search
    private let load: Load
    private let apps: Apps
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
        let path: String
        let modified: Date
        let terms: [String]
    }

    init(search: @escaping Search, load: @escaping Load, apps: @escaping Apps = { _ in [:] }) {
        self.search = search
        self.load = load
        self.apps = apps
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
            set(home.rows, message: nil, marked: Self.nearest(0, in: home.rows))
        } else {
            shown = nil
            set([], message: nil)
        }
        ask()
    }

    /// The finder closes. No text of a note is kept.
    func end() {
        number += 1
        pressed = nil
        searching?.cancel()
        (shown, terms) = (nil, [])
        set([], message: nil)
    }

    /// Another vault: nothing of the old one is shown again.
    func forget() { home = nil }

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
        ask()
    }

    /// From the project to everything.
    func widen() {
        guard project != nil else { return }
        project = nil
        (isChosen, pressed, warning) = (false, nil, nil)
        ask()
    }

    /// Only files that are for the person's AIs, or everything again. The
    /// typed words stay; a ↵ waiting for the old answer opens nothing.
    /// An undo for the trash survives, as it does when a project widens.
    func setForMyAIs(_ on: Bool) {
        guard on != forMyAIs else { return }
        forMyAIs = on
        (isChosen, pressed, warning) = (false, nil, nil)
        ask()
    }

    /// The files changed. The mark stays on its item.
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
                notice = found.notice
                show(rows, unknown: found.answer.unknownFilter, for: text, project, forMyAIs)
            } catch is CancellationError {
                return
            } catch {
                guard current == number else { return }
                (notice, pressed) = (nil, nil)
                shown = (text, project, forMyAIs)
                set([], message: (error as? IndexError)?.message ?? "Context couldn't search. Try again.")
            }
        }
    }

    private func show(_ all: [FinderRow], unknown: String?, for text: String, _ project: String?, _ forMyAIs: Bool) {
        let isSame = shown.map { $0.text == text && $0.project == project && $0.forMyAIs == forMyAIs } ?? false
        let (oldPath, oldRow) = (markedItem?.path, marked)
        shown = (text, project, forMyAIs)
        let rows = trashed.isEmpty ? all : Self.without(trashed, all)
        if text.isEmpty { home = (project, forMyAIs, rows) }
        var message: String?
        if rows.isEmpty {
            message = unknown.map { "Nothing has \($0)." }
                ?? (forMyAIs ? (text.isEmpty ? "No skills, prompts, voices, packs or rules yet." : "Nothing found for your AIs.") : nil)
                ?? project.map { "Nothing in \($0)." }
                ?? (text.isEmpty ? "Nothing here yet." : "Nothing found.")
        }
        var row = rows.firstIndex { $0.item != nil }
        if pressed == nil, isSame || isChosen, let oldPath {
            if let same = rows.firstIndex(where: { $0.item?.path == oldPath }) {
                row = same
            } else if isSame, let oldRow {
                row = Self.nearest(oldRow, in: rows)
            }
        }
        set(rows, message: message, marked: row)
        if let beside = pressed {
            pressed = nil
            if let first = markedItem { onReady(first, beside) }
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
        let rows = Self.without([item.path], rows)
        let row = marked.flatMap { Self.nearest(min($0, rows.count - 1), in: rows) }
        set(rows, message: rows.isEmpty ? "Nothing left here." : nil, marked: row)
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
        let key = markedItem.map { PreviewKey(path: $0.path, modified: $0.modified, terms: terms) }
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
        guard answer.terms.isEmpty else { return answer.hits.map { .item(item($0, days, isUnderDay: false, forMyAIs, apps)) } }
        let hits = Dictionary(answer.hits.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        return RecentSection.byDay(answer.hits.map(\.item), date: \.lastTouched, calendar: calendar, now: now).flatMap { section in
            [.day(section.name)] + section.items.map { .item(item(hits[$0.path] ?? SearchHit(item: $0), days, isUnderDay: true, forMyAIs, apps)) }
        }
    }

    private nonisolated static func item(_ hit: SearchHit, _ days: DayNames, isUnderDay: Bool, _ forMyAIs: Bool, _ apps: [String: Int]) -> FinderItem {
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
            name: isNote ? (hit.title.isEmpty ? "Untitled" : hit.title) : Self.name(ofFile: hit.path, kind),
            day: short, spokenDay: spoken, snippet: snippet, found: found,
            // Every file of an unknown kind is kept from an AI. Nobody chose that.
            isPrivate: hit.item.isHiddenFromAI && kind != .other,
            modified: hit.item.modified, size: hit.item.size, aiKind: hit.aiKind)
    }

    /// With its ending, but for a whiteboard: the sign beside it says that.
    private nonisolated static func name(ofFile path: String, _ kind: DocumentKind) -> String {
        let name = (path as NSString).lastPathComponent
        guard kind == .board, let ending = [".excalidraw.md", ".excalidraw"].first(where: { name.lowercased().hasSuffix($0) }), name.count > ending.count else { return name }
        return String(name.dropLast(ending.count))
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
