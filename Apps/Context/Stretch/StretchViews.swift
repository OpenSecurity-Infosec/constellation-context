import AppKit
import ContextAI
import ContextDomain

/// Text of the page's own look, for words that are shown over the page and are
/// not in it yet.
@MainActor
enum StretchText {
    /// One line of the page, the room around it included.
    static var line: CGFloat { ContextSettings.shared.fontSize * CanvasTypography.bodyLineHeight }
    /// The part of that room above the letters, and as much is below them.
    static var lead: CGFloat { max(0, line - ContextTheme.naturalLine(ContextTheme.bodyFont)) / 2 }

    static func attributed(_ text: String) -> NSAttributedString {
        let style = ContextTheme.bodyParagraph(prose: true)
        let storage = NSTextStorage(string: text, attributes: [
            .font: ContextTheme.bodyFont, .foregroundColor: ContextTheme.ink, .paragraphStyle: style,
        ])
        MarkdownStyling.apply(to: storage)
        // The first line starts at the very top.
        let first = (text as NSString).lineRange(for: NSRange(location: 0, length: 0))
        if first.length > 0, let top = style.mutableCopy() as? NSMutableParagraphStyle {
            top.paragraphSpacingBefore = 0
            storage.addAttribute(.paragraphStyle, value: top, range: first)
        }
        return NSAttributedString(attributedString: storage)
    }

    /// How tall `text` is, `width` wide, in the page's lines.
    static func height(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        let between = ContextSettings.shared.fontSize * CanvasTypography.paragraphSpacing
        let whole = text.string as NSString
        var height: CGFloat = 0, at = 0, count = 0
        while at < whole.length {
            let range = whole.lineRange(for: NSRange(location: at, length: 0))
            at = NSMaxRange(range)
            let words = text.attributedSubstring(from: NSRange(location: range.location, length: range.length - (whole.character(at: at - 1) == 0x0A ? 1 : 0)))
            let box = words.boundingRect(with: NSSize(width: max(1, width), height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin)
            height += max(1, ((box.height + lead) / line).rounded()) * line
            count += 1
        }
        return height + CGFloat(max(0, count - 1)) * between
    }
}

/// The pill on a paragraph's bottom edge. It is what is grabbed; the page gets
/// every other click.
@MainActor
final class StretchGrip: NSView {
    static let size = NSSize(width: 80, height: 10)
    /// A little more than what is drawn, so that it is easy to hit.
    static let reach = NSSize(width: 8, height: 5)

    var onGrab: ((NSEvent) -> Void)?
    var onPull: ((NSEvent) -> Void)?
    var onLetGo: (() -> Void)?
    /// One length longer (1) or shorter (-1), for VoiceOver.
    var onStep: ((Int) -> Void)?
    var spoken = ""

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// The pill in the layer's numbers, from its middle and its top.
    func put(center: CGFloat, top: CGFloat) {
        let frame = NSRect(x: (center - Self.size.width / 2).rounded(), y: top.rounded(), width: Self.size.width, height: Self.size.height)
            .insetBy(dx: -Self.reach.width, dy: -Self.reach.height)
        if self.frame != frame {
            self.frame = frame
            window?.invalidateCursorRects(for: self)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        ContextTheme.color(.accent).setFill()
        let pill = bounds.insetBy(dx: Self.reach.width, dy: Self.reach.height)
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { onGrab?(event) }
    override func mouseDragged(with event: NSEvent) {
        NSCursor.resizeUpDown.set()
        onPull?(event)
    }
    override func mouseUp(with event: NSEvent) { onLetGo?() }

    override func isAccessibilityElement() -> Bool { !isHidden }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { "How much this paragraph says" }
    override func accessibilityValue() -> Any? { spoken }
    override func accessibilityIdentifier() -> String { "stretch.grip" }
    override func accessibilityPerformIncrement() -> Bool { onStep?(1); return onStep != nil }
    override func accessibilityPerformDecrement() -> Bool { onStep?(-1); return onStep != nil }
}

/// Who it is for, from plain words to technical.
@MainActor
final class StretchSlider: NSView {
    static let knob: CGFloat = 18
    static let height: CGFloat = 24

    private(set) var value = StretchRequest.ownWords
    /// Where the knob is while it is dragged, from 0 to 1.
    private(set) var dragged: CGFloat?
    /// It moved, and hasn't been let go of.
    var onDrag: (() -> Void)?
    var onSet: ((Int) -> Void)?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func set(_ level: Int) {
        guard value != level || dragged != nil else { return }
        (value, dragged) = (level, nil)
        needsDisplay = true
    }

    private var track: NSRect { NSRect(x: Self.knob / 2, y: bounds.midY - 2, width: max(1, bounds.width - Self.knob), height: 4) }
    var place: CGFloat { dragged ?? CGFloat(value) / CGFloat(StretchRequest.levels.upperBound) }
    var nearest: Int { Int((place * CGFloat(StretchRequest.levels.upperBound)).rounded()) }

    override func draw(_ dirtyRect: NSRect) {
        ContextTheme.color(.line).setFill()
        let line = track.insetBy(dx: -Self.knob / 2, dy: 0)
        NSBezierPath(roundedRect: line, xRadius: 2, yRadius: 2).fill()
        ContextTheme.color(.text).setFill()
        let x = track.minX + place * track.width
        NSBezierPath(ovalIn: NSRect(x: x - Self.knob / 2, y: bounds.midY - Self.knob / 2, width: Self.knob, height: Self.knob)).fill()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { follow(event) }
    override func mouseDragged(with event: NSEvent) { follow(event) }
    override func mouseUp(with event: NSEvent) {
        follow(event)
        choose(nearest)
    }

    private func follow(_ event: NSEvent) {
        dragged = min(1, max(0, (convert(event.locationInWindow, from: nil).x - track.minX) / track.width))
        needsDisplay = true
        onDrag?()
    }

    func choose(_ level: Int) {
        let level = min(max(level, StretchRequest.levels.lowerBound), StretchRequest.levels.upperBound)
        set(level)
        onSet?(level)
    }

    /// What VoiceOver says of a place on it.
    static func spoken(_ level: Int) -> String {
        switch level {
        case StretchRequest.ownWords: "Your own words"
        case ..<StretchRequest.ownWords: "Plainer, \(StretchRequest.ownWords - level) of \(StretchRequest.ownWords)"
        default: "More technical, \(level - StretchRequest.ownWords) of \(StretchRequest.ownWords)"
        }
    }

    override func isAccessibilityElement() -> Bool { !isHidden }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { "Who it’s for, from plain words to technical" }
    override func accessibilityValue() -> Any? { Self.spoken(value) }
    override func accessibilityIdentifier() -> String { "stretch.audience" }
    override func accessibilityPerformIncrement() -> Bool { choose(value + 1); return true }
    override func accessibilityPerformDecrement() -> Bool { choose(value - 1); return true }
}

/// What lies over the paragraph while it is pulled: the box, the place of the
/// words that were pulled away, the lengths beside it and the slider below.
/// Nothing here is in the page's text.
@MainActor
final class StretchCanvas: NSView {
    enum Words: Equatable {
        /// The page's own text shows through.
        case page
        case over(NSAttributedString)
    }

    struct Picture: Equatable {
        var layout: StretchLayout
        /// The page's column.
        var column: NSRect
        var words: Words
        /// Something shorter is being written: what is there is only the text before it.
        var isWaiting: Bool
        var stops: [StretchStop]
        var count: Int
        var of: Int
        var hint: String
        /// The hint is about something that went wrong.
        var isMessage: Bool
    }

    var picture: Picture? { didSet { if picture != oldValue { needsDisplay = true; needsLayout = true } } }
    let slider = StretchSlider()

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(slider)
        slider.onDrag = { [weak self] in self?.needsDisplay = true }
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// The page behind it is covered, so a click here must not reach it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let picture else { return nil }
        let local = convert(point, from: superview)
        if !slider.isHidden, slider.frame.insetBy(dx: -4, dy: -4).contains(local) { return slider }
        return cover(picture).contains(local) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {}
    override func resetCursorRects() { if let picture { addCursorRect(cover(picture), cursor: .arrow) } }

    /// All that is drawn over the page's own column.
    private func cover(_ picture: Picture) -> NSRect {
        NSRect(x: picture.column.minX - StretchLayout.side, y: 0, width: picture.column.width + 2 * StretchLayout.side, height: bounds.height)
    }

    /// The slider's track on the board: 100 in from the left, 90 from the right.
    private func track(_ picture: Picture) -> NSRect? {
        picture.layout.slider.map { top in
            NSRect(x: picture.column.minX + 100, y: top + 10 - StretchSlider.height / 2, width: max(40, picture.column.width - 190), height: StretchSlider.height)
        }
    }

    override func layout() {
        super.layout()
        guard let picture else { return }
        if let track = track(picture) {
            slider.frame = track
            slider.isHidden = false
        } else {
            slider.isHidden = true
        }
    }

    // MARK: - Drawing

    static let hintFont = NSFont.systemFont(ofSize: 15)

    static func title(_ stop: StretchStop) -> String {
        switch stop {
        case .oneLine: "One line"
        case .keyPoints: "Key points"
        case .everything: "Everything"
        }
    }

    static func words(_ count: Int) -> String { count == 1 ? "1 word" : "\(count) words" }

    private func write(_ text: String, x: CGFloat, top: CGFloat, size: CGFloat, weight: NSFont.Weight = .regular, line: CGFloat, color: ThemeToken, right: Bool = false) {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ContextTheme.color(color)])
        let box = string.size()
        string.draw(at: NSPoint(x: right ? x - box.width : x, y: top + (line - box.height) / 2))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let picture else { return }
        let layout = picture.layout, cover = cover(picture), column = picture.column
        let box = NSRect(x: cover.minX, y: 0, width: cover.width, height: layout.box).insetBy(dx: 0.5, dy: 0.5)
        let shape = NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10)

        // The page's own words go under the page's color, except where the box shows them.
        ContextTheme.editorBackground.setFill()
        NSRect(x: cover.minX, y: layout.box, width: cover.width, height: bounds.height - layout.box).fill()
        if case .over(let words) = picture.words {
            NSRect(x: cover.minX, y: 1, width: cover.width, height: layout.box).fill()
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            words.draw(with: NSRect(x: column.minX, y: StretchLayout.pad + StretchText.lead, width: column.width, height: 100_000), options: .usesLineFragmentOrigin)
            NSGraphicsContext.restoreGraphicsState()
        }
        if picture.isWaiting {
            ContextTheme.editorBackground.withAlphaComponent(0.55).setFill()
            shape.fill()
        }
        ContextTheme.color(.faint).setStroke()
        shape.lineWidth = 1
        shape.stroke()

        if let away = layout.away {
            let place = NSRect(x: cover.minX, y: away.top, width: cover.width, height: away.height).insetBy(dx: 0.5, dy: 0.5)
            let dashed = NSBezierPath(roundedRect: place, xRadius: 10, yRadius: 10)
            ContextTheme.color(.accent).withAlphaComponent(0.045).setFill()
            dashed.fill()
            ContextTheme.color(.line).setStroke()
            dashed.setLineDash([3, 3], count: 2, phase: 0)
            dashed.stroke()
            ContextTheme.color(.selected).setFill()
            for (index, top) in layout.bars.enumerated() {
                let bar = NSRect(x: column.minX, y: top, width: (column.width * StretchLayout.barWidth(index, of: layout.bars.count)).rounded(), height: 7)
                NSBezierPath(roundedRect: bar, xRadius: 3.5, yRadius: 3.5).fill()
            }
        }
        if layout.isWide { drawLengths(picture, x: cover.maxX + 16) } else { drawRow(picture) }

        if let top = layout.slider {
            let level = slider.nearest
            write("Plain words", x: column.minX, top: top, size: 14, line: 21, color: level < StretchRequest.ownWords ? .text : .secondary)
            write("Technical", x: column.maxX, top: top, size: 14, line: 21, color: level > StretchRequest.ownWords ? .text : .secondary, right: true)
        }
        Self.hint(picture.hint, isMessage: picture.isMessage)
            .draw(with: NSRect(x: column.minX, y: layout.hintTop + 2, width: Self.hintWidth(column: column.width, wide: layout.isHintWide), height: 400), options: .usesLineFragmentOrigin)
    }

    static func hint(_ text: String, isMessage: Bool) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: hintFont, .foregroundColor: ContextTheme.color(isMessage ? .text : .secondary)])
    }

    /// On a wide page the hint may go on under the lengths, on one line.
    static func hintWidth(column: CGFloat, wide: Bool) -> CGFloat { wide ? column + 160 : column }

    private func countText(_ picture: Picture) -> String { picture.isWaiting ? "Writing…" : Self.words(picture.count) }

    private func drawLengths(_ picture: Picture, x: CGFloat) {
        let layout = picture.layout
        if let ruler = layout.ruler {
            ContextTheme.color(.line).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: ruler.top, width: 2, height: ruler.height), xRadius: 1, yRadius: 1).fill()
        }
        for stop in picture.stops {
            let top = switch stop {
            case .oneLine: layout.oneLineLabel
            case .keyPoints: layout.keyPointsLabel
            case .everything: layout.everythingLabel
            }
            write(Self.title(stop), x: x + 14, top: top, size: 13, line: 20, color: stop == layout.stop ? .text : .secondary)
        }
        write(countText(picture), x: x, top: layout.count, size: 15, weight: .semibold, line: 22, color: .accent)
        write("of \(picture.of)", x: x, top: layout.count + 24, size: 14, line: 21, color: .secondary)
    }

    /// Without room beside the page, one line below says the same.
    private func drawRow(_ picture: Picture) {
        guard let top = picture.layout.row else { return }
        write(Self.title(picture.layout.stop), x: picture.column.minX, top: top, size: 13, line: 20, color: .text)
        let of = " of \(picture.of)"
        let width = NSAttributedString(string: of, attributes: [.font: NSFont.systemFont(ofSize: 14)]).size().width
        write(of, x: picture.column.maxX, top: top, size: 14, line: 20, color: .secondary, right: true)
        write(countText(picture), x: picture.column.maxX - width, top: top, size: 14, weight: .semibold, line: 20, color: .accent, right: true)
    }

    // MARK: - For VoiceOver

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { slider.isHidden ? [] : [slider] }
}

/// Draws nothing and takes no click. It says where the pointer is on the page.
@MainActor
final class StretchPointer: NSView {
    var onMove: ((NSPoint?) -> Void)?
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) { onMove?(convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { onMove?(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { onMove?(nil) }
}
