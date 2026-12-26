import AppKit

/// Leaves Markdown marks out of the drawing on every line but those the caret
/// or the selection is on, as Obsidian's live preview does.
///
/// The text storage is never touched, so the file, copying, finding, undo,
/// Vim, spelling, input methods and VoiceOver all have the full text. What is
/// drawn is a copy of the paragraph, of the same length, in which the marks
/// (`QuietMark`, put there by `MarkdownStyling`) are letters without a width
/// or a colour. TextKit asks for that copy when it lays the paragraph out, so
/// a long note costs nothing extra: when the caret goes to another line, the
/// line it left and the line it came to are laid out anew, and no others.
///
/// While the mouse is down nothing comes or goes, or the letters would move
/// away from under it.
@MainActor
final class QuietMarks: NSObject {
    private unowned let view: ContextTextView
    /// The paragraphs drawn with their marks, in order. Places are the text
    /// storage's, and follow every edit to it.
    private(set) var shown: [NSRange] = []
    /// What was shown when the last click began, for the second click of a
    /// double click: it means the letter that was there for the first.
    private var atClick: [NSRange]?
    private weak var storage: NSTextStorage?

    init(_ view: ContextTextView) {
        self.view = view
        super.init()
    }

    /// Takes the place of the page's one delegate. What AIs would change is
    /// drawn first (`EditorHeld`), and the marks are left out of that.
    func attach() {
        guard view.stylesAsMarkdown, let content = view.textContentStorage else { return }
        if content.delegate !== self { content.delegate = self }
        guard let now = view.textStorage, now !== storage else { return }
        if let storage { NotificationCenter.default.removeObserver(self, name: NSTextStorage.didProcessEditingNotification, object: storage) }
        storage = now
        NotificationCenter.default.addObserver(self, selector: #selector(edited(_:)), name: NSTextStorage.didProcessEditingNotification, object: now)
    }

    /// Words came or went. A paragraph that is touched counts as shown until
    /// `follow` has looked at it.
    @objc private func edited(_ note: Notification) {
        guard let storage, storage.editedMask.contains(.editedCharacters) else { return }
        atClick = nil
        let new = storage.editedRange, growth = storage.changeInLength
        let start = new.location, oldEnd = NSMaxRange(new) - growth
        shown = shown.map { range in
            if NSMaxRange(range) < start { return range }
            if range.location > oldEnd { return NSRange(location: range.location + growth, length: range.length) }
            let from = min(range.location, start)
            return NSRange(location: from, length: max(NSMaxRange(range), oldEnd) + growth - from)
        }
    }

    // MARK: - Following the caret

    /// Shows the marks where the caret or the selection is now, and leaves
    /// them out where it was.
    func follow() {
        guard storage != nil, let text = view.textStorage?.mutableString, view.textStorage?.editedMask.isEmpty == true,
              !view.hasMarkedText(), !view.isMouseBusy else { return }
        var next: [NSRange] = []
        for value in view.selectedRanges {
            let start = min(value.rangeValue.location, text.length)
            let range = text.paragraphRange(for: NSRange(location: start, length: min(value.rangeValue.length, text.length - start)))
            if let last = next.last, range.location <= NSMaxRange(last) { next[next.count - 1] = NSUnionRange(last, range) } else { next.append(range) }
        }
        show(next)
    }

    private func show(_ next: [NSRange]) {
        guard next != shown else { return }
        let changed = Self.subtract(shown, from: next) + Self.subtract(next, from: shown)
        shown = next
        redraw(changed)
    }

    private static func subtract(_ taken: [NSRange], from ranges: [NSRange]) -> [NSRange] {
        var left = ranges.filter { $0.length > 0 }
        for part in taken where part.length > 0 {
            left = left.flatMap { range -> [NSRange] in
                guard NSIntersectionRange(range, part).length > 0 else { return [range] }
                return [
                    NSRange(location: range.location, length: max(0, part.location - range.location)),
                    NSRange(location: NSMaxRange(part), length: max(0, NSMaxRange(range) - NSMaxRange(part))),
                ].filter { $0.length > 0 }
            }
        }
        return left
    }

    /// Has the paragraphs with marks among these laid out anew. A line above
    /// the caret can break in another place without its marks; then the page
    /// is scrolled by as much, and the caret's line stays where it is.
    private func redraw(_ ranges: [NSRange]) {
        guard let storage else { return }
        let text = storage.mutableString, length = text.length, caret = view.selectedRange().location
        var grown: CGFloat = 0, hasMarks = false
        for range in ranges {
            let range = NSIntersectionRange(range, NSRange(location: 0, length: length))
            // From the first to the last. Everything selected is one range.
            guard range.length > 0, let first = mark(in: range, fromEnd: false), let last = mark(in: range, fromEnd: true) else { continue }
            let marks = NSUnionRange(first, last)
            hasMarks = true
            let paragraphs = text.paragraphRange(for: marks)
            let isAbove = NSMaxRange(paragraphs) <= caret && (view.enclosingScrollView?.contentView.bounds.minY ?? 0) > 0
            let before = isAbove ? height(of: paragraphs, laidOut: false) : nil
            storage.edited(.editedAttributes, range: paragraphs, changeInLength: 0)
            if let before, let after = height(of: paragraphs, laidOut: true) { grown += after - before }
        }
        guard hasMarks else { return }
        if abs(grown) > 0.5 { view.scroll(by: grown) }
        // What is drawn over the page finds its place again.
        view.needsLayout = true
    }

    private func mark(in range: NSRange, fromEnd: Bool) -> NSRange? {
        var found: NSRange?
        storage?.enumerateAttribute(.quietMark, in: range, options: fromEnd ? .reverse : []) { value, part, stop in
            guard value != nil else { return }
            found = part
            stop.pointee = true
        }
        return found
    }

    /// Of a paragraph that is laid out, or is to be. Nil for a guess, and for
    /// more than one paragraph.
    private func height(of paragraph: NSRange, laidOut: Bool) -> CGFloat? {
        guard let layout = view.textLayoutManager, let start = layout.location(layout.documentRange.location, offsetBy: paragraph.location),
              let end = layout.location(start, offsetBy: paragraph.length) else { return nil }
        if laidOut, let range = NSTextRange(location: start, end: end) { layout.ensureLayout(for: range) }
        guard let fragment = layout.textLayoutFragment(for: start), fragment.state == .layoutAvailable,
              fragment.rangeInElement.endLocation.compare(end) == .orderedSame else { return nil }
        return fragment.layoutFragmentFrame.height
    }

    // MARK: - The mouse

    /// The first click of a double click showed the line's marks and moved
    /// its letters. The second one finds them where they were.
    func willClick(_ count: Int) {
        guard count > 1 else { return atClick = shown }
        guard let atClick, atClick != shown else { return }
        show(atClick)
        view.textLayoutManager?.textViewportLayoutController.layoutViewport()
    }

    /// The click put the caret somewhere. Before and after marks that aren't
    /// drawn is one place on the screen, and it goes to the side of the letter
    /// that was clicked.
    func didClick(at point: NSPoint) {
        let caret = view.selectedRange()
        guard caret.length == 0 else { return }
        let place = place(ofClickAt: point, near: caret.location)
        if place != caret.location { view.setSelectedRange(NSRange(location: place, length: 0)) }
    }

    private func place(ofClickAt point: NSPoint, near index: Int) -> Int {
        guard let marks = hidden(around: index), let text = storage?.mutableString,
              let frame = view.rect(forCharacterRange: NSRange(location: marks.location, length: 1)) else { return index }
        let hasLetterBefore = marks.location > text.paragraphRange(for: NSRange(location: marks.location, length: 0)).location
        return hasLetterBefore && point.y <= frame.maxY && point.x < frame.minX ? marks.location : NSMaxRange(marks)
    }

    /// Whether this letter is a mark that isn't drawn.
    func hides(_ index: Int) -> Bool {
        hidden(around: index).map { NSLocationInRange(index, $0) } ?? false
    }

    /// The marks that aren't drawn right before, at or after a place.
    private func hidden(around index: Int) -> NSRange? {
        guard let storage, index <= storage.length, storage.length > 0 else { return nil }
        let paragraph = storage.mutableString.paragraphRange(for: NSRange(location: index, length: 0))
        guard !isShown(paragraph) else { return nil }
        func isMark(_ at: Int) -> Bool {
            NSLocationInRange(at, paragraph) && storage.attribute(.quietMark, at: at, effectiveRange: nil) != nil
        }
        var start = index, end = index
        while isMark(start - 1) { start -= 1 }
        while isMark(end) { end += 1 }
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    private func isShown(_ paragraph: NSRange) -> Bool {
        shown.contains { NSIntersectionRange($0, paragraph).length > 0 }
    }

    /// Letters of no width. A size of 0 would mean the standard size.
    private static let nothing: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 0.001), .foregroundColor: NSColor.clear]
}

extension QuietMarks: @preconcurrency NSTextContentStorageDelegate {
    func textContentStorage(_ content: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        let drawn = view.held?.textContentStorage(content, textParagraphWith: range)
        guard let storage = content.textStorage, NSMaxRange(range) <= storage.length, !isShown(range) else { return drawn }
        var marks: [(mark: QuietMark, range: NSRange)] = []
        storage.enumerateAttribute(.quietMark, in: range) { value, part, _ in
            if let mark = value as? QuietMark { marks.append((mark, NSRange(location: part.location - range.location, length: part.length))) }
        }
        guard !marks.isEmpty else { return drawn }
        let copy = NSMutableAttributedString(attributedString: drawn?.attributedString ?? storage.attributedSubstring(from: range))
        // Marks an AI would change, or that make the room for its words, show.
        var changing: Set<QuietMark> = []
        if drawn != nil {
            for (mark, part) in marks {
                copy.enumerateAttributes(in: part) { attributes, _, _ in
                    if attributes[.attachment] != nil || attributes[.strikethroughStyle] != nil { changing.insert(mark) }
                }
            }
        }
        for (mark, part) in marks where !changing.contains(mark) {
            var nothing = Self.nothing
            nothing[.paragraphStyle] = copy.attribute(.paragraphStyle, at: part.location, effectiveRange: nil)
            copy.setAttributes(nothing, range: part)
        }
        return NSTextParagraph(attributedString: copy)
    }
}
