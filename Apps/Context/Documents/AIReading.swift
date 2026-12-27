import ContextDocuments
import ContextDomain
import ContextStore
import ContextVault
import Darwin
import Foundation

/// What an AI gets of one file, and why it gets nothing if that is so.
///
/// It is found the way `read_file` finds it: the same readers, the same rule
/// for companions and the same black-outs. `AIReadingToolTests` compares the
/// two, because the tools' own gate is in a module the app doesn't have.
struct AIReading: Sendable {
    struct Row: Identifiable, Equatable, Sendable {
        let id: String
        let place: String
        /// The first of its place, which is written above it.
        let startsPlace: Bool
        /// What the AI gets. Of a part that is left out, the part's own words.
        let text: String
        let length: Int
        let isLeftOut: Bool
    }

    enum Standing: Equatable, Sendable {
        /// All of it goes out, but for the parts that are left out.
        case shared
        /// A note has the name the marks need. All goes out.
        case nameTaken(String)
        /// The person's switch.
        case kept
        /// The file's own text, or a note about it, says "private".
        case saysPrivate(inNote: Bool)
        /// The file changed since. So many marks don't fit any more.
        case changed(lost: Int)
        case movedFrom([Companion])
        case notFullyChecked
        /// The path of the note that can't be trusted.
        case damaged(String)
        /// It never reaches an AI, or not in this place.
        case never(String)
        /// It can't be read, so nothing is sent.
        case problem(String, mayRetry: Bool)

        /// Something of the file goes to AIs.
        var isOut: Bool {
            switch self {
            case .shared, .nameTaken: true
            default: false
            }
        }
    }

    let path: String
    let kind: DocumentKind
    /// `read_note` reads it: any Markdown file.
    var isNote = false
    var hash = ""
    var standing: Standing
    var rows: [Row] = []
    /// As its reader gave them, for the marks and for the outlines on a page.
    var pages = PagePassages([])
    var companion: Companion?
    /// Passwords and keys that are blacked out.
    var secrets = 0
    /// Where they are on the pages.
    var secretAreas: [PassageArea] = []
    /// Only its name, kind and size go out.
    var isNameOnly = false

    var leftOut: Set<String> { Set(rows.lazy.filter(\.isLeftOut).map(\.id)) }

    /// Parts can be left out and put back.
    var canMark: Bool {
        guard !isNameOnly, !rows.isEmpty else { return false }
        return switch standing {
        case .shared, .changed: true
        default: false
        }
    }

    var canKeep: Bool {
        switch standing {
        case .shared, .kept, .changed: true
        default: false
        }
    }

    /// The marks for these parts, next to those that are there already.
    func marks(leaving ids: Set<String>) -> [String] { pages.all.filter { ids.contains($0.id) }.map(\.mark) }
}

/// A file's passages, and which are on which page. Made off the main thread:
/// a long PDF has thousands.
struct PagePassages: Sendable {
    let all: [Passage]
    let byPage: [Int: [Passage]]

    static let none = PagePassages([])

    init(_ passages: [Passage]) {
        all = passages
        byPage = passages.reduce(into: [:]) { pages, passage in
            for page in Set(passage.areas.map(\.page)) { pages[page, default: []].append(passage) }
        }
    }
}

/// Finds out what an AI gets, and saves what the person decides, on a thread
/// of its own.
actor AIReadingDesk {
    private let queue = DispatchSerialQueue(label: "context.library.ai-reading", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Hashing and reading a file keep a thread busy, also in others' code.
    private final class Executor: TaskExecutor {
        let queue: DispatchSerialQueue
        init(_ queue: DispatchSerialQueue) { self.queue = queue }

        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
        }
    }

    /// The last one, which is good until the file changes.
    private var last: OpenedDocument?
    /// For tests: how many files were read.
    private(set) var opened = 0

    private static let largestText = 20 * 1_048_576

    func apply(_ command: CompanionCommand, in workspace: Workspace) throws -> CompanionSaved? {
        guard case .companion(let saved) = try workspace.apply(.companion(command)) else { return nil }
        return saved
    }

    func forget() { last = nil }

    /// For tests: runs after a reading is worked out and before it is handed
    /// back, so a test can make one reading arrive late.
    private var beforeAnswering: (@Sendable () async -> Void)?
    func hold(_ pause: (@Sendable () async -> Void)?) { beforeAnswering = pause }

    /// `shown` is what the pane has read already. PDFs and pictures come from
    /// nowhere else, because each reading of them is a long job.
    func read(_ path: String, in workspace: Workspace, shown: OpenedDocument?) async -> AIReading {
        let reading = await work(out: path, in: workspace, shown: shown)
        await beforeAnswering?()
        return reading
    }

    private func work(out path: String, in workspace: Workspace, shown: OpenedDocument?) async -> AIReading {
        let vault = workspace.vault, url = vault.url(forRelativePath: path)
        let kind = shown?.file.kind ?? (try? DocumentRecognizer.recognize(url).kind) ?? .other
        func nothing(_ standing: AIReading.Standing) -> AIReading { AIReading(path: path, kind: kind, standing: standing) }

        let parts = path.split(separator: "/")
        if parts.first?.lowercased() == "clipboard" { return nothing(.never("AIs never get what is in Clipboard.")) }
        if parts.contains(where: { $0.hasPrefix(".") }) { return nothing(.never("AIs never get what is in a hidden folder.")) }

        // The person's own list, in Settings: folders and tags.
        guard let hidden = try? vault.hiddenFromAIs() else { return nothing(.never(HiddenListError.messageForPerson)) }
        if hidden.hides(at: url) { return nothing(.never("You keep this place from AIs, so they get nothing from this file.")) }

        let rule = CompanionRule(vault: vault)
        do {
            let document = try await document(at: url, shown: shown)
            try Task.checkCancellation()
            var reading = AIReading(path: path, kind: document.file.kind, hash: document.file.hash, standing: .shared)
            reading.isNote = ["md", "markdown"].contains(url.pathExtension.lowercased())
            reading.isNameOnly = document.isNameOnly
            if let sentence = Self.ownText(of: document.file, hidden) {
                reading.standing = sentence
                return reading
            }
            let verdict = rule.verdict(for: url, hash: document.file.hash)
            (reading.standing, reading.companion) = standing(of: url, document, in: workspace, hidden, verdict)
            var marks: LeaveOut?
            switch verdict {
            case .whole: marks = .nothing
            case .parts(let ids, let hash): marks = LeaveOut(ids: ids, sourceHash: hash)
            case .unclear, .hidden: break
            }
            Self.fill(&reading, from: document, marks: marks)
            return reading
        } catch let error as DocumentError {
            if case .tooLarge(let limit) = error {
                return nothing(.problem("AIs can’t read this file, because it is larger than \(limit / 1_048_576) MB.", mayRetry: false))
            }
            return nothing(.problem(error.message, mayRetry: error == .changedWhileReading))
        } catch let error as VisualDocumentError {
            return nothing(.problem(error.message, mayRetry: true))
        } catch is CancellationError {
            return nothing(.problem("", mayRetry: false))
        } catch {
            return nothing(.problem("Context can’t read this file.", mayRetry: true))
        }
    }

    private func document(at url: URL, shown: OpenedDocument?) async throws -> OpenedDocument {
        for known in [shown, last].compactMap(\.self) where known.file.url.path == url.path {
            if (try? known.file.checkUnchanged()) != nil { return known }
        }
        last = nil
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw DocumentError.notFound }
        let most = HandoverLimits().fileBytes
        guard info.st_size <= most else { throw DocumentError.tooLarge(limit: most) }
        opened += 1
        let document = try await withTaskExecutorPreference(Executor(queue)) { try await DocumentRegistry.context.open(url) }
        last = document
        return document
    }

    /// As the tools read it: all of it has to be UTF-8.
    private static func decode(_ data: Data) -> String? {
        String(validating: data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data, as: UTF8.self)
    }

    /// The words nobody can see on a page, by their place. Only to show them
    /// to the person: these passages have other ids, so none of them is ever
    /// marked.
    func hiddenWords(in document: OpenedDocument) async throws -> [String: String] {
        let reader = DocumentRegistry([PDFReader(includesHiddenText: true)])
        let found = try await withTaskExecutorPreference(Executor(queue)) { try await reader.open(document.file.url) }
        guard found.file.hash == document.file.hash else { throw DocumentError.changedWhileReading }
        return found.passagesForPerson.filter { $0.id.hasPrefix("h") }.reduce(into: [:]) { words, passage in
            words[passage.place, default: ""] += (words[passage.place] == nil ? "" : "\n") + passage.text
        }
    }

    /// What a text file says about itself comes before any companion.
    private static func ownText(of file: DocumentFile, _ hidden: HiddenFromAIs) -> AIReading.Standing? {
        let isText = switch file.format {
        case .markdown, .plainText, .sourceCode, .csv, .tsv, .excalidraw, .excalidrawMarkdown: true
        case .png, .jpeg, .gif, .webp, .heic, .tiff, .pdf, .docx, .sqlite, .unknown:
            ["md", "markdown"].contains(file.url.pathExtension.lowercased())
        }
        guard isText else { return nil }
        guard file.size <= largestText else {
            return .never("AIs can’t read this file, because it is larger than \(largestText / 1_048_576) MB.")
        }
        guard let data = try? file.data(limit: largestText), let text = decode(data) else {
            return .never("Context can’t read all of this file as text, so AIs don’t get it.")
        }
        if Companion.isCompanion(text) { return .never("This note says what AIs may read of another file. They never get it.") }
        return hidden.hides(data: data) ? .saysPrivate(inNote: false) : nil
    }

    /// `verdict` decides whether anything goes out. This only finds the words
    /// for it, and where it can't, nothing may look shared.
    private func standing(
        of url: URL, _ document: OpenedDocument, in workspace: Workspace, _ hidden: HiddenFromAIs, _ verdict: CompanionRule.Verdict
    ) -> (AIReading.Standing, Companion?) {
        let store = CompanionStore(base: workspace.vault, linkedFolders: workspace.linkedFolders), hash = document.file.hash
        let place = (try? store.location(for: url)).flatMap(workspace.vault.relativePath) ?? ""
        let found: CompanionStore.Lookup
        do { found = try store.find(for: url, fileHash: hash) } catch CompanionError.damaged {
            return (.damaged(place), nil)
        } catch CompanionError.unreadable { return (.damaged(place), nil) } catch {
            return (.never("Context can’t save marks for a file here, so AIs don’t get it."), nil)
        }
        switch (found, verdict) {
        case (.none, .whole): return (.shared, nil)
        case (.nameTaken, .whole): return (.nameTaken(place), nil)
        case (.nameTaken, _): return (.saysPrivate(inNote: true), nil)
        case (.found(let companion), .whole): return (.shared, companion)
        case (.found(let companion), .parts(let ids, let marked)):
            let fits = (try? document.passagesForAI(leaving: LeaveOut(ids: ids, sourceHash: marked))) != nil
            return (fits ? .shared : .changed(lost: Self.lost(companion, in: document)), companion)
        case (.found(let companion), .hidden) where hidden.hides(data: Data(companion.document.text.utf8)):
            var open = companion.document
            open.setValue(nil, for: "private")
            return (hidden.hides(data: Data(open.text.utf8)) ? .saysPrivate(inNote: true) : .kept, companion)
        case (.found(let companion), .unclear): return (.changed(lost: Self.lost(companion, in: document)), companion)
        case (.movedFrom(let companions), _): return (.movedFrom(companions), nil)
        case (.notFullyChecked, _): return (.notFullyChecked, nil)
        default: return (.damaged(place), nil)
        }
    }

    private static func lost(_ companion: Companion, in document: OpenedDocument) -> Int {
        let there = Set(document.passagesForPerson.map(\.mark))
        return companion.leaveOut.count { !there.contains($0) }
    }

    private static func fill(_ reading: inout AIReading, from document: OpenedDocument, marks: LeaveOut?) {
        let all = document.passagesForPerson
        reading.pages = PagePassages(all)
        var left: Set<String> = []
        if let marks, reading.standing.isOut {
            left = Set(all.lazy.filter(marks.leavesOut).map(\.id))
        } else if let companion = reading.companion {
            // A mark is shown only where the same words are in the same place.
            // The person confirms these before anything goes out.
            let known = Set(companion.leaveOut)
            left = Set(all.lazy.filter { known.contains($0.mark) }.map(\.id))
        }
        let covered = CoveredPassages(all.filter { !left.contains($0.id) })
        reading.secrets = covered.secrets.reduce(into: Set<Int>()) { $0.formUnion($1) }.count
        reading.secretAreas = covered.areasToCover ?? []
        var kept = covered.passages.makeIterator(), place: String?
        reading.rows = all.map { passage in
            let isLeftOut = left.contains(passage.id)
            let text = isLeftOut ? passage.text : kept.next()?.text ?? ""
            defer { place = passage.place }
            return AIReading.Row(
                id: passage.id, place: passage.place, startsPlace: place != passage.place, text: text, length: text.count, isLeftOut: isLeftOut)
        }
    }
}
