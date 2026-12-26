import AppKit
import ContextDomain
import SwiftUI

// What goes to an AI, one row for each thing: its name, what of it goes and
// what it costs, with a cross to take it out. What stays behind has a row too
// and says why. For a pack, and for every other place that shows such a list.

struct ReadingFromRow: Identifiable, Equatable {
    /// Its place in the list, which changes when one above it is taken out.
    var id: Int
    /// The thing itself. A click acts on this, never on a number.
    var item: PackItem?
    var title: String
    /// What of it goes: "pages 3 and 4".
    var detail: String
    /// In tokens. Counted only when nothing is left out.
    var cost: Int
    /// Its part of the bar.
    var tint: ThemeToken
    var thumb: ReadingFromThumb
    /// Why it does not go. Nil when it goes.
    var leftOut: String?
    /// False from a change until its cost is known. `cost` is then the old one.
    var isCounted = true

    var spoken: String {
        [title, leftOut.map { "Left out: \($0)" } ?? detail, leftOut == nil && isCounted ? "\(cost.formatted()) tokens" : nil]
            .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// The small picture at the left: pages or a picture as they go, or the sign
/// of its kind.
struct ReadingFromThumb: Equatable, @unchecked Sendable {
    enum Shape: Equatable { case icon, picture, pages }

    var icon: KindIcon
    var shape = Shape.icon
    /// Never changed once made.
    var images: [CGImage] = []

    static func == (a: Self, b: Self) -> Bool {
        a.icon == b.icon && a.shape == b.shape && a.images.count == b.images.count && zip(a.images, b.images).allSatisfy { $0 === $1 }
    }
}

struct ReadingFromList<Choices: View>: View {
    var rows: [ReadingFromRow]
    /// How much larger than drawn: the person's text size.
    var scale: CGFloat = 1
    var takeOut: (ReadingFromRow) -> Void
    @ViewBuilder var choices: (ReadingFromRow) -> Choices

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                ReadingFromRowView(row: row, scale: scale, takeOut: { takeOut(row) }, choices: { choices(row) })
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What goes along")
    }
}

private struct ReadingFromRowView<Choices: View>: View {
    var row: ReadingFromRow
    var scale: CGFloat
    var takeOut: () -> Void
    @ViewBuilder var choices: () -> Choices
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            thumb.padding(.top, 8)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.title)
                    .ctxLine(16 * scale, row.leftOut == nil ? .text : .tertiary)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(minHeight: 24 * scale)
                    .help(row.title)
                if let why = row.leftOut {
                    (Text("Left out: ").foregroundStyle(Color.ctx(.warn)) + Text(why).foregroundStyle(Color.ctx(.secondary)))
                        .font(.system(size: 14 * scale))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 21 * scale)
                } else {
                    Text(row.detail)
                        .ctxLine(14 * scale, .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 21 * scale)
                }
            }
            .padding(.top, 6)
            Spacer(minLength: 0)
            if row.leftOut == nil {
                Text(row.isCounted || row.cost > 0 ? row.cost.formatted() : "…")
                    .ctxLine(15 * scale, .secondary)
                    .monospacedDigit()
                    .fixedSize()
                    .opacity(row.isCounted ? 1 : 0.5)
                    .frame(minHeight: 22 * scale)
                    .padding(.top, 17)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken)
        .padding(.bottom, 9)
        .frame(maxWidth: .infinity, minHeight: 61, alignment: .topLeading)
        .overlay(alignment: .trailing) { controls }
        .padding(.top, 1)
        .overlay(alignment: .top) { Rectangle().fill(Color.ctx(.lineSoft)).frame(height: 1) }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            choices()
            Button("Take Out", action: takeOut)
        }
        .accessibilityElement(children: .contain)
    }

    private var isLit: Bool { hovering || focused }

    /// Beside the column, so nothing in it moves when they appear.
    private var controls: some View {
        HStack(spacing: 2) {
            Menu {
                choices()
                Button("Take Out", action: takeOut)
            } label: {
                CtxIconShape(icon: .more, color: isLit ? Color.ctx(.secondary) : .clear)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .focused($focused)
            .accessibilityLabel("Choices for \(row.title)")
            .accessibilityIdentifier("reading.choices.\(row.id)")
            Button(action: takeOut) {
                Path { p in
                    p.move(to: CGPoint(x: 8, y: 8)); p.addLine(to: CGPoint(x: 16, y: 16))
                    p.move(to: CGPoint(x: 16, y: 8)); p.addLine(to: CGPoint(x: 8, y: 16))
                }
                .stroke(isLit ? Color.ctx(.secondary) : .clear, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focused)
            .help(isLit ? "Take it out" : "")
            .accessibilityLabel("Take out \(row.title)")
            .accessibilityIdentifier("reading.takeOut.\(row.id)")
        }
        .padding(.leading, 4)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .offset(x: 54)
    }

    // MARK: The small picture

    @ViewBuilder private var thumb: some View {
        let isDim = row.leftOut != nil
        Group {
            switch row.thumb.shape {
            case .pages where !row.thumb.images.isEmpty:
                ZStack(alignment: .topLeading) {
                    ForEach(Array(row.thumb.images.prefix(2).enumerated()), id: \.offset) { index, image in
                        Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                            .frame(width: 34, height: 44, alignment: .top)
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Color.ctx(.window).opacity(0.35), lineWidth: 1))
                            .offset(x: row.thumb.images.count == 1 ? 15 : 4 + 24 * CGFloat(index))
                    }
                }
                .frame(width: 64, height: 44, alignment: .topLeading)
            case .picture where !row.thumb.images.isEmpty:
                Image(decorative: row.thumb.images[0], scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .frame(width: 64, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.ctx(.line), lineWidth: row.thumb.icon == .board ? 1 : 0))
            default:
                Image(nsImage: row.thumb.icon.image(18))
                    .foregroundStyle(Color.ctx(.secondary))
                    .frame(width: 64, height: 44)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.ctx(.panel)))
            }
        }
        .opacity(isDim ? 0.45 : 1)
        .accessibilityHidden(true)
    }
}

/// What each thing takes of the whole, side by side.
struct ReadingFromBar: View {
    var rows: [ReadingFromRow]

    static let gap: CGFloat = 2

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: Self.gap) {
                ForEach(Array(zip(counted, Self.widths(counted.map(\.cost), in: proxy.size.width))), id: \.0.id) { row, width in
                    RoundedRectangle(cornerRadius: min(2, width / 2), style: .continuous)
                        .fill(Color.ctx(row.tint))
                        .frame(width: width)
                        .help("\(row.title): \(row.cost.formatted())")
                }
            }
        }
        .frame(height: 10)
        .accessibilityHidden(true) // The rows say it in numbers.
    }

    private var counted: [ReadingFromRow] { rows.filter { $0.leftOut == nil && $0.cost > 0 } }

    /// By cost, and never thinner than one point.
    static func widths(_ costs: [Int], in width: CGFloat) -> [CGFloat] {
        guard !costs.isEmpty else { return [] }
        let room = max(width - gap * CGFloat(costs.count - 1), CGFloat(costs.count))
        let total = CGFloat(max(costs.reduce(0, +), 1))
        let wanted = costs.map { max(1, room * CGFloat($0) / total) }
        let over = max(0, wanted.reduce(0, +) - room), loose = wanted.reduce(0) { $0 + ($1 - 1) }
        return wanted.map { loose > 0 ? $0 - over * ($0 - 1) / loose : $0 }
    }
}

/// An AI as a dot with its first letter, in the color it has everywhere.
struct AgentDot: View {
    var name: String
    /// What the letter is taken from.
    var shown: String

    var body: some View {
        Text(shown.first.map { String($0).uppercased() } ?? "?")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.ctx(.deep))
            .frame(width: 20, height: 20)
            .background(Circle().fill(AIHistoryColors.agent(name)))
            .accessibilityHidden(true)
    }
}
