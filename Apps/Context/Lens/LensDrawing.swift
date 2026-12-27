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
    }

    private struct Part {
        var text: NSAttributedString
        var x: CGFloat
        var width: CGFloat
        var height: CGFloat
        /// From the top to the first line's letters.
        var baseline: CGFloat
    }

    private var parts: [Part] = []

    static let scales: [CGFloat] = [1, 0.92, 0.85, 0.78]
    static let columnGap: CGFloat = 20

    /// Nil when the words don't fit and must not be cut.
    init?(_ reading: LensReading, of passage: LensPassage, in place: Place, remark: ThemeToken, lastColumn: ThemeToken? = nil) {
        let isRow = if case .row = passage.kind { true } else { false }
        if isRow {
            for (index, cell) in reading.cells.enumerated() {
                guard index * 2 + 1 < place.columns.count else { return nil }
                let isLast = index == reading.cells.count - 1 && index > 0
                let size = ContextSettings.shared.fontSize * (isLast ? 15 : 16) / 18
                guard let part = Self.fit(
                    [cell, reading.short?[index]].compactMap { $0 }, font: .systemFont(ofSize: size), x: place.columns[index * 2], width: place.columns[index * 2 + 1],
                    height: ContextTheme.naturalLine(.systemFont(ofSize: size)) + CGFloat(place.lines - 1) * StretchText.line + 2, isWhole: reading.isWhole, remark: remark,
                    plain: isLast ? lastColumn ?? .secondary : .text) else { return nil }
                parts.append(part)
            }
        } else {
            let font: NSFont = switch passage.kind {
            case .title: ContextTheme.titleFont
            case .heading(let level): ContextTheme.headingFont(level)
            default: ContextTheme.bodyFont
            }
            // The heading's own mark isn't drawn on the page either.
            let mark: [LensPiece] = if case .heading = passage.kind { [] } else { passage.mark.isEmpty ? [] : [LensPiece(passage.mark, .quiet)] }
            let line = max(StretchText.line, ContextTheme.naturalLine(font))
            guard let part = Self.fit(
                [reading.cells.first, reading.short?.first].compactMap { $0 }.map { mark + $0 }, font: font, x: 0, width: place.width,
                height: CGFloat(place.lines) * line + ContextSettings.shared.fontSize * CanvasTypography.paragraphSpacing * 0.6,
                isWhole: reading.isWhole, remark: remark, plain: .text) else { return nil }
            parts = [part]
        }
    }

    /// The first of `choices` that fits at some size; else the last, cut off.
    private static func fit(
        _ choices: [[LensPiece]], font: NSFont, x: CGFloat, width: CGFloat, height: CGFloat, isWhole: Bool, remark: ThemeToken, plain: ThemeToken
    ) -> Part? {
        func set(_ pieces: [LensPiece], _ scale: CGFloat) -> Part {
            let font = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * scale) ?? font
            let text = attributed(pieces, font: font, remark: remark, plain: plain)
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

    static func attributed(_ pieces: [LensPiece], font: NSFont, remark: ThemeToken, plain: ThemeToken) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = max(0, font.pointSize * CanvasTypography.bodyLineHeight - ContextTheme.naturalLine(font))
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

    /// `left` is the page's column and `baseline` the first line's.
    func draw(left: CGFloat, baseline: CGFloat) {
        for part in parts {
            part.text.draw(
                with: NSRect(x: left + part.x, y: baseline - part.baseline, width: part.width, height: ceil(part.height)),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    // MARK: - Columns

    /// Left edge and width of each column: as wide as the words in them need,
    /// and all of them together as wide as the page's column.
    static func columns(of rows: [LensPassage], width: CGFloat) -> [CGFloat] {
        let count = rows.map(\.cells.count).max() ?? 0
        guard count > 0 else { return [] }
        let font = NSFont.systemFont(ofSize: ContextSettings.shared.fontSize * 16 / 18)
        var needs = Array(repeating: CGFloat(24), count: count)
        for row in rows.prefix(60) {
            for (index, cell) in row.cells.enumerated() { needs[index] = max(needs[index], ceil(NSAttributedString(string: cell.words, attributes: [.font: font]).size().width)) }
        }
        let room = max(CGFloat(count) * 24, width - CGFloat(count - 1) * columnGap), sum = needs.reduce(0, +)
        var x: CGFloat = 0, out: [CGFloat] = []
        for need in needs {
            let wide = (need * room / sum).rounded(.down)
            out += [x, wide]
            x += wide + columnGap
        }
        return out
    }
}
