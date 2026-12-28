import ContextAI
import ContextDomain
import SwiftUI

/// What letting go would add, below the last row of the table (board 27): the
/// rows in the columns they will be in, and one sentence. Only drawn; nothing
/// of it is in a file.
struct DropGhost: View {
    let work: PhotoRows
    var metrics: NoteTableMetrics
    /// Between the rows and the sentence.
    var gap: CGFloat
    var add: () -> Void = {}
    var place: () -> Void = {}
    var close: () -> Void = {}

    private var s: CGFloat { metrics.scale }

    static func box(_ work: PhotoRows, _ metrics: NoteTableMetrics) -> CGFloat {
        let rows = work.stage == .ready ? min(work.rows.count, most) + (work.rows.count > most ? 1 : 0) : 1
        return CGFloat(rows) * metrics.row + 16 * metrics.scale
    }

    /// More rows than this are said, not shown.
    static let most = 12

    /// While it is held the photo hangs from the pointer, over what is right
    /// below the rows; the sentence keeps clear of it where there is the room.
    static func gap(_ work: PhotoRows, _ metrics: NoteTableMetrics, room: CGFloat) -> CGFloat {
        let least = 16 * metrics.scale
        return work.isLetGo ? least : min(122 * metrics.scale, max(least, room - height(work, metrics, gap: 0)))
    }

    static func height(_ work: PhotoRows, _ metrics: NoteTableMetrics, gap: CGFloat) -> CGFloat {
        box(work, metrics) + gap + (work.isLetGo ? 92 : 48) * metrics.scale
    }

    var body: some View {
        let _ = ContextTheme.current
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if work.stage == .ready { rows } else { Text(verbatim: isFailed ? "" : "…").font(.system(size: 16 * s)).foregroundStyle(tint).frame(height: metrics.row) }
            }
            .padding(.vertical, 8 * s)
            .padding(.horizontal, metrics.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10 * s, style: .continuous).fill(Color.ctx(.accent).opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 10 * s, style: .continuous).strokeBorder(Color.ctx(isFailed ? .tertiary : .accent), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
            Text(work.sentence)
                .font(.system(size: 15 * s)).foregroundStyle(Color.ctx(isFailed ? .textSoft : .accent)).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, gap)
                .padding(.horizontal, metrics.inset)
                .accessibilityIdentifier("drop.sentence")
            if work.isLetGo {
                HStack(spacing: 10) {
                    if work.stage == .ready { Button("Add \(work.count)" + (work.addsWithReturn ? " ↩" : "")) { add() }.buttonStyle(.ctxPrimary).accessibilityLabel("Add \(work.count)").accessibilityIdentifier("drop.add") }
                    if isFailed, work.photo != nil { Button("Add the File’s Path") { place() }.buttonStyle(.ctxOutline).accessibilityIdentifier("drop.place") }
                    Button(isFailed ? "Close" : "Leave it") { close() }.buttonStyle(.ctxOutline).accessibilityIdentifier("drop.close")
                }
                .padding(.top, 14 * s)
                .padding(.horizontal, metrics.inset)
            }
            Spacer(minLength: 0)
        }
        // What is below the table is out of sight for the moment, not moved.
        .frame(width: metrics.width + 2 * metrics.inset, height: Self.height(work, metrics, gap: gap), alignment: .topLeading)
        .background(Color.ctxEditorBackground)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Rows from the photo")
        .accessibilityIdentifier("drop.ghost")
    }

    private var isFailed: Bool { if case .failed = work.stage { true } else { false } }
    /// The accent, nearer to the text: these words are not there yet.
    private var tint: Color { Color.ctx(.text).mix(with: .ctx(.accent), by: 0.4) }

    private var rows: some View {
        let widths = metrics.widths(work.model), columns = Array(zip(work.model.columns, widths))
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(work.rows.prefix(Self.most)) { row in
                HStack(spacing: 0) {
                    ForEach(columns, id: \.0.id) { column, width in cell(row, column).frame(width: width, height: metrics.row, alignment: .leading) }
                }
                .accessibilityElement(children: .combine)
            }
            if work.rows.count > Self.most {
                Text("and \(work.rows.count - Self.most) more").font(.system(size: 15 * s)).foregroundStyle(Color.ctx(.secondary)).frame(height: metrics.row)
            }
        }
    }

    private func cell(_ row: PhotoRows.Row, _ column: NoteTableModel.Column) -> some View {
        let value = column.isName ? SortedValue(row.name, isGuess: false) : row.values[column.key]
        return HStack(spacing: 7 * s) {
            if let value, work.model.isRanked(column), let rank = CellText.rank(value.text) {
                Circle().fill(Color.ctx(rank.token)).frame(width: 9 * s, height: 9 * s).accessibilityHidden(true)
            }
            Text(value.map { CellText.shown($0.text) + ($0.isGuess ? "?" : "") } ?? "")
                .font(.system(size: 16 * s)).foregroundStyle(tint).lineLimit(1).truncationMode(.tail)
        }
        .padding(.trailing, 10 * s)
    }
}

/// What a drop can make, beside the page while something is held over a
/// table: every rule there is, and no other (`DropRule.all`).
struct DropList: View {
    static let width: CGFloat = 432
    /// So much nearer than on the board the text may come to it.
    static let slack: CGFloat = 24

    var body: some View {
        let _ = ContextTheme.current
        HStack(alignment: .top, spacing: 0) {
            Rectangle().fill(Color.ctx(.line)).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                Text("Drop one thing on another")
                    .font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.ctx(.text))
                    .frame(height: 27)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 24)
                    .padding(.bottom, 21)
                ForEach(DropRule.all) { rule in
                    HStack(spacing: 16) {
                        DropGlyph(rule: rule)
                            .stroke(Color.ctx(.accent), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                            .frame(width: 18, height: 18)
                            .frame(width: 44, height: 44)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.ctx(.panel)))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(rule.title).font(.system(size: 16)).foregroundStyle(Color.ctx(.text)).frame(height: 24)
                            Text(rule.outcome).font(.system(size: 14)).foregroundStyle(Color.ctx(.secondary)).frame(height: 21)
                        }
                    }
                    .frame(height: 82, alignment: .top)
                    .accessibilityElement(children: .combine)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 35)
            Spacer(minLength: 0)
        }
        .frame(width: Self.width)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Drop one thing on another")
        .accessibilityIdentifier("drop.list")
    }
}

/// The small drawings of the board, on a 16 by 16 grid.
struct DropGlyph: Shape {
    var rule: DropRule

    func path(in rect: CGRect) -> Path {
        var p = Path()
        func line(_ points: (Double, Double)..., closed: Bool = false) {
            p.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
            if closed { p.closeSubpath() }
        }
        switch rule.from {
        case .photo:
            line((2.5, 3), (13.5, 3), (13.5, 13), (2.5, 13), closed: true)
            line((3, 11), (6, 8), (8.5, 10.5), (10.5, 8), (13, 11))
        case .error:
            line((6, 4), (2.5, 8), (6, 12))
            line((10, 4), (13.5, 8), (10, 12))
        }
        return p.applying(CGAffineTransform(scaleX: rect.width / 16, y: rect.height / 16)).offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

/// Where in its photo a row was read. Opens with a click on the row.
struct PhotoSpotView: View {
    var cut: PhotoCut
    var name: String
    /// What the row says, for VoiceOver.
    var row: String
    var openNote: () -> Void
    var openPhoto: () -> Void

    static let width: CGFloat = 460

    private var size: CGSize {
        let tall = Self.width * CGFloat(cut.image.height) / CGFloat(max(1, cut.image.width))
        return tall <= 420 ? CGSize(width: Self.width, height: tall) : CGSize(width: Self.width * 420 / tall, height: 420)
    }

    var body: some View {
        let _ = ContextTheme.current
        VStack(alignment: .leading, spacing: 12) {
            Image(decorative: cut.image, scale: 1).resizable().interpolation(.high)
                .frame(width: size.width, height: size.height)
                .overlay { if let spot = cut.spot { frame(spot) } }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .frame(maxWidth: .infinity)
                .accessibilityElement()
                .accessibilityLabel(cut.spot == nil ? "The photo “\(name)”" : "Where “\(row)” stands in the photo “\(name)”")
            HStack(spacing: 8) {
                Text(cut.spot == nil ? "\(name) was changed since, so the spot isn’t known." : name)
                    .font(.system(size: 13)).foregroundStyle(Color.ctx(.secondary)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Button("Open Photo") { openPhoto() }.buttonStyle(.ctxOutline).accessibilityIdentifier("drop.spot.photo")
                Button("Open Note") { openNote() }.buttonStyle(.ctxPrimary).accessibilityIdentifier("drop.spot.note")
            }
        }
        .padding(16)
        .frame(width: Self.width + 32)
        .background(Color.ctx(.panel))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("drop.spot")
    }

    private func frame(_ spot: CGRect) -> some View {
        let box = CGRect(x: spot.minX * size.width, y: spot.minY * size.height, width: spot.width * size.width, height: spot.height * size.height).insetBy(dx: -5, dy: -4)
        return ZStack {
            // The rest steps back a little.
            Path { p in
                p.addRect(CGRect(origin: .zero, size: size))
                p.addRoundedRect(in: box, cornerSize: CGSize(width: 5, height: 5))
            }
            .fill(Color.ctx(.deep).opacity(0.45), style: FillStyle(eoFill: true))
            Path(roundedRect: box, cornerRadius: 5).stroke(Color.ctx(.accent), lineWidth: 2)
        }
        .accessibilityHidden(true)
    }
}
