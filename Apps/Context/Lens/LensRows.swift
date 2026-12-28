import AppKit
import ContextAI
import ContextDomain
import ContextIndex
import ContextVault

/// One row of a table of notes that the page draws itself (board 3). Its words
/// are not in the page's text: they are from another note, so that note is
/// asked about before a model gets them or somebody else sees them.
struct LensRow {
    var path: String
    var passage: LensPassage
    /// Left edges and widths of its cells, from the row's own left edge.
    var columns: [CGFloat]
    /// How serious a cell is, as the table shows it.
    var dots: [Int: ThemeToken]
    var height: CGFloat
    /// The index knows it as hidden from AIs.
    var isHidden: Bool
    /// A cell of it is a password or key.
    var isSecret: Bool
    /// The hash of the page's own line that the table stands for.
    var line = ""

    @MainActor
    init(_ row: NoteRow, in model: NoteTableModel, _ metrics: NoteTableMetrics, widths: [CGFloat]) {
        let words = model.columns.map { model.text(row, $0) }
        path = row.path
        // As the table shows them: a guess says that it is one.
        passage = LensPassage(row: model.columns.map { model.shownText(row, $0) }, columns: model.columns.map(\.title))
        height = metrics.row - 4 * metrics.scale
        isHidden = row.isHiddenFromAI
        // With its column's name: that is what gives a password away.
        isSecret = !BlackOut.cover(zip(model.columns, words).map { "\($0.title): \($1)" }.joined(separator: "\n")).spots.isEmpty
        var x = metrics.inset
        (columns, dots) = ([], [:])
        for (index, column) in model.columns.enumerated() where widths.indices.contains(index) {
            columns += [x, max(1, widths[index] - 10 * metrics.scale)]
            x += widths[index]
            if model.isRanked(column) { dots[index] = CellText.rank(words[index])?.token }
        }
    }

    /// Which of these notes an AI may read as they are on the disk now. One
    /// that isn't there may not be.
    static func open(_ paths: [String], in vault: BaseVault) async -> [String: Bool] {
        var out: [String: Bool] = [:]
        for path in paths where out[path] == nil {
            guard !Task.isCancelled else { break }
            let file = vault.root.appendingPathComponent(path)
            let isPrivate = await StretchExtension.isPrivate(file, in: vault)
            out[path] = !isPrivate && FileManager.default.fileExists(atPath: file.path)
        }
        return out
    }
}
