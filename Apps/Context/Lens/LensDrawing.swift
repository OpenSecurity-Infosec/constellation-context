import AppKit
import ContextAI
import ContextDomain

/// How one passage shows under the lens.
enum LensSight: Equatable {
    /// The page's own words: quiet while they wait or have nothing to say,
    /// marked at the side when an answer was refused.
    case page(isQuiet: Bool, isRefused: Bool = false)
    case reading(LensReading)
    /// Not for whoever looks through this lens, and why.
    case leftOut(String)
    /// The page is being read again after an edit: lines without words.
    case bars
    /// The page draws something there that the lens can't read. It shows
    /// through, quiet.
    case through
}

/// The words of one passage, set in the place it has on the page. Made once
/// for each passage, lens and width, and then only drawn.
@MainActor
struct LensDrawing {
    /// Where the passage is, in numbers that stay the same when the page moves.
    struct Place: Hashable {
        var width: CGFloat
        var lines: Int
        /// Left edges and widths of the columns, for a row.
        var columns: [CGFloat] = []
        /// Only for a row that the page draws: how tall it is, and the dots
        /// before its cells.
        var height: CGFloat?
        var dots: [Int: ThemeToken] = [:]
    }

    private struct Part {
        var text: NSAttributedString
        var x: CGFloat
        var width: CGFloat
        var height: CGFloat
        /// From the top to the first line's letters.
        var baseline: CGFloat
        var dot: ThemeToken?
    }

    private var parts: [Part] = []

    static let scales: [CGFloat] = [1, 0.92, 0.85, 0.78]
    static let columnGap: CGFloat = 20

    /// Nil when the words don't fit and must not be cut.
    init?(_ reading: LensReading, of passage: LensPassage, in place: Place, look: PageLook = .plain, remark: ThemeToken, lastColumn: ThemeToken? = nil) {
        let isRow = if case .row = passage.kind { true } else { false }
        if isRow {
            guard reading.cells.count * 2 <= place.columns.count else { return nil }
            let last = reading.cells.count - 1, scale = ContextSettings.shared.fontSize / 18, isDrawn = place.height != nil
            // A remark in a narrow last column takes the room of those before
            // it, but never of the first or of the words it is about.
            var from = last
            if reading.cells.last?.contains(where: { $0.style == .remark }) == true {
                let end = place.columns[last * 2] + place.columns[last * 2 + 1]
                while from > 1, end - place.columns[from * 2] < 200 * scale, !reading.cells[from - 1].contains(where: { $0.style == .marked }) { from -= 1 }
            }
            for (index, cell) in reading.cells.enumerated() where index < from || index == last {
                let isLast = index == last && index > 0, size = scale * (isLast && !isDrawn ? 15 : 16), column = isLast ? from : index
                let dot = cell.contains { $0.style == .remark } ? nil : place.dots[index], indent = dot == nil ? 0 : 16 * scale
                let x = place.columns[column * 2] + indent, width = place.columns[last * 2] + place.columns[last * 2 + 1] - x
                let isDone = isDrawn && CellText.isDone(cell.map(\.text).joined())
                guard var part = Self.fit(
                    [cell, reading.short?[index]].compactMap { $0 }, font: .systemFont(ofSize: size), x: x, width: isLast ? width : place.columns[index * 2 + 1] - indent,
                    height: place.height ?? ContextTheme.naturalLine(.systemFont(ofSize: size)) + CGFloat(place.lines - 1) * StretchText.line + 2, isWhole: reading.isWhole, remark: remark,
                    plain: isLast ? lastColumn ?? (isDrawn && !isDone ? .text : .secondary) : isDone ? .secondary : .text) else { return nil }
                part.dot = dot
                parts.append(part)
            }
        } else {
            let font: NSFont = switch passage.kind {
            case .title: ContextTheme.titleFont
            case .heading(let level): look.headingFont(level)
            default: look.bodyFont
            }
            // The heading's own mark isn't drawn on the page either.
            let isHeading = switch passage.kind { case .title, .heading: true; default: false }
            let mark: [LensPiece] = if isHeading { [] } else { passage.mark.isEmpty ? [] : [LensPiece(passage.mark, .quiet)] }
            let line = max(look.line, ContextTheme.naturalLine(font))
            guard let part = Self.fit(
                [reading.cells.first, reading.short?.first].compactMap { $0 }.map { mark + $0 }, font: font, x: 0, width: place.width,
                height: CGFloat(place.lines) * line + ContextSettings.shared.fontSize * CanvasTypography.paragraphSpacing * 0.6, spacing: isHeading ? nil : look.line / look.bodyFont.pointSize,
                isWhole: reading.isWhole, remark: remark, plain: .text) else { return nil }
            parts = [part]
        }
    }

    /// The first of `choices` that fits at some size; else the last, cut off.
    private static func fit(
        _ choices: [[LensPiece]], font: NSFont, x: CGFloat, width: CGFloat, height: CGFloat, spacing: CGFloat? = nil, isWhole: Bool, remark: ThemeToken, plain: ThemeToken
    ) -> Part? {
        func set(_ pieces: [LensPiece], _ scale: CGFloat) -> Part {
            let font = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * scale) ?? font
            let text = attributed(pieces, font: font, spacing: spacing, remark: remark, plain: plain)
            let box = text.boundingRect(with: NSSize(width: max(1, width), height: 10_000), options: [.usesLineFragmentOrigin])
            return Part(text: text, x: x, width: width, height: box.height, baseline: NSLayoutManager().defaultBaselineOffset(for: font))
        }
        for pieces in choices {
            for scale in scales {
                let part = set(pieces, scale)
                if part.height <= height { return part }
            }
        }
        guard !isWhole, let last = choices.last else { return nil }
        var part = set(last, 0.85)
        part.height = height
        return part
    }

    /// - Parameter spacing: the height of a line, by the size of its letters.
    static func attributed(_ pieces: [LensPiece], font: NSFont, spacing: CGFloat? = nil, remark: ThemeToken, plain: ThemeToken) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = max(0, font.pointSize * (spacing ?? CanvasTypography.bodyLineHeight) - ContextTheme.naturalLine(font))
        let out = NSMutableAttributedString()
        for piece in pieces {
            var look: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: style, .foregroundColor: ContextTheme.color(plain)]
            switch piece.style {
            case .plain: break
            case .quiet: look[.foregroundColor] = ContextTheme.color(.secondary)
            case .added:
                look[.foregroundColor] = ContextTheme.color(.good)
                look[.underlineStyle] = NSUnderlineStyle.single.rawValue
            case .removed:
                look[.foregroundColor] = ContextTheme.color(.bad)
                look[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            case .marked:
                look[.foregroundColor] = ContextTheme.color(.text)
                look[.underlineStyle] = NSUnderlineStyle.thick.rawValue
                look[.underlineColor] = ContextTheme.color(.warn)
            case .remark: look[.foregroundColor] = ContextTheme.color(remark)
            }
            // Struck words and the ones in their place need a gap to be read.
            if let last = out.string.last, !last.isWhitespace, piece.text.first?.isWhitespace == false, piece.style == .added || piece.style == .removed {
                out.append(NSAttributedString(string: " ", attributes: [.font: font, .paragraphStyle: style]))
            }
            out.append(NSAttributedString(string: piece.text, attributes: look))
        }
        return out
    }

    /// Where each cell begins, its dot included. For the tests.
    var lefts: [CGFloat] { parts.map { $0.x - ($0.dot == nil ? 0 : 16 * ContextSettings.shared.fontSize / 18) } }

    /// `left` is the page's column and `baseline` the first line's.
    func draw(left: CGFloat, baseline: CGFloat) {
        for part in parts {
            if let dot = part.dot { Self.draw(dot, before: left + part.x, middle: baseline - NSFont.systemFont(ofSize: ContextSettings.shared.fontSize * CanvasTypography.tableScale).xHeight / 2) }
            part.text.draw(
                with: NSRect(x: left + part.x, y: baseline - part.baseline, width: part.width, height: ceil(part.height)),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    /// The same for a row that the page draws: each cell in the middle of it.
    func draw(left: CGFloat, middle: CGFloat) {
        for part in parts {
            if let dot = part.dot { Self.draw(dot, before: left + part.x, middle: middle) }
            part.text.draw(
                with: NSRect(x: left + part.x, y: middle - part.height / 2, width: part.width, height: ceil(part.height)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    private static func draw(_ dot: ThemeToken, before x: CGFloat, middle: CGFloat) {
        let scale = ContextSettings.shared.fontSize / 18
        ContextTheme.color(dot).setFill()
        NSBezierPath(ovalIn: NSRect(x: x - 16 * scale, y: middle - 4.5 * scale, width: 9 * scale, height: 9 * scale)).fill()
    }

    // MARK: - Columns

    /// Left edge and width of each column: as wide as the words in them need,
    /// and all of them together as wide as the page's column.
    static func columns(of rows: [LensPassage], width: CGFloat) -> [CGFloat] {
        let count = rows.map(\.cells.count).max() ?? 0
        guard count > 0 else { return [] }
        let font = NSFont.systemFont(ofSize: ContextSettings.shared.fontSize * 16 / 18)
        var needs = Array(repeating: CGFloat(24), count: count), isOpen = Array(repeating: false, count: count)
        for row in rows.prefix(60) {
            if case .row = row.kind { for index in row.openCells { isOpen[index] = true } }
            for (index, cell) in row.cells.enumerated() { needs[index] = max(needs[index], ceil(NSAttributedString(string: cell.words, attributes: [.font: font]).size().width)) }
        }
        let room = max(CGFloat(count) * 24, width - CGFloat(count - 1) * columnGap), sum = needs.reduce(0, +)
        // What is left over goes to the columns whose words may come out
        // longer. A severity stays as it is.
        let open = CGFloat(isOpen.count { $0 })
        var x: CGFloat = 0, out: [CGFloat] = []
        for (need, isOpen) in zip(needs, isOpen) {
            let wide = (room < sum || open == 0 ? need * room / sum : need + (isOpen ? (room - sum) / open : 0)).rounded(.down)
            out += [x, wide]
            x += wide + columnGap
        }
        return out
    }
}
