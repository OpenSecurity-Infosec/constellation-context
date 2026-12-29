import AppKit

/// A transparent view over the text, for what is drawn on the page without
/// being in it: a chip, a faded suggestion, a block. It takes no click except
/// on the children that claim one, and what it draws never enters
/// `textStorage`, so it is never saved.
@MainActor
final class PageLayer: NSView {
    private(set) weak var textView: ContextTextView?
    /// Room made below a line, by line start, so that it can be taken back.
    private var reserved: [Int: (base: NSParagraphStyle, applied: NSParagraphStyle)] = [:]

    override var isFlipped: Bool { true }

    init(over textView: ContextTextView) {
        self.textView = textView
        super.init(frame: textView.bounds)
        autoresizingMask = [.width, .height]
        textView.addSubview(self)
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Only the children that claim the point; the text below gets the rest.
    override func hitTest(_ point: NSPoint) -> NSView? {
        for child in subviews.reversed() where !child.isHidden {
            if let hit = child.hitTest(convert(point, to: child.superview ?? self)) { return hit }
        }
        return nil
    }

    override func accessibilityChildren() -> [Any]? { subviews.filter { !$0.isHidden } }
    override func isAccessibilityElement() -> Bool { false }

    /// Where the characters are, in this layer's (the text view's) coordinates.
    /// Nil while they are not laid out.
    func rect(forCharacterRange range: NSRange) -> NSRect? {
        textView?.rect(forCharacterRange: range)
    }

    /// Makes `height` points of room below the line that holds `index`, by
    /// adding to that paragraph's spacing as a display attribute. The file
    /// never changes. A height of 0 takes the room back. Styling the page
    /// again sets the paragraphs plain, so an extension asks again from
    /// `styling(storage:lines:)`.
    func reserveHeight(_ height: CGFloat, belowLine index: Int) {
        guard let storage = textView?.textStorage, storage.length > 0 else { return }
        let line = (storage.string as NSString).lineRange(for: NSRange(location: min(index, storage.length - 1), length: 0))
        let current = storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle ?? .default
        // What is there is either ours, to be taken off, or a plain style. Ours
        // may come back as another object: the storage keeps one of those that
        // are equal, and a line above may have had as much room.
        let base = reserved[line.location].flatMap { $0.applied.isEqual(current) ? $0.base : nil } ?? current
        guard height > 0 || base !== current else { reserved[line.location] = nil; return }
        let next = base.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        next.paragraphSpacing = base.paragraphSpacing + max(0, height)
        storage.beginEditing()
        storage.addAttribute(.paragraphStyle, value: height > 0 ? next : base, range: line)
        storage.endEditing()
        reserved[line.location] = height > 0 ? (base, next) : nil
    }

    /// `lines` of the page were styled again, nil for all of it, and those
    /// paragraphs are plain. The room below any other is still there, maybe in
    /// another place by now. Says where each of those was, and where it is.
    @discardableResult func forgetReserved(in lines: NSRange?) -> [Int: Int] {
        let had = reserved
        reserved = [:]
        guard lines != nil, !had.isEmpty, let storage = textView?.textStorage, storage.length > 0 else { return [:] }
        let text = storage.mutableString
        func hasRoom(_ place: Int, _ made: NSParagraphStyle) -> Bool {
            place < storage.length && made.isEqual(storage.attribute(.paragraphStyle, at: place, effectiveRange: nil))
        }
        var moved: [Int: Int] = [:]
        for (line, made) in had {
            var place = hasRoom(line, made.applied) && text.lineRange(for: NSRange(location: line, length: 0)).location == line ? line : nil
            if place == nil {
                storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { style, range, stop in
                    guard made.applied.isEqual(style) else { return }
                    place = text.lineRange(for: NSRange(location: range.location, length: 0)).location
                    stop.pointee = true
                }
            }
            guard let place else { continue }
            reserved[place] = made
            moved[line] = place
        }
        return moved
    }
}

extension ContextTextView {
    /// The box around `range`, in this view's coordinates.
    func rect(forCharacterRange range: NSRange) -> NSRect? {
        guard let layout = textLayoutManager, let storage = textStorage, NSMaxRange(range) <= storage.length,
              let start = layout.location(layout.documentRange.location, offsetBy: range.location),
              let end = layout.location(start, offsetBy: range.length),
              let text = NSTextRange(location: start, end: end) else { return nil }
        var box: NSRect?
        layout.enumerateTextSegments(in: text, type: .standard, options: []) { _, frame, _, _ in
            box = box.map { $0.union(frame) } ?? frame
            return true
        }
        return box.map { $0.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y) }
    }
}
