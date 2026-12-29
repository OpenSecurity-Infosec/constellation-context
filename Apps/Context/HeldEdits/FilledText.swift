import AppKit
import ContextDomain
import ContextStore

/// The words of a line that is filled in below one of the person's (board 2),
/// and which of its sentences is where. Gray, a little smaller than the page's
/// text, and in the margin a glass.
@MainActor
final class FilledText {
    /// Between the person's line and these words, and between these and the
    /// outline's edges.
    static let above: CGFloat = 8, pad: CGFloat = 3
    static let margin: CGFloat = 38
    private static let glass: CGFloat = 18, glassPlace: CGFloat = 32

    let words: String
    private let from: [AgentSource]
    /// Where each sentence is in the words, by the sources it has.
    private var sentences: [(range: NSRange, sources: [AgentSource])] = []

    var font = ContextTheme.bodyFont { didSet { if font != oldValue { laidOutFor = nil } } }
    /// Where the words begin, in the chip.
    private(set) var start = NSPoint.zero
    private var width: CGFloat = 0
    private var laidOutFor: CGFloat?
    private let storage = NSTextStorage(), layout = NSLayoutManager(), container = NSTextContainer()

    init(_ words: String, from: [AgentSource]) {
        (self.words, self.from) = (words, from)
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let text = words as NSString
        var next = 0
        for source in from {
            if let last = sentences.last, text.substring(with: last.range) == source.about { sentences[sentences.count - 1].sources.append(source); continue }
            let range = text.range(of: source.about, options: .literal, range: NSRange(location: next, length: text.length - next))
            guard range.location != NSNotFound else { continue }
            sentences.append((range, [source]))
            next = NSMaxRange(range)
        }
    }

    // MARK: Measures

    private var size: CGFloat { (font.pointSize * 17 / 18 * 2).rounded() / 2 }

    private func lay(out width: CGFloat) {
        guard laidOutFor != width else { return }
        laidOutFor = width
        let style = NSMutableParagraphStyle(), line = (size * 26 / 17).rounded()
        (style.minimumLineHeight, style.maximumLineHeight) = (line, line)
        let own = NSFont(descriptor: font.fontDescriptor, size: size) ?? .systemFont(ofSize: size)
        // The spare room of a line goes above its letters; half of it belongs below.
        let lift = (line - ContextTheme.naturalLine(own)) / 2
        storage.setAttributedString(NSAttributedString(string: words, attributes: [.font: own, .paragraphStyle: style, .baselineOffset: max(0, lift)]))
        container.size = NSSize(width: max(40, width), height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
    }

    func height(_ width: CGFloat) -> CGFloat {
        lay(out: width)
        return layout.usedRect(for: container).height.rounded(.up)
    }

    /// Of the outline around the words, which reaches into the margin. `text`
    /// is where they begin.
    func frame(_ text: NSPoint, width: CGFloat) -> NSRect {
        let height = height(width), left = max(2, text.x - Self.margin)
        let used = layout.usedRect(for: container).width.rounded(.up)
        return NSRect(x: left, y: text.y - Self.pad, width: text.x + max(width - 48, min(used + 10, width + 6)) - left, height: height + 2 * Self.pad)
    }

    func place(_ start: NSPoint, width: CGFloat) {
        (self.start, self.width) = (start, width)
        lay(out: width)
    }

    /// Where the last line ends, in the chip.
    var end: CGFloat {
        lay(out: width)
        let last = max(0, layout.numberOfGlyphs - 1)
        return start.x + (layout.numberOfGlyphs == 0 ? 0 : layout.lineFragmentUsedRect(forGlyphAt: last, effectiveRange: nil).maxX)
    }

    // MARK: Sources

    /// The sentence at a place in the chip. Nil in the margin and behind the
    /// last word.
    func sentence(at place: NSPoint) -> Int? {
        lay(out: width)
        let point = NSPoint(x: place.x - start.x, y: place.y - start.y)
        guard layout.numberOfGlyphs > 0, point.x >= 0 else { return nil }
        let glyph = layout.glyphIndex(for: point, in: container)
        guard layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).insetBy(dx: -4, dy: -Self.pad).contains(point) else { return nil }
        let letter = layout.characterIndexForGlyph(at: glyph)
        return sentences.firstIndex { NSLocationInRange(letter, $0.range) }
    }

    /// Of one sentence, or of all, each once.
    func sources(of sentence: Int?) -> [FilledCard.Source] {
        let all = sentence.flatMap { sentences.indices.contains($0) ? sentences[$0].sources : nil } ?? from
        var out: [FilledCard.Source] = []
        for source in all {
            let one = FilledCard.Source(title: CleanText.line(source.title, limit: 90), words: CleanText.line(source.words, limit: 260))
            if !out.contains(one) { out.append(one) }
        }
        return out
    }

    var spokenSources: String {
        sources(of: nil).map { " From \($0.title)" + ($0.words.isEmpty ? "." : ": “\($0.words)”") }.joined()
    }

    // MARK: Drawing

    func draw(in bounds: NSRect, isOutlined: Bool) {
        if isOutlined {
            // The page's own color below it: it may lie on another line's edge.
            let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            ContextTheme.color(.line).setStroke()
            box.stroke()
        }
        lay(out: width)
        let all = NSRange(location: 0, length: layout.numberOfGlyphs)
        layout.addTemporaryAttribute(.foregroundColor, value: ContextTheme.color(.secondary), forCharacterRange: NSRange(location: 0, length: storage.length))
        layout.drawGlyphs(forGlyphRange: all, at: start)
        // A narrow page has no margin for it.
        if start.x >= Self.glassPlace - 4 { Self.drawGlass(at: NSPoint(x: start.x - Self.glassPlace, y: start.y + ((size * 26 / 17 - Self.glass) / 2).rounded())) }
    }

    private static func drawGlass(at place: NSPoint) {
        let scale = glass / 16, path = NSBezierPath()
        path.appendOval(in: NSRect(x: place.x + 2 * scale, y: place.y + 2 * scale, width: 10 * scale, height: 10 * scale))
        path.move(to: NSPoint(x: place.x + 10.7 * scale, y: place.y + 10.7 * scale))
        path.line(to: NSPoint(x: place.x + 14 * scale, y: place.y + 14 * scale))
        path.lineWidth = 1.4 * scale
        path.lineCapStyle = .round
        ContextTheme.color(.secondary).setStroke()
        path.stroke()
    }
}

/// Where a sentence is from: who said it and when, or which note, and the words.
final class FilledCard: NSView {
    struct Source: Equatable {
        var title: String
        var words: String
    }

    /// Room around it for its shadow.
    static let shade: CGFloat = 40
    private static let side: CGFloat = 20, top: CGFloat = 12, bottom: CGFloat = 20, gap: CGFloat = 4, between: CGFloat = 12

    let sources: [Source]

    init(_ sources: [Source]) {
        self.sources = sources
        super.init(frame: .zero)
        // The line it is about says it to VoiceOver.
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
        setAccessibilityIdentifier("held.source")
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private static func text(_ words: String, size: CGFloat, line: CGFloat, _ color: ThemeToken) -> NSAttributedString {
        let style = NSMutableParagraphStyle(), font = NSFont.systemFont(ofSize: size)
        (style.minimumLineHeight, style.maximumLineHeight) = (line, line)
        return NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: ContextTheme.color(color), .paragraphStyle: style, .baselineOffset: max(0, (line - ContextTheme.naturalLine(font)) / 2)])
    }

    private func rows(_ width: CGFloat) -> [(text: NSAttributedString, frame: NSRect)] {
        var y = Self.top, out: [(NSAttributedString, NSRect)] = []
        func add(_ text: NSAttributedString, _ space: CGFloat) {
            let height = text.boundingRect(with: NSSize(width: width - 2 * Self.side, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height.rounded(.up)
            out.append((text, NSRect(x: Self.side, y: y, width: width - 2 * Self.side, height: height)))
            y += height + space
        }
        for source in sources {
            add(Self.text(source.title, size: 13, line: 20, .secondary), source.words.isEmpty ? Self.between : Self.gap)
            if !source.words.isEmpty { add(Self.text("“\(source.words)”", size: 16, line: 24, .text), Self.between) }
        }
        return out
    }

    func height(_ width: CGFloat) -> CGFloat { (rows(width).last?.frame.maxY ?? 0) + Self.bottom }

    override func draw(_ dirtyRect: NSRect) {
        let place = bounds.insetBy(dx: Self.shade, dy: Self.shade)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowOffset = NSSize(width: 0, height: -12)
        shadow.shadowBlurRadius = 28
        shadow.set()
        ContextTheme.color(.panel).setFill()
        NSBezierPath(roundedRect: place, xRadius: 10, yRadius: 10).fill()
        NSGraphicsContext.restoreGraphicsState()
        ContextTheme.color(.faint).setStroke()
        NSBezierPath(roundedRect: place.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10).stroke()
        for row in rows(place.width) { row.text.draw(with: row.frame.offsetBy(dx: place.minX, dy: place.minY), options: [.usesLineFragmentOrigin]) }
    }
}
