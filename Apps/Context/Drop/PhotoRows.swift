import AppKit
import ContextAI
import ContextDomain
import ContextStore
import Observation

/// A photo held over a table: it is read on this Mac, a model sorts the lines
/// into rows, and those are shown. Nothing is in any file until `add`.
@MainActor @Observable
final class PhotoRows {
    enum Stage: Equatable {
        /// Held for less than a moment: maybe it only passes by.
        case waiting
        case reading
        case ready
        /// Why there are no rows, in one sentence.
        case failed(String)
    }

    struct Row: Equatable, Identifiable {
        var id: Int
        /// As its note will be called.
        var name: String
        /// By the column's key as the table has it.
        var values: [String: SortedValue]
        var spot: PhotoSpot
        /// As they were read.
        var words: String
    }

    private(set) var stage = Stage.waiting { didSet { if stage != oldValue { onChange() } } }
    private(set) var rows: [Row] = []
    /// The photo was let go before the rows were there. They wait for a yes:
    /// nobody has seen them yet.
    var isLetGo = false { didSet { if isLetGo != oldValue { onChange() } } }
    /// Return is a yes. Not anymore once the person writes on.
    var addsWithReturn = true
    /// Another photo was let go meanwhile, and that one was not taken.
    var hasRefusedOther = false { didSet { if hasRefusedOther != oldValue { onChange() } } }
    static let oneAtATime = "One photo at a time: drop the other one again after this."

    let model: NoteTableModel
    /// What the table was when the photo came. Its line can be changed since.
    @ObservationIgnored private let source: PageParts.Source
    @ObservationIgnored private let folder: String
    /// Nil for a picture that is no file.
    let photo: URL?
    @ObservationIgnored private let picture: () -> Data?
    @ObservationIgnored private var taken: Data?
    @ObservationIgnored private var isTaken = false
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private var read: ReadPhoto?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// `picture` gives one that is no file, while it is being dragged.
    init(_ photo: URL?, on model: NoteTableModel, picture: @escaping () -> Data? = { nil }) {
        (self.photo, self.model, self.picture) = (photo, model, picture)
        (source, folder) = (model.source, model.plan.folder)
    }

    /// A picture that is no file is there only as long as the drag.
    func take() { if photo == nil, !isTaken { (taken, isTaken) = (picture(), true) } }

    /// The file to read, and whether it is a copy made for that.
    private func file() async throws -> (url: URL, isCopy: Bool) {
        if let photo { return (photo, false) }
        take()
        guard let data = taken else { throw ReadPhoto.Failure.noPhoto }
        taken = nil
        return (try await DropThing.file(of: data), true)
    }

    /// The lines with their passwords blacked out, by the same rule as the
    /// passages of any file.
    nonisolated static func covered(_ lines: [String]) -> [String] {
        CoveredPassages(lines.enumerated().map { Passage(id: String($0.offset), text: $0.element, place: "") }).texts.map(\.text)
    }

    /// `mayAsk` is the page's own check, asked again right before sending.
    func start(_ environment: DropEnvironment, textGuard: TextGuard, window: LargeJobWindowBox, mayAsk: @escaping @MainActor () -> Bool) {
        guard task == nil else { return }
        let model = model, photo = photo
        let sorter = RowSorter(client: environment.client(), textGuard: textGuard, coverLines: Self.covered, maxTokens: environment.maxTokens())
        let refusal: @Sendable () async -> AIActionError? = {
            guard await mayAsk() else { return .privateNote }
            return await model.keepsFromAI(photo: photo) ? .privateNote : nil
        }
        task = Task { [weak self] in
            await LargeJobWindow.$current.withValue(window) {
                do {
                    try await Task.sleep(for: environment.delay)
                    self?.stage = .reading
                    if let reason = await refusal() { throw reason }
                    guard let file = try await self?.file() else { return }
                    defer { if file.isCopy { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) } }
                    let read = try await environment.read(file.url)
                    try Task.checkCancellation()
                    guard !read.lines.isEmpty else { throw RowSortError.noRows }
                    let columns = await model.columnsForAI().filter { $0.words != ["true", "false"] }
                    let request = RowSortRequest(
                        noun: model.noun, lines: read.lines.map(\.text),
                        columns: columns.map { RowSortColumn(key: NoteTableModel.plain($0.column.key), title: $0.column.title, words: $0.words) })
                    let sorted = try await sorter.rows(of: request, refusal: refusal)
                    try Task.checkCancellation()
                    self?.show(sorted, read, columns.map(\.column))
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.stage = .failed(Self.sentence(error))
                }
            }
        }
    }

    func cancel() {
        task?.cancel()
        onChange = {}
    }

    private func show(_ sorted: [SortedRow], _ read: ReadPhoto, _ columns: [NoteTableModel.Column]) {
        self.read = read
        rows = sorted.enumerated().compactMap { index, row in
            guard let first = row.lines.first else { return nil }
            let spot = row.lines.dropFirst().reduce(read.lines[first].spot) { $0.union(read.lines[$1].spot) }
            var values: [String: SortedValue] = [:]
            for column in columns { values[column.key] = row.values[NoteTableModel.plain(column.key)] }
            // What the view asks of all its rows is no guess.
            for entry in model.plan.properties {
                guard case .text(let text) = entry.value, let column = model.columns.first(where: { NoteTableModel.plain($0.key) == NoteTableModel.plain(entry.key) }) else { continue }
                values[column.key] = SortedValue(text, isGuess: false)
            }
            return Row(id: index, name: Self.fileName(row.name), values: values, spot: spot, words: row.lines.map { read.lines[$0].text }.joined(separator: "\n"))
        }
        stage = rows.isEmpty ? .failed(RowSortError.noRows.message) : .ready
    }

    /// Makes the rows. True when they are there; else the table says why not.
    func add() -> Bool {
        guard stage == .ready, let read else { return false }
        guard model.source == source, model.plan.folder == folder else {
            model.notice = "This table shows other notes by now, so nothing was added. Drop the photo again."
            return false
        }
        let known = Set(model.plan.properties.map { NoteTableModel.plain($0.key) })
        let new = rows.map { row in
            var properties = model.plan.properties, guessed: [String] = []
            for column in model.columns where !known.contains(NoteTableModel.plain(column.key)) {
                guard let value = row.values[column.key] else { continue }
                let key = column.key.lowercased().hasPrefix("note.") ? String(column.key.dropFirst(5)) : column.key
                properties.append(PropertyEntry(key: key, value: .text(value.text)))
                if value.isGuess { guessed.append(PhotoSource.guess(key, value.text)) }
            }
            if !guessed.isEmpty { properties.append(PropertyEntry(key: PhotoSource.guessedKey, value: .list(guessed))) }
            // What a file's name can't say, or leaves out, is kept in the note.
            return DroppedRow(name: row.name, properties: properties, spot: row.spot, words: row.words == row.name ? "" : row.words)
        }
        return model.add(new, photo: photo.flatMap(model.inVault).map { .inVault(path: $0) } ?? .new(name: read.name, data: read.data))
    }

    var count: String { rows.count == 1 ? "1 row" : "\(rows.count) rows" }

    /// The line below the rows.
    var sentence: String {
        switch stage {
        case .waiting: ""
        case .reading: "Reading the photo…" + (hasRefusedOther ? " " + Self.oneAtATime : "")
        case .ready:
            (isLetGo ? "\(count) read in the photo. " : "Let go to add \(count). ") + (hasRefusedOther ? Self.oneAtATime : rows.count == 1 ? "It keeps a link to its spot in the photo." : "Each keeps a link to its spot in the photo.")
        case .failed(let why): why + " Nothing was added."
        }
    }

    /// The words as a file can be called: without the signs a name can't have.
    static func fileName(_ words: String) -> String {
        var name = words.replacingOccurrences(of: ": ", with: " – ")
        for (sign, other) in ["[": "(", "]": ")", "#": "", "^": "", "|": "-", "/": "-", "\\": "-", ":": "-"] { name = name.replacingOccurrences(of: sign, with: other) }
        name = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        name = name.split(separator: " ").joined(separator: " ")
        while name.count > 100 || name.utf8.count > 180 { name.removeLast() }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return name.isEmpty ? "Row" : name
    }

    static func sentence(_ error: Error) -> String {
        switch error {
        case let error as RowSortError: error.message
        case let error as AIActionError: error.message
        case let error as ModelError: error.message
        default: "The photo couldn’t be read."
        }
    }
}
