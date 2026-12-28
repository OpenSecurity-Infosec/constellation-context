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
/// The rows of a table are such copies too, with a tab in the place of each
/// bar (`PageTables`). A selection over more than one of them leaves them as a
/// table: the words are taken as they stand there, and nothing moves.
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
    /// Paragraphs that may be laid out as they were before their marks came
    /// or went. They are out of sight.
    private var waiting: [NSRange] = []
    /// The caret, or where it was before the words that are selected now were:
    /// its line stays in its place. It is the start of the words when the caret
    /// was somewhere else, or the mouse took them.
    private(set) var caret: Int?
    /// Where the button went down, asked before a drag scrolls the page.
    private var pressed: (index: Int, hit: PageTables.Hit?)?
    /// The selection before the last single click.
    private var beforeClick = NSRange(location: 0, length: 0)
    private var isLayingOut = false
    private weak var storage: NSTextStorage?
    /// The Markdown tables of the page. Their bars and lines of dashes are
    /// marks like others; what is left of a row stands in columns.
    let tables: PageTables

    init(_ view: ContextTextView) {
        self.view = view
        tables = PageTables(view)
        super.init()
    }

    /// Takes the place of the page's one delegate. What AIs would change is
    /// drawn first (`EditorHeld`), and the marks are left out of that.
    func attach() {
        guard view.stylesAsMarkdown, let content = view.textContentStorage else { return }
        if content.delegate !== self { content.delegate = self }
        if let layout = view.textLayoutManager, layout.delegate !== self { layout.delegate = self }
        guard let now = view.textStorage, now !== storage else { return }
        if let storage { NotificationCenter.default.removeObserver(self, name: NSTextStorage.didProcessEditingNotification, object: storage) }
        storage = now
        NotificationCenter.default.addObserver(self, selector: #selector(edited(_:)), name: NSTextStorage.didProcessEditingNotification, object: now)
    }

    /// The page moves under this window from now on.
    func follow(_ clip: NSClipView?) {
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        guard let clip else { return }
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
    }

    @objc private func scrolled() { cameNear() }

    /// Words came or went. A paragraph that is touched counts as shown until
    /// `follow` has looked at it.
    @objc private func edited(_ note: Notification) {
        guard let storage, storage.editedMask.contains(.editedCharacters) else { return }
        atClick = nil
        pressed = nil
        column = nil
        let new = storage.editedRange, growth = storage.changeInLength
        let start = new.location, oldEnd = NSMaxRange(new) - growth
        func moved(_ range: NSRange) -> NSRange {
            if NSMaxRange(range) < start { return range }
            if range.location > oldEnd { return NSRange(location: range.location + growth, length: range.length) }
            let from = min(range.location, start)
            return NSRange(location: from, length: max(NSMaxRange(range), oldEnd) + growth - from)
        }
        shown = shown.map(moved)
        waiting = waiting.map(moved)
        caret = caret.map { moved(NSRange(location: $0, length: 0)).location }
        tables.moved(by: growth, at: start, to: oldEnd)
        view.pageTag.moved(by: growth, at: start, to: oldEnd)
    }

    // MARK: - Following the caret

    /// Shows the marks where the caret or the selection is now, and leaves
    /// them out where it was.
    func follow() {
        guard storage != nil, let text = view.textStorage?.mutableString, view.textStorage?.editedMask.isEmpty == true,
              !view.hasMarkedText(), !view.isMouseBusy else { return }
        let selection = view.selectedRange()
        if !(caret.map { $0 >= selection.location && $0 <= NSMaxRange(selection) } ?? false) { caret = selection.location }
        var next: [NSRange] = []
        for value in view.selectedRanges {
            let start = min(value.rangeValue.location, text.length)
            let range = text.paragraphRange(for: NSRange(location: start, length: min(value.rangeValue.length, text.length - start)))
            if let last = next.last, range.location <= NSMaxRange(last) { next[next.count - 1] = NSUnionRange(last, range) } else { next.append(range) }
        }
        let drawn = tables.staysDrawn(isGoingPast: isGoingPast)
        if !drawn.isEmpty {
            // The row the caret is on, or was before all of it was selected,
            // shows its Markdown already, and stays as it is too.
            let own = [caret, view.vim?.visualCursor].compactMap { $0 }.filter { !isGoingPast || !tables.isRule(at: $0) }
                .map { text.paragraphRange(for: NSRange(location: min($0, text.length), length: 0)) }
            next = Self.subtract(Self.subtract(own, from: drawn), from: next) + next.filter { $0.length == 0 }
        }
        show(next, with: tables.settle(around: next))
    }

    /// `more` is drawn anew too: tables whose columns changed.
    private func show(_ next: [NSRange], with more: [NSRange] = []) {
        guard next != shown || !more.isEmpty else { return }
        let changed = Self.subtract(shown, from: next) + Self.subtract(next, from: shown)
        shown = next
        redraw(more + Self.subtract(more, from: changed))
    }

    /// The page got wider or narrower: the columns of its tables too. Asked
    /// right before the text is laid out, which it is now anyway.
    func fitTables() {
        guard let storage, storage.editedMask.isEmpty else { return }
        let tables = tables.outOfDate()
        guard !tables.isEmpty else { return }
        waiting = Self.subtract(tables, from: waiting) + tables
        guard view.enclosingScrollView != nil, let seen = view.shownRange else { return }
        let around = near(seen, in: storage)
        for part in tables.map({ NSIntersectionRange($0, around) }) where part.length > 0 { drawAnew(part) }
        waiting = Self.subtract([around], from: waiting)
    }

    /// TextKit forgets how these paragraphs were laid out.
    ///
    /// It has to be told between the begin and the end of an edit, and of one
    /// for each part. Without them TextKit only writes the change down, and
    /// goes through what it wrote when it looks at the page next. When letters
    /// came or went by then, it kept a laid out paragraph that has no place in
    /// the text any more. Looking for a place further down it then began again
    /// at the top of the page each time it met that one, and never ended.
    private func drawAnew(_ part: NSRange) {
        guard let storage else { return }
        storage.beginEditing()
        storage.edited(.editedAttributes, range: part, changeInLength: 0)
        storage.endEditing()
    }

    /// As much above and below as there is in the window.
    private func near(_ shown: NSRange, in storage: NSTextStorage) -> NSRange {
        let more = max(shown.length, 2_000), start = max(0, shown.location - more), end = min(NSMaxRange(shown) + more, storage.length)
        return storage.mutableString.paragraphRange(for: NSRange(location: start, length: max(0, end - start)))
    }

    /// What is left, in order. One pass over both: a page can have many tables.
    private static func subtract(_ taken: [NSRange], from ranges: [NSRange]) -> [NSRange] {
        func inOrder(_ ranges: [NSRange]) -> [NSRange] { ranges.filter { $0.length > 0 }.sorted { $0.location < $1.location } }
        var parts: [NSRange] = [], left: [NSRange] = [], first = 0
        for part in inOrder(taken) {
            if let last = parts.last, part.location <= NSMaxRange(last) { parts[parts.count - 1] = NSUnionRange(last, part) } else { parts.append(part) }
        }
        for range in inOrder(ranges) {
            while first < parts.count, NSMaxRange(parts[first]) <= range.location { first += 1 }
            var from = range.location, next = first
            while next < parts.count, parts[next].location < NSMaxRange(range) {
                if parts[next].location > from { left.append(NSRange(location: from, length: parts[next].location - from)) }
                from = NSMaxRange(parts[next])
                next += 1
            }
            if from < NSMaxRange(range) { left.append(NSRange(location: from, length: NSMaxRange(range) - from)) }
        }
        return left
    }

    /// Has the paragraphs with marks among these laid out anew, but only those
    /// near the window: the height of a paragraph that isn't laid out is
    /// TextKit's guess, and the page would land somewhere else unless all of a
    /// long note were laid out. The others wait (`cameNear`).
    private func redraw(_ ranges: [NSRange]) {
        guard let storage else { return }
        let whole = NSRange(location: 0, length: storage.length)
        let parts = ranges.compactMap { range -> NSRange? in
            let range = NSIntersectionRange(range, whole)
            guard range.length > 0, let first = mark(in: range, fromEnd: false), let last = mark(in: range, fromEnd: true) else { return nil }
            return storage.mutableString.paragraphRange(for: NSUnionRange(first, last))
        }
        guard !parts.isEmpty else { return }
        marksCameOrWent = true
        waiting = Self.subtract(parts, from: waiting) + parts
        cameNear()
    }

    /// The page was scrolled, or laid out: paragraphs that waited are near.
    func cameNear() {
        guard !waiting.isEmpty, !isLayingOut, !view.isMouseBusy, let storage, storage.editedMask.isEmpty, storage.length > 0 else { return }
        var near = NSRange(location: 0, length: storage.length)
        if view.enclosingScrollView != nil {
            guard let shown = view.shownRange else { return }
            near = self.near(shown, in: storage)
        }
        let parts = waiting.map { NSIntersectionRange($0, near) }.filter { $0.length > 0 }
        guard !parts.isEmpty else { return }
        waiting = Self.subtract([near], from: waiting)
        layOut(paragraphs(in: parts))
    }

    /// A line can break in another place without its marks; then the page is
    /// scrolled by as much, and what is on screen stays where it is: the
    /// caret's line, or the first one that shows. When all is selected, that is
    /// the line the caret was on: the lines above it grow by their marks.
    private func layOut(_ paragraphs: [NSRange]) {
        let paragraphs = paragraphs.sorted { $0.location < $1.location }
        guard let storage, !paragraphs.isEmpty else { return }
        isLayingOut = true
        defer { isLayingOut = false }
        // A page at its top stays there.
        let isScrolled = (view.enclosingScrollView?.contentView.bounds.minY ?? 0) > 0
        let place = isScrolled ? view.placeOnScreen(caretWas: caret).map { steady($0, among: paragraphs) } : nil
        // All are measured before the first one changes: laying that one out
        // can lay out the next ones too, and they'd be measured as they will be.
        let above = paragraphs.filter { paragraph in place.map { NSMaxRange(paragraph) <= $0.index } == true }
        let before = above.map { height(of: $0, laidOut: false) }
        if let place, paragraphs.count > 40 || before.contains(nil) {
            // A guess says nothing of how much a paragraph grew, and it changes
            // too, so what counts is the place.
            paragraphs.forEach(drawAnew)
            for _ in 0..<2 {
                if paragraphs[0].location < place.index { _ = height(of: NSRange(location: paragraphs[0].location, length: place.index - paragraphs[0].location), laidOut: true) }
                guard let top = view.top(of: place.index), let clip = view.enclosingScrollView?.contentView else { break }
                view.scroll(by: top - clip.bounds.minY - place.top)
                view.textLayoutManager?.textViewportLayoutController.layoutViewport()
            }
            return view.needsLayout = true
        }
        paragraphs.forEach(drawAnew)
        var grown: CGFloat = 0
        for (paragraph, before) in zip(above, before) {
            if let before, let after = height(of: paragraph, laidOut: true) { grown += after - before }
        }
        view.scroll(by: grown)
        // The lines below move now. AppKit drops the request for another pass
        // when this is part of one (`cameNear`).
        if grown != 0 { view.textLayoutManager?.textViewportLayoutController.layoutViewport() }
        // What is drawn over the page finds its place again.
        view.needsLayout = true
    }

    /// A row of a table that is partly scrolled away and gets another height
    /// says nothing of where the page is. The line below it does.
    private func steady(_ place: (index: Int, top: CGFloat), among paragraphs: [NSRange]) -> (index: Int, top: CGFloat) {
        guard place.index != caret, place.index != view.selectedRange().location, tables.table(at: place.index) != nil,
              let row = paragraphs.first(where: { NSLocationInRange(place.index, $0) }), let clip = view.enclosingScrollView?.contentView.bounds,
              let start = view.top(of: row.location), start < clip.minY, let top = view.top(of: NSMaxRange(row)), top >= clip.minY, top < clip.maxY else { return place }
        return (NSMaxRange(row), top - clip.minY)
    }

    /// The paragraphs with marks in them.
    private func paragraphs(in parts: [NSRange]) -> [NSRange] {
        guard let storage else { return [] }
        var found: [NSRange] = []
        for part in parts {
            var end = part.location
            storage.enumerateAttribute(.quietMark, in: part) { value, range, _ in
                guard value != nil, NSMaxRange(range) > end else { return }
                let paragraph = storage.mutableString.paragraphRange(for: range)
                found.append(paragraph)
                end = NSMaxRange(paragraph)
            }
        }
        return found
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

    /// Of a paragraph that is laid out, or is to be. Nil for a guess.
    private func height(of paragraph: NSRange, laidOut: Bool) -> CGFloat? {
        guard let layout = view.textLayoutManager, let start = layout.location(layout.documentRange.location, offsetBy: paragraph.location),
              let end = layout.location(start, offsetBy: paragraph.length) else { return nil }
        if laidOut, let range = NSTextRange(location: start, end: end) { layout.ensureLayout(for: range) }
        guard let fragment = layout.textLayoutFragment(for: start), fragment.state == .layoutAvailable,
              fragment.rangeInElement.endLocation.compare(end) == .orderedSame else { return nil }
        return fragment.layoutFragmentFrame.height
    }

    // MARK: - The up and down arrows

    /// A run of up and down moves: how far to the right the caret was when it
    /// began, the end of the selection that moves and the one that doesn't,
    /// and the selection the last move made.
    private struct Column {
        var x: CGFloat, head: Int, anchor: Int, made: NSRange
        /// Marks came or went meanwhile.
        var isOff = false
        /// The caret is behind the last letter of a row, not in front of the
        /// first one of the next, which is the same place in the text.
        var isAtRowEnd = false
    }

    private var column: Column?
    /// Since the last such move began.
    private var marksCameOrWent = false

    /// Up or down is on its way, which goes past a line of dashes.
    private var isGoingPast = false

    /// The line of dashes has no height, and up and down go past it.
    func moveVertically(down: Bool, extending: Bool, _ move: () -> Void) {
        guard !tables.all.isEmpty else { return moveOnce(down: down, extending: extending, move) }
        func isOnRule() -> Bool {
            let range = view.selectedRange()
            guard let head = column.flatMap({ $0.made == range ? $0.head : nil }) ?? (range.length == 0 ? range.location : nil) else { return false }
            return tables.isRule(at: head)
        }
        isGoingPast = true
        moveOnce(down: down, extending: extending, move)
        if isOnRule() { moveOnce(down: down, extending: extending, move) }
        isGoingPast = false
        // It is the last line of the page.
        if isOnRule() { follow() }
    }

    /// Up and down keep to their column. The marks of the line the caret comes
    /// to appear and move its letters, and AppKit would go on from there. As
    /// long as no marks come or go, the move is AppKit's own.
    private func moveOnce(down: Bool, extending: Bool, _ move: () -> Void) {
        let before = view.selectedRange()
        guard storage != nil, view.selectedRanges.count == 1, !view.hasMarkedText(), extending || before.length == 0 else { return move() }
        let known = column.flatMap { $0.made == before ? $0 : nil }
        let ends = known == nil ? (left(of: before.location), left(of: NSMaxRange(before))) : (nil, nil)
        marksCameOrWent = false
        if let known, known.isOff, extending, let head = destination(from: known, down: down) {
            select(known.anchor, head, upstream: false)
        } else {
            move()
        }
        let after = view.selectedRange()
        guard var run = known ?? begun(before, after, ends) else { return column = nil }
        let old = run
        if !extending { run.anchor = after.location }
        run.head = after.location == run.anchor ? NSMaxRange(after) : after.location
        run.isOff = run.isOff || marksCameOrWent
        if run.isOff, let place = place(in: run, from: old, down: down) {
            if !extending { run.anchor = place.index }
            run.head = place.index
            run.isAtRowEnd = place.upstream
            select(run.anchor, run.head, upstream: place.upstream)
        } else {
            run.isAtRowEnd = false
        }
        run.made = view.selectedRange()
        column = run
        // AppKit shows the end that moves only when the move is its own. Its
        // place is known when the lines whose marks came and went are laid out.
        guard extending, run.isOff, let text = storage?.mutableString else { return }
        _ = height(of: text.paragraphRange(for: NSRange(location: min(old.head, run.head), length: abs(run.head - old.head))), laidOut: true)
        guard let box = view.rect(forCharacterRange: NSRange(location: run.head, length: 0)) else { return }
        _ = view.scrollToVisible(NSRect(x: box.minX, y: box.minY, width: 1, height: max(box.height, view.look.line)))
    }

    /// A new run. Which end of a selection moves shows when it has moved.
    private func begun(_ before: NSRange, _ after: NSRange, _ ends: (CGFloat?, CGFloat?)) -> Column? {
        let isEnd = after.location == before.location
        guard isEnd || before.length == 0 || NSMaxRange(after) == NSMaxRange(before), let x = isEnd ? ends.1 : ends.0 else { return nil }
        let head = isEnd ? NSMaxRange(before) : before.location, anchor = isEnd ? before.location : NSMaxRange(before)
        return Column(x: x, head: head, anchor: anchor, made: after)
    }

    private func select(_ anchor: Int, _ head: Int, upstream: Bool) {
        let range = NSRange(location: min(anchor, head), length: abs(head - anchor))
        view.setSelectedRanges([NSValue(range: range)], affinity: upstream ? .upstream : .downstream, stillSelecting: false)
    }

    private func destination(from run: Column, down: Bool) -> Int? {
        guard let layout = view.textLayoutManager, let place = layout.location(layout.documentRange.location, offsetBy: run.head) else { return nil }
        let start = NSTextSelection(place, affinity: run.isAtRowEnd ? .upstream : .downstream)
        let end = layout.textSelectionNavigation.destinationSelection(for: start, direction: down ? .down : .up, destination: .character, extending: false, confined: false)
        return end?.textRanges.first.map { layout.offset(from: layout.documentRange.location, to: $0.location) }
    }

    /// The place under the run's column in the row the move came to. Nil at
    /// the first and the last row of the page, where there is no other.
    ///
    /// Asked of the paragraph itself and not of a point on the page: the marks
    /// that just went from the line above have not moved this one yet.
    private func place(in run: Column, from old: Column, down: Bool) -> (index: Int, upstream: Bool)? {
        guard let text = storage?.mutableString else { return nil }
        let paragraph = text.paragraphRange(for: NSRange(location: run.head, length: 0))
        guard let rows = rows(of: paragraph), !rows.isEmpty else { return nil }
        func row(of place: Int) -> Int { rows.lastIndex { $0.range.location <= place } ?? 0 }
        // Another paragraph is entered at its first row, or from below at its
        // last, wherever its letters went.
        var number = down ? 0 : rows.count - 1
        if text.paragraphRange(for: NSRange(location: old.head, length: 0)) == paragraph {
            number = row(of: run.head)
            guard number != row(of: old.head) - (old.isAtRowEnd ? 1 : 0) else { return nil }
        }
        let (line, range, left) = rows[number]
        var end = NSMaxRange(range)
        if end > range.location, text.character(at: end - 1) == 0x0A { end -= 1 }
        var best = (index: range.location, off: CGFloat.infinity), index = range.location
        while index <= end {
            let off = abs(left + line.locationForCharacter(at: index - paragraph.location).x - run.x)
            if off < best.off { best = (index, off) }
            guard index < end else { break }
            index = NSMaxRange(text.rangeOfComposedCharacterSequence(at: index))
        }
        // Behind the last letter of a row, the text goes on in the next one.
        return (best.index, best.index == NSMaxRange(range) && number + 1 < rows.count)
    }

    /// The rows of a paragraph: their letters, and their left edges.
    private func rows(of paragraph: NSRange) -> [(line: NSTextLineFragment, range: NSRange, left: CGFloat)]? {
        guard let layout = view.textLayoutManager, let start = layout.location(layout.documentRange.location, offsetBy: paragraph.location) else { return nil }
        if let end = layout.location(start, offsetBy: paragraph.length), let range = NSTextRange(location: start, end: end) { layout.ensureLayout(for: range) }
        guard let fragment = layout.textLayoutFragment(for: start), fragment.rangeInElement.location.compare(start) == .orderedSame else { return nil }
        return fragment.textLineFragments.compactMap { line in
            // After the last line break is one more, of its own.
            guard line.characterRange.location <= paragraph.length, line.characterRange.location < paragraph.length || paragraph.length == 0 else { return nil }
            return (line, NSRange(location: paragraph.location + line.characterRange.location, length: line.characterRange.length),
                    fragment.layoutFragmentFrame.minX + line.typographicBounds.minX)
        }
    }

    /// Where a place is drawn from the left.
    private func left(of index: Int) -> CGFloat? {
        guard let layout = view.textLayoutManager, let place = layout.location(layout.documentRange.location, offsetBy: index) else { return nil }
        var left: CGFloat?
        layout.enumerateTextSegments(in: NSTextRange(location: place), type: .standard, options: [.rangeNotRequired]) { _, frame, _, _ in
            left = frame.minX
            return false
        }
        return left
    }

    // MARK: - The mouse

    /// The first click of a double click showed the line's marks and moved
    /// its letters. The second one finds them where they were.
    func willClick(_ count: Int, at point: NSPoint? = nil) {
        defer { pressed = point.flatMap { tables.all.isEmpty ? nil : look(at: $0) } }
        caret = nil
        guard count > 1 else {
            beforeClick = view.selectedRange()
            return atClick = shown
        }
        guard let atClick, atClick != shown else { return }
        show(atClick)
        view.textLayoutManager?.textViewportLayoutController.layoutViewport()
    }

    /// The place AppKit has for a point, and the cell that is there.
    private func look(at point: NSPoint) -> (index: Int, hit: PageTables.Hit?) {
        let index = view.characterIndexForInsertion(at: point)
        return (index, tables.hit(at: point, near: index))
    }

    /// The click put the caret somewhere, or a drag took some words. Before
    /// and after marks that aren't drawn is one place on the screen. A caret
    /// goes to the side of the letter that was clicked.
    ///
    /// - Parameter end: where the button came up.
    /// - Parameter flags: ⇧ makes the selection longer or shorter. What ⌘ does,
    ///   or a drag with ⌥, is AppKit's.
    func didClick(at point: NSPoint, count: Int = 1, to end: NSPoint? = nil, flags: NSEvent.ModifierFlags = []) {
        let range = view.selectedRange()
        guard !tables.all.isEmpty, !flags.contains(.command) else { return count == 1 ? select(range, clickedAt: point) : () }
        let (start, hit) = pressed ?? look(at: point), isDrag = end.map { hypot($0.x - point.x, $0.y - point.y) > 3 } == true
        // Of cells that are drawn by themselves AppKit knows no letters.
        if count == 1, isDrag, let end {
            // Below what shows AppKit answers with the end of the text.
            let seen = view.visibleRect
            let (last, other) = look(at: NSPoint(x: end.x, y: max(seen.minY + 1, min(end.y, seen.maxY - 1))))
            guard hit?.isDrawn == true || other?.isDrawn == true, !flags.contains(.option) else { return select(range, clickedAt: point) }
            let to = other?.index ?? last
            let from = flags.contains(.shift) ? stays(whenClickedAt: to) : hit?.index ?? start
            return view.setSelectedRange(NSRange(location: min(from, to), length: abs(to - from)))
        }
        if let hit, hit.isDrawn, let index = hit.index {
            guard count > 1 else {
                if flags.contains(.shift) {
                    let from = stays(whenClickedAt: index)
                    return view.setSelectedRange(wordsAndMarks(NSRange(location: min(from, index), length: abs(index - from))))
                }
                view.setSelectedRange(NSRange(location: index, length: 0))
                if flags.contains(.option) { return }
                if let letter = hit.letter, letter < storage?.length ?? 0, let link = storage?.attribute(.link, at: letter, effectiveRange: nil) { view.clicked(onLink: link, at: letter) }
                return
            }
            let taken = view.selectionRange(forProposedRange: NSRange(location: hit.letter ?? index, length: 0), granularity: count == 2 ? .selectByWord : .selectByParagraph)
            var words = count == 2 ? NSIntersectionRange(taken, hit.words) : taken
            // Beside the words there is none to take.
            if words.length == 0 { words = NSRange(location: index, length: 0) }
            return view.setSelectedRange(flags.contains(.shift) ? NSUnionRange(words, NSRange(location: stays(whenClickedAt: index), length: 0)) : words)
        }
        guard count == 1 else { return }
        guard range.length == 0, let hit else { return select(range, clickedAt: point) }
        let place = hit.index ?? min(max(place(ofClickAt: point, near: range.location), hit.words.location), NSMaxRange(hit.words))
        if place != range.location { view.setSelectedRange(NSRange(location: place, length: 0)) }
    }

    /// The end of the selection that a click with ⇧ leaves where it is: the one
    /// AppKit left, or else the one farther away.
    private func stays(whenClickedAt index: Int) -> Int {
        let old = beforeClick, now = view.selectedRange(), start = old.location, end = NSMaxRange(old)
        let keepsStart = now.location == start, keepsEnd = NSMaxRange(now) == end
        if keepsStart != keepsEnd { return keepsStart ? start : end }
        return abs(index - start) < abs(index - end) ? end : start
    }

    private func select(_ range: NSRange, clickedAt point: NSPoint) {
        let wanted = range.length > 0 ? wordsAndMarks(range) : NSRange(location: place(ofClickAt: point, near: range.location), length: 0)
        if wanted != range { view.setSelectedRange(wanted) }
    }

    /// The letters that were seen to be taken, with the marks that belong to
    /// all of them and to nothing else: both of a pair or neither, or deleting
    /// the words would leave one behind that nobody saw.
    private func wordsAndMarks(_ range: NSRange) -> NSRange {
        guard let storage else { return range }
        let first = hidden(around: range.location), last = hidden(around: NSMaxRange(range))
        guard first != nil || last != nil else { return range }
        let from = first?.location ?? range.location, to = last.map(NSMaxRange) ?? NSMaxRange(range)
        var start = first.map(NSMaxRange) ?? range.location, end = last?.location ?? NSMaxRange(range)
        guard start < end else { return range }
        let text = storage.mutableString
        // The # of a heading belong to all of its line.
        let line = first.map { text.lineRange(for: NSRange(location: $0.location, length: 0)) }
        var opened: [QuietMark: NSRange] = [:], lineEnd = 0
        storage.enumerateAttribute(.quietMark, in: NSRange(location: from, length: to - from)) { value, part, _ in
            guard let mark = value as? QuietMark else { return }
            // Marks are told apart by their place in their line.
            if part.location >= lineEnd {
                opened = [:]
                lineEnd = NSMaxRange(text.lineRange(for: NSRange(location: part.location, length: 0)))
            }
            if let other = opened[mark] {
                start = min(start, other.location)
                end = max(end, NSMaxRange(part))
            } else {
                opened[mark] = part
                if let line, tables.table(at: line.location) == nil, NSLocationInRange(part.location, line), text.character(at: part.location) == 0x23 || text.character(at: part.location) == 0x20, to >= NSMaxRange(line) - 1 {
                    start = min(start, part.location)
                }
            }
        }
        return NSRange(location: start, length: end - start)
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
    static let nothing: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 0.001), .foregroundColor: NSColor.clear]
}

extension QuietMarks: @preconcurrency NSTextContentStorageDelegate {
    func textContentStorage(_ content: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        let drawn = view.held?.textContentStorage(content, textParagraphWith: range)
        guard let storage = content.textStorage, NSMaxRange(range) <= storage.length else { return drawn }
        // A row that an AI would change shows its Markdown, and the change.
        let isTable = tables.table(at: range.location) != nil
        guard !isShown(range), !isTable || view.held?.isChanging(range) != true && tables.hasPlace(range) else {
            guard isTable else { return drawn }
            return tables.paragraph(range, drawn: NSMutableAttributedString(attributedString: drawn?.attributedString ?? storage.attributedSubstring(from: range)), showsMarkdown: true) ?? drawn
        }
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
            // A tab goes to its stop whatever its size.
            for index in part.location..<NSMaxRange(part) where copy.mutableString.character(at: index) == 0x09 {
                copy.mutableString.replaceCharacters(in: NSRange(location: index, length: 1), with: "\u{200B}")
            }
        }
        if isTable, changing.isEmpty, let line = tables.paragraph(range, drawn: copy, showsMarkdown: false) { return line }
        return NSTextParagraph(attributedString: copy)
    }
}

extension QuietMarks: @preconcurrency NSTextLayoutManagerDelegate {
    func textLayoutManager(_ layout: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation, in element: NSTextElement) -> NSTextLayoutFragment {
        let line = (element as? TableParagraph)?.line
        if let held = view.held {
            let fragment = held.textLayoutManager(layout, textLayoutFragmentFor: location, in: element)
            guard let line else { return fragment }
            if let held = fragment as? TableFragment {
                held.line = line
                return held
            }
        }
        guard let line else { return NSTextLayoutFragment(textElement: element, range: element.elementRange) }
        let fragment = TableFragment(textElement: element, range: element.elementRange)
        fragment.line = line
        return fragment
    }
}
