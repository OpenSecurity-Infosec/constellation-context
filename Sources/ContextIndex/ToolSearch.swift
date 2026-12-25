import ContextDomain
import ContextVault
import Foundation

/// One validated hit for the `search_context` tool: a file that may be
/// shown to an AI, with a short passage round the match.
public struct ToolSearchHit: Sendable, Equatable {
    public var path: String
    public var title: String
    public var kind: String
    public var modified: Date
    public var snippet: String
    /// Where the reader gives one: a heading in a note, "Page 3" in a PDF.
    /// Nil when the file has no such place.
    public var place: String?

    public init(path: String, title: String, kind: String, modified: Date, snippet: String, place: String? = nil) {
        (self.path, self.title, self.kind, self.modified, self.snippet, self.place) =
            (path, title, kind, modified, snippet, place)
    }
}

/// The validated hits of a tool search, best first.
///
/// `totalKnown` is true only when every candidate was validated, so
/// `hits.count` is the exact number of matches that may be shown. When a
/// cap or the deadline stopped the search, `truncated` is true instead:
/// the answer must say that not everything was searched. Both flags are
/// about the vault as a whole, never about any one file.
public struct ToolSearchAnswer: Sendable, Equatable {
    public var hits: [ToolSearchHit]
    public var totalKnown: Bool
    public var truncated: Bool

    public init(hits: [ToolSearchHit], totalKnown: Bool, truncated: Bool) {
        (self.hits, self.totalKnown, self.truncated) = (hits, totalKnown, truncated)
    }
}

/// Answers, once per search and folder, whether a companion made for
/// these exact bytes sits in the folder under another name while its
/// file is gone (`CompanionStore.Lookup.movedFrom`). Built from the
/// vault listing the search already took, so it costs one scan of a
/// folder however many hits it holds, instead of one scan per hit.
/// A folder that cannot be fully checked (too much to read, a note
/// that will not read) is blocked, and its files are not shown.
final class CompanionLookup: @unchecked Sendable {
    private enum Built: Sendable {
        case blocked
        /// `(source_hash, its source file is gone)` per companion found.
        /// An empty hash is a damaged companion, counted for its folder.
        case entries([(hash: String, lost: Bool)])
    }

    private let lock = NSLock()
    private let rootPath: String
    private let pathsByFolder: [String: [String]]
    private let existing: Set<String>
    private var cache: [String: Built] = [:]

    init(rootPath: String, paths: [String]) {
        self.rootPath = rootPath
        existing = Set(paths)
        pathsByFolder = Dictionary(grouping: paths) {
            ($0 as NSString).deletingLastPathComponent
        }
    }

    func isClear(folder: String, hash: String) -> Bool {
        let built = lock.withLock { () -> Built in
            if let built = cache[folder] { return built }
            let built = build(folder)
            cache[folder] = built
            return built
        }
        switch built {
        case .blocked: return false
        case .entries(let entries):
            return !entries.contains { ($0.hash == hash || $0.hash.isEmpty) && $0.lost }
        }
    }

    private func build(_ folder: String) -> Built {
        var entries: [(hash: String, lost: Bool)] = []
        var scannedBytes = 0
        for path in pathsByFolder[folder] ?? []
        where ["md", "markdown"].contains((path as NSString).pathExtension.lowercased()) {
            let url = URL(fileURLWithPath: rootPath + "/" + path)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .blocked }
            scannedBytes += Int(min(info.st_size, 65_536))
            guard scannedBytes <= 64 * 1_048_576 else { return .blocked }
            guard let handle = try? FileHandle(forReadingFrom: url),
                  let head = try? handle.read(upToCount: 65_536) ?? Data()
            else { return .blocked }
            try? handle.close()
            let text: String
            if info.st_size <= 65_536 {
                guard let whole = String(data: head, encoding: .utf8) else { return .blocked }
                text = whole
            } else {
                text = String(decoding: head, as: UTF8.self)
            }
            guard Companion.isCompanion(text) else { continue }
            guard info.st_size <= 5 * 1_048_576 else { return .blocked }
            let document = MarkdownDocument(parsing: text)
            let source = document.value(for: "source") ?? ""
            let unescaped = source
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
            func beside(_ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }
            let lost = !existing.contains(beside(source)) && !existing.contains(beside(unescaped))
            entries.append((document.value(for: "source_hash") ?? "", lost))
        }
        return .entries(entries)
    }
}

/// Search for the MCP tool: the index when it can be used, the files
/// themselves when it cannot, with the same matching either way.
///
/// The index path is only a candidate finder. Its query is built from the
/// same words, with colons spaced out, so it can only
/// widen the match (never a typed `type:` filter, never FTS5 syntax);
/// every candidate is then read again from disk, checked the same way,
/// and matched exactly, so the hits are the same as a direct search.
/// Files the index has not seen, or has seen in another version, are
/// found by listing the vault and comparing each file's stamp with the
/// index, reading only those.
///
/// Privacy: `includePrivate: false` throughout. A file is shown only when
/// a fresh read of it is not private (`NotePrivacy`), it is not a
/// companion, its own companion (if any) is not private and is fully
/// understood, and it passes the same size gates the index applies.
/// Clipboard, `.trash`, dot-files and symlinks are never searched:
/// `VaultFolder.list` does not follow links and `Root.isExcluded`
/// refuses those places, and both are rechecked here.
public enum ToolSearch {
    /// At most this many index candidates are asked for. Reaching the cap
    /// means there may be more, so the total is not known.
    static let indexCandidateLimit = 200
    /// Files read directly (changed since indexing, or no index at all).
    static let directFileLimit = 2_000
    /// Bytes read directly, in total.
    static let directByteLimit = 64 * 1_048_576
    /// Validated hits kept. Reaching it stops the search as truncated.
    static let hitLimit = 512

    public static func search(
        query: String,
        project: String? = nil,
        vaultRoot: URL,
        databaseURL: URL,
        registry: DocumentRegistry = .standard,
        deadline: ContinuousClock.Instant
    ) async throws -> ToolSearchAnswer {
        let tokens = IndexQuery.tokenize(query).filter { !$0.text.isEmpty }
        let terms = tokens.map(\.text)
        let matcher = TextMatcher(terms: terms)
        guard !matcher.isEmpty else {
            // No letter or digit to look for (punctuation only): no hits,
            // on either path, by the same rule.
            return ToolSearchAnswer(hits: [], totalKnown: true, truncated: false)
        }
        let folder = VaultFolder(url: vaultRoot, databaseURL: databaseURL)
        var truncated = false

        // MARK: Candidates

        var candidates: [String] = []
        var indexedStamps: [String: String]?
        var listingPaths: [String] = []
        do {
            let root = try folder.root()
            let reader = IndexReader(databaseURL: databaseURL, vaultRoot: vaultRoot, registry: registry)
            // A multi-word term stays a quoted phrase in the wide query:
            // split into separate words it would stop matching when its
            // last word is short ("a" must be a whole word for the index,
            // but only a word start for a phrase). Colons are spaced out
            // so a typed `type:` filter cannot narrow the candidates.
            let wide = tokens.map { token -> String in
                let spaced = token.text.replacingOccurrences(of: ":", with: " :")
                return spaced.split(whereSeparator: { $0.isWhitespace }).count > 1
                    ? "\"\(spaced)\""
                    : spaced
            }.joined(separator: " ")
            let found = try await reader.search(query: wide, includePrivate: false, limit: indexCandidateLimit)
            if found.count >= indexCandidateLimit { truncated = true }
            candidates += found.map(\.path)
            indexedStamps = try await reader.itemStamps()
            // Files changed since they were indexed, or never indexed:
            // the index cannot know whether they match now.
            let listing = try VaultFolder.list("", in: root)
            listingPaths = listing.files.map(\.path)
            var directBytes = 0
            var directCount = 0
            for file in listing.files.sorted(by: { $0.path < $1.path }) {
                guard indexedStamps?[file.path] != file.stamp.text else { continue }
                guard project.map({ file.path.hasPrefix("Projects/\($0)/") }) ?? true else { continue }
                directCount += 1
                directBytes += Int(clamping: file.stamp.size)
                guard directCount <= directFileLimit, directBytes <= directByteLimit,
                      ContinuousClock.now < deadline
                else { truncated = true; break }
                candidates.append(file.path)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // No usable index (missing, damaged, mid-build, locked, from a
            // newer version, another vault): read the notes directly.
            indexedStamps = nil
            candidates = []
            truncated = false
            do {
                let root = try folder.root()
                let listing = try VaultFolder.list("", in: root)
                listingPaths = listing.files.map(\.path)
                var directBytes = 0
                var directCount = 0
                for file in listing.files.sorted(by: { $0.path < $1.path }) {
                    guard project.map({ file.path.hasPrefix("Projects/\($0)/") }) ?? true else { continue }
                    directCount += 1
                    directBytes += Int(clamping: file.stamp.size)
                    guard directCount <= directFileLimit, directBytes <= directByteLimit,
                          ContinuousClock.now < deadline
                    else { truncated = true; break }
                    candidates.append(file.path)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // The vault itself cannot be listed. Say so by truncation:
                // nothing was searched, and nothing about any file leaks.
                return ToolSearchAnswer(hits: [], totalKnown: false, truncated: true)
            }
        }

        let root: VaultFolder.Root
        do { root = try folder.root() } catch {
            return ToolSearchAnswer(hits: [], totalKnown: false, truncated: true)
        }

        // MARK: Validate every candidate from the file itself

        let lookup = CompanionLookup(rootPath: root.path, paths: listingPaths)
        var hits: [ToolSearchHit] = []
        var seen = Set<String>()
        for path in candidates where seen.insert(path).inserted {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { truncated = true; break }
            guard project.map({ path.hasPrefix("Projects/\($0)/") }) ?? true else { continue }
            guard let hit = await validate(path, root: root, matcher: matcher, registry: registry, lookup: lookup) else { continue }
            hits.append(hit)
            if hits.count >= hitLimit { truncated = true; break }
        }

        let folded = matcher.foldedText
        hits.sort {
            let left = Self.titleRank($0.title, folded: folded)
            let right = Self.titleRank($1.title, folded: folded)
            if left != right { return left < right }
            if $0.modified != $1.modified { return $0.modified > $1.modified }
            return $0.path < $1.path
        }
        return ToolSearchAnswer(hits: hits, totalKnown: !truncated, truncated: truncated)
    }

    private static func titleRank(_ title: String, folded: String) -> Int {
        let name = TextMatcher.folded(title)
        if name == folded { return 0 }
        if name.hasPrefix(folded) { return 1 }
        return 2
    }

    // MARK: - One file, read again

    /// Everything an AI may be shown about one file, from a fresh read, or
    /// nil when the file must not be shown or does not match. The caller
    /// (the tool) opens the file once more and checks it again before the
    /// answer goes out.
    private static func validate(
        _ path: String, root: VaultFolder.Root, matcher: TextMatcher, registry: DocumentRegistry,
        lookup: CompanionLookup
    ) async -> ToolSearchHit? {
        guard !root.isExcluded(path), let stamp = FileStamp.of(root.url(path)) else { return nil }
        let url = root.url(path)
        let format: DocumentFormat
        do { format = try DocumentRecognizer.recognize(url).format } catch { return nil }
        let isText = Self.isText(format)
        guard stamp.size <= IndexExtractor.largestFile,
              stamp.size <= IndexExtractor.largestText || !isText
        else { return nil }

        let opened: OpenedDocument
        do { opened = try await registry.open(url) } catch { return nil }
        guard FileStamp.of(url) == stamp, !opened.file.hash.isEmpty else { return nil }
        var textData: Data?
        if isText {
            // The same gate the index and `read_note` apply, on these bytes.
            guard let data = try? opened.file.data(limit: IndexExtractor.largestText),
                  !NotePrivacy.isPrivate(data: data)
            else { return nil }
            textData = data
        } else {
            guard format != .unknown else { return nil }
        }

        // The companion's marks, and whether the companion itself may be
        // shared. Anything unclear stops the file from being shown.
        // `CompanionStore.find` scans the whole folder when there is no
        // companion beside the file, which is fine for a person's search
        // but far too slow per hit in a folder of thousands. So it is
        // used only when a companion really sits beside the file (the
        // common case it parses exactly); otherwise the per-search
        // `CompanionLookup` answers the moved-companion question from
        // one scan of the folder.
        let store = CompanionStore(base: BaseVault(root: URL(fileURLWithPath: root.path)), linkedFolders: [])
        guard let companionPlace = try? store.location(for: url) else { return nil }
        let companionData = Self.companionBytes(at: companionPlace)
        if let companionData, NotePrivacy.isPrivate(data: companionData) { return nil }
        var marks = LeaveOut.nothing
        let siblingText = companionData.flatMap { String(data: $0, encoding: .utf8) }
        if companionData != nil, siblingText == nil { return nil }
        if let siblingText, Companion.isCompanion(siblingText) {
            do {
                switch try store.find(for: url, fileHash: opened.file.hash) {
                case .found(let companion):
                    guard !NotePrivacy.isPrivate(data: Data(companion.document.text.utf8)) else { return nil }
                    if !companion.leaveOut.isEmpty {
                        marks = LeaveOut(ids: companion.leaveOut, sourceHash: companion.sourceHash)
                    }
                case .none, .nameTaken:
                    break
                case .movedFrom, .notFullyChecked:
                    return nil
                }
            } catch { return nil }
        } else {
            let folder = (path as NSString).deletingLastPathComponent
            guard lookup.isClear(folder: folder, hash: opened.file.hash) else { return nil }
        }

        let passages: [Passage]
        do { passages = try opened.passagesForAI(leaving: marks) } catch { return nil }
        // As one text, with each passage's span, so a match can be placed.
        var text = ""
        var spans: [(Range<Int>, String)] = []
        for passage in passages {
            if !text.isEmpty, text.utf8.last != UInt8(ascii: "\n") { text += "\n" }
            let start = text.utf8.count
            text += passage.text
            spans.append((start..<text.utf8.count, passage.place))
        }
        if opened.isNameOnly {
            // No reader for this format: the index searches only its name,
            // so its placeholder line must not become searchable text here.
            text = ""
            spans = []
        }
        if format == .markdown || format == .excalidrawMarkdown {
            // A companion note is never a hit itself.
            guard !Companion.isCompanion(text), !Companion.isCompanion(textData.map { String(decoding: $0, as: UTF8.self) } ?? text)
            else { return nil }
        }

        var title = IndexRecord.plainName(path)
        if format == .markdown {
            let searched = textData.map { String(decoding: $0, as: UTF8.self) } ?? text
            let document = MarkdownDocument(parsing: searched)
            if !document.title.isEmpty {
                title = String(document.title.prefix(300))
            }
        }

        let plainName = IndexRecord.plainName(path)
        guard matcher.allMatch(names: [title, plainName], text: text) else { return nil }

        let snippet = Self.snippet(of: text, matcher: matcher)
        let place: String?
        if format == .markdown || format == .excalidrawMarkdown {
            place = Self.heading(in: text, matcher: matcher)
        } else if let range = matcher.matches(in: text, most: 1).first {
            place = spans.first { $0.0.lowerBound <= range.lowerBound && range.lowerBound < $0.0.upperBound }?.1
                ?? spans.first?.1
        } else {
            place = nil
        }
        let shownPlace = place.flatMap { $0.isEmpty || $0 == title ? nil : $0 }
        return ToolSearchHit(
            path: path, title: title, kind: Self.kind(of: format, at: url).rawValue,
            modified: Date(timeIntervalSince1970: stamp.modified),
            snippet: snippet.text, place: shownPlace)
    }

    /// Bytes of the companion beside a file, for the privacy check. Nil
    /// when there is none. A companion that is there but cannot be read
    /// as a small regular file counts as private (fail closed), which the
    /// caller sees as empty data that `NotePrivacy` refuses... except
    /// empty data is not private, so unreadable is returned as one NUL
    /// byte, which `NotePrivacy` does refuse.
    private static func companionBytes(at url: URL) -> Data? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            return (errno == ENOENT || errno == ENOTDIR) ? nil : Data([0])
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: return nil
        case S_IFREG:
            guard info.st_size <= 5 * 1_048_576, let data = try? Data(contentsOf: url) else { return Data([0]) }
            return data
        default: return Data([0])
        }
    }

    private static func kind(of format: DocumentFormat, at url: URL) -> DocumentKind {
        guard format == .unknown else { return format.kind }
        return switch url.pathExtension.lowercased() {
        case "md", "markdown": .note
        case "txt": .text
        default: .other
        }
    }

    private static func isText(_ format: DocumentFormat) -> Bool {
        switch format {
        case .markdown, .plainText, .sourceCode, .csv, .tsv, .excalidraw, .excalidrawMarkdown: true
        case .png, .jpeg, .gif, .webp, .heic, .tiff, .pdf, .docx, .sqlite, .unknown: false
        }
    }

    // MARK: - Snippet and place

    /// About 20 to 40 words round the first match (title-only matches get
    /// the start of the text), on one line.
    private static func snippet(of text: String, matcher: TextMatcher) -> (text: String, matchAt: Int?) {
        var searchText = text
        searchText.makeContiguousUTF8()
        let body = Self.bodyStart(of: searchText)
        let bodyOffset = searchText.utf8.distance(from: searchText.startIndex, to: body)
        let match = matcher.matches(in: String(searchText[body...]), most: 1).first
        let center: String.Index
        if let match {
            center = searchText.utf8.index(
                searchText.startIndex,
                offsetBy: bodyOffset + match.lowerBound + (match.upperBound - match.lowerBound) / 2,
                limitedBy: searchText.endIndex) ?? searchText.endIndex
        } else if let match = matcher.matches(in: searchText, most: 1).first {
            center = searchText.utf8.index(
                searchText.startIndex, offsetBy: match.lowerBound,
                limitedBy: searchText.endIndex) ?? searchText.endIndex
        } else {
            center = body
        }
        // Grow by words: up to 14 before the match, 21 after, and never
        // more than about 600 characters either way (a CJK run has no
        // spaces, so words alone would take the whole file).
        var from = center
        var remaining = 14
        var cursor = center
        while remaining > 0, let gap = searchText[searchText.startIndex..<cursor].lastIndex(where: \.isWhitespace) {
            from = searchText.index(after: gap)
            cursor = gap
            remaining -= 1
            if searchText.utf8.distance(from: from, to: center) > 600 { break }
        }
        var to = center
        remaining = 21
        cursor = center
        while remaining > 0, let gap = searchText[cursor..<searchText.endIndex].firstIndex(where: \.isWhitespace) {
            to = gap
            cursor = searchText.index(after: gap)
            remaining -= 1
            if searchText.utf8.distance(from: center, to: to) > 600 { break }
        }
        let words = searchText[from..<to].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let clipped = String(words.split(separator: " ").prefix(40).joined(separator: " "))
        guard !clipped.isEmpty else { return ("", nil) }
        let hasBefore = searchText[..<from].contains { $0.isLetter || $0.isNumber }
        let hasAfter = searchText[to...].contains { $0.isLetter || $0.isNumber }
        return ((hasBefore ? "…" : "") + clipped + (hasAfter ? "…" : ""), nil)
    }

    private static func bodyStart(of text: String) -> String.Index {
        guard text.hasPrefix("---\n") || text.hasPrefix("---\r\n"),
              let fence = text.range(of: #"\r?\n(---|\.\.\.)[ \t]*(\r?\n|$)"#, options: .regularExpression)
        else { return text.startIndex }
        return fence.upperBound
    }

    /// The last Markdown heading at or before the first match, flattened
    /// and cut down. Nil when the match is above any heading.
    private static func heading(in text: String, matcher: TextMatcher) -> String? {
        var cut = text.endIndex
        if let match = matcher.matches(in: text, most: 1).first {
            cut = text.utf8.index(text.startIndex, offsetBy: match.lowerBound, limitedBy: text.endIndex) ?? text.endIndex
        }
        var found: String?
        var at = text.startIndex
        while at < cut {
            let lineEnd = text[at...].firstIndex(where: \.isNewline) ?? text.endIndex
            let line = text[at..<lineEnd]
            let trimmed = line.drop(while: { $0 == " " })
            let hashes = trimmed.prefix(while: { $0 == "#" })
            if (1...6).contains(hashes.count), trimmed.dropFirst(hashes.count).first == " " {
                let title = trimmed.dropFirst(hashes.count)
                    .trimmingCharacters(in: CharacterSet(charactersIn: " #\t"))
                    .split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !title.isEmpty { found = String(title.prefix(120)) }
            }
            at = lineEnd < cut ? text.index(after: lineEnd) : cut
        }
        return found
    }
}

extension IndexReader {
    /// Every indexed file's stamp, for comparing with the vault as it is.
    func itemStamps() async throws -> [String: String] {
        try await call { call in
            try read(call) { db in
                var stamps: [String: String] = [:]
                for row in try db.query("SELECT path, stamp FROM item") {
                    if let path = row.text(at: 0) { stamps[path] = row.text(at: 1) ?? "" }
                }
                return stamps
            }
        }
    }
}
