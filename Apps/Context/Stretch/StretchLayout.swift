import ContextAI
import Foundation

/// Where everything goes while a paragraph is pulled: numbers only, down from
/// the top of the box, so that it can be checked without a window.
struct StretchLayout: Equatable {
    /// From the box to the text above and below it.
    static let pad: CGFloat = 14
    /// From the box to the text at its sides.
    static let side: CGFloat = 20
    /// Between the box and the place of the words that were pulled away.
    static let gap: CGFloat = 4
    static let controlsGap: CGFloat = 28
    static let hintDrop: CGFloat = 58
    static let compactRow: CGFloat = 26
    static let tail: CGFloat = 30
    static let labelHeight: CGFloat = 20
    static let labelStep: CGFloat = 24
    static let countHeight: CGFloat = 45

    /// Heights of the text at each length, in the design's lines.
    var oneLine: CGFloat
    var keyPoints: CGFloat
    var everything: CGFloat
    /// The tallest the whole of it may be to stay in sight.
    var fit: CGFloat
    var stop: StretchStop
    /// Where the edge is while it is being pulled.
    var pulled: CGFloat?
    /// Whether the lengths fit beside the page. If not, one row below says it.
    var isWide = true
    var hasSlider = true
    var hint: CGFloat = 22

    // MARK: The three edges

    /// Room for the grip under words that were made shorter. An everyday
    /// paragraph of a few lines has less of it, or its box would be as tall as
    /// the one with every word.
    var foot: CGFloat { min(30, max(8, everything - keyPoints - 20)) }
    var oneLineEdge: CGFloat { 2 * Self.pad + foot + oneLine }
    var keyPointsEdge: CGFloat { max(2 * Self.pad + foot + keyPoints, oneLineEdge + Self.least) }
    /// The box with every word in it.
    var full: CGFloat { 2 * Self.pad + everything }
    /// What the names of the lengths need beside words that were made shorter.
    private var roomy: CGFloat { keyPointsEdge + 72 }
    /// A long paragraph that says less is drawn shorter than it was, so that
    /// what belongs to it stays in sight.
    var short: CGFloat { min(max(full, roomy), max(fit, roomy)) }

    func edge(of stop: StretchStop) -> CGFloat {
        switch stop {
        case .oneLine: oneLineEdge
        case .keyPoints: keyPointsEdge
        case .everything: full
        }
    }

    /// The least an edge is pulled from one length to the next.
    static let least: CGFloat = 18

    /// Where an edge that is pulled stands for a length: at that box's own
    /// edge, but always some way up from the full text.
    func place(of stop: StretchStop) -> CGFloat {
        switch stop {
        case .oneLine: min(oneLineEdge, full - 2 * Self.least)
        case .keyPoints: min(keyPointsEdge, full - Self.least)
        case .everything: min(full, short)
        }
    }

    /// The length an edge stands for: the nearest of those there are.
    func stop(at edge: CGFloat, among stops: [StretchStop]) -> StretchStop {
        stops.min { abs(place(of: $0) - edge) < abs(place(of: $1) - edge) } ?? .everything
    }

    // MARK: What is drawn

    var box: CGFloat { pulled.map { min(max($0, place(of: .oneLine)), full) } ?? edge(of: stop) }
    var region: CGFloat {
        if full < roomy { return full + (roomy - full) * spread }
        return pulled == nil && stop == .everything || box > short ? full : short
    }

    /// How far a paragraph of a few lines has opened, from 0 to 1: the room its
    /// lengths need comes with the pull.
    private var spread: CGFloat {
        guard full < roomy else { return 1 }
        guard pulled != nil else { return stop == .everything ? 0 : 1 }
        return min(1, (full - box) / Self.least)
    }

    /// Top and height of the place the pulled away words had.
    var away: (top: CGFloat, height: CGFloat)? {
        let top = box + Self.gap, height = region - top
        return height >= 12 ? (top, height) : nil
    }

    /// Tops of the bars that stand for lines, in the box's own numbers.
    var bars: [CGFloat] {
        guard let away, away.height >= 45 else { return [] }
        return (0...Int(max(0, away.height - 61) / 28)).map { away.top + 26 + CGFloat($0) * 28 }.filter { $0 + 7 <= away.top + away.height - 12 }
    }

    /// A bar's width as part of the column: uneven, as lines are, and the last
    /// one short.
    static func barWidth(_ index: Int, of count: Int) -> CGFloat {
        if index == count - 1, count > 1 { return 0.47 }
        return [0.969, 0.922, 0.99, 0.64, 0.953, 0.984, 0.906, 0.972][index % 8]
    }

    /// Beside their edges, and closer together when there are only a few lines.
    var oneLineLabel: CGFloat { min(18, keyPointsLabel - Self.labelStep) }
    var keyPointsLabel: CGFloat {
        let middle = (min(18, everythingLabel - 2 * Self.labelStep) + everythingLabel) / 2
        return min(middle + (keyPointsEdge + 14 - middle) * spread, everythingLabel - Self.labelStep)
    }
    var everythingLabel: CGFloat { max(region - 34, 2 * Self.labelStep) }

    /// The line beside the pulled away words, down to "Everything".
    var ruler: (top: CGFloat, height: CGFloat)? {
        let end = count + Self.countHeight
        let top = count < everythingLabel ? max(box + 14, end + 6) : box + 14, height = everythingLabel + 14 - top
        return height >= 8 ? (top, height) : nil
    }

    /// "31 words of 310", beside the edge and clear of the labels.
    var count: CGFloat {
        let labels = [oneLineLabel, keyPointsLabel, everythingLabel], height = Self.countHeight
        func isClear(_ top: CGFloat) -> Bool { labels.allSatisfy { top >= $0 + Self.labelHeight || top + height <= $0 } }
        // Right under "One line" it has a little air when there is any.
        let first = oneLineLabel + Self.labelHeight
        let wanted = max(first + min(10, max(2, (keyPointsLabel - first - height) / 2)), box - 64)
        if isClear(wanted) { return wanted }
        let places = labels.flatMap { [$0 - height - 2, $0 + Self.labelHeight + ($0 == everythingLabel ? 6 : 2)] }
            .filter { $0 >= oneLineLabel + Self.labelHeight && isClear($0) }
        return places.min { abs($0 - wanted) < abs($1 - wanted) } ?? wanted
    }

    var row: CGFloat? { isWide ? nil : region + 8 }
    private var controls: CGFloat { region + Self.controlsGap + (isWide ? 0 : Self.compactRow) }
    var slider: CGFloat? { hasSlider ? controls : nil }
    /// The hint may go on under the lengths, unless the count is there.
    var isHintWide: Bool { isWide && hasSlider }
    var hintTop: CGFloat { hasSlider ? controls + Self.hintDrop : controls }
    var total: CGFloat { hintTop + hint + Self.tail }
    /// All of it but the text, for working out `fit`.
    var below: CGFloat { total - region }
}
