import ContextAI
import ContextDomain
import ContextStore
import ContextVault
import Foundation

/// What a lens has to know about the whole page, worked out off the main
/// thread for one version of its text. The lens itself only ever looks at the
/// few lines under it.
struct LensGround: Sendable {
    /// Why there is no record of changes to show.
    enum History: Equatable, Sendable {
        case read
        /// Hidden from AIs: then their words stay out of every screen.
        case hidden
        /// Not a note of the vault, or not saved yet.
        case unknown
    }

    let page: LensPage
    /// Words that are names somewhere on the page.
    var known: Set<String> = []
    /// The passages with a password or key in them.
    var secrets: Set<Int> = []
    var history = History.unknown
    var changes: [PassageChange] = []
    var sources: PageSources?
    /// The names of the files of the vault, lower case. Nil when unknown.
    var files: Set<String>?
    /// Everything but the lines themselves is there.
    var isFull = false

    /// Only the lines. Quick, for a page of a usual length.
    init(text: String, titlesFirstLine: Bool) { page = LensPage.read(text, titlesFirstLine: titlesFirstLine) }

    /// All of it. Reads the records of the AIs and the names in the vault.
    static func full(_ text: String, titlesFirstLine: Bool, file: URL?, workspace: Workspace?) -> LensGround {
        var ground = LensGround(text: text, titlesFirstLine: titlesFirstLine)
        ground.known = LensGuard.names(ofPage: text)
        let ns = text as NSString, utf8 = text.utf8
        // Looked at whole: the word that gives a password away may stand in
        // another line.
        for spot in BlackOut.cover(text).spots {
            let start = utf8.index(utf8.startIndex, offsetBy: spot.source.lowerBound), end = utf8.index(start, offsetBy: spot.source.count)
            let range = NSRange(start..<end, in: text)
            var at = range.location
            repeat {
                if let index = ground.page.index(at: at) { ground.secrets.insert(index) }
                at = NSMaxRange(ns.lineRange(for: NSRange(location: min(at, ns.length), length: 0)))
            } while at < NSMaxRange(range)
        }
        ground.sources = PageSources(page: text)
        if let workspace {
            if text.contains("[[") { ground.files = AIHistoryReader.linkNames(in: workspace.vault.root) }
            if let path = workspace.turnPath(of: file) {
                switch workspace.noteSight(path) {
                case .open:
                    ground.history = .read
                    ground.changes = Workspace.passageChanges(for: path, in: text, turns: workspace.agentTurns().turns)
                case .hidden: ground.history = .hidden
                case .gone: break
                }
            }
        }
        ground.isFull = true
        return ground
    }

    /// Whether all of these lines, by their hashes, are still on the page and
    /// not for oneself. `tables` are those in whose place the page draws a
    /// table of notes.
    static func hasOpen(_ lines: Set<String>, tables: Set<String> = [], in text: String, titlesFirstLine: Bool) -> Bool {
        let now = full(text, titlesFirstLine: titlesFirstLine, file: nil, workspace: nil), all = now.page.passages
        guard tables.isSubset(of: all.lazy.filter { !$0.isForSelf }.map(\.hash)) else { return false }
        return lines.isSubset(of: all.indices.lazy.filter { all[$0].isAskable && !now.secrets.contains($0) }.map { all[$0].hash })
    }

    // MARK: - The two lenses that need no model

    /// The changes in one passage. Words that were taken out belong to the
    /// line they were before.
    func changes(in index: Int) -> [PassageChange] {
        let range = page.passages[index].range
        return changes.filter { $0.range.location <= NSMaxRange(range) && NSMaxRange($0.range) >= range.location && $0.runs.contains { Self.part(of: $0, in: range) != nil } }
    }

    private static func part(of run: PassageChange.Run, in range: NSRange) -> NSRange? {
        guard run.kind != .same else { return nil }
        if run.range.length == 0 { return run.range.location >= range.location && run.range.location <= NSMaxRange(range) ? run.range : nil }
        let part = NSIntersectionRange(run.range, range)
        return part.length > 0 ? part : nil
    }

    /// The passage with the old words struck beside the new. Nil when no AI
    /// changed it.
    func changed(_ index: Int, in text: NSString) -> LensReading? {
        let passage = page.passages[index]
        let changes = changes(in: index)
        guard !changes.isEmpty, NSMaxRange(passage.range) <= text.length else { return nil }
        let runs = changes.flatMap(\.runs)
        func pieces(_ range: NSRange, isLast: Bool) -> [LensPiece] {
            var out: [LensPiece] = [], at = range.location
            func add(_ words: String, _ style: LensPiece.Style) {
                let words = words.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n").joined(separator: " ")
                guard !words.isEmpty else { return }
                if let last = out.last, last.style == style { out[out.count - 1].text += words } else { out.append(LensPiece(words, style)) }
            }
            for run in runs {
                guard let part = Self.part(of: run, in: range) else { continue }
                // At the end of a cell the next one begins.
                if part.length == 0, part.location == NSMaxRange(range), !isLast, range.length > 0 { continue }
                if part.location > at { add(text.substring(with: NSRange(location: at, length: part.location - at)), .plain) }
                add(run.kind == .removed ? run.text : text.substring(with: part), run.kind == .removed ? .removed : .added)
                at = max(at, NSMaxRange(part))
            }
            if at < NSMaxRange(range) { add(text.substring(with: NSRange(location: at, length: NSMaxRange(range) - at)), .plain) }
            return Self.tidy(out)
        }
        let cells: [[LensPiece]]
        if case .row = passage.kind {
            cells = passage.cells.enumerated().map { pieces($1.range, isLast: $0 == passage.cells.count - 1) }
        } else {
            let mark = (passage.mark as NSString).length
            cells = [pieces(NSRange(location: passage.range.location + mark, length: passage.range.length - mark), isLast: true)]
        }
        return LensReading(cells: cells, short: cells.map(Self.shortened))
    }

    /// Without Markdown's marks, as the page draws it. A pair may be split
    /// over two pieces, so they go one by one.
    private static func tidy(_ pieces: [LensPiece]) -> [LensPiece] {
        pieces.map { piece in
            var piece = piece
            for mark in ["**", "`", "[[", "]]", "=="] { piece.text = piece.text.replacingOccurrences(of: mark, with: "") }
            return piece
        }.filter { !$0.text.isEmpty }
    }

    /// Long stretches that didn't change give way to the words that did.
    static func shortened(_ pieces: [LensPiece]) -> [LensPiece] {
        pieces.enumerated().map { index, piece in
            guard piece.style == .plain else { return piece }
            let words = piece.text.split(separator: " ", omittingEmptySubsequences: false)
            guard words.count > 9 else { return piece }
            let before = index == 0 ? "… " : words.prefix(3).joined(separator: " ") + " … "
            return LensPiece(before + (index == pieces.count - 1 ? "" : words.suffix(3).joined(separator: " ")), .plain)
        }
    }

    /// What the page says in its properties that all of it is from.
    var sourceOfPage: String? {
        let all = (sources?.ofPage ?? []).map(name)
        return all.isEmpty ? nil : all.prefix(3).joined(separator: ", ")
    }

    /// Where a passage is from: its links, then the AI that wrote in it. Nil
    /// when nothing says.
    func source(_ index: Int, in text: NSString) -> LensReading? {
        let passage = page.passages[index]
        guard NSMaxRange(passage.range) <= text.length else { return nil }
        switch passage.kind {
        case .title, .head, .rule, .code, .properties, .comment: return nil
        case .heading, .text, .item, .quote, .row, .other: break
        }
        var said = (sources?.sources(of: text.substring(with: passage.range)) ?? []).map(name)
        for change in changes(in: index) {
            let line = "\(Self.agent(change)), \(Self.day(change.date))"
            if !said.contains(line) { said.append(line) }
        }
        guard !said.isEmpty else { return nil }
        let remark = LensPiece("← " + said.prefix(4).joined(separator: " · ") + (said.count > 4 ? " · …" : ""), .remark)
        var cells = passage.cells.map { [LensPiece($0.words, .quiet)] }
        if case .row = passage.kind, cells.count > 1 {
            cells[cells.count - 1] = [remark]
        } else {
            cells = [[remark, LensPiece("   " + passage.words, .quiet)]]
        }
        return LensReading(cells: cells)
    }

    private func name(_ source: PassageSource) -> String {
        switch source {
        case .note(let name, let part):
            let isThere = files.map { $0.isEmpty || $0.contains(AIHistoryReader.linkKey(name)) } ?? true
            return name + (part.map { ", \($0)" } ?? "") + (isThere ? "" : " (not in your vault)")
        case .web(let host): return host
        case .words(let words): return CleanText.line(words, limit: 80)
        }
    }

    static func agent(_ change: PassageChange) -> String {
        let name = CleanText.line(change.agent, limit: 40)
        return name.isEmpty ? "An AI" : name
    }

    static func day(_ date: Date) -> String {
        let isThisYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        return date.formatted(isThisYear ? .dateTime.day().month(.wide) : .dateTime.day().month(.wide).year())
    }
}

/// What came back from a model, for as long as Context runs: a passage that
/// was under this lens before is there at once. Only in memory, because it
/// holds the words of notes.
@MainActor
final class LensCache {
    static let shared = LensCache()
    static let most = 2_000

    private var answers: [String: LensAnswer] = [:]
    private var order: [String] = []

    subscript(key: String) -> LensAnswer? {
        get { answers[key] }
        set {
            if answers[key] == nil, newValue != nil { order.append(key) }
            if newValue == nil { order.removeAll { $0 == key } }
            answers[key] = newValue
            while order.count > Self.most { answers[order.removeFirst()] = nil }
        }
    }
}
