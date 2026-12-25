import ContextDomain
import ContextSQLite
import ContextVault
import Foundation

/// Search for an AI, with the index or without one. The answer is the same.
///
/// 1. Find every file that could match: from the index for files that have not
///    changed since, and from the files themselves for the rest.
/// 2. Sort them: matches in the title or file name, then the newest, then by path.
/// 3. From the top, ask the gate whether the file may be shown, read it again
///    and match what may be shown. Stop once there are enough.
///
/// So private notes cost time and nothing else. They take no place in the
/// answer, change no order and fill no limit.
public struct ToolSearch: Sendable {
    public struct Hit: Sendable, Equatable {
        public var path: String
        public var title: String
        public var kind: String
        public var modified: Date
        /// The words round the match, longest first, so that an answer can be
        /// made shorter without cutting one.
        public var passages: [String]
        /// A heading in a note, or the reader's own name for the place.
        public var place: String?
        /// One number for each password or key covered in it.
        public var secrets: Set<Int>
        /// What the file is for the person's AIs, if anything. When it is
        /// set, `kind` says the same thing in the existing `kind` field, so
        /// answers for vaults without these kinds are unchanged.
        public var aiKind: AIFileKind? = nil
    }

    public struct Answer: Sendable, Equatable {
        public var hits: [Hit] = []
        /// There is at least one more that may be shown.
        public var hasMore = false
        /// Time ran out before every file was looked at.
        public var isCutShort = false
        public init() {}
        /// Out of time with nothing to show.
        public static var nothingYet: Answer { var answer = Answer(); answer.isCutShort = true; return answer }
    }

    /// A file that may be shown, and what the person left out of it.
    public struct Allowed: Sendable {
        let file: DocumentFile
        let path: String
        let marks: LeaveOut
        let isStillAllowed: @Sendable () -> Bool

        public init(file: DocumentFile, path: String, marks: LeaveOut, isStillAllowed: @escaping @Sendable () -> Bool) {
            (self.file, self.path, self.marks, self.isStillAllowed) = (file, path, marks, isStillAllowed)
        }
    }

    /// The one rule for what an AI may see. Nil for a no. `companionNames` is
    /// for `CompanionStore`, which would read every note in a folder each time.
    public typealias Gate = @Sendable (_ path: String, _ companionNames: @escaping @Sendable (URL) -> [String]?) -> Allowed?

    let folder: VaultFolder
    let databaseURL: URL
    let registry: DocumentRegistry
    let gate: Gate

    public init(vaultRoot: URL, databaseURL: URL, registry: DocumentRegistry, gate: @escaping Gate) {
        folder = VaultFolder(url: vaultRoot, databaseURL: databaseURL)
        (self.databaseURL, self.registry, self.gate) = (databaseURL, registry, gate)
    }

    private struct Candidate {
        var isInTitle: Bool
        let modified: Double
        let path: String
        let aiKind: AIFileKind?

        func comes(before other: Candidate) -> Bool {
            if isInTitle != other.isInTitle { return isInTitle }
            if modified != other.modified { return modified > other.modified }
            return path.utf8.lexicographicallyPrecedes(other.path.utf8)
        }
    }

    /// Waits for the disk, so call it off Swift's shared threads.
    public func search(_ query: String, project: String? = nil, limit: Int, seconds: Double) async throws -> Answer {
        let start = ContinuousClock.now, end = start + .seconds(seconds)
        // What is found has to be read once more.
        let endOfLooking = start + .seconds(seconds * 0.75)
        let matcher = TextMatcher(terms: IndexQuery.tokenize(query).map(\.text))
        var answer = Answer()
        guard !matcher.isEmpty else { return answer }

        let root = try folder.root()
        let reader = IndexReader(databaseURL: databaseURL, vaultRoot: folder.url, registry: registry, timeLimit: .zero, busyTimeoutMs: 250)
        let rows: [String: IndexReader.ToolRow]
        do { rows = try await reader.toolRows(matcher, until: endOfLooking) } catch let error as CancellationError { throw error } catch {
            rows = [:] // Missing, damaged, busy, of another vault: the files know.
        }
        await reader.close()

        var candidates: [Candidate] = []
        var changed: [VaultFolder.File] = []
        for file in try VaultFolder.list(project.map { "Projects/" + $0 } ?? "", in: root).files {
            guard let row = rows[file.path], row.stamp == file.stamp.text else { changed.append(file); continue }
            guard let isInTitle = row.isInTitle, !row.isHidden, !row.isCompanion else { continue }
            candidates.append(Candidate(isInTitle: isInTitle, modified: file.stamp.modified, path: file.path, aiKind: row.aiKind))
        }
        let extractor = IndexExtractor(registry: registry)
        for file in changed.sorted(by: { $0.stamp.modified > $1.stamp.modified }) {
            try Task.checkCancellation()
            guard ContinuousClock.now < endOfLooking else { answer.isCutShort = true; break }
            if let found = try await look(at: file, root, matcher, extractor) { candidates.append(found) }
        }
        // The best one is last.
        candidates.sort { $1.comes(before: $0) }

        let companions = CompanionNames(rootPath: root.path, rows: rows)
        while let next = candidates.popLast() {
            try Task.checkCancellation()
            guard ContinuousClock.now < end else { answer.isCutShort = true; break }
            guard let (hit, isInTitle) = try await show(next, root, matcher, companions) else { continue }
            guard isInTitle == next.isInTitle else {
                // The title is left out or covered, so it comes later.
                let late = Candidate(isInTitle: isInTitle, modified: next.modified, path: next.path, aiKind: next.aiKind)
                candidates.insert(late, at: candidates.firstIndex { !late.comes(before: $0) } ?? candidates.endIndex)
                continue
            }
            guard answer.hits.count < limit else { answer.hasMore = true; break }
            answer.hits.append(hit)
        }
        return answer
    }

    // MARK: - A file the index doesn't know

    private func look(at file: VaultFolder.File, _ root: VaultFolder.Root, _ matcher: TextMatcher, _ extractor: IndexExtractor) async throws -> Candidate? {
        let url = root.url(file.path)
        guard file.stamp.size <= IndexExtractor.largestFile, let format = try? DocumentRecognizer.recognize(url).format else { return nil }
        if IndexExtractor.isText(format) {
            // Most files end here, for the price of one read.
            guard file.stamp.size <= IndexExtractor.largestText, let data = try? Data(contentsOf: url), !NotePrivacy.isPrivate(data: data),
                  matcher.allMatch(names: [IndexRecord.plainName(file.path), String(decoding: data, as: UTF8.self)], text: "")
            else { return nil }
        }
        guard case .record(let record)? = try? await extractor.read(file.path, at: url),
              !record.isHiddenFromAI, !record.isCompanion, record.answers(matcher, []) else { return nil }
        return Candidate(isInTitle: matcher.allMatch(names: [record.title, IndexRecord.plainName(file.path)], text: ""),
                         modified: record.stamp.modified, path: file.path, aiKind: record.aiKind)
    }

    // MARK: - What may be shown

    /// From a fresh read. The words are what `read_file` would hand over, and
    /// they are matched after passwords are covered: an AI must not be able to
    /// guess one letter by letter.
    private func show(
        _ candidate: Candidate, _ root: VaultFolder.Root, _ matcher: TextMatcher, _ companions: CompanionNames
    ) async throws -> (Hit, isInTitle: Bool)? {
        guard let allowed = gate(candidate.path, { companions.names(in: $0) }),
              let opened = try? await registry.open(allowed.file.url), opened.file.hash == allowed.file.hash,
              // A Word file can say it is private in its text.
              IndexExtractor.isText(allowed.file.format) || !NotePrivacy.isPrivate(text: opened.passagesForPerson.map(\.text).joined(separator: "\n")),
              let kept = try? opened.passagesForAI(leaving: allowed.marks)
        else { return nil }
        let text = CoveredText(opened.isNameOnly ? [] : kept)

        let name = BlackOut.cover(IndexRecord.plainName(allowed.path)).text
        var title = name
        // With parts left out, the title may be one of them.
        if allowed.file.format == .markdown, allowed.marks.ids.isEmpty {
            let own = MarkdownDocument(parsing: text.text).title
            if !own.isEmpty { title = String(own.prefix(300)) }
        }
        // Decided again from the file the gate let through, so a change
        // since ranking cannot give it the wrong kind.
        let aiKind = freshAIKind(candidate, allowed)
        if aiKind == .skill, let folder = IndexExtractor.skillFolder(allowed.path) { title = folder }
        guard matcher.allMatch(names: [title, name], text: text.text), allowed.isStillAllowed() else { return nil }
        let (passages, place, secrets) = text.passages(matcher, hasHeadings: allowed.file.kind == .note)
        let hit = Hit(
            path: allowed.path, title: title, kind: aiKind?.rawValue ?? allowed.file.kind.rawValue, modified: Date(timeIntervalSince1970: candidate.modified),
            passages: passages, place: place == title ? nil : place, secrets: secrets, aiKind: aiKind)
        return (hit, matcher.allMatch(names: [title, name], text: ""))
    }

    /// The file's AI kind from its own bytes, or the candidate's when they
    /// can't be read that way.
    private func freshAIKind(_ candidate: Candidate, _ allowed: Allowed) -> AIFileKind? {
        guard allowed.file.format == .markdown || allowed.file.format == .excalidrawMarkdown else { return candidate.aiKind }
        guard let data = try? allowed.file.data(limit: IndexExtractor.largestText),
              let text = String(data: data, encoding: .utf8) else { return candidate.aiKind }
        return IndexExtractor.aiKind(path: allowed.path, document: MarkdownDocument(parsing: text))
    }
}

/// The notes in a folder that could be companions, found once for a whole
/// search. The index knows for the notes that have not changed.
private final class CompanionNames: @unchecked Sendable {
    private let rootPath: String
    private let rows: [String: IndexReader.ToolRow]
    private let lock = NSLock()
    private var known: [String: [String]] = [:]

    init(rootPath: String, rows: [String: IndexReader.ToolRow]) { (self.rootPath, self.rows) = (rootPath, rows) }

    func names(in folder: URL) -> [String]? {
        lock.withLock {
            let path = folder.path
            if let names = known[path] { return names }
            guard let all = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
            let inside = path == rootPath ? "" : path.hasPrefix(rootPath + "/") ? path.dropFirst(rootPath.count + 1) + "/" : nil
            let names = all.filter { name in
                guard name.lowercased().hasSuffix(".md") else { return false }
                let file = path + "/" + name
                if let inside, let row = rows[inside + name], row.wasRead, !row.isCompanion,
                   VaultFolder.info(file).map({ FileStamp($0).text }) == row.stamp { return false }
                // One that can't be read could be anything.
                guard let handle = FileHandle(forReadingAtPath: file), let head = try? handle.read(upToCount: 65_536) else { return true }
                let text = String(decoding: head, as: UTF8.self).lowercased()
                return text.contains("source_hash") || text.contains("leave_out")
            }
            known[path] = names
            return names
        }
    }
}

/// The passages of a file as one text, with passwords and keys covered.
private struct CoveredText {
    var text = ""
    /// Where each passage begins, as UTF-8 offsets like all the others here.
    private var places: [(start: Int, name: String)] = []
    private var marks: [(range: Range<Int>, secret: Int)] = []

    init(_ passages: [Passage]) {
        let covered = CoveredPassages(passages)
        for (passage, (new, spots)) in zip(passages, zip(covered.passages, covered.texts.map(\.spots))) {
            if !text.isEmpty, text.utf8.last != UInt8(ascii: "\n") { text += "\n" }
            let start = text.utf8.count
            places.append((start, passage.place))
            let bytes = Array(passage.text.utf8)
            marks += spots.map {
                (start + $0.covered.lowerBound..<start + $0.covered.upperBound, bytes[$0.source].hashValue)
            }
            text += new.text
        }
        text.makeContiguousUTF8()
    }

    /// The words round the first match, or the beginning if only the name matched.
    func passages(_ matcher: TextMatcher, hasHeadings: Bool) -> (passages: [String], place: String?, secrets: Set<Int>) {
        let body = TextMatcher.bodyStart(of: text)
        let bodyOffset = text.utf8.distance(from: text.startIndex, to: body)
        var found = matcher.matches(in: String(text[body...]), most: 1).first.map { $0.lowerBound + bodyOffset..<$0.upperBound + bodyOffset }
        let isInBody = found != nil
        found = found ?? matcher.matches(in: text, most: 1).first
        let first = found == nil || isInBody ? bodyOffset : 0
        // A match in a mark takes in the whole mark.
        let match = found.map { found in marks.first { $0.range.overlaps(found) }?.range ?? found } ?? bodyOffset..<bodyOffset
        // Nobody reads a word of a thousand letters.
        guard match.count <= 400 else { return ([""], nil, []) }

        let ranges = [(100, 160), (50, 80), (20, 40)].map { window(match, from: first, before: $0.0, after: $0.1) }
        let shown = ranges.map { range -> String in
            let words = text[index(range.lowerBound)..<index(range.upperBound)].split { $0.isWhitespace || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }
            guard !words.isEmpty else { return "" }
            let isCutBefore = text[index(first)..<index(range.lowerBound)].contains { !$0.isWhitespace }
            let isCutAfter = text[index(range.upperBound)...].contains { !$0.isWhitespace }
            return (isCutBefore ? "…" : "") + words.joined(separator: " ") + (isCutAfter ? "…" : "")
        }
        let place = found.flatMap { found in hasHeadings ? heading(before: found.lowerBound) : places.last { $0.start <= found.lowerBound }?.name }
        return (shown, place, Set(marks.filter { $0.range.overlaps(ranges[0]) }.map(\.secret)))
    }

    private func index(_ offset: Int) -> String.Index { text.utf8.index(text.startIndex, offsetBy: offset) }

    /// About that many characters on each side, cut between words and never
    /// inside the match or a mark.
    private func window(_ match: Range<Int>, from first: Int, before: Int, after: Int) -> Range<Int> {
        let lower = index(match.lowerBound), upper = index(match.upperBound), beginning = index(first)
        var from = text.index(lower, offsetBy: -before, limitedBy: beginning) ?? beginning
        while from > beginning, from < lower, !isBorder(from) { from = text.index(after: from) }
        var to = text.index(upper, offsetBy: after, limitedBy: text.endIndex) ?? text.endIndex
        while to > upper, to < text.endIndex, !isBorder(to) { to = text.index(before: to) }
        return text.utf8.distance(from: text.startIndex, to: min(from, lower))..<text.utf8.distance(from: text.startIndex, to: max(to, upper))
    }

    /// At a space, or next to a Chinese or Japanese character, which are
    /// written without them.
    private func isBorder(_ at: String.Index) -> Bool {
        let offset = text.utf8.distance(from: text.startIndex, to: at)
        guard !marks.contains(where: { $0.range.lowerBound < offset && offset < $0.range.upperBound }) else { return false }
        return [text[text.index(before: at)], text[at]].contains { $0.isWhitespace || $0.unicodeScalars.contains { (0x2E80..<0xAC00).contains($0.value) } }
    }

    /// The last heading at or above the match.
    private func heading(before offset: Int) -> String? {
        let end = text[index(offset)...].firstIndex(where: \.isNewline) ?? text.endIndex
        return text[..<end].split(whereSeparator: \.isNewline).last { line in
            let hashes = line.prefix { $0 == "#" }.count
            return (1...6).contains(hashes) && line.dropFirst(hashes).first == " "
        }.map { String($0.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces).prefix(120)) }
    }
}

extension IndexReader {
    /// What the index knows about one file, for `ToolSearch`.
    struct ToolRow: Sendable {
        let stamp: String
        let isHidden: Bool
        let isCompanion: Bool
        let wasRead: Bool
        /// Nil when it doesn't match, true when the title or name does alone.
        let isInTitle: Bool?
        let aiKind: AIFileKind?
    }

    /// Every file, by path. All from one moment.
    func toolRows(_ matcher: TextMatcher, until end: ContinuousClock.Instant) async throws -> [String: ToolRow] {
        try await call { call in try read(call) { db in try db.withTimeLimit(ContinuousClock.now.duration(to: end)) { db in
            func ids(_ expression: String) throws -> Set<Int64> {
                Set(try db.query("SELECT rowid FROM item_fts WHERE item_fts MATCH ?", bindings: [.text(expression)]).compactMap { $0.int(at: 0) })
            }
            let anywhere = try ids(matcher.ftsExpression), inTitle = try ids(matcher.ftsTitleExpression)
            var rows: [String: ToolRow] = [:]
            for row in try db.query("SELECT path, id, stamp, hidden, companion, hash <> '', ai_kind FROM item") {
                guard let path = row.text(at: 0), let id = row.int(at: 1) else { continue }
                rows[path] = ToolRow(
                    stamp: row.text(at: 2) ?? "", isHidden: row.int(at: 3) != 0, isCompanion: row.int(at: 4) != 0, wasRead: row.int(at: 5) != 0,
                    isInTitle: anywhere.contains(id) || inTitle.contains(id) ? inTitle.contains(id) : nil,
                    aiKind: row.text(at: 6).flatMap { AIFileKind(rawValue: $0) })
            }
            return rows
        } } }
    }
}
