import ContextDomain
import ContextSQLite
import ContextVault
import Dispatch
import Foundation
import Synchronization

/// Search for an AI, with the index or without one. The answer is the same.
///
/// 1. Find every file that could match: from the index for files that have not
///    changed since, and from the files themselves for the rest.
/// 2. Sort them: matches in the title or file name, then the newest, then by path.
/// 3. From the top, ask the gate whether the file may be shown, read it again
///    and match what may be shown. Stop once there are enough.
///
/// Files that take long to read (pictures, PDFs, Word, SQLite) come last, are
/// read once, and are given up when their time is over. Every hit still gets
/// its own place in the order.
///
/// So hidden notes cost time and nothing else. They take no place in the
/// answer, change no order and fill no limit. The gate is asked before a slow
/// file is read, so one the person made private can't cut the answer short.
/// A slow file that says it is private in its own words can, because nobody
/// knows before it is read. It looks the same as any other slow file, whatever
/// is searched for.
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
    /// What the person keeps from AIs. The gate asks again; this spares it
    /// files, and time, that a search has no use for.
    let hidden: HiddenFromAIs
    let gate: Gate

    public init(vaultRoot: URL, databaseURL: URL, registry: DocumentRegistry, hidden: HiddenFromAIs = .onlyPrivate, gate: @escaping Gate) {
        folder = VaultFolder(url: vaultRoot, databaseURL: databaseURL)
        (self.databaseURL, self.registry, self.hidden, self.gate) = (databaseURL, registry, hidden, gate)
    }

    private struct Candidate {
        var isInTitle: Bool
        let modified: Double
        let path: String

        func comes(before other: Candidate) -> Bool {
            if isInTitle != other.isInTitle { return isInTitle }
            if modified != other.modified { return modified > other.modified }
            return path.utf8.lexicographicallyPrecedes(other.path.utf8)
        }
    }

    /// Waits for the disk, so call it off Swift's shared threads.
    /// - Parameter ready: gets the answer so far with every new hit, for a
    ///   caller that can't wait for a disk or a reader that hangs.
    public func search(
        _ query: String, project: String? = nil, limit: Int, seconds: Double, ready: @Sendable (Answer) -> Void = { _ in }
    ) async throws -> Answer {
        let start = ContinuousClock.now, end = start + .seconds(seconds)
        // What is found has to be read once more.
        let endOfLooking = start + .seconds(seconds * 0.75)
        let matcher = TextMatcher(terms: IndexQuery.tokenize(query).map(\.text))
        var answer = Answer()
        guard !matcher.isEmpty else { return answer }

        let root = try folder.root()
        let reader = IndexReader(databaseURL: databaseURL, vaultRoot: folder.url, registry: registry, timeLimit: .zero, busyTimeoutMs: 250)
        let rows: [String: IndexReader.ToolRow]
        do { rows = try await reader.toolRows(matcher, hidden, until: endOfLooking) } catch let error as CancellationError { throw error } catch {
            rows = [:] // Missing, damaged, busy, of another vault: the files know.
        }
        await reader.close()

        var candidates: [Candidate] = []
        var changed: [VaultFolder.File] = []
        var hiddenFolders: [String: Bool] = [:]
        func isHidden(_ path: String) -> Bool {
            guard hidden.hasFolders else { return false }
            let folder = (path as NSString).deletingLastPathComponent
            if let known = hiddenFolders[folder] { return known }
            let answer = hidden.hides(at: root.url(folder))
            hiddenFolders[folder] = answer
            return answer
        }
        for file in try VaultFolder.list(project.map { "Projects/" + $0 } ?? "", in: root).files where !isHidden(file.path) {
            guard let row = rows[file.path], row.stamp == file.stamp.text else { changed.append(file); continue }
            guard let isInTitle = row.isInTitle, !row.isHidden, !row.isCompanion else { continue }
            candidates.append(Candidate(isInTitle: isInTitle, modified: file.stamp.modified, path: file.path))
        }
        let extractor = IndexExtractor(registry: registry, hidden: hidden)
        for file in changed.sorted(by: { $0.stamp.modified > $1.stamp.modified }) {
            try Task.checkCancellation()
            guard ContinuousClock.now < endOfLooking else { answer.isCutShort = true; break }
            if let found = try await look(at: file, root, matcher, extractor) { candidates.append(found) }
        }
        candidates.sort { $0.comes(before: $1) }

        let companions = CompanionNames(rootPath: root.path, rows: rows)
        var found: [(place: Candidate, hit: Hit)] = []
        /// Nothing after the first one too many changes the answer.
        func isNeeded(_ next: Candidate) -> Bool { found.count <= limit || next.comes(before: found[limit].place) }
        func add(_ next: Candidate, until end: ContinuousClock.Instant) async throws {
            guard let (hit, isInTitle) = try await show(next, root, matcher, companions, until: end) else { return }
            // The title may be left out or covered, and then it comes later.
            let place = Candidate(isInTitle: isInTitle, modified: next.modified, path: next.path)
            found.insert((place, hit), at: found.firstIndex { place.comes(before: $0.place) } ?? found.endIndex)
            answer.hits = found.prefix(limit).map(\.hit)
            answer.hasMore = found.count > limit
            var soFar = answer
            soFar.isCutShort = true
            ready(soFar)
        }

        var slow: [(needsHelper: Bool, file: Candidate)] = []
        for next in candidates where isNeeded(next) {
            try Task.checkCancellation()
            guard ContinuousClock.now < end else { answer.isCutShort = true; break }
            guard let format = try? DocumentRecognizer.recognize(root.url(next.path)).format else { continue }
            guard IndexExtractor.isText(format) else { slow.append((format != .docx && format != .sqlite, next)); continue }
            do { try await add(next, until: end) } catch is TimeIsUp { answer.isCutShort = true }
        }
        slow = slow.filter { !$0.needsHelper } + slow.filter(\.needsHelper)
        for (number, next) in slow.enumerated() where isNeeded(next.file) {
            try Task.checkCancellation()
            let now = ContinuousClock.now
            guard now < end else { answer.isCutShort = true; break }
            // One that hangs leaves some time for the next.
            let share = number == slow.count - 1 ? end : now + (end - now) * 2 / 3
            do { try await add(next.file, until: share) } catch is TimeIsUp { answer.isCutShort = true }
        }
        return answer
    }

    private struct TimeIsUp: Error {}
    private final class Race<T: Sendable>: Sendable {
        let box = Mutex<CheckedContinuation<T, any Error>?>(nil)
        let timer = Mutex<Task<Void, Never>?>(nil)
        init(_ continuation: CheckedContinuation<T, any Error>) { box.withLock { $0 = continuation } }
        func take() -> CheckedContinuation<T, any Error>? { box.withLock { let taken = $0; $0 = nil; return taken } }
    }

    /// Throws `TimeIsUp` at `end`, even when the work cannot stop: it is told
    /// to stop (which kills a helper) and given up. A reader that ignores
    /// cancellation keeps running on its own thread after this returns.
    private static func limited<T: Sendable>(until end: ContinuousClock.Instant, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        do {
            let value = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
                let race = Race<T>(continuation)
                // Its own threads: a reader that blocks one must not block the
                // search, which resumes on the caller's executor instead.
                let worker = Task(executorPreference: ReadThread()) {
                    let result: Result<T, any Error>
                    do { result = .success(try await work()) } catch { result = .failure(error) }
                    if let taken = race.take() {
                        race.timer.withLock { $0 }?.cancel()
                        taken.resume(with: result)
                    }
                }
                let timer = Task {
                    try? await Task.sleep(until: end, clock: .continuous)
                    worker.cancel()
                    if let taken = race.take() { taken.resume(throwing: TimeIsUp()) }
                }
                race.timer.withLock { $0 = timer }
            }
            try Task.checkCancellation()
            return value
        } catch is TimeIsUp {
            throw TimeIsUp()
        } catch {
            if ContinuousClock.now >= end { throw TimeIsUp() }
            throw error
        }
    }

    // MARK: - A file the index doesn't know

    private func look(at file: VaultFolder.File, _ root: VaultFolder.Root, _ matcher: TextMatcher, _ extractor: IndexExtractor) async throws -> Candidate? {
        let url = root.url(file.path)
        guard file.stamp.size <= IndexExtractor.largestFile, let format = try? DocumentRecognizer.recognize(url).format else { return nil }
        guard IndexExtractor.isText(format) else {
            // `show` reads it, once and last. Its name is its title.
            guard format != .unknown else { return nil }
            return Candidate(isInTitle: matcher.allMatch(names: [IndexRecord.plainName(file.path)], text: ""), modified: file.stamp.modified, path: file.path)
        }
        // Most files end here, for the price of one read.
        guard file.stamp.size <= IndexExtractor.largestText, let data = try? Data(contentsOf: url), !hidden.hides(data: data),
              matcher.allMatch(names: [IndexRecord.plainName(file.path), String(decoding: data, as: UTF8.self)], text: "")
        else { return nil }
        guard case .record(let record)? = try? await extractor.read(file.path, at: url),
              !record.isHiddenFromAI, !record.isCompanion, record.answers(matcher, []) else { return nil }
        return Candidate(isInTitle: matcher.allMatch(names: [record.title, IndexRecord.plainName(file.path)], text: ""),
                         modified: record.stamp.modified, path: file.path)
    }

    // MARK: - What may be shown

    /// From a fresh read. The words are what `read_file` would hand over, and
    /// they are matched after passwords are covered: an AI must not be able to
    /// guess one letter by letter.
    private func show(
        _ candidate: Candidate, _ root: VaultFolder.Root, _ matcher: TextMatcher, _ companions: CompanionNames,
        until end: ContinuousClock.Instant
    ) async throws -> (Hit, isInTitle: Bool)? {
        guard let allowed = gate(candidate.path, { companions.names(in: $0) }) else { return nil }
        let opened: OpenedDocument
        do { opened = try await Self.limited(until: end) { [registry] in try await registry.open(allowed.file.url) } } catch {
            try Task.checkCancellation()
            guard error is TimeIsUp else { return nil }
            throw error
        }
        guard opened.file.hash == allowed.file.hash,
              IndexExtractor.isText(allowed.file.format) || answers(opened, matcher),
              let kept = try? opened.passagesForAI(leaving: allowed.marks)
        else { return nil }
        let text = CoveredText(opened.isNameOnly ? [] : kept)

        let name = BlackOut.cover(IndexRecord.plainName(allowed.path)).text
        var title = name
        // From this read and not from the index, which may be behind.
        let aiKind: AIFileKind?
        if allowed.marks.ids.isEmpty {
            let own = Self.markdown(allowed.file, text)
            aiKind = IndexExtractor.aiKind(path: allowed.path, document: own)
            if allowed.file.format == .markdown, let own, !own.title.isEmpty { title = String(own.title.prefix(300)) }
        } else {
            // The title may be one of the parts left out, and so may the kind.
            aiKind = IndexExtractor.aiKind(path: allowed.path, of: allowed.file.format == .markdown ? opened.passagesForPerson : [], kept: kept)
        }
        if aiKind == .skill, let folder = IndexExtractor.skillFolder(allowed.path) { title = BlackOut.cover(folder).text }
        guard matcher.allMatch(names: [title, name], text: text.text), allowed.isStillAllowed() else { return nil }
        let (passages, place, secrets) = text.passages(matcher, hasHeadings: allowed.file.kind == .note)
        let hit = Hit(
            path: allowed.path, title: title, kind: aiKind?.rawValue ?? allowed.file.kind.rawValue, modified: Date(timeIntervalSince1970: candidate.modified),
            passages: passages, place: place == title ? nil : place, secrets: secrets, aiKind: aiKind)
        return (hit, matcher.allMatch(names: [title, name], text: ""))
    }

    /// Nil for a file that has no front matter. Nothing reads a whiteboard's
    /// text yet, so that comes from its bytes.
    private static func markdown(_ file: DocumentFile, _ text: CoveredText) -> MarkdownDocument? {
        switch file.format {
        case .markdown: MarkdownDocument(parsing: text.text)
        case .excalidrawMarkdown:
            (try? file.data(limit: IndexExtractor.largestText)).flatMap { String(data: $0, encoding: .utf8) }.map(MarkdownDocument.init(parsing:))
        default: nil
        }
    }
}

extension ToolSearch {
    /// Whether the index would have it as a match: a Word file can say it is
    /// private in its text, and the words of a mark are not the file's.
    private func answers(_ opened: OpenedDocument, _ matcher: TextMatcher) -> Bool {
        let texts = opened.passagesForPerson.map(\.text)
        guard !hidden.hides(text: texts.joined(separator: "\n")) else { return false }
        var size = 0
        let body = opened.isNameOnly ? "" : texts.prefix { size += $0.utf8.count; return size <= IndexExtractor.mostText }.joined(separator: "\n")
        return matcher.allMatch(names: [IndexRecord.plainName(opened.file.name)], text: body)
    }
}

/// Threads for one timed read, so a reader that blocks a thread blocks
/// nothing the search still needs.
private final class ReadThread: TaskExecutor {
    private let queue = DispatchQueue(label: "context.search.read", qos: .userInitiated, attributes: .concurrent)

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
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
    }

    /// Every file, by path. All from one moment.
    /// - Parameter hidden: a note with one of its tags is hidden, as far as the
    ///   index knows the tags. The gate finds the rest.
    func toolRows(_ matcher: TextMatcher, _ hidden: HiddenFromAIs, until end: ContinuousClock.Instant) async throws -> [String: ToolRow] {
        try await call { call in try read(call) { db in try db.withTimeLimit(ContinuousClock.now.duration(to: end)) { db in
            func ids(_ expression: String) throws -> Set<Int64> {
                Set(try db.query("SELECT rowid FROM item_fts WHERE item_fts MATCH ?", bindings: [.text(expression)]).compactMap { $0.int(at: 0) })
            }
            let anywhere = try ids(matcher.ftsExpression), inTitle = try ids(matcher.ftsTitleExpression)
            var tagged = Set<Int64>()
            if hidden.hasTags {
                var known: [String: Bool] = [:]
                for row in try db.query("SELECT item, text FROM prop WHERE key = 'tag'") {
                    guard let id = row.int(at: 0), let tag = row.text(at: 1) else { continue }
                    let isHidden = known[tag] ?? hidden.hides(tag: tag)
                    known[tag] = isHidden
                    if isHidden { tagged.insert(id) }
                }
            }
            var rows: [String: ToolRow] = [:]
            for row in try db.query("SELECT path, id, stamp, hidden, companion, hash <> '' FROM item") {
                guard let path = row.text(at: 0), let id = row.int(at: 1) else { continue }
                rows[path] = ToolRow(
                    stamp: row.text(at: 2) ?? "", isHidden: row.int(at: 3) != 0 || tagged.contains(id), isCompanion: row.int(at: 4) != 0, wasRead: row.int(at: 5) != 0,
                    isInTitle: anywhere.contains(id) || inTitle.contains(id) ? inTitle.contains(id) : nil)
            }
            return rows
        } } }
    }
}
