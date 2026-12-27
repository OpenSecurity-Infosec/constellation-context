import AppKit
import ContextDomain

/// The list itself: a tag, in how many notes it is, and under the chosen one
/// what it brings, each with a tick. A click never takes the keyboard from
/// the page.
@MainActor
final class TagSkillsList: NSView {
    static let width: CGFloat = 500
    private static let inset: CGFloat = 8, tagHeight: CGFloat = 44, skillHeight: CGFloat = 52
    private static let headingHeight: CGFloat = 42

    enum Row: Equatable { case tag(Int), skill(tag: Int, Int) }

    private(set) var choices: [TagSkills.Choice] = []
    var counts: [String: String] = [:] { didSet { refresh() } }
    /// Skills this note does without.
    var off: Set<String> = [] { didSet { if off != oldValue { refresh() } } }
    private(set) var marked: Row = .tag(0)
    var onPick: ((String) -> Void)?
    var onToggle: ((String) -> Void)?
    /// Another row has the mark, so another tag may be the chosen one.
    var onMark: (() -> Void)?
    /// It needs another height now.
    var onSize: (() -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.5)
        shadow.shadowBlurRadius = 30
        shadow.shadowOffset = NSSize(width: 0, height: -24)
        self.shadow = shadow
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel("What the tag brings along")
        setAccessibilityIdentifier("tag.skills")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func show(_ next: [TagSkills.Choice], counts: [String: String]) {
        self.counts = counts
        guard next != choices || isHidden else { return }
        choices = next
        marked = .tag(0)
        refresh()
        speak()
    }

    // MARK: - The mark

    private var chosen: Int {
        switch marked {
        case .tag(let index), .skill(let index, _): index
        }
    }

    var chosenTag: String? { choices.indices.contains(chosen) ? choices[chosen].tag : nil }
    /// The tag under the mark, and nil on a skill.
    var markedTag: String? { if case .tag = marked { chosenTag } else { nil } }
    /// Of the chosen tag, whether or not they are ticked.
    var shownSkills: Set<String> { choices.indices.contains(chosen) ? Set(choices[chosen].skills.map(\.name)) : [] }
    var markedSkill: TagSkills.Skill? {
        guard case .skill(let tag, let index) = marked, choices.indices.contains(tag), choices[tag].skills.indices.contains(index) else { return nil }
        return choices[tag].skills[index]
    }

    /// Through a tag's skills, then to the next tag.
    func move(_ by: Int) {
        let all = rows.map(\.row)
        guard let at = all.firstIndex(of: marked), all.indices.contains(at + by) else { return }
        marked = all[at + by]
        refresh()
        speak()
        onMark?()
    }

    // MARK: - Where things are

    private var rows: [(row: Row, frame: NSRect)] {
        var y = Self.inset, all: [(Row, NSRect)] = []
        for index in choices.indices {
            all.append((.tag(index), NSRect(x: Self.inset, y: y, width: bounds.width - 2 * Self.inset, height: Self.tagHeight)))
            y += Self.tagHeight
            guard index == chosen else { continue }
            y += Self.headingHeight
            for skill in choices[index].skills.indices {
                all.append((.skill(tag: index, skill), NSRect(x: Self.inset, y: y, width: bounds.width - 2 * Self.inset, height: Self.skillHeight)))
                y += Self.skillHeight
            }
            y += Self.inset
        }
        return all
    }

    var wantedHeight: CGFloat { (rows.last?.frame.maxY ?? 0) + 18 }

    private func refresh() {
        needsDisplay = true
        if abs(frame.height - wantedHeight) > 0.5 { onSize?() }
        setAccessibilityChildren(rows.map(element))
    }

    // MARK: - Drawing

    private static func text(_ string: String, _ size: CGFloat, _ token: ThemeToken) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: size), .foregroundColor: ContextTheme.color(token), .paragraphStyle: style,
        ])
    }

    /// One line in the middle of a box, as the board sets it.
    private static func draw(_ text: NSAttributedString, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        let own = ceil(text.size().height)
        text.draw(with: NSRect(x: x, y: y + (height - own) / 2, width: width, height: own), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    override func draw(_ dirtyRect: NSRect) {
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        // As the finder's card and its marked row.
        FinderView.card.setFill()
        edge.fill()
        ContextTheme.color(.faint).setStroke()
        edge.stroke()
        for (row, frame) in rows {
            if row == marked {
                FinderView.mark.setFill()
                NSBezierPath(roundedRect: isTag(row) ? frame : frame.insetBy(dx: 0, dy: 1).offsetBy(dx: 0, dy: -3), xRadius: 8, yRadius: 8).fill()
            }
            switch row {
            case .tag(let index):
                let tag = choices[index].tag
                let count = Self.text(counts[tag] ?? "", 14, .secondary), wide = ceil(count.size().width)
                Self.draw(Self.text("#" + tag, 16, index == chosen ? .text : .secondary), x: 24, y: frame.minY + 10, width: bounds.width - 64 - wide, height: 24)
                Self.draw(count, x: bounds.width - 24 - wide, y: frame.minY + 11, width: wide + 1, height: 22)
                if index == chosen { Self.draw(Self.text("It brings along", 13, .secondary), x: 24, y: frame.maxY + 14, width: bounds.width - 48, height: 20) }
            case .skill(let tag, let index):
                let skill = choices[tag].skills[index], isOn = !off.contains(skill.name)
                KindIcon.skill.draw(in: NSRect(x: 24, y: frame.minY + 3, width: 18, height: 18), ContextTheme.color(.strategy))
                let room = bounds.width - 54 - 56
                Self.draw(Self.text(skill.name, 16, isOn ? .text : .secondary), x: 54, y: frame.minY, width: room, height: 24)
                Self.draw(Self.text(skill.short, 14, .secondary), x: 54, y: frame.minY + 23, width: room, height: 20)
                Self.drawTick(NSRect(x: bounds.width - 40, y: frame.minY + 6, width: 16, height: 16), isOn: isOn)
            }
        }
    }

    private static func drawTick(_ box: NSRect, isOn: Bool) {
        let shape = NSBezierPath(roundedRect: isOn ? box : box.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        guard isOn else {
            ContextTheme.color(.tertiary).setStroke()
            return shape.stroke()
        }
        ContextTheme.color(.accent).setFill()
        shape.fill()
        let mark = NSBezierPath()
        mark.move(to: NSPoint(x: box.minX + 4, y: box.minY + 8.5))
        mark.line(to: NSPoint(x: box.minX + 6.6, y: box.minY + 11.1))
        mark.line(to: NSPoint(x: box.minX + 11.6, y: box.minY + 5.1))
        (mark.lineWidth, mark.lineCapStyle, mark.lineJoinStyle) = (1.4, .round, .round)
        ContextTheme.color(.deep).setStroke()
        mark.stroke()
    }

    private func isTag(_ row: Row) -> Bool { if case .tag = row { true } else { false } }

    // MARK: - The mouse

    override func mouseDown(with event: NSEvent) { press(at: convert(event.locationInWindow, from: nil)) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    func press(at point: NSPoint) {
        guard let row = rows.first(where: { $0.frame.contains(point) })?.row else { return }
        press(row)
    }

    /// A tag that is not the chosen one shows what it brings first. A tick
    /// leaves the mark on the tag: on a skill, the next space or Return would
    /// tick it again, and a person who clicked goes on typing.
    private func press(_ row: Row) {
        let wasChosen = chosen
        switch row {
        case .tag(let index):
            marked = row
            refresh()
            if index == wasChosen { onPick?(choices[index].tag) } else { onMark?() }
        case .skill(let tag, let index):
            marked = .tag(tag)
            refresh()
            onToggle?(choices[tag].skills[index].name)
        }
    }

    // MARK: - VoiceOver

    private func spoken(_ row: Row) -> String {
        switch row {
        case .tag(let index):
            let choice = choices[index]
            return ["#" + choice.tag, counts[choice.tag] ?? "", "brings " + choice.skills.map(\.name).joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: ", ")
        case .skill(let tag, let index):
            let skill = choices[tag].skills[index]
            return [skill.name, skill.short, off.contains(skill.name) ? "left out" : "comes along"].filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    private func element(_ row: Row, _ frame: NSRect) -> NSAccessibilityElement {
        let element = PressableElement(
            press: { [weak self] in self?.press(row) },
            place: { [weak self] in self.map { NSAccessibility.screenRect(fromView: $0, rect: frame) } ?? .zero })
        element.setAccessibilityRole(isTag(row) ? .button : .checkBox)
        element.setAccessibilityLabel(spoken(row))
        element.setAccessibilityParent(self)
        if case .skill(let tag, let index) = row { element.setAccessibilityValue(off.contains(choices[tag].skills[index].name) ? 0 : 1) }
        return element
    }

    /// The caret stays in the text, so the mark has to be said.
    private func speak() {
        guard let window, choices.indices.contains(chosen) else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: spoken(marked), .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }
}

private final class PressableElement: NSAccessibilityElement {
    private let press: @MainActor () -> Void
    private let place: @MainActor () -> NSRect

    init(press: @escaping @MainActor () -> Void, place: @escaping @MainActor () -> NSRect) {
        (self.press, self.place) = (press, place)
        super.init()
    }

    // AppKit asks on the main thread, but does not say so.
    override func accessibilityFrame() -> NSRect {
        let place = place
        return MainActor.assumeIsolated { place() }
    }

    override func accessibilityPerformPress() -> Bool {
        let press = press
        MainActor.assumeIsolated { press() }
        return true
    }
}

/// The line at the foot of the page while the list is open.
@MainActor
final class TagSkillsFooter: NSView {
    static let height: CGFloat = 110
    /// The note is private, or on the person's list.
    var isKept = false { didSet { needsDisplay = true; setAccessibilityValue(words) } }

    /// Every skill on the list is unticked.
    var isEmpty = false { didSet { if isEmpty != oldValue { needsDisplay = true; setAccessibilityValue(words) } } }

    var words: String {
        if isEmpty, !isKept { return "No AI that opens this note gets these." }
        return isKept ? "This note is kept from AIs, so none of them gets these." : "Any AI that opens this note gets these too."
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityIdentifier("tag.skills.footer")
        setAccessibilityValue(words)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        // The page's own text does not run through it.
        ContextTheme.editorBackground.setFill()
        bounds.fill()
        ContextTheme.color(.line).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        KindIcon.skill.draw(in: NSRect(x: 0, y: 17, width: 18, height: 18), ContextTheme.color(.strategy))
        let text = NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: ContextTheme.color(.secondary)])
        text.draw(with: NSRect(x: 28, y: 14 + (23 - ceil(text.size().height)) / 2, width: bounds.width - 28, height: 23), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
