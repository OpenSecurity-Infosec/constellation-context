import AppKit
import ContextDomain

/// Draws the offer over the page: the old words struck through and the new
/// ones beside or above them. It takes no click and never touches the text,
/// its look or its layout, so the page can't change.
@MainActor
final class TwiceCanvas: NSView {
    /// One thing to draw, worked out while the page lies still.
    private enum Piece {
        case fill(NSRect, ThemeToken, CGFloat, radius: CGFloat)
        case line(from: NSPoint, to: NSPoint, ThemeToken, isDotted: Bool)
        case text(NSAttributedString, NSRect)
        /// Letters from this place on, on this line.
        case letters(NSAttributedString, NSPoint)
    }

    private enum Kind {
        case done(String)
        case place(String)
        case unsure(TwiceOffer.Why)
    }

    private weak var textView: ContextTextView?
    private var pieces: [Piece] = []
    private var offer: TwiceOffer?
    /// Where the second column begins. It only ever moves to the right while
    /// an offer is shown, so nothing jumps when the page is scrolled.
    private var second: CGFloat = 0
    /// How many of the places aren't on the screen.
    private(set) var outOfSight = 0
    /// The new words that are drawn, for the tests.
    private(set) var drawn: [String] = []
    /// Lines that something else is drawn over.
    var isCovered: (Int) -> Bool = { _ in false }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { offer != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityIdentifier() -> String { "twice.changes" }
    override func accessibilityLabel() -> String? { "What would change" }
    override func accessibilityValue() -> Any? {
        guard let offer else { return "" }
        let some = offer.places.prefix(20).map { "\($0.old) becomes \($0.new)" }
        return (some + (offer.places.count > 20 ? ["and \(offer.places.count - 20) more"] : [])).joined(separator: ". ")
    }

    init(over view: ContextTextView) {
        textView = view
        super.init(frame: .zero)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("built in code only") }

    func show(_ offer: TwiceOffer?) {
        self.offer = offer
        second = 0
        isHidden = offer == nil
        (pieces, drawn, outOfSight) = ([], [], 0)
        place()
    }

    /// Works out what is on the screen and where. Call after every scroll and
    /// layout. Only the lines on the screen are looked at.
    func place() {
        guard let offer, let view = textView, let clip = view.enclosingScrollView?.contentView else { return }
        let seen = view.convert(clip.bounds, from: clip)
        if frame != seen { frame = seen }
        (pieces, drawn) = ([], [])
        needsDisplay = true
        guard let shown = view.shownRange, let text = view.textStorage?.mutableString else { return }
        let lines = text.lineRange(for: shown)
        func isSeen(_ range: NSRange) -> Bool { range.location <= NSMaxRange(lines) && NSMaxRange(range) >= lines.location }
        let done = offer.done.filter { isSeen($0.range) }, places = offer.places.filter { isSeen($0.range) }, unsure = offer.unsure.filter { isSeen($0.range) }
        outOfSight = offer.places.count - places.count
        let marks = (done.map { ($0.range, Kind.done($0.old)) } + places.map { ($0.range, .place($0.new)) } + unsure.map { ($0.range, .unsure($0.why)) })
            .filter { NSMaxRange($0.0) <= text.length && !isCovered($0.0.location) }.sorted { $0.0.location < $1.0.location }
        if offer.rule.isAboutLines { rows(marks, view, text) } else { words(marks, offer.rule, view, text) }
        drawn = pieces.compactMap { if case .letters(let text, _) = $0 { text.string } else if case .text(let text, _) = $0 { text.string } else { nil } }
    }

    // MARK: - Whole lines

    /// A line of the page: its letters, and its room.
    private struct Row {
        var kind: Kind
        /// The page's words of this line without its "- ", one box for each
        /// row of them.
        var boxes: [NSRect]
        var baseline: CGFloat
        var room: NSRect
        var font: NSFont
        /// What stands in the second column.
        var text: NSAttributedString
        /// What stands in the first, when that isn't what the page says: the
        /// old words of a line the person changed.
        var old: NSAttributedString?
        /// How far into the second column the caret stands, if it is here.
        var caret: CGFloat?
        /// Some of it is selected: then the page's own words are seen.
        var isSelected = false
        /// Where the first column ends.
        var end: CGFloat { old.map { boxes[0].minX + ceil($0.size().width) } ?? boxes[0].maxX }
    }

    private static let side: CGFloat = 14

    private func rows(_ marks: [(NSRange, Kind)], _ view: ContextTextView, _ text: NSMutableString) {
        let left = view.textContainerOrigin.x + (view.textContainer?.lineFragmentPadding ?? 0)
        let width = (view.textContainer?.size.width ?? view.bounds.width) - 2 * (view.textContainer?.lineFragmentPadding ?? 0), right = left + width
        let small = NSFont.systemFont(ofSize: 14)
        func label(_ kind: Kind) -> NSAttributedString {
            let (words, token): (String, ThemeToken) = switch kind {
            case .done: ("you did this", .good)
            case .place: ("suggested", .tertiary)
            case .unsure: ("you choose", .live)
            }
            return NSAttributedString(string: words, attributes: [.font: small, .foregroundColor: ContextTheme.color(token)])
        }
        let labels = ceil(label(.done("")).size().width)
        let rows: [Row] = marks.compactMap { range, kind in
            guard range.length > 0, let line = Self.line(at: range.location, view), let storage = view.textStorage else { return nil }
            let head = Twice.headLength(of: text.substring(with: range)), at = min(range.location + head, storage.length - 1)
            let boxes = Self.boxes(of: NSRange(location: range.location + head, length: max(0, range.length - head)), view)
            guard !boxes.isEmpty else { return nil }
            // The line's own size, and not the look of its first word.
            let isTitle = text.character(at: range.location) == 0x23 || range.location == 0 && view.titlesFirstLine
            let font = isTitle ? (storage.attribute(.font, at: at, effectiveRange: nil) as? NSFont) ?? view.look.bodyFont : view.look.bodyFont
            @MainActor func body(_ line: String, _ color: NSColor) -> NSAttributedString { TwiceWording.drawn((line as NSString).substring(from: Twice.headLength(of: line)), font: font, color: color, look: view.look) }
            var old: NSAttributedString?, caret: CGFloat?
            let shown: NSAttributedString
            switch kind {
            case .place(let new): shown = body(new, Self.newWords())
            case .done(let was):
                old = Self.struck(body(was, ContextTheme.color(.tertiary)))
                shown = body(text.substring(with: range), ContextTheme.color(.text))
                let place = view.selectedRange().location
                if view.window?.firstResponder === view, place >= range.location + head, place <= NSMaxRange(range) {
                    let before = text.substring(with: NSRange(location: range.location + head, length: place - range.location - head))
                    caret = min(shown.size().width, TwiceWording.drawn(before, font: font, color: .black, look: view.look).size().width)
                }
            case .unsure(let why): shown = NSAttributedString(string: TwiceWording.why(why), attributes: [.font: font, .foregroundColor: ContextTheme.color(.live)])
            }
            // The last line of a note has an empty one below it, or no room.
            var room = line.frame
            if font == view.look.bodyFont { room.size.height = CGFloat(boxes.count) * view.look.line + view.look.spacing }
            return Row(kind: kind, boxes: boxes, baseline: line.baseline, room: room, font: font, text: shown, old: old, caret: caret, isSelected: NSIntersectionRange(view.selectedRange(), range).length > 0)
        }
        guard !rows.isEmpty else { return }
        // One long line doesn't take the second column from all the others.
        let short = rows.filter { $0.boxes.count == 1 && $0.end <= left + width * 0.5 }
        second = max(second, (left + width * 0.31).rounded(), (short.map(\.end).max() ?? 0).rounded(.up) + 24)
        func fits(_ row: Row) -> Bool {
            guard row.boxes.count == 1, row.end + 16 <= second else { return false }
            if case .unsure = row.kind { return second + 16 + labels <= right }
            return second + ceil(row.text.size().width) + 16 + labels <= right
        }
        let isMostlyShort = rows.count(where: fits) * 2 > rows.count
        for row in rows {
            let room = NSRect(x: left - Self.side, y: row.room.minY, width: width + 2 * Self.side, height: row.room.height)
            let green = Piece.fill(room.insetBy(dx: 0, dy: 1), .good, 0.07, radius: 8)
            guard isMostlyShort, fits(row) else {
                if case .done = row.kind { pieces.append(green) }
                inPlace(row, left: left, width: width, view: view, label: label(row.kind))
                continue
            }
            switch row.kind {
            case .done where row.isSelected: pieces.append(green)
            case .done:
                // The page has the new words where the old ones stood. As on
                // every other row, the old ones are on the left.
                pieces.append(.fill(NSRect(x: row.boxes[0].minX - 1, y: room.minY, width: right - row.boxes[0].minX + 1, height: room.height), .window, 1, radius: 0))
                pieces.append(green)
                if let old = row.old { pieces.append(.letters(old, NSPoint(x: row.boxes[0].minX, y: row.baseline))) }
                if let caret = row.caret {
                    pieces.append(.fill(NSRect(x: (second + caret).rounded(), y: row.baseline - ceil(row.font.ascender), width: CanvasTypography.caretWidth, height: ceil(row.font.ascender - row.font.descender)), .accent, 1, radius: 0))
                }
            case .place: strike(row.boxes, row.font, row.baseline)
            case .unsure: pieces.append(.fill(row.boxes[0], .window, 0.4, radius: 0))
            }
            pieces.append(.fill(NSRect(x: left, y: room.maxY, width: width, height: 1), .lineSoft, 1, radius: 0))
            let note = label(row.kind)
            pieces.append(.letters(note, NSPoint(x: right - ceil(note.size().width), y: row.baseline)))
            if case .done = row.kind, row.isSelected { continue }
            pieces.append(.letters(row.text, NSPoint(x: second, y: row.baseline)))
        }
    }

    /// No room beside it: the new line lies over the old one.
    private func inPlace(_ row: Row, left: CGFloat, width: CGFloat, view: ContextTextView, label: NSAttributedString) {
        switch row.kind {
        case .done: return
        case .unsure(let why):
            under(row.boxes, row.baseline, .live)
            chip(Self.small(TwiceWording.why(why), .live, Self.smallFont(row.font)), above: row.boxes[0], after: nil, font: row.font, small: Self.smallFont(row.font))
        case .place:
            // The list's dash stays, and the rows below begin where they did.
            let first = row.boxes[0], edge = row.boxes.map(\.minX).min() ?? left
            let room = NSRect(x: edge, y: row.room.minY, width: left + width - edge, height: row.room.height)
            pieces.append(.fill(NSRect(x: first.minX, y: room.minY + 1, width: room.maxX - first.minX, height: room.height - 1), .window, 1, radius: 0))
            if first.maxY < room.maxY { pieces.append(.fill(NSRect(x: room.minX, y: first.maxY, width: room.width, height: room.maxY - first.maxY), .window, 1, radius: 0)) }
            pieces.append(.fill(NSRect(x: left - Self.side, y: room.minY + 3, width: 2, height: room.height - 6), .accent, 1, radius: 1))
            let words = NSMutableAttributedString(attributedString: row.text), whole = NSRange(location: 0, length: words.length)
            let style = NSMutableParagraphStyle()
            style.firstLineHeadIndent = first.minX - edge
            // The page's own distance from line to line.
            (style.minimumLineHeight, style.maximumLineHeight) = (view.look.line, view.look.line)
            words.addAttribute(.paragraphStyle, value: style, range: whole)
            func height() -> CGFloat { words.boundingRect(with: NSSize(width: room.width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin).height }
            // One row more than the old line has: smaller, down to a size
            // that can still be read.
            var scale: CGFloat = 1
            while height() > room.height + 4, scale > 0.75 {
                scale -= 0.05
                words.enumerateAttribute(.font, in: whole) { value, range, _ in
                    if let font = value as? NSFont { words.addAttribute(.font, value: font.withSize(row.font.pointSize * scale), range: range) }
                }
                (style.minimumLineHeight, style.maximumLineHeight) = (view.look.line * scale, view.look.line * scale)
                words.addAttribute(.paragraphStyle, value: style, range: whole)
            }
            pieces.append(.text(words, room))
            // Behind the last words, when there is room.
            if let end = Self.end(of: words, in: room.width), end.y <= room.height, end.x + 16 + ceil(label.size().width) <= room.width {
                pieces.append(.letters(label, NSPoint(x: room.maxX - ceil(label.size().width), y: room.minY + end.y)))
            }
        }
    }

    /// Where the last row of these words ends, and its baseline.
    private static func end(of words: NSAttributedString, in width: CGFloat) -> NSPoint? {
        let storage = NSTextStorage(attributedString: words), layout = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        guard layout.numberOfGlyphs > 0 else { return nil }
        layout.ensureLayout(for: container)
        let last = layout.numberOfGlyphs - 1, row = layout.lineFragmentRect(forGlyphAt: last, effectiveRange: nil)
        return NSPoint(x: layout.lineFragmentUsedRect(forGlyphAt: last, effectiveRange: nil).maxX, y: row.minY + layout.location(forGlyphAt: last).y)
    }

    // MARK: - Words in a line

    private func words(_ marks: [(NSRange, Kind)], _ rule: TwiceRule, _ view: ContextTextView, _ text: NSMutableString) {
        // Two labels on one row never lie over each other.
        var ends: [Int: CGFloat] = [:]
        for (range, kind) in marks {
            let boxes = Self.boxes(of: range, view)
            guard let first = boxes.first, let storage = view.textStorage, range.location < storage.length else { continue }
            let font = (storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont) ?? view.look.bodyFont
            let baseline = first.midY + (font.capHeight / 2).rounded()
            // The rows of a table's cell are closer.
            let small = Self.smallFont(font, isTight: first.height < view.look.line - 2)
            var words: (NSAttributedString, ThemeToken)?
            switch kind {
            case .done:
                for box in boxes { pieces.append(.fill(Self.letters(box, font).insetBy(dx: -2, dy: 0), .good, 0.16, radius: 3)) }
            case .place(let new):
                if case .mark(let open, _, _) = rule {
                    under(boxes, baseline, .accent, isDotted: false, font: font)
                    words = (Self.small(TwiceWording.name(ofMark: String(decoding: open, as: UTF16.self)), .accent, small), .accent)
                } else {
                    strike(boxes, font, nil)
                    words = (TwiceWording.drawn(new, font: small, color: Self.newWords()), .accent)
                }
            case .unsure(let why):
                under(boxes, baseline, .live, font: font)
                words = (Self.small(TwiceWording.why(why), .live, small), .live)
            }
            guard let words else { continue }
            let row = Int(first.midY)
            ends[row] = chip(words.0, above: first, after: ends[row], font: font, small: small)
        }
    }

    private static func small(_ words: String, _ token: ThemeToken, _ font: NSFont) -> NSAttributedString {
        NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: ContextTheme.color(token)])
    }

    /// Letters that fit between two lines of such words.
    private static func smallFont(_ font: NSFont, isTight: Bool = false) -> NSFont { .systemFont(ofSize: min(13, max(9, (font.pointSize * (isTight ? 0.5 : 0.61)).rounded())), weight: .medium) }

    /// Small words over the old ones, between them and the line above. Gives
    /// back where they end.
    @discardableResult
    private func chip(_ words: NSAttributedString, above box: NSRect, after end: CGFloat?, font: NSFont, small: NSFont) -> CGFloat {
        let size = words.size()
        // From the foot of the line above to the top of the letters here.
        let baseline = (box.midY - font.capHeight / 2 - 3).rounded()
        let page = textView.map { $0.textContainerOrigin.x + ($0.textContainer?.size.width ?? $0.bounds.width) } ?? .greatestFiniteMagnitude
        let x = max(end.map { $0 + 4 } ?? 0, min(box.minX, page - ceil(size.width) - 4))
        let room = NSRect(x: (x - 2).rounded(), y: baseline - ceil(small.capHeight) - 1, width: ceil(size.width) + 4, height: ceil(small.capHeight) + 3)
        pieces.append(.fill(room, .window, 0.85, radius: 2))
        pieces.append(.letters(words, NSPoint(x: room.minX + 2, y: baseline)))
        return room.maxX
    }

    /// Letters from the top of a capital to a little below the line, in a box
    /// that has the line's room around them.
    private static func letters(_ box: NSRect, _ font: NSFont) -> NSRect {
        let high = font.capHeight + 7
        return NSRect(x: box.minX, y: box.midY - high / 2, width: box.width, height: high)
    }

    /// The page's words as those that go: paler, with a line through them.
    private func strike(_ boxes: [NSRect], _ font: NSFont, _ baseline: CGFloat?) {
        for box in boxes {
            pieces.append(.fill(box, .window, 0.5, radius: 0))
            let y = baseline.map { $0 - font.xHeight / 2 } ?? box.midY + font.capHeight / 2 - font.xHeight / 2
            pieces.append(.line(from: NSPoint(x: box.minX, y: y.rounded() + 0.5), to: NSPoint(x: box.maxX, y: y.rounded() + 0.5), .tertiary, isDotted: false))
        }
    }

    private func under(_ boxes: [NSRect], _ baseline: CGFloat, _ token: ThemeToken, isDotted: Bool = true, font: NSFont? = nil) {
        for box in boxes {
            let y = (font.map { box.midY + $0.capHeight / 2 + 3 } ?? box.maxY - 3).rounded() + 0.5
            pieces.append(.line(from: NSPoint(x: box.minX, y: y), to: NSPoint(x: box.maxX, y: y), token, isDotted: isDotted))
        }
    }

    private static func struck(_ words: NSAttributedString) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: words)
        out.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: ContextTheme.color(.tertiary)], range: NSRange(location: 0, length: out.length))
        return out
    }

    /// Between the page's text and the accent, in every theme: words that
    /// could be there and aren't yet.
    static func newWords(in theme: ColorTheme = ContextTheme.current) -> NSColor {
        NSColor(name: "Context.\(theme.rawValue).twice") { appearance in
            let dark = !theme.followsSystem || appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let text = ContextTheme.resolved(.text, in: theme, dark: dark)
            return text.blended(withFraction: 0.55, of: ContextTheme.resolved(.accent, in: theme, dark: dark)) ?? text
        }
    }

    // MARK: - Where things are

    /// One box for each row the words take, in the page's coordinates.
    static func boxes(of range: NSRange, _ view: ContextTextView) -> [NSRect] {
        if let own = view.quiet.tables.boxes(of: range) { return own }
        guard range.length > 0, let layout = view.textLayoutManager, let start = layout.location(layout.documentRange.location, offsetBy: range.location),
              let end = layout.location(start, offsetBy: range.length), let words = NSTextRange(location: start, end: end) else { return [] }
        var out: [NSRect] = []
        let origin = view.textContainerOrigin
        layout.enumerateTextSegments(in: words, type: .standard, options: [.rangeNotRequired]) { _, frame, _, _ in
            let box = frame.offsetBy(dx: origin.x, dy: origin.y)
            guard box.width > 0.5 else { return true }
            if let last = out.last, abs(last.midY - box.midY) < 2 { out[out.count - 1] = last.union(box) } else { out.append(box) }
            return true
        }
        return out
    }

    /// The baseline of a line's first row, and the room all its rows take.
    private static func line(at index: Int, _ view: ContextTextView) -> (baseline: CGFloat, frame: NSRect)? {
        guard let layout = view.textLayoutManager, let place = layout.location(layout.documentRange.location, offsetBy: index),
              let fragment = layout.textLayoutFragment(for: place), let first = fragment.textLineFragments.first else { return nil }
        let frame = fragment.layoutFragmentFrame.offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
        return (frame.minY + first.typographicBounds.minY + first.glyphOrigin.y, frame)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }
        NSBezierPath(rect: bounds).addClip()
        let shift = NSAffineTransform()
        shift.translateX(by: -frame.minX, yBy: -frame.minY)
        shift.concat()
        for piece in pieces {
            switch piece {
            case .fill(let rect, let token, let alpha, let radius):
                ContextTheme.color(token).withAlphaComponent(alpha).setFill()
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            case .line(let from, let to, let token, let isDotted):
                ContextTheme.color(token).setStroke()
                let path = NSBezierPath()
                path.lineWidth = isDotted ? 2 : 1
                if isDotted {
                    path.setLineDash([0.1, 4], count: 2, phase: 0)
                    path.lineCapStyle = .round
                }
                path.move(to: from)
                path.line(to: to)
                path.stroke()
            case .text(let words, let rect):
                words.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            case .letters(let words, let place):
                // The baseline is where the page has its own.
                words.draw(with: NSRect(origin: place, size: .zero), options: [])
            }
        }
    }
}
