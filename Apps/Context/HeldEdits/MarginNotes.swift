import AppKit
import ContextDomain

/// The reasons AIs sent with their changes, on small cards in the page's right
/// margin beside them (board 16). A page too narrow for that has each on a
/// line under its change instead. A change without a reason has neither: an AI
/// leaves no comment nobody asked for.
///
/// The cards lie over the page and are not in its text.
@MainActor
final class MarginNotes: EditorExtension {
    struct Note: Equatable {
        var key: HeldKey
        var agent: String
        var why: String
        /// The middle of the change, in the page.
        var y: CGFloat
    }

    /// The page's own changes, and those its tables show.
    enum Source: CaseIterable { case page, tables }

    private weak var view: ContextTextView?
    private var notes: [Source: [Note]] = [:]
    private var cards: [HeldKey: HeldCard] = [:]
    private var theme = ContextTheme.current
    var shown: [HeldCard] { cards.values.sorted { $0.frame.minY < $1.frame.minY } }

    static func of(_ view: ContextTextView) -> MarginNotes? { view.extensions.lazy.compactMap { $0 as? MarginNotes }.first }

    func install(textView: ContextTextView, scroll: NSScrollView) { view = textView }
    func laidOut() { place() }

    /// Where a card can stand, or nil.
    var room: (x: CGFloat, width: CGFloat)? {
        guard let view, let column = view.textContainer?.size.width else { return nil }
        let end = view.textContainerOrigin.x + column
        for (gap, edge) in [(CGFloat(38), CGFloat(26)), (24, 14)] {
            let width = view.bounds.width - end - gap - edge
            if width >= 160 { return (end + gap, min(206, width)) }
        }
        return nil
    }

    /// Something else is in the margin for the moment. The page keeps its
    /// lines, so this is not the same as having no room.
    var isCovered = false { didSet { if isCovered != oldValue { place() } } }

    func show(_ next: [Note], from source: Source) {
        guard notes[source, default: []] != next else { return }
        notes[source] = next
        place()
    }

    private func place() {
        guard let view else { return }
        let all = room == nil || isCovered ? [] : Source.allCases.flatMap { notes[$0] ?? [] }.sorted { $0.y < $1.y }
        let keys = Set(all.map(\.key))
        for (key, card) in cards where !keys.contains(key) {
            card.removeFromSuperview()
            cards[key] = nil
        }
        if theme != ContextTheme.current {
            theme = ContextTheme.current
            for card in cards.values { card.needsDisplay = true }
        }
        guard let room else { return }
        var free: CGFloat = 0, isPlaced = Set<HeldKey>()
        // One reason for several cells of a row is said once.
        for note in all where isPlaced.insert(note.key).inserted {
            let card = cards[note.key].flatMap { $0.why == note.why && $0.agent == note.agent ? $0 : nil } ?? HeldCard(agent: note.agent, why: note.why)
            if cards[note.key] !== card {
                cards[note.key]?.removeFromSuperview()
                view.addSubview(card)
                cards[note.key] = card
            }
            let height = card.height(room.width)
            let frame = NSRect(x: room.x.rounded(), y: max(free, (note.y - height / 2).rounded()), width: room.width, height: height)
            if card.frame != frame {
                card.frame = frame
                card.needsDisplay = true
            }
            free = frame.maxY + 8
        }
    }
}

/// One reason: who, and why.
final class HeldCard: NSView {
    private static let pad: CGFloat = 16, head: CGFloat = 28, letter: CGFloat = 20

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
        let style = NSMutableParagraphStyle()
        (style.minimumLineHeight, style.maximumLineHeight) = (21, 21)
        return NSAttributedString(string: why, attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: ContextTheme.color(.text), .paragraphStyle: style])
    }

    private var known: (width: CGFloat, height: CGFloat)?

    func height(_ width: CGFloat) -> CGFloat {
        if let known, known.width == width { return known.height }
        let height = Self.height(why, width: width)
        known = (width, height)
        return height
    }

    private static func height(_ why: String, width: CGFloat) -> CGFloat {
        text(why).boundingRect(with: NSSize(width: width - 2 * pad + 2, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height.rounded(.up) + 2 * pad + head
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        ContextTheme.color(.panel).setFill()
        box.fill()
        ContextTheme.color(HeldAgent.token(agent)).withAlphaComponent(0.34).setStroke()
        box.stroke()
        HeldAgent.drawLetter(agent, in: NSRect(x: Self.pad, y: Self.pad, width: Self.letter, height: Self.letter), size: 12)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let name = NSAttributedString(string: agent, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: ContextTheme.color(.text), .paragraphStyle: style])
        let height = name.size().height, x = Self.pad + Self.letter + 8
        name.draw(with: NSRect(x: x, y: Self.pad + (Self.letter - height) / 2, width: bounds.width - x - 10, height: height), options: [.usesLineFragmentOrigin])
        Self.text(why).draw(with: NSRect(x: Self.pad, y: Self.pad + Self.head, width: bounds.width - 2 * Self.pad + 2, height: bounds.height), options: [.usesLineFragmentOrigin])
    }
}
