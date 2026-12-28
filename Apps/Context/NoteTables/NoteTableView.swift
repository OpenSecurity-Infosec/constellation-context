import AppKit
import ContextDomain
import ContextIndex
import SwiftUI

/// The sizes of a table on a page, read off its board at text size 18. They
/// grow with the text.
struct NoteTableMetrics: Equatable {
    var scale: CGFloat
    /// The column of text the table stands in.
    var width: CGFloat
    /// The page has no margin for an AI's reasons, so they are below the rows.
    var hasReasons = false

    /// The chosen row reaches this far past the text on both sides.
    var inset: CGFloat { 14 * scale }
    var heading: CGFloat { max(32, 32 * scale) }
    var headerTop: CGFloat { 14 * scale }
    var header: CGFloat { 20 * scale }
    var rowsTop: CGFloat { 8 * scale }
    var row: CGFloat { 40 * scale }
    var footTop: CGFloat { 12 * scale }
    var foot: CGFloat { 22 * scale }
    var card: CGFloat { 72 * scale }
    var cardGap: CGFloat { 8 * scale }
    var stackGap: CGFloat { 12 * scale }

    /// Where the first row starts.
    var top: CGFloat { heading + headerTop + header + rowsTop }

    @MainActor func height(_ model: NoteTableModel) -> CGFloat {
        if model.problem != nil { return heading + headerTop + 2 * header }
        guard model.look == .board, model.total != nil else { return top + CGFloat(model.expectedRows) * row + model.places(self).reasonsHeight + footTop + foot }
        let most = CGFloat(max(1, model.stacks.map { model.cut($0.rows).count }.max() ?? 1))
        return top + most * card + (most - 1) * cardGap + footTop + foot
    }

    @MainActor func reasons(below path: String, _ model: NoteTableModel) -> [NoteTablePlaces.Reason] {
        guard hasReasons, !model.held.isEmpty else { return [] }
        return model.places(self).reasons[path] ?? []
    }

    /// The name has what the others leave. Each of those is as wide as what is
    /// in it, within limits, so that the columns line up as on the board.
    @MainActor func widths(_ model: NoteTableModel) -> [CGFloat] { model.places(self).widths }

    @MainActor fileprivate func measuredWidths(_ model: NoteTableModel) -> [CGFloat] {
        guard !model.columns.isEmpty else { return [] }
        let font = NSFont.systemFont(ofSize: 16 * scale), small = NSFont.systemFont(ofSize: 13 * scale)
        func measure(_ text: String, _ font: NSFont) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
        let wide = model.columns.firstIndex(where: \.isName) ?? 0
        var widths = model.columns.enumerated().map { index, column -> CGFloat in
            guard index != wide else { return 0 }
            let dot: CGFloat = model.isRanked(column) ? 16 * scale : 0
            let cells = model.shown.prefix(200).map { row -> CGFloat in
                let held = model.held.isEmpty ? nil : model.held[NoteTableModel.Cell(path: row.path, column: column.key)]
                return measure(model.shownText(row, column), font) + dot + (held.map { measure(model.text($0.new, column), font) + 10 * scale } ?? 0)
            }.max() ?? 0
            let isLast = index == model.columns.count - 1
            let least = (isLast ? 80 : model.isRanked(column) ? 110 : 120) * scale
            return min(220 * scale, max(least, ceil(max(cells, measure(column.title, small))) + (isLast ? 6 : 30) * scale))
        }
        let others = widths.reduce(0, +), most = width - min(width * 0.4, 260 * scale)
        if others > most, others > 0 { widths = widths.map { $0 * most / others } }
        widths[wide] = width - widths.reduce(0, +)
        return widths
    }

    /// Where a cell is, in the table's own place.
    @MainActor func frame(of cell: NoteTableModel.Cell, in model: NoteTableModel) -> CGRect? {
        let places = model.places(self)
        guard let row = places.rows[cell.path], let column = model.columns.firstIndex(where: { $0.key == cell.column }) else { return nil }
        return CGRect(x: inset + places.widths[..<column].reduce(0, +), y: places.tops[row], width: places.widths[column], height: self.row)
    }
}

/// Where the rows and columns of a table are. All its words are measured for
/// that, so the model keeps it until one of them changes: it is asked for
/// with each key typed on the page.
struct NoteTablePlaces {
    typealias Reason = (cell: HeldCell, height: CGFloat)

    var widths: [CGFloat]
    /// By path, in the order of the rows shown.
    var rows: [String: Int] = [:]
    var tops: [CGFloat] = []
    /// Below the row of that path.
    var reasons: [String: [Reason]] = [:]
    var reasonsHeight: CGFloat = 0

    @MainActor init(_ model: NoteTableModel, _ metrics: NoteTableMetrics) {
        widths = metrics.measuredWidths(model)
        var y = metrics.top
        for row in model.shown {
            rows[row.path] = rows[row.path] ?? tops.count
            tops.append(y)
            y += metrics.row
            guard metrics.hasReasons, !model.held.isEmpty else { continue }
            let below = model.held(in: row.path).filter { !$0.why.isEmpty }.map { ($0, HeldReason.height($0.why, width: metrics.width)) }
            guard !below.isEmpty else { continue }
            reasons[row.path] = below
            let height = below.reduce(0) { $0 + $1.1 }
            y += height
            reasonsHeight += height
        }
    }
}

/// A table of notes on the page (board 3), or the same notes as a board.
struct NoteTableView: View {
    @Bindable var model: NoteTableModel
    var metrics: NoteTableMetrics
    /// Shows the words a cell can have, below it.
    var choose: (NoteTableModel.Cell) -> Void = { _ in }
    @State private var dragged: (path: String, by: CGSize)?
    @State private var target: String?

    private var s: CGFloat { metrics.scale }

    var body: some View {
        // Reading the theme here makes the table draw again when it changes.
        let _ = ContextTheme.current
        VStack(alignment: .leading, spacing: 0) {
            heading.frame(height: metrics.heading)
            if let problem = model.problem {
                Text(problem)
                    .font(.system(size: 15 * s)).foregroundStyle(Color.ctx(.secondary)).lineLimit(2)
                    .padding(.top, metrics.headerTop)
                    .accessibilityIdentifier("note.table.problem")
            } else {
                if model.look == .board { board } else { table }
                foot
            }
        }
        .padding(.horizontal, metrics.inset)
        .frame(width: metrics.width + 2 * metrics.inset, height: metrics.height(model), alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.title)
        .accessibilityIdentifier("note.table")
    }

    // MARK: Above the rows

    private var heading: some View {
        HStack(spacing: 0) {
            Text(model.title)
                .font(.system(size: 16 * s, weight: .semibold)).foregroundStyle(Color.ctx(.text))
                .lineLimit(1).truncationMode(.middle)
                .accessibilityAddTraits(.isHeader)
            if model.problem == nil, let total = model.total {
                Text(total.formatted() + (model.isTruncated ? "+" : ""))
                    .font(.system(size: 16 * s)).foregroundStyle(Color.ctx(.secondary))
                    .padding(.leading, 14 * s)
                    .accessibilityLabel("\(total) notes")
            }
            Spacer(minLength: 12)
            if model.problem == nil, model.group != nil {
                CtxSegmented(options: NoteTableModel.Look.allCases, title: \.rawValue, selection: $model.look, label: "Show as", scale: max(1, s), minWidth: 66)
                    .fixedSize()
                    .accessibilityIdentifier("note.table.look")
            }
        }
    }

    // MARK: Table

    private var table: some View {
        let widths = metrics.widths(model), shown = model.shown
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(zip(model.columns, widths)), id: \.0.id) { column, width in
                    header(column).frame(width: width, height: metrics.header, alignment: .leading)
                }
            }
            .padding(.top, metrics.headerTop)
            .padding(.bottom, metrics.rowsTop)
            ForEach(Array(shown.enumerated()), id: \.element.path) { index, row in
                line(row, widths, isLast: index == shown.count - 1)
                ForEach(metrics.reasons(below: row.path, model), id: \.cell.key) { cell, height in
                    HeldReasonLine(cell: cell).frame(width: metrics.width, height: height, alignment: .leading)
                }
            }
            // Until the notes are read there is only the room they will need.
            if model.total == nil { Color.clear.frame(height: CGFloat(model.expectedRows) * metrics.row) }
        }
    }

    private func header(_ column: NoteTableModel.Column) -> some View {
        let sort = model.sort?.key == column.key ? model.sort : nil
        return Button { model.sort(by: column) } label: {
            HStack(spacing: 4) {
                Text(column.title).lineLimit(1)
                if let sort { Image(systemName: sort.descending ? "chevron.down" : "chevron.up").font(.system(size: 9 * s, weight: .semibold)) }
            }
            .font(.system(size: 13 * s)).foregroundStyle(Color.ctx(.secondary))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(column.title)
        .accessibilityValue(sort.map { $0.descending ? "Sorted down" : "Sorted up" } ?? "")
        .accessibilityHint("Sorts the table")
    }

    private func line(_ row: NoteRow, _ widths: [CGFloat], isLast: Bool) -> some View {
        let isPointed = model.pointed == row.path || model.editing?.path == row.path
        return HStack(spacing: 0) {
            ForEach(Array(zip(model.columns, widths)), id: \.0.id) { column, width in
                cell(row, column).frame(width: width, height: metrics.row, alignment: .leading)
            }
        }
        .frame(height: metrics.row)
        .background(alignment: .top) {
            // The line under a row, and the light over the line above it.
            Rectangle().fill(Color.ctx(.lineSoft)).frame(height: isLast ? 0 : 1).offset(y: metrics.row - 0.5)
        }
        .background {
            RoundedRectangle(cornerRadius: CtxMetrics.tileRadius, style: .continuous)
                .fill(isPointed ? Color.ctx(.panel) : .clear)
                .padding(.horizontal, -metrics.inset)
                .offset(y: -2 * s)
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { model.pointed = row.path } else if model.pointed == row.path { model.pointed = nil }
        }
        .contextMenu {
            Button("Open Note") { model.open?(row.path) }
            ForEach(model.held(in: row.path), id: \.key) { cell in
                Divider()
                if model.heldPartly.contains(cell.key) {
                    // Keep would also write words this page doesn't show.
                    Button("See All of \(cell.agent)’s Change") { model.open?(row.path) }
                } else {
                    Button("Keep \(cell.agent)’s Change") { model.decide?(cell.key, true) }
                }
                Button("Undo \(cell.agent)’s Change") { model.decide?(cell.key, false) }
            }
            if model.hasGuess(row) { Button("Keep the Guesses") { model.keepGuesses(of: row.path) } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.name)
    }

    @ViewBuilder
    private func cell(_ row: NoteRow, _ column: NoteTableModel.Column) -> some View {
        let place = NoteTableModel.Cell(path: row.path, column: column.key), text = model.text(row, column), isGuess = model.isGuess(row, column)
        let held = model.held[place], next = held.map { model.text($0.new, column) }
        if model.editing == place {
            CellField(text: $model.draft, prompt: column.title, size: 16 * s) { model.finish(place) } done: { model.onDone?() } cancel: { model.cancel() }
            .padding(.trailing, 8 * s)
        } else {
            Button {
                if column.isFile { model.press(row) } else if model.choices(column).isEmpty { model.edit(place) } else { choose(place) }
            } label: {
                HStack(spacing: 7 * s) {
                    if model.isRanked(column), let rank = CellText.rank(next ?? text) {
                        Circle().fill(Color.ctx(rank.token)).frame(width: 9 * s, height: 9 * s).accessibilityHidden(true)
                    }
                    if let next {
                        // As the page has a change: the old word struck, the new one on green.
                        if !text.isEmpty { Text(text).font(.system(size: 16 * s)).strikethrough().lineLimit(1).foregroundStyle(Color.ctx(.tertiary)).padding(.trailing, -2 * s) }
                        if !next.isEmpty { Text(next).font(.system(size: 16 * s)).lineLimit(1).foregroundStyle(Color.ctx(.good)).background(Color.ctx(.good).opacity(0.16)).layoutPriority(1) }
                    } else {
                        Text(model.shownText(row, column)).font(.system(size: 16 * s)).lineLimit(1).truncationMode(.tail)
                            .foregroundStyle(Color.ctx(CellText.isDone(text) ? .secondary : .text))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.trailing, 10 * s)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .ctxFocusRing(radius: 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(column.title), \(text.isEmpty ? "empty" : text)\(isGuess ? ", a guess" : "")" + (held.map { ". \($0.agent) would \(next?.isEmpty == false ? "make it \(next ?? "")" : "clear it").\($0.why.isEmpty ? "" : " \($0.why)")" } ?? ""))
            .accessibilityHint(column.isFile ? (model.photo(of: row) == nil ? "Opens the note" : "Shows its spot in the photo") : isGuess ? "Keeps or changes it" : "Changes it")
        }
    }

    // MARK: Board

    private var board: some View {
        let stacks = model.stacks, count = CGFloat(max(1, stacks.count))
        let width = max(170 * s, (metrics.width - (count - 1) * metrics.stackGap) / count)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: metrics.stackGap) {
                ForEach(stacks) { stack in
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 6 * s) {
                            Text(stack.value.isEmpty ? "None" : CellText.shown(stack.value)).lineLimit(1)
                            Text("\(stack.rows.count)").foregroundStyle(Color.ctx(.tertiary))
                        }
                        .font(.system(size: 13 * s)).foregroundStyle(Color.ctx(.secondary))
                        .frame(height: metrics.header, alignment: .leading)
                        .padding(.top, metrics.headerTop)
                        .padding(.bottom, metrics.rowsTop)
                        VStack(spacing: metrics.cardGap) {
                            ForEach(model.cut(stack.rows), id: \.path) { card($0, stack, stacks, width) }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(width: width, alignment: .topLeading)
                    .background(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: CtxMetrics.tileRadius, style: .continuous)
                            .fill(target == stack.value && dragged != nil ? Color.ctx(.lineSoft) : .clear)
                            .padding(.top, metrics.headerTop + metrics.header)
                            .padding(.horizontal, -4 * s)
                    }
                    .zIndex(stack.rows.contains { $0.path == dragged?.path } ? 1 : 0)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("\(stack.value.isEmpty ? "None" : stack.value), \(stack.rows.count)")
                }
            }
        }
        .scrollClipDisabled(dragged != nil)
        .scrollDisabled(dragged != nil || count * (width + metrics.stackGap) <= metrics.width + 2 * metrics.stackGap)
        .frame(height: metrics.height(model) - metrics.heading - metrics.footTop - metrics.foot)
    }

    private func card(_ row: NoteRow, _ stack: NoteTableModel.Stack, _ stacks: [NoteTableModel.Stack], _ width: CGFloat) -> some View {
        let facts = model.columns.filter { !$0.isFile && $0.key != model.group?.key && !model.text(row, $0).isEmpty }
        let isDragged = dragged?.path == row.path
        return Button { model.press(row) } label: {
            VStack(alignment: .leading, spacing: 5 * s) {
                Text(row.name).font(.system(size: 15 * s)).foregroundStyle(Color.ctx(.text)).lineLimit(2).multilineTextAlignment(.leading)
                HStack(spacing: 7 * s) {
                    ForEach(facts.prefix(3)) { column in
                        if model.isRanked(column), let rank = CellText.rank(model.text(row, column)) {
                            Circle().fill(Color.ctx(rank.token)).frame(width: 8 * s, height: 8 * s).accessibilityHidden(true)
                        }
                        Text(model.shownText(row, column)).lineLimit(1).padding(.trailing, 5 * s)
                    }
                }
                .font(.system(size: 13 * s)).foregroundStyle(Color.ctx(.secondary))
            }
            .padding(.horizontal, 12 * s)
            .frame(width: width, height: metrics.card, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: CtxMetrics.tileRadius, style: .continuous).fill(Color.ctx(isDragged || model.pointed == row.path ? .panelRaised : .panel)))
            .contentShape(Rectangle())
            .ctxFocusRing(radius: CtxMetrics.tileRadius)
        }
        .buttonStyle(.plain)
        .offset(isDragged ? dragged?.by ?? .zero : .zero)
        .zIndex(isDragged ? 1 : 0)
        .onHover { inside in
            if inside { model.pointed = row.path } else if model.pointed == row.path { model.pointed = nil }
        }
        // Not the system's drag: a card let go over the text would be put in
        // the note as words.
        .highPriorityGesture(DragGesture(minimumDistance: 6).onChanged { drag in
            dragged = (row.path, drag.translation)
            target = Self.stack(from: stack, by: drag.translation.width, in: stacks, step: width + metrics.stackGap)
        }.onEnded { drag in
            let to = Self.stack(from: stack, by: drag.translation.width, in: stacks, step: width + metrics.stackGap)
            (dragged, target) = (nil, nil)
            // Let go anywhere else, it goes back.
            if let to, to != stack.value { model.move(row.path, to: to) }
        })
        .contextMenu {
            Button("Open Note") { model.open?(row.path) }
            if model.hasGuess(row) { Button("Keep the Guesses") { model.keepGuesses(of: row.path) } }
            Menu("Move to") {
                ForEach(stacks.filter { $0.value != stack.value }) { other in
                    Button(other.value.isEmpty ? "None" : other.value) { model.move(row.path, to: other.value) }
                }
            }
        }
        .accessibilityLabel(([row.name] + facts.map { model.text(row, $0) + (model.isGuess(row, $0) ? ", a guess" : "") }).joined(separator: ", "))
        .accessibilityActions {
            ForEach(stacks.filter { $0.value != stack.value }) { other in
                Button("Move to \(other.value.isEmpty ? "None" : other.value)") { model.move(row.path, to: other.value) }
            }
        }
    }

    /// The column a card is over, by how far it was taken. Nil past the ends.
    static func stack(from stack: NoteTableModel.Stack, by x: CGFloat, in stacks: [NoteTableModel.Stack], step: CGFloat) -> String? {
        guard step > 0, let start = stacks.firstIndex(where: { $0.value == stack.value }) else { return nil }
        let index = start + Int((x / step).rounded())
        return stacks.indices.contains(index) ? stacks[index].value : nil
    }

    // MARK: Below the rows

    private var foot: some View {
        HStack(spacing: 16 * s) {
            if model.isAdding {
                CellField(text: $model.newName, prompt: "Name of the \(model.noun)", size: 15 * s) { model.add(model.newName) } done: { model.onDone?() } cancel: { model.isAdding = false }
                .frame(width: metrics.widths(model).first ?? metrics.width / 2)
            } else {
                Button { model.isAdding = true } label: {
                    Text("+ New \(model.noun)").font(.system(size: 15 * s)).foregroundStyle(Color.ctx(.secondary)).contentShape(Rectangle())
                        .ctxFocusRing(radius: 4)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("New \(model.noun)")
                .accessibilityIdentifier("note.table.new")
            }
            if model.hidden > 0 {
                Button { model.showMore() } label: {
                    Text("\(moreTitle)")
                        .font(.system(size: 15 * s)).foregroundStyle(Color.ctx(.secondary)).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityIdentifier("note.table.more")
            }
            Spacer(minLength: 0)
            if let remark {
                Text(remark).font(.system(size: 13 * s)).foregroundStyle(Color.ctx(model.notice == nil ? .tertiary : .warn)).lineLimit(1).truncationMode(.tail)
                    .help(remark)
                    .accessibilityIdentifier("note.table.remark")
            }
        }
        .frame(height: metrics.foot)
        .padding(.top, metrics.footTop)
    }

    private var moreTitle: String {
        // Cards come by column, so how many is not said.
        guard model.look == .table else { return "Show more" }
        let count = model.shown.count, most = NoteTableModel.moreRows
        return "Show \(min(model.hidden, count < most ? most - count : most).formatted()) more"
    }

    private var remark: String? {
        if let notice = model.notice { return notice }
        if model.isCutShort { return "Only the first \(model.rows.count.formatted()) notes are on the board." }
        if model.hasUnsupportedFilter { return "Context can’t run a part of this view’s filter, so it may show more." }
        return model.isTruncated ? "Only the newest notes were looked at." : nil
    }
}

/// Why, on a line under the row, where the page has no margin for it.
private struct HeldReasonLine: NSViewRepresentable {
    var cell: HeldCell
    func makeNSView(context: Context) -> HeldReason { HeldReason(agent: cell.agent, why: cell.why) }
    func updateNSView(_ view: HeldReason, context: Context) { view.needsDisplay = true }
}

extension CellText.Rank {
    var token: ThemeToken {
        switch self {
        case .high: .bad
        case .medium: .live
        case .low: .secondary
        }
    }
}

/// Typing in a cell: ↩ or going elsewhere keeps it, Esc leaves it as it was.
/// What can't be kept stays in the field.
private struct CellField: View {
    @Binding var text: String
    var prompt: String
    var size: CGFloat
    var keep: () -> Bool
    /// The keyboard can go back to the note. Not when it went elsewhere by itself.
    var done: () -> Void
    var cancel: () -> Void
    @FocusState private var isFocused: Bool
    @State private var isOver = false

    var body: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: size))
            .foregroundStyle(Color.ctx(.text))
            .focused($isFocused)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.ctx(.deep)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.ctx(.accent), lineWidth: 1))
            .padding(.leading, -6)
            .onSubmit { if finish(keep) { done() } else { isFocused = true } }
            .onExitCommand { if finish({ cancel(); return true }) { done() } }
            .onChange(of: isFocused) { _, now in if !now { finish(keep) } }
            .onAppear { isFocused = true }
            .accessibilityLabel(prompt)
            .accessibilityIdentifier("note.table.field")
    }

    /// Once: ↩ also takes the focus away.
    @discardableResult
    private func finish(_ work: () -> Bool) -> Bool {
        guard !isOver else { return false }
        isOver = true
        isOver = work()
        return isOver
    }
}

/// Things side by side, and on the next line when there is no more room.
struct WrappedRow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let places = arrange(subviews, proposal.width ?? .infinity)
        return CGSize(width: places.map(\.maxX).max() ?? 0, height: places.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, arrange(subviews, bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: ProposedViewSize(place.size))
        }
    }

    private func arrange(_ subviews: Subviews, _ width: CGFloat) -> [CGRect] {
        var places: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for view in subviews {
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width + 0.5 { (x, y, line) = (0, y + line + lineSpacing, 0) }
            places.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            line = max(line, size.height)
        }
        return places
    }
}

/// The note's own properties in one quiet line: "Larkspur · Priya Nair · due
/// Jan 22 · draft". A click goes to the property in the note.
struct PropertyLine: View {
    var properties: [ShownProperty]
    var scale: CGFloat
    var width: CGFloat
    var choose: (ShownProperty) -> Void = { _ in }

    var body: some View {
        let _ = ContextTheme.current
        WrappedRow(spacing: 0, lineSpacing: 0) {
            ForEach(Array(properties.enumerated()), id: \.offset) { index, property in
                HStack(spacing: 0) {
                    Button { choose(property) } label: {
                        Text(property.text).lineLimit(1).truncationMode(.tail).contentShape(Rectangle()).ctxFocusRing(radius: 3)
                    }
                    .buttonStyle(.plain)
                    .help(property.key)
                    .accessibilityLabel("\(property.key), \(property.text)")
                    .accessibilityHint("Goes to it in the note")
                    if index < properties.count - 1 { Text("\u{a0}\u{a0}·\u{a0}\u{a0}").accessibilityHidden(true) }
                }
                .frame(height: 21 * scale)
            }
        }
        .font(.system(size: 14 * scale))
        .foregroundStyle(Color.ctx(.secondary))
        .frame(width: width, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Properties")
        .accessibilityIdentifier("note.properties")
    }
}

/// The notes that link to this one, below its text.
struct LinkedFromLine: View {
    var paths: [String]
    var scale: CGFloat
    var width: CGFloat
    var open: (String) -> Void = { _ in }

    static let most = 12

    var body: some View {
        let _ = ContextTheme.current
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Color.ctx(.line)).frame(height: 1).accessibilityHidden(true)
            WrappedRow(spacing: 30 * scale, lineSpacing: 4 * scale) {
                Text("Linked from").font(.system(size: 13 * scale)).foregroundStyle(Color.ctx(.secondary))
                    .padding(.trailing, -10 * scale)
                    .frame(height: 22 * scale)
                ForEach(paths.prefix(Self.most), id: \.self) { path in
                    Button { open(path) } label: {
                        Text(NoteTableSource.linkName(path)).font(.system(size: 15 * scale)).foregroundStyle(Color.ctx(.accent)).lineLimit(1).truncationMode(.middle)
                            .frame(height: 22 * scale)
                            .contentShape(Rectangle())
                            .ctxFocusRing(radius: 3)
                    }
                    .buttonStyle(.plain)
                    .help(path)
                    .accessibilityHint("Opens the note")
                }
                if paths.count > Self.most {
                    Text("and \(paths.count - Self.most) more").font(.system(size: 13 * scale)).foregroundStyle(Color.ctx(.secondary)).frame(height: 22 * scale)
                }
            }
            .padding(.top, 11 * scale)
        }
        .frame(width: width, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Linked from")
        .accessibilityIdentifier("note.linked.from")
    }
}
