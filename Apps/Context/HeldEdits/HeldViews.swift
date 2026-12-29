import AppKit
import ContextDomain
import ContextStore

/// The mark in the margin beside a change, in the AI's color.
final class HeldBar: NSView {
    /// From the text to its left edge.
    static let gap: CGFloat = 24

    var color = ThemeToken.accent { didSet { if color != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        ContextTheme.color(color).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 1.5, yRadius: 1.5).fill()
    }
}

/// The new words of one change. A click on it goes to the page; Undo and Keep
/// are on its flag.
final class HeldChip: NSView {
    static let gap: CGFloat = 6
    /// The AI's caret is on the end of the words and `tail`, which is there
    /// with and without it: the text must not move when it goes.
    private static let pad: CGFloat = 5, inner: CGFloat = 1, tail: CGFloat = 1, nameGap: CGFloat = 5

    var mark: HeldMark { didSet { if mark.why != oldValue.why { reasonHeights = [:] } } }
    /// Never beside the old words, however short.
    var staysBelow = false
    var isChosen = false { didSet { if isChosen != oldValue { needsDisplay = true } } }
    /// The pointer is on it, which shows on a filled in line.
    var isPointed = false { didSet { if isPointed != oldValue { needsDisplay = true } } }
    /// The AI is writing here right now.
    var isAtCaret = false { didSet { if isAtCaret != oldValue { needsDisplay = true } } }
    /// The last change of its turn, so it has the AI's name.
    var isNewest = false { didSet { if isNewest != oldValue { needsDisplay = true } } }
    /// The AI's name is part of the line.
    var hasNameInLine = false { didSet { if hasNameInLine != oldValue { needsDisplay = true } } }
    var isPlaced = false
    private(set) var isBelow = false { didSet { if isBelow != oldValue { needsDisplay = true } } }
    var flag: HeldFlag?
    /// For a line that is filled in: gray words like the page's own, with a
    /// glass in the margin that leads to where they are from.
    let filled: FilledText?
    /// A click on a filled in line.
    var pressed: (() -> Void)?
    var decide: ((_ keep: Bool) -> Void)?
    var font = ContextTheme.bodyFont {
        didSet {
            guard font != oldValue else { return }
            (heights, knownWordsWidth) = ([:], nil)
            filled?.font = font
            needsDisplay = true
        }
    }

    /// Whether a name at a place covers one of these lines of the text.
    struct Look {
        var place: NSRect
        var lines: NSRange
        var isFree: Bool
    }

    /// The last few (`EditorHeld.canStand`).
    var looked: [Look] = []

    private let words: String
    private var heights: [CGFloat: CGFloat] = [:], reasonHeights: [CGFloat: CGFloat] = [:]
    private var knownWordsWidth: CGFloat?
    private var letter: NSAttributedString?
    private var baseline: CGFloat = 0

    init(_ mark: HeldMark) {
        self.mark = mark
        words = Self.shown(mark.new)
        filled = mark.isFillIn ? FilledText(words, from: mark.from) : nil
        super.init(frame: .zero)
        filled?.font = font
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("held.change")
        setAccessibilityLabel(spoken)
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Keep") { [weak self] in self?.decide?(true); return true },
            NSAccessibilityCustomAction(name: "Undo") { [weak self] in self?.decide?(false); return true },
        ])
    }

    required init?(coder: NSCoder) { nil }

    /// As the page would have it, with hidden characters by name. A very long
    /// text says how much of it is missing.
    private static func shown(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        while lines.count > 1, lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.count > 1, lines.last?.isEmpty == true { lines.removeLast() }
        if lines == [""] { return "↵" }
        let (start, isCut) = CleanText.cut(lines.prefix(60).map { CleanText.visible(String($0)) }.joined(separator: "\n"), limit: 5000)
        guard isCut || lines.count > 60 else {
            // The spaces between it and its neighbours are the chip's own.
            let words = start.trimmingCharacters(in: .whitespaces)
            return words.isEmpty ? start : lines.count == 1 ? words : start
        }
        let more = max(1, lines.count - start.split(separator: "\n", omittingEmptySubsequences: false).count)
        return start + "…\n" + (more == 1 ? "1 more line" : "\(more) more lines")
    }

    private var spoken: String {
        func said(_ text: String) -> String { "“\(CleanText.line(text, limit: 300))”" }
        if let filled { return "Added below by \(mark.agent): \(words)" + filled.spokenSources }
        let what: String
        switch (mark.oldText.isEmpty, mark.new.isEmpty) {
        case (true, _): what = "add \(said(mark.new))"
        case (_, true): what = "remove \(said(mark.oldText))"
        default: what = "change \(said(mark.oldText)) to \(said(mark.new))"
        }
        return "\(mark.agent) would \(what)" + (mark.why.isEmpty ? "" : ". \(mark.why)")
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { filled != nil && !isHidden && frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) { pressed?() }
    override func resetCursorRects() { if filled != nil { addCursorRect(bounds, cursor: .arrow) } }
    /// It takes no keyboard from the page.
    override var acceptsFirstResponder: Bool { false }

    // MARK: Measures

    private var styledWords: NSAttributedString {
        NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: ContextTheme.color(.good)])
    }

    private lazy var nameSize = HeldFlag.size(mark.agent, open: false, isSmall: true)
    private lazy var flagSizes = [false, true].map { HeldFlag.size(mark.agent, open: $0, isPlain: filled != nil) }
    func flagSize(open isOpen: Bool) -> NSSize { flagSizes[isOpen ? 1 : 0] }

    private var wordsWidth: CGFloat {
        if let knownWordsWidth { return knownWordsWidth }
        let width = words.isEmpty ? 0 : styledWords.size().width.rounded(.up) + 2 * Self.inner
        knownWordsWidth = width
        return width
    }

    /// Of the AI's reason, below the change.
    func reasonHeight(_ width: CGFloat) -> CGFloat {
        if let known = reasonHeights[width] { return known }
        let height = HeldReason.height(mark.why, width: width)
        reasonHeights[width] = height
        return height
    }

    /// Beside the old words, without the character that makes the room.
    var width: CGFloat { Self.pad + wordsWidth + Self.tail + (hasNameInLine ? Self.nameGap + nameSize.width + Self.pad : 0) }

    /// How far in the new words end.
    var end: CGFloat { isBelow ? belowEnd : Self.pad + wordsWidth }
    private var belowEnd: CGFloat = 0

    /// Where the pointer finds it. One that only takes words out is narrow.
    var touch: NSRect { isBelow ? frame : NSRect(x: frame.minX, y: frame.minY, width: max(width, 8), height: frame.height) }

    func height(below width: CGFloat) -> CGFloat {
        if let known = heights[width] { return known }
        if let filled {
            let height = filled.height(width) + FilledText.above
            heights[width] = height
            return height
        }
        let line = (font.ascender - font.descender).rounded(.up)
        let height = words.isEmpty ? line : styledWords.boundingRect(with: blockSize(width), options: [.usesLineFragmentOrigin]).height.rounded(.up)
        heights[width] = height + 4
        return height + 4
    }

    /// With room for the name at the end of the last line.
    private func blockSize(_ width: CGFloat) -> NSSize {
        NSSize(width: max(40, width - nameSize.width - Self.nameGap - 2 * Self.inner), height: .greatestFiniteMagnitude)
    }

    // MARK: Placing

    func putBeside(_ gap: NSRect, baseline: CGFloat, letter: NSAttributedString?) {
        let ascent = font.ascender.rounded(.up), height = ascent - font.descender.rounded(.down)
        if self.letter != letter || self.baseline != ascent + 1 { needsDisplay = true }
        self.letter = letter
        self.baseline = ascent + 1
        isBelow = false
        move(to: NSRect(x: gap.minX, y: gap.minY + baseline - ascent - 1, width: gap.width, height: height + 2))
    }

    func putBelow(_ frame: NSRect) {
        letter = nil
        isBelow = true
        baseline = frame.height - 2 + font.descender.rounded(.down)
        // Right behind the words.
        belowEnd = words.isEmpty ? 0 : min(blockSize(frame.width).width, styledWords.boundingRect(with: blockSize(frame.width), options: [.usesLineFragmentOrigin]).width.rounded(.up)) + 2 * Self.inner + Self.nameGap
        move(to: frame)
    }

    /// `text` is where its words begin, in the page.
    func putFilled(_ frame: NSRect, text: NSPoint, width: CGFloat) {
        letter = nil
        isBelow = true
        filled?.place(NSPoint(x: text.x - frame.minX, y: text.y - frame.minY), width: width)
        move(to: frame)
    }

    private func move(to next: NSRect) {
        guard frame != next else { return }
        frame = next
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        if let filled { return filled.draw(in: bounds, isOutlined: isChosen || isPointed) }
        if let letter {
            letter.draw(with: NSRect(x: bounds.width - letter.size().width, y: baseline, width: 0, height: 0), options: [])
        }
        if !words.isEmpty {
            ContextTheme.color(.good).withAlphaComponent(isChosen ? 0.32 : 0.16).setFill()
            if isBelow {
                let size = blockSize(bounds.width)
                let text = styledWords.boundingRect(with: size, options: [.usesLineFragmentOrigin])
                let box = NSRect(x: 0, y: 0, width: min(size.width, text.width.rounded(.up)) + 2 * Self.inner, height: bounds.height)
                NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2).fill()
                styledWords.draw(with: NSRect(x: Self.inner, y: 2, width: size.width, height: bounds.height), options: [.usesLineFragmentOrigin])
            } else {
                NSBezierPath(rect: NSRect(x: Self.pad, y: 0, width: wordsWidth, height: bounds.height)).fill()
                styledWords.draw(with: NSRect(x: Self.pad + Self.inner, y: baseline, width: 0, height: 0), options: [])
            }
        }
        // Words that go have nothing in their place, so they have its caret.
        if isAtCaret || words.isEmpty, !isBelow {
            ContextTheme.color(HeldAgent.token(mark.agent)).setFill()
            NSRect(x: Self.pad + wordsWidth - 1, y: 1, width: 2, height: bounds.height - 2).fill()
        }
        // Below there is always room for the name.
        if isBelow && isNewest || hasNameInLine {
            let x = isBelow ? belowEnd : Self.pad + wordsWidth + Self.tail + Self.nameGap
            HeldFlag.drawName(mark.agent, in: NSRect(x: x, y: isBelow ? bounds.height - nameSize.height - 3 : ((bounds.height - nameSize.height) / 2).rounded(), width: nameSize.width, height: nameSize.height), isSmall: true)
        }
    }
}

/// The AI's name on its color, at a change. Under the pointer, or with the keys
/// on the change, it has Undo and Keep too.
final class HeldFlag: NSView {
    private static let pad: CGFloat = 10, smallPad: CGFloat = 6

    var isOpen = false {
        didSet {
            guard isOpen != oldValue else { return }
            undo.isHidden = !isOpen
            keep.isHidden = !isOpen
            needsDisplay = true
        }
    }
    var decide: ((_ keep: Bool) -> Void)?

    private let agent: String
    /// On a line that is filled in: in the colors of the page and without a
    /// name, which the row at the bottom has.
    private let isPlain: Bool
    private let undo = NSButton(title: "Undo", target: nil, action: nil)
    private let keep = NSButton(title: "Keep", target: nil, action: nil)

    init(_ agent: String, isPlain: Bool = false) {
        (self.agent, self.isPlain) = (agent, isPlain)
        super.init(frame: .zero)
        for (button, id) in [(undo, "held.undo"), (keep, "held.keep")] {
            button.isBordered = false
            button.refusesFirstResponder = true
            button.target = self
            button.action = #selector(pressed(_:))
            button.setAccessibilityIdentifier(id)
            button.isHidden = true
            addSubview(button)
        }
        // For VoiceOver the change itself has both.
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
    }

    required init?(coder: NSCoder) { nil }

    private static func text(_ words: String, isSmall: Bool = false, _ color: ThemeToken = .deep) -> NSAttributedString {
        NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: isSmall ? 11 : 12, weight: .semibold), .foregroundColor: ContextTheme.color(color)])
    }

    private static func name(_ agent: String, isSmall: Bool) -> NSAttributedString { text(CleanText.line(agent, limit: 24), isSmall: isSmall) }

    private static let buttons: CGFloat = ["Undo", "Keep"].reduce(0) { $0 + buttonWidth($1) }
    private static func buttonWidth(_ title: String) -> CGFloat { text(title).size().width.rounded(.up) + 14 }

    static func size(_ agent: String, open isOpen: Bool, isSmall: Bool = false, isPlain: Bool = false) -> NSSize {
        if isPlain { return NSSize(width: buttons + 8, height: 22) }
        let words = name(agent, isSmall: isSmall).size()
        return NSSize(width: words.width.rounded(.up) + 2 * (isSmall ? smallPad : pad) + (isOpen ? buttons : 0), height: isSmall ? 17 : 21)
    }

    static func drawName(_ agent: String, in frame: NSRect, isSmall: Bool) {
        ContextTheme.color(HeldAgent.token(agent)).setFill()
        NSBezierPath(roundedRect: frame, xRadius: isSmall ? 4 : 5, yRadius: isSmall ? 4 : 5).fill()
        let name = name(agent, isSmall: isSmall)
        name.draw(at: NSPoint(x: frame.minX + (isSmall ? smallPad : pad), y: frame.midY - name.size().height / 2))
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        var x = bounds.width - 4
        for button in [keep, undo] {
            let width = Self.buttonWidth(button.title)
            x -= width
            button.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        for button in [undo, keep] { button.attributedTitle = Self.text(button.title, isPlain ? .text : .deep) }
        if isPlain {
            let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            ContextTheme.color(.panel).setFill()
            box.fill()
            ContextTheme.color(.faint).setStroke()
            box.stroke()
        } else {
            Self.drawName(agent, in: bounds, isSmall: false)
        }
        guard isOpen else { return }
        (isPlain ? ContextTheme.color(.faint) : ContextTheme.color(.deep).withAlphaComponent(0.25)).setFill()
        for button in isPlain ? [keep] : [undo, keep] { NSRect(x: button.frame.minX - 0.5, y: 5, width: 1, height: bounds.height - 10).fill() }
    }

    /// Closed, a click on it goes to the page.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isOpen, !isHidden, frame.contains(point) else { return nil }
        let hit = super.hitTest(point)
        return hit === undo || hit === keep ? hit : self
    }

    override func mouseDown(with event: NSEvent) {}
    override func resetCursorRects() { if isOpen { addCursorRect(bounds, cursor: .arrow) } }
    @objc private func pressed(_ button: NSButton) { decide?(button === keep) }
}

/// Hears where the pointer is over the page.
final class HeldPointer: NSResponder {
    weak var view: NSView?
    var moved: (@MainActor (NSPoint?) -> Void)?

    override func mouseMoved(with event: NSEvent) { if let view { moved?(view.convert(event.locationInWindow, from: nil)) } }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { moved?(nil) }
}

/// Why, in the AI's words, on a quiet line under the change. Only for a page
/// without a margin, and only when the AI sent a reason with the edit.
final class HeldReason: NSView {
    private static let letter: CGFloat = 16, gap: CGFloat = 8, space: CGFloat = 6

    let agent: String
    let why: String

    init(agent: String, why: String) {
        (self.agent, self.why) = (agent, why)
        super.init(frame: .zero)
        // The change says it to VoiceOver.
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
    }

    required init?(coder: NSCoder) { nil }

    private static func text(_ why: String) -> NSAttributedString {
        NSAttributedString(string: why, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ContextTheme.color(.secondary)])
    }

    private static func box(_ why: String, _ width: CGFloat) -> NSRect {
        text(why).boundingRect(with: NSSize(width: max(40, width - letter - gap), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin])
    }

    static func height(_ why: String, width: CGFloat) -> CGFloat { max(letter, box(why, width).height.rounded(.up)) + 2 * space }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        HeldAgent.drawLetter(agent, in: NSRect(x: 0, y: Self.space, width: Self.letter, height: Self.letter), size: 10)
        Self.text(why).draw(with: NSRect(x: Self.letter + Self.gap, y: Self.space, width: bounds.width - Self.letter - Self.gap, height: bounds.height), options: [.usesLineFragmentOrigin])
    }
}
