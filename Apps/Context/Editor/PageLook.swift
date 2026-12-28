import AppKit
import ContextAI
import ContextDomain
import ContextVault

/// The type a page's words are set in. Most pages have the app's own
/// (`ContextTheme`). A page of finished writing, one that carries a tag from
/// Settings → Writing → "Learn how I write from", has the larger serif of
/// boards 37 to 39. Only how it is drawn: the text is the same.
struct PageLook: Hashable, Sendable {
    var isWriting = false

    static let plain = PageLook()
    static let writing = PageLook(isWriting: true)
}

@MainActor
extension PageLook {
    private var size: CGFloat { ContextSettings.shared.fontSize }

    // Asked on every key.
    private struct Made: Hashable { var size: CGFloat, level: Int }
    private static var made: [Made: NSFont] = [:]

    private static func serif(_ size: CGFloat, level: Int, _ weight: NSFont.Weight) -> NSFont {
        if let known = made[Made(size: size, level: level)] { return known }
        let sans = NSFont.systemFont(ofSize: size, weight: weight)
        let font = sans.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? sans
        made[Made(size: size, level: level)] = font
        return font
    }

    var bodyFont: NSFont { isWriting ? Self.serif(size * CanvasTypography.writingScale, level: 0, .regular) : ContextTheme.bodyFont }
    /// From one line of a paragraph to the next.
    var line: CGFloat { size * (isWriting ? CanvasTypography.writingLineHeight : CanvasTypography.bodyLineHeight) }
    /// Between two paragraphs.
    var spacing: CGFloat { size * (isWriting ? CanvasTypography.writingSpacing : CanvasTypography.paragraphSpacing) }
    /// The part of a line's room above the letters, and as much is below them.
    var lead: CGFloat { max(0, line - ContextTheme.naturalLine(bodyFont)) / 2 }
    var columnRatio: CGFloat { isWriting ? CanvasTypography.writingColumnRatio : CanvasTypography.columnWidthRatio }

    var bodyParagraph: NSParagraphStyle {
        isWriting ? ContextTheme.rhythm(font: bodyFont, lineHeight: line, after: spacing) : ContextTheme.bodyParagraph(prose: true)
    }

    /// A line of a list: no wider apart than on any other page.
    var listParagraph: NSParagraphStyle {
        isWriting ? ContextTheme.rhythm(font: bodyFont, lineHeight: line, after: size * CanvasTypography.paragraphSpacing) : bodyParagraph
    }

    /// The title is the same on every page, with more room below it here.
    var titleParagraph: NSParagraphStyle {
        guard isWriting else { return ContextTheme.titleParagraph }
        // The words below have their own spare room above their first line.
        let high = size * CanvasTypography.titleLineHeight, spare = max(0, high - ContextTheme.naturalLine(ContextTheme.titleFont))
        return ContextTheme.rhythm(font: ContextTheme.titleFont, lineHeight: high, after: size * CanvasTypography.writingTitleSpacing + spare - 2 * lead)
    }

    /// See `ContextTheme.emptyLineUnderTitle`. Between two paragraphs too, on a
    /// page where these are far enough apart already.
    var emptyLine: NSParagraphStyle {
        guard isWriting else { return ContextTheme.emptyLineUnderTitle }
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = bodyParagraph.paragraphSpacingBefore
        return style
    }

    func headingFont(_ level: Int) -> NSFont {
        guard isWriting else { return ContextTheme.headingFont(level) }
        return Self.serif((size * CanvasTypography.headingScale(level) * CanvasTypography.writingScale).rounded(), level: level, .semibold)
    }

    func headingParagraph(_ level: Int) -> NSParagraphStyle {
        guard isWriting else { return ContextTheme.headingParagraph(level) }
        let plain = ContextTheme.rhythm(
            font: headingFont(level), lineHeight: size * CanvasTypography.headingLineHeight(level) * CanvasTypography.writingScale, after: size * CanvasTypography.writingSpacing / 2)
        guard let style = plain.mutableCopy() as? NSMutableParagraphStyle else { return plain }
        style.paragraphSpacingBefore += size * CanvasTypography.headingAbove
        return style
    }

    /// Bold words on a line set in `font`, at the same size.
    func strongFont(on font: NSFont) -> NSFont {
        guard isWriting, font == bodyFont else { return ContextTheme.strongFont(on: font) }
        return Self.serif(font.pointSize, level: -1, .semibold)
    }
}

/// Whether a page is one of finished writing: it has a tag that Settings →
/// Writing learns from, in its text or in the lines at its top. As the search
/// index finds tags (`IndexExtractor`), so that it is the same pages.
///
/// A key looks only at its own line, and the look waits until a tag that is
/// being written is done: "#report" may become "#reporting".
@MainActor
final class PageTag {
    private(set) var isOn = false
    /// The tag that says so, or the lines at the top it stands in.
    private var place: NSRange?
    /// The caret is in a word that may be such a tag.
    private(set) var isWaiting = false

    private static var wanted: [String] {
        ContextSettings.shared.writing.learnFrom.map(PartsPlanner.tag).filter { !$0.isEmpty }
    }

    /// Words came or went.
    func moved(by growth: Int, at start: Int, to oldEnd: Int) {
        guard let old = place, start <= NSMaxRange(old) else { return }
        place = oldEnd < old.location ? NSRange(location: old.location + growth, length: old.length) : nil
    }

    /// - Parameter lines: the lines an edit touched, nil for all.
    /// - Parameter caret: nil when nobody writes there.
    func look(in text: NSString, lines: NSRange?, caret: Int?) {
        let wanted = Self.wanted
        guard !wanted.isEmpty else { return (isOn, place, isWaiting) = (false, nil, false) }
        if lines != nil, isOn, place != nil { return isWaiting = false }
        let header = CanvasTypography.propertiesRange(in: text)
        if let lines, !isOn, !isWaiting, header.map({ $0.location < NSMaxRange(lines) && lines.location <= NSMaxRange($0) }) != true, !MarkdownStyling.hasMarks("#", in: text, lines) { return }
        if lines != nil, let caret, isTag(at: caret, in: text, header) { return isWaiting = true }
        isWaiting = false
        let isAll = lines == nil || isOn
        place = Self.find(wanted, in: text, isAll ? NSRange(location: 0, length: text.length) : lines ?? NSRange(), header: header)
        isOn = place != nil
    }

    /// The caret went somewhere else. True when the page looks different now.
    func caretMoved(in text: NSString, to caret: Int) -> Bool {
        guard isWaiting, !isTag(at: caret, in: text, CanvasTypography.propertiesRange(in: text)) else { return false }
        let was = isOn
        look(in: text, lines: nil, caret: nil)
        return was != isOn
    }

    private func isTag(at caret: Int, in text: NSString, _ header: NSRange?) -> Bool {
        if let header, caret < NSMaxRange(header) { return true }
        var start = min(caret, text.length)
        while start > 0, !Self.isSpace(text.character(at: start - 1)) { start -= 1 }
        return start < min(caret, text.length) && text.character(at: start) == 0x23 && start + 1 < text.length && !Self.isSpace(text.character(at: start + 1))
    }

    private static func isSpace(_ letter: unichar) -> Bool { UnicodeScalar(letter).map(CharacterSet.whitespacesAndNewlines.contains) ?? false }

    private static func find(_ wanted: [String], in text: NSString, _ range: NSRange, header: NSRange?) -> NSRange? {
        if let header, NSIntersectionRange(header, range).length > 0 {
            let document = MarkdownDocument(parsing: text.substring(with: header))
            let tags = document.keys.filter { ["tags", "tag"].contains($0.lowercased()) }.flatMap { document.list(for: $0).flatMap { $0.split(separator: ",") } }.map { PartsPlanner.tag(String($0)) }
            if tags.contains(where: { tag in wanted.contains { tag == $0 || tag.hasPrefix($0 + "/") } }) { return header }
        }
        let start = max(range.location, header.map(NSMaxRange) ?? 0)
        for tag in wanted {
            var at = start
            while at < NSMaxRange(range) {
                let found = text.range(of: "#" + tag, options: [.caseInsensitive, .literal], range: NSRange(location: at, length: NSMaxRange(range) - at))
                guard found.location != NSNotFound else { break }
                at = NSMaxRange(found)
                let isStart = found.location == 0 || isSpace(text.character(at: found.location - 1))
                if isStart, at == text.length || !isLetter(text.character(at: at)) { return found }
            }
        }
        return nil
    }

    /// Whether a tag goes on with it. One that is nested in it counts too.
    private static func isLetter(_ letter: unichar) -> Bool {
        letter == 0x2D || letter == 0x5F || UnicodeScalar(letter).map(CharacterSet.alphanumerics.contains) ?? true
    }
}
