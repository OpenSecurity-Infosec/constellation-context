import AppKit
import ContextDomain

/// The faded words after the caret. It sits on the page layer, never in the
/// text storage, so the file never holds it, and it takes no click.
@MainActor
final class GhostView: NSView {
    var text = "" { didSet { needsDisplay = true } }
    var font: NSFont = ContextTheme.bodyFont { didSet { needsDisplay = true } }
    var paragraph: NSParagraphStyle = .default { didSet { needsDisplay = true } }
    var color: NSColor = ContextTheme.color(.textSoft) { didSet { needsDisplay = true } }
    /// How far in the first line starts, so that it carries on from the caret.
    var firstIndent: CGFloat = 0 { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The look of the faded paragraph, the page's own line height and all.
    var attributed: NSAttributedString {
        let style = paragraph.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        style.firstLineHeadIndent = firstIndent
        style.headIndent = 0
        style.paragraphSpacing = 0
        style.paragraphSpacingBefore = 0
        return NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: style, .foregroundColor: color])
    }

    /// How tall the words are when set `width` wide.
    func height(forWidth width: CGFloat) -> CGFloat {
        ceil(attributed.boundingRect(with: NSSize(width: max(1, width), height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin).height)
    }

    override func draw(_ dirtyRect: NSRect) {
        attributed.draw(with: bounds, options: .usesLineFragmentOrigin)
    }

    override func isAccessibilityElement() -> Bool { !text.isEmpty && !isHidden }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { "Suggestion" }
    override func accessibilityValue() -> Any? { text }
}

/// A chip or a key button of the strip: a real button, by mouse, keyboard
/// (through the shortcut it shows) and VoiceOver, that never takes the
/// keyboard from the page.
@MainActor
final class StripButton: NSButton {
    enum Look { case chip(selected: Bool), key(filled: Bool) }

    var look: Look = .chip(selected: false) { didSet { restyle() } }

    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    convenience init(title: String, label: String, target: AnyObject?, action: Selector) {
        self.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        wantsLayer = true
        font = .systemFont(ofSize: 14)
        setAccessibilityLabel(label)
        setAccessibilityRole(.button)
        sizeToFit()
        restyle()
    }

    override func layout() {
        super.layout()
        if case .key = look { layer?.cornerRadius = 8 } else { layer?.cornerRadius = 7 }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    /// A layer keeps one fixed color, so it is asked for in the view's own
    /// appearance, and again when that turns light or dark.
    func restyle() { effectiveAppearance.performAsCurrentDrawingAppearance { setColors() } }

    private func setColors() {
        let text = ContextTheme.color(.text), soft = ContextTheme.color(.secondary)
        switch look {
        case .chip(let selected):
            layer?.backgroundColor = selected ? ContextTheme.color(.panelRaised).cgColor : NSColor.clear.cgColor
            layer?.borderWidth = 0
            contentTintColor = selected ? text : soft
            attributedTitle = NSAttributedString(string: title, attributes: [.font: font as Any, .foregroundColor: selected ? text : soft])
            setAccessibilitySelected(selected)
        case .key(let filled):
            layer?.backgroundColor = filled ? text.cgColor : NSColor.clear.cgColor
            layer?.borderWidth = 1
            layer?.borderColor = (filled ? text : ContextTheme.color(.faint)).cgColor
            let ink = filled ? ContextTheme.color(.deep) : text
            attributedTitle = NSAttributedString(string: title, attributes: [.font: font as Any, .foregroundColor: ink])
        }
    }
}

/// Board 38: under the faded words, one chip for each model that has
/// something to say, with how long it took, and the two keys.
@MainActor
final class WriterStrip: NSView {
    static let height: CGFloat = 44 + 24 + 34
    static let gap: CGFloat = 20

    var onChoose: ((String) -> Void)?
    var onTake: (() -> Void)?
    var onNext: (() -> Void)?

    let well = NSView()
    private var chips: [(model: String, button: StripButton)] = []
    /// What the chips say, in order.
    var chipTitles: [String] { chips.map { $0.button.title } }
    private let take = StripButton(title: WriterStrip.takeTitle(KeySlot.takeSuggestion.defaultChord), label: "Take the suggestion", target: nil, action: #selector(takeTapped))
    private let next = StripButton(title: WriterStrip.nextTitle(KeySlot.nextModel.defaultChord), label: "Show the next model's suggestion", target: nil, action: #selector(nextTapped))
    /// What the two key buttons say.
    var keyTitles: [String] { [take.title, next.title] }
    private let hint = NSTextField(labelWithString: "or keep typing, and it goes away")

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        well.wantsLayer = true
        addSubview(well)
        take.target = self
        next.target = self
        for item in [take, next] { addSubview(item) }
        hint.font = .systemFont(ofSize: 14)
        hint.isSelectable = false
        addSubview(hint)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    @objc private func takeTapped() { onTake?() }
    @objc private func nextTapped() { onNext?() }
    @objc private func chipTapped(_ sender: StripButton) {
        if let model = chips.first(where: { $0.button === sender })?.model { onChoose?(model) }
    }

    /// The text of a chip, as the board has it: "Opus 5.6, 1.1 s".
    static func title(model: String, seconds: Double) -> String {
        "\(WriterSettingsMap.displayName(model)), \(String(format: "%.1f", seconds)) s"
    }

    private static func takeTitle(_ key: KeyChord) -> String { "\(key.display)  Take it" }
    private static func nextTitle(_ key: KeyChord) -> String { "\(key.display)  Next model" }

    /// The keys as they are in Settings now.
    func setKeys(take takeKey: KeyChord, next nextKey: KeyChord) {
        take.title = Self.takeTitle(takeKey)
        next.title = Self.nextTitle(nextKey)
        for button in [take, next] { button.restyle() }
        needsLayout = true
    }

    func show(_ choices: [(model: String, seconds: Double, isShown: Bool)]) {
        chips.forEach { $0.button.removeFromSuperview() }
        chips = choices.map { choice in
            let title = Self.title(model: choice.model, seconds: choice.seconds)
            let button = StripButton(
                title: title, label: "\(WriterSettingsMap.displayName(choice.model)), \(String(format: "%.1f", choice.seconds)) seconds",
                target: self, action: #selector(chipTapped(_:)))
            button.look = .chip(selected: choice.isShown)
            addSubview(button)
            return (choice.model, button)
        }
        colorWell()
        well.layer?.borderWidth = 1
        well.layer?.cornerRadius = 10
        take.look = .key(filled: true)
        next.look = .key(filled: false)
        hint.textColor = ContextTheme.color(.secondary)
        needsLayout = true
        isHidden = choices.isEmpty
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colorWell()
    }

    private func colorWell() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let window = ContextTheme.color(.window)
            well.layer?.backgroundColor = (window.blended(withFraction: 0.5, of: ContextTheme.color(.panel)) ?? window).cgColor
            well.layer?.borderColor = ContextTheme.color(.faint).cgColor
        }
    }

    override func layout() {
        super.layout()
        // The board's room around each name, less in a narrow page.
        let names = chips.map { ceil($0.button.attributedTitle.size().width) }
        let free = bounds.width - 6 - names.reduce(0) { $0 + $1 + 6 }
        let room = min(56, max(16, free / CGFloat(max(1, names.count))))
        var x: CGFloat = 6
        for (chip, name) in zip(chips, names) {
            let width = floor(name + room)
            chip.button.frame = NSRect(x: x, y: 6, width: width, height: 32)
            x += width + 6
        }
        well.frame = NSRect(x: 0, y: 0, width: x, height: 44)
        let y: CGFloat = 68
        let takeWidth = ceil(take.attributedTitle.size().width) + 64, nextWidth = ceil(next.attributedTitle.size().width) + 56
        take.frame = NSRect(x: 0, y: y, width: takeWidth, height: 34)
        next.frame = NSRect(x: takeWidth + 10, y: y, width: nextWidth, height: 34)
        hint.sizeToFit()
        hint.frame.origin = NSPoint(x: next.frame.maxX + 18, y: y + (34 - hint.frame.height) / 2)
        hint.isHidden = hint.frame.maxX > bounds.width
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let local = convert(point, from: superview)
        for child in [take, next] + chips.map(\.button) where child.frame.contains(local) { return child }
        return nil
    }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { (chips.map(\.button) + [take, next]) }
}
