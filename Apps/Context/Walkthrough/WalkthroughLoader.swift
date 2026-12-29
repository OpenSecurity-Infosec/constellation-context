import ContextDocuments
import ContextDomain
import ContextVault
import Foundation
import InkCore

/// What a pane shows, read and ready.
enum WalkthroughContent: Sendable {
    case picture(PagePicture)
    case board(BoardFile)
    case table(WalkthroughTable)
    case words(String, isCode: Bool)
    case word(DocumentFile)
    /// Instead of the file, one sentence.
    case sentence(String)

    static let gone = "This isn’t in Context anymore."
    static let notReady = "Context is getting ready to read pictures on this Mac. This can take a few minutes."
}

/// The rows of one table, after the filter.
struct WalkthroughTable: Sendable {
    var columns: [TableColumn]
    var rows: [[TableCell]]
    /// Columns of ids, names and addresses, in the fixed-width face.
    var monospaced: Set<Int>
    var marked: Int?
    /// Such as that the row is not there.
    var remark: String?
}

/// Reads the files of a walkthrough with the readers the Library uses, away
/// from the main thread. Asks `ShownFileGate` before a file is read and again
/// before it is given out.
actor WalkthroughLoader {
    private let queue = DispatchSerialQueue(label: "context.walkthrough", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static let mostRows = 2_000
    private static let longestText = 50_000

    private let gate: ShownFileGate
    private let finder: FileFinder
    private let helper: ReaderHelper
    private let canShow: @MainActor @Sendable (URL) -> Bool
    /// Pictures and PDFs as they were opened. Finding their words is slow, so
    /// going back a step doesn't do it again while the file is the same.
    private var known: [String: OpenedDocument] = [:]

    init(gate: ShownFileGate, own: OwnDatabases = .standard, helper: ReaderHelper = ReaderHelper(),
         canShow: @escaping @MainActor @Sendable (URL) -> Bool = { _ in true }) {
        self.canShow = canShow
        (self.gate, self.helper) = (gate, helper)
        finder = FileFinder(own: own, helper: helper)
    }

    func load(_ pane: Walkthrough.Pane) async throws -> WalkthroughContent {
        guard let allowed = gate.open(pane.path), await canShow(allowed.url) else { return .sentence(WalkthroughContent.gone) }
        guard let file = allowed.file else { return .sentence("This file is too large to show here.") }
        let content: WalkthroughContent
        do { content = try await read(file, pane) } catch is CancellationError { throw CancellationError() } catch VisualDocumentError.visionNotReady {
            content = .sentence(WalkthroughContent.notReady)
        } catch {
            // Never a system message, which could name a path.
            content = .sentence((error as? DocumentError)?.message ?? (error as? VisualDocumentError)?.message
                ?? (error as? TableError)?.message ?? (error as? BoardFileError)?.errorDescription ?? "Context can’t open this file.")
        }
        try Task.checkCancellation()
        // Hidden, or another file, since it was read.
        guard gate.open(pane.path)?.url == allowed.url, await canShow(allowed.url) else { return .sentence(WalkthroughContent.gone) }
        guard (try? file.checkUnchanged()) != nil else { return .sentence("This file changed while it was read. Go back and forward to see it.") }
        return content
    }

    /// Forgets the files that are not in `paths`.
    func keep(_ paths: Set<String>) { known = known.filter { paths.contains($0.key) } }

    private func read(_ file: DocumentFile, _ pane: Walkthrough.Pane) async throws -> WalkthroughContent {
        switch file.kind {
        case .image, .pdf:
            let document = try await document(file, pane.path)
            // Sharp on a large display, and when it is drawn larger.
            let side = min(PagePicture.maxLongSide, Int(2_000 * max(1, min(pane.zoom ?? 1, 2))))
            if file.kind == .pdf {
                let count = try await helper.pageSizes(of: document).count
                guard (pane.page ?? 1) <= count else {
                    return .sentence("This PDF has \(count == 1 ? "1 page" : "\(count) pages"), so there is no page \(pane.page ?? 1).")
                }
            }
            return .picture(try await helper.picture(ofPage: pane.page ?? 1, in: document, longSide: side))
        case .board:
            return .board(try BoardFile(try file.data(limit: BoardFile.maximumBytes)))
        case .table: return .table(try await Self.table(file.url, pane))
        case .word:
            let isPreviewed = await QuickLookPane.canPreview(name: file.name, format: file.format)
            return isPreviewed ? .word(file) : .sentence("This file can’t be shown here.")
        case .note, .text, .code:
            guard var text = ShownFileGate.decode(try file.data(limit: 20 * 1_048_576)) else { return .sentence("Context can’t read this file.") }
            if file.kind == .note { text = MarkdownDocument(parsing: text).body }
            let isCut = text.count > Self.longestText
            return .words(isCut ? text.prefix(Self.longestText) + "…" : text, isCode: file.kind == .code)
        case .other: return .sentence("This file can’t be shown here.")
        }
    }

    private func document(_ file: DocumentFile, _ path: String) async throws -> OpenedDocument {
        if let document = known[path], document.file.hash == file.hash, (try? document.file.checkUnchanged()) != nil { return document }
        let found = try await finder.find(file.url, onChange: {})
        switch found.content {
        case .pdf(let document, _), .picture(let document, _):
            // The one that was allowed, not one that took its place since.
            guard document.file.hash == file.hash else { throw DocumentError.changedWhileReading }
            known[path] = document
            return document
        // The finder tells errors as sentences only.
        case .problem(VisualDocumentError.visionNotReady.message): throw VisualDocumentError.visionNotReady
        case .problem(let sentence): throw TableError(sentence)
        default: throw DocumentError.changedWhileReading
        }
    }

    // MARK: - Tables

    static func table(_ url: URL, _ pane: Walkthrough.Pane) async throws -> WalkthroughTable {
        let file = try await TableFiles.open(url)
        do {
            let table = try await table(in: file, pane)
            await file.close()
            return table
        } catch {
            await file.close()
            throw error
        }
    }

    private static func table(in file: any TableFile, _ pane: Walkthrough.Pane) async throws -> WalkthroughTable {
        // The first table that has the column, or simply the first.
        var chosen: (name: String, shape: TableShape)?
        for info in try await file.tables() where info.problem == nil {
            let shape = try await file.shape(of: info.name)
            guard pane.filter == nil || shape.columns.contains(where: { $0.name == pane.filter?.column }) else { continue }
            chosen = (info.name, shape)
            break
        }
        guard let (name, shape) = chosen else {
            throw TableError(pane.filter == nil ? "This file has no tables." : "No table in this file has that column.")
        }
        let filter = pane.filter.map { filter in
            let op: TableFilterOperator = switch filter.comparison {
            case .contains: .contains
            case .isEqual: .isEqual
            case .greaterThan: .greaterThan
            case .lessThan: .lessThan
            }
            return TableFilter(column: filter.column, op: op, value: filter.value)
        }
        var rows: [[TableCell]] = []
        var isAll = false
        while rows.count < mostRows {
            try Task.checkCancellation()
            let page = try await file.page(table: name, offset: rows.count, sort: nil, filter: filter)
            rows += page.rows
            if let problem = page.problem { throw problem }
            if page.rows.count < 200 { isAll = true; break }
        }
        var table = WalkthroughTable(
            columns: shape.columns, rows: rows,
            monospaced: await TablePaneModel.monospaced(Array(rows.prefix(200)), columns: shape.columns))
        if rows.isEmpty { table.remark = filter == nil ? "This table is empty." : "No rows match." }
        if !isAll { table.remark = "The first \(mostRows.formatted()) rows." }
        if case .row(let id)? = pane.point, !rows.isEmpty {
            let column = shape.columns.firstIndex { $0.name.lowercased() == "id" } ?? 0
            let found = rows.indices.filter { rows[$0].indices.contains(column) && rows[$0][column].displayText == id }
            switch found.count {
            case 1: table.marked = found[0]
            case 0: table.remark = isAll ? "The row to point at isn’t here." : "The row to point at isn’t in the first \(mostRows.formatted()) rows."
            // Marking one of them would be a guess.
            default: table.remark = "\(found.count.formatted()) rows go by that name, so none is marked."
            }
        }
        return table
    }
}
