import AppKit
import ContextDomain
import ContextStore

/// Draws what AIs would change into one page, without touching its text.
///
/// The text storage never has a held word in it, so nothing that reads the
/// storage can save, copy, search or count one. What is drawn differs from it
/// in three ways, all made when a paragraph is laid out and gone with it:
///
/// 1. The paragraph on screen is a copy (`textContentStorage(_:textParagraphWith:)`)
///    of the same length, in which the words on their way out are struck.
/// 2. In that copy one character, the one after those words, is an empty
///    attachment as wide as the new words need. A `HeldChip`, a view over the
///    page, has the new words and draws that character behind them. The copy
///    keeps its length, so the caret, a selection and an input method count
///    the real text and never stop inside the gap.
/// 3. At the end of a line there is nothing to push aside, so the chip is just
///    put there. If it doesn't fit, or the change is long, it gets room below
///    the paragraph (`HeldFragment`). So does the AI's reason, on a page with
///    no margin for it (`MarginNotes`).
///
/// The AI's name stands above the last change of its turn (`HeldFlag`). Where
/// it would cover words it is in the line instead, behind the new ones.
///
/// A line that is filled in below one of the person's (`HeldMark.isFillIn`) is
/// drawn as gray words of the page (`FilledText`), with no bar and no name. The
/// pointer on a sentence, or the keys on the change, show what it is from on a
/// card (`FilledCard`).
///
/// The page's delegate is `QuietMarks`, which asks here first. A page with
/// nothing held has no `EditorHeld`.
///
/// Places are kept in `ContextTextView.page`, the text without what is being
/// composed. A paragraph can be laid out in the middle of an edit, when the
/// storage is ahead of that. So before anything is drawn the words are looked
/// at, and if they aren't the expected ones the paragraph is drawn plain.
@MainActor
final class EditorHeld: NSObject {
    private unowned let view: ContextTextView
    private(set) var marks: [HeldMark] = []
    /// Words an AI has saved a moment ago.
    private(set) var saved: [NSRange] = []
    private var chips: [HeldKey: HeldChip] = [:]
    private var bars: [HeldBar] = []
    private var reasons: [HeldKey: HeldReason] = [:]
    private var chosen: HeldKey?
    /// Where the AIs' names go, and the change being written right now.
    private var newest: Set<HeldKey> = [], atCaret: Set<HeldKey> = []
    /// The change under the pointer, and where each one's old words are.
    private(set) var pointed: HeldKey?
    private var oldFrames: [HeldKey: [NSRect]] = [:]
    /// The sentence of a filled in line that the pointer is on. Nil in its
    /// margin, which stands for all of them.
    private var pointedSentence: Int?
    private(set) var card: FilledCard?
    private let pointer = HeldPointer()
    private var pointerArea: NSTrackingArea?
    private var hadMargin = false
    /// What everything was drawn in last.
    private var theme = ContextTheme.current
    /// Where the lowest of what is below a paragraph ends, or 0.
    private(set) var bottom: CGFloat = 0
    /// Arrived while an input method was composing, which must not be
    /// disturbed. Drawn when it is done.
    private var waits: [NSRange] = []
    private var width: CGFloat = 0
    /// Of the page, in UTF-16. Counting a long one takes a while.
    private var pageLength = 0

    init(_ view: ContextTextView) {
        self.view = view
        super.init()
        width = lineWidth
        hadMargin = hasMargin
        pointer.moved = { [weak self] point in self?.point(at: point) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: pointer)
        pointer.view = view
        view.addTrackingArea(area)
        pointerArea = area
        view.textContentStorage?.delegate = self
        view.textLayoutManager?.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(edited), name: NSTextStorage.didProcessEditingNotification, object: view.textStorage)
        if let clip = view.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
        }
        // TextKit moves paragraphs it had only guessed at when it lays them
        // out, and tells the view nothing, so a chip put by their old places
        // can end up on text. Each turn of the run loop, just before the
        // screen is drawn, the chips are looked at again. That is a handful of
        // frames, and it only goes on while something is held.
        let watcher = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 1_999_000) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.settle() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), watcher, .commonModes)
        self.watcher = watcher
    }

    private var watcher: CFRunLoopObserver?

    /// Puts the chips again if the paragraphs are no longer where they were.
    private func settle() {
        guard !marks.isEmpty, view.window != nil else { return }
        placeChips()
    }

    /// Nothing is held any more.
    func end() {
        if let watcher { CFRunLoopRemoveObserver(CFRunLoopGetMain(), watcher, .commonModes) }
        watcher = nil
        view.textContentStorage?.delegate = nil
        view.textLayoutManager?.delegate = nil
        if let pointerArea { view.removeTrackingArea(pointerArea) }
        chips.values.forEach(remove)
        reasons.values.forEach { $0.removeFromSuperview() }
        margin?.show([], from: .page)
        bars.forEach { $0.removeFromSuperview() }
        card?.removeFromSuperview()
        view.heightForChips = 0
        roomFor = [:]
    }

    private var text: NSString { view.textStorage?.mutableString ?? NSMutableString() }

    /// As wide as text can be.
    private var lineWidth: CGFloat {
        guard let container = view.textContainer else { return 0 }
        return max(80, container.size.width - 2 * container.lineFragmentPadding)
    }

    // MARK: - What is held

    func show(_ next: [HeldMark], saved nextSaved: [NSRange], chosen: HeldKey?) {
        let old = marks, oldSaved = saved
        self.chosen = chosen
        newest = view.heldPage?.newest(next) ?? []
        atCaret = newest.filter { view.heldPage?.isAtCaret($0) == true }
        pageLength = (view.page as NSString).length
        guard old != next || oldSaved != nextSaved else { return dressChips() }
        // Beside words being typed right now nothing may shift, so there the
        // new words go below, and stay there.
        let caret = view.window?.isKeyWindow == true && view.window?.firstResponder === view ? view.selectedRange().location : nil
        let line = caret.flatMap { $0 <= text.length ? text.paragraphRange(for: NSRange(location: $0, length: 0)) : nil }
        marks = next
        saved = nextSaved
        var kept: [HeldKey: HeldChip] = [:], nameless: [NSRange] = []
        for mark in next {
            let chip = chips[mark.key].flatMap { $0.mark.new == mark.new && $0.mark.agent == mark.agent && $0.mark.from == mark.from ? $0 : nil } ?? makeChip(mark)
            let isBeingWritten = Self.isBeingWritten(mark.old, caret: caret, line: line)
            if chip.superview == nil, isBeingWritten { chip.staysBelow = true }
            chip.mark = mark
            // The name goes on to the newer change, or back. Not out of a line
            // being written or into it, which would move.
            if chip.isNewest != newest.contains(mark.key) {
                chip.isNewest.toggle()
                if chip.isNewest, !isBeingWritten { chip.isPlaced = false }
            }
            if chip.hasNameInLine, !chip.isNewest, !isBeingWritten {
                chip.hasNameInLine = false
                nameless.append(mark.old)
            }
            kept[mark.key] = chip
        }
        for (key, chip) in chips where kept[key] !== chip { remove(chip) }
        chips = kept
        for chip in kept.values where chip.superview == nil { view.addSubview(chip) }
        dressChips()
        let changed = (old.filter { !next.contains($0) } + next.filter { !old.contains($0) }).map(\.old)
            + oldSaved.filter { !nextSaved.contains($0) } + nextSaved.filter { !oldSaved.contains($0) }
        redraw(changed + nameless)
    }

    /// Whether the person is writing in the line of a change, behind it: what
    /// comes or goes at the change would move their words. In front of it
    /// nothing moves for them.
    static func isBeingWritten(_ old: NSRange, caret: Int?, line: NSRange?) -> Bool {
        guard let caret, let line, caret >= old.location else { return false }
        return NSIntersectionRange(old, line).length > 0 || NSLocationInRange(old.location, line)
    }

    func choose(_ key: HeldKey?) {
        chosen = key
        dressChips()
    }

    private func dressChips() {
        for (key, chip) in chips {
            chip.isChosen = key == chosen
            chip.isAtCaret = atCaret.contains(key)
        }
        placeSoon()
    }

    private func remove(_ chip: HeldChip) {
        chip.flag?.removeFromSuperview()
        chip.removeFromSuperview()
    }

    /// The pointer is at this place of the page, or nowhere on it. Over a
    /// change its name, Undo and Keep show, and stay for as long as it is on
    /// any of them.
    func point(at place: NSPoint?) {
        func isOver(_ key: HeldKey) -> Bool {
            guard let place, let chip = chips[key], !chip.isHidden else { return false }
            // With the way there from the new words, which end below it.
            let flag = chip.flag.flatMap { $0.isOpen && !$0.isHidden ? $0.frame.insetBy(dx: -2, dy: -3).union(NSRect(x: chip.frame.minX + chip.end, y: chip.frame.minY, width: 1, height: 3)) : nil }
            return ([chip.touch, flag].compactMap { $0 } + (oldFrames[key] ?? [])).contains { $0.contains(place) }
        }
        let next = pointed.flatMap { isOver($0) ? $0 : nil } ?? marks.map(\.key).first(where: isOver)
        let sentence = next.flatMap { chips[$0] }.flatMap { chip in place.flatMap { chip.filled?.sentence(at: chip.convert($0, from: view)) } }
        guard next != pointed || sentence != pointedSentence else { return }
        (pointed, pointedSentence) = (next, sentence)
        placeFlags()
    }

    /// The person's edit, or one from elsewhere, is in the text. Changes on
    /// other words move along. One on the same words is out of date and goes;
    /// when it fits again, after ⌘Z, `HeldPage` puts it back.
    func follow(_ edit: TextEdit) {
        guard !edit.isEmpty else { return }
        pageLength += edit.changes.reduce(0) { $0 + $1.growth }
        var gone: [NSRange] = []
        /// Also by what was put in right in front of it.
        func shift(_ range: NSRange) -> Int {
            edit.changes.reduce(0) { $1.end <= range.location ? $0 + $1.growth : $0 }
        }
        // The end of the line that a place is in, in the text as it is now.
        lazy var page = view.page as NSString
        func lineEnd(_ index: Int) -> Int {
            guard index < page.length else { return page.length }
            let end = page.range(of: "\n", options: .literal, range: NSRange(location: index, length: page.length - index)).location
            return end == NSNotFound ? page.length : end
        }
        /// Where the words of a line now are that something goes below. Written
        /// in, in front of or behind, it is that line for as long as they stand
        /// there, and `Workspace.agentMarks` says the same after the pause.
        func place(of words: String, _ mark: HeldMark) -> Int? {
            let near = mark.whole.location + shift(mark.whole)
            // What took the place of the words and of what was right beside them.
            var from = mark.whole.location, to = NSMaxRange(mark.whole), start: Int?, growth = 0
            var end = to
            for change in edit.changes {
                if change.end >= mark.whole.location, change.at <= NSMaxRange(mark.whole) {
                    from = min(from, change.at)
                    start = start ?? from + growth
                    to = max(to, change.end)
                    end = to + growth + change.growth
                }
                growth += change.growth
            }
            guard let start else { return near }
            guard end - start >= mark.whole.length, end <= page.length else { return nil }
            let above = page.range(of: "\n", options: [.literal, .backwards], range: NSRange(location: 0, length: start)), first = above.location == NSNotFound ? 0 : NSMaxRange(above)
            let lines = page.substring(with: NSRange(location: first, length: lineEnd(end) - first))
            return Workspace.places(of: words, in: lines).map { $0 + first }.filter { $0 >= start && $0 + mark.whole.length <= end }.min { abs($0 - near) < abs($1 - near) }
        }
        func leave(_ mark: HeldMark, _ place: Int) {
            chips.removeValue(forKey: mark.key).map(remove)
            gone.append(NSRange(location: place, length: 0))
        }
        marks = marks.compactMap { mark in
            var mark = mark
            let start = mark.line.map { place(of: $0, mark) } ?? (edit.touches(mark.whole) ? nil : mark.whole.location + shift(mark.whole))
            guard let start else {
                leave(mark, edit.place(of: mark.old.location, lineStart: false))
                return nil
            }
            // Typing right behind it goes on without the chip in between.
            if edit.changes.contains(where: { $0.at == NSMaxRange(mark.old) && !$0.new.isEmpty }) { chips[mark.key]?.staysBelow = true }
            let shift = start - mark.whole.location
            mark.whole.location += shift
            mark.old.location += shift
            if mark.line != nil, edit.changes.contains(where: { $0.end >= start - shift && $0.at <= mark.old.location - shift }), case let end = lineEnd(NSMaxRange(mark.whole)), end != mark.old.location {
                // It goes below the line, and the line ends elsewhere now.
                mark.old.location = end
                gone.append(mark.old)
            }
            chips[mark.key]?.mark = mark
            return mark
        }
        // Two lines made one: nobody knows which of the two goes first below it.
        let ends = Dictionary(grouping: marks.filter { $0.line != nil }) { "\($0.old.location) \($0.key.turn)" }.values.filter { $0.count > 1 }.joined()
        for mark in ends { leave(mark, mark.old.location) }
        marks.removeAll { mark in ends.contains { $0.key == mark.key } }
        saved = saved.compactMap { edit.touches($0) ? nil : NSRange(location: $0.location + shift($0), length: $0.length) }
        waits = waits.map { NSRange(location: edit.place(of: $0.location, lineStart: false), length: 0) }
        redraw(gone)
    }

    /// The input method is done.
    func catchUp() {
        guard !waits.isEmpty else { return }
        let ranges = waits
        waits = []
        redraw(ranges)
    }

    /// Has the paragraphs of these places laid out anew, with the page
    /// standing still.
    private func redraw(_ ranges: [NSRange]) {
        guard !ranges.isEmpty, let storage = view.textStorage else { return placeSoon() }
        guard !view.hasMarkedText(), storage.length == pageLength else {
            waits += ranges
            return placeSoon()
        }
        let length = storage.length
        view.standStill(from: ranges.map(\.location).min() ?? 0) {
            storage.beginEditing()
            for range in ranges {
                let start = min(range.location, length)
                // Up to the one before, whose end may carry a chip.
                let lines = text.paragraphRange(for: NSRange(location: start, length: min(range.length, length - start)))
                if lines.length > 0 { storage.edited(.editedAttributes, range: lines, changeInLength: 0) }
            }
            storage.endEditing()
        }
        placeSoon()
    }

    // MARK: - Where it goes

    /// Where a range of `page` is in the storage, if the words there are still
    /// those.
    private func find(_ range: NSRange, saying words: String? = nil) -> NSRange? {
        let text = text, ahead = text.length - pageLength
        // What is being composed says itself which way it moved a bare place,
        // which has no words to be known by.
        let isBare = words?.isEmpty == true && ahead != 0 && view.hasMarkedText()
        for shift in ahead == 0 ? [0] : isBare ? [view.markedRange().location <= range.location ? ahead : 0] : [0, ahead] {
            let there = NSRange(location: range.location + shift, length: range.length)
            guard there.location >= 0, NSMaxRange(there) <= text.length else { continue }
            guard let words else { return there }
            if text.substring(with: there) == words, ahead == 0 || !NSLocationInRange(there.location, NSRange(location: view.markedRange().location, length: view.markedRange().length)) {
                return there
            }
        }
        return nil
    }

    /// The changes that may have to do with a paragraph. AppKit asks about
    /// every one it lays out, so this only compares numbers.
    private func marks(near paragraph: NSRange) -> [HeldMark] {
        let ahead = text.length - pageLength
        func isNear(_ old: NSRange) -> Bool { old.location <= NSMaxRange(paragraph) && NSMaxRange(old) >= paragraph.location }
        return marks.filter { isNear($0.old) || ahead != 0 && isNear(NSRange(location: $0.old.location + ahead, length: $0.old.length)) }
    }

    private struct Place {
        enum Spot: Equatable {
            /// In front of the character at this index, which makes the room.
            case gap(Int)
            /// Behind the paragraph's last word, or below if it doesn't fit.
            case lineEnd
            case below
        }

        var old: NSRange
        var spot: Spot
        /// Where the words end that the chip belongs to.
        var end: Int
    }

    private func place(of mark: HeldMark) -> Place? {
        guard let old = find(mark.old, saying: mark.oldText), let chip = chips[mark.key] else { return nil }
        let text = text
        // Its last word, not the line break after it.
        var end = NSMaxRange(old)
        while end > old.location, text.character(at: end - 1) == 0x0A { end -= 1 }
        var place = Place(old: old, spot: .below, end: end)
        guard !chip.staysBelow, !mark.new.contains("\n"), !mark.oldText.dropLast(NSMaxRange(old) - end).contains("\n"), chip.width <= lineWidth * 0.6 else { return place }
        guard end < text.length, text.character(at: end) != 0x0A else {
            place.spot = .lineEnd
            return place
        }
        // A character by itself, which no other change strikes or uses.
        if text.character(at: end) >= 0x20, ![0x2028, 0x2029].contains(text.character(at: end)), text.rangeOfComposedCharacterSequence(at: end).length == 1,
           !marks.contains(where: { $0.key != mark.key && $0.old.location <= mark.old.location + (end - old.location) && NSMaxRange($0.old) >= mark.old.location + (end - old.location) }) {
            place.spot = .gap(end)
        }
        return place
    }

    /// The chips of a paragraph that aren't in a gap, and whether each goes on
    /// its last line. That has room for one, if it ends early enough.
    private func tail(of paragraph: NSRange, lineEnd: () -> CGFloat) -> [HeldFragment.Chip] {
        var free: CGFloat?
        return marks(near: paragraph).compactMap { mark in
            guard let place = place(of: mark), isIn(place.end, paragraph), let chip = chips[mark.key] else { return nil }
            let reason = hasMargin || mark.why.isEmpty ? 0 : chip.reasonHeight(lineWidth)
            if case .gap = place.spot { return reason > 0 ? .init(key: mark.key, isBeside: true, height: 0, reason: reason) : nil }
            var isBeside = false
            if place.spot == .lineEnd {
                isBeside = chip.width <= free ?? (lineWidth - lineEnd())
                free = 0
            }
            return .init(key: mark.key, isBeside: isBeside, height: isBeside ? 0 : chip.height(below: lineWidth - filledIndent(mark)) + HeldChip.gap, reason: reason)
        }
    }

    /// Where the last line of a paragraph ends, found by laying it out by
    /// itself: when the paragraph asks for its room its lines aren't there yet.
    private func lineEnd(of paragraph: NSAttributedString) -> CGFloat {
        let content = NSTextContentStorage(), layout = NSTextLayoutManager()
        let container = NSTextContainer(size: NSSize(width: view.textContainer?.size.width ?? 0, height: 0))
        container.lineFragmentPadding = view.textContainer?.lineFragmentPadding ?? 0
        layout.textContainer = container
        content.addTextLayoutManager(layout)
        // A line break at the end would give it one more line, an empty one.
        let hasBreak = paragraph.string.utf16.last == 0x0A
        content.textStorage?.setAttributedString(hasBreak ? paragraph.attributedSubstring(from: NSRange(location: 0, length: paragraph.length - 1)) : paragraph)
        layout.ensureLayout(for: layout.documentRange)
        return layout.textLayoutFragment(for: layout.documentRange.location)?.textLineFragments.last?.typographicBounds.maxX ?? .greatestFiniteMagnitude
    }

    /// Whether what ends at `end` belongs to the paragraph.
    private func isIn(_ end: Int, _ paragraph: NSRange) -> Bool {
        end >= paragraph.location && (end < NSMaxRange(paragraph) || (NSMaxRange(paragraph) == text.length && end == text.length))
    }

    /// Whether an AI would change something in this paragraph. Such a row of a
    /// table shows its Markdown, with the change in it.
    func isChanging(_ paragraph: NSRange) -> Bool {
        marks(near: paragraph).contains { mark in
            find(mark.old).map { isIn(NSMaxRange($0), paragraph) || NSIntersectionRange($0, paragraph).length > 0 } ?? false
        }
    }

    // MARK: - Chips and bars

    private func makeChip(_ mark: HeldMark) -> HeldChip {
        let chip = HeldChip(mark)
        chip.decide = decide(mark.key)
        chip.pressed = { [weak view, key = mark.key] in view?.heldPage?.choose(key) }
        return chip
    }

    /// How far in the words of its line begin: behind the dash of a list. The
    /// spaces it will have in the note say how many letters that is.
    private func filledIndent(_ mark: HeldMark) -> CGFloat {
        guard mark.isFillIn, let storage = view.textStorage, let old = find(mark.old), old.location > 0, old.location <= storage.length else { return 0 }
        let line = (storage.string as NSString).lineRange(for: NSRange(location: old.location - 1, length: 0))
        let lead = mark.new.dropFirst().prefix { $0 == " " || $0 == "\t" }.utf16.count
        guard lead > 0, line.location + lead <= old.location else { return 0 }
        return min(storage.attributedSubstring(from: NSRange(location: line.location, length: lead)).size().width.rounded(), lineWidth / 2)
    }

    private func decide(_ key: HeldKey) -> (_ keep: Bool) -> Void {
        { [weak view] keep in
            if keep { view?.heldPage?.keep(key) } else { view?.heldPage?.undo(key) }
        }
    }

    private var margin: MarginNotes? { MarginNotes.of(view) }
    /// The reasons have a place beside the text.
    private var hasMargin: Bool { margin?.room != nil }

    /// With the next layout, which comes before anything is drawn.
    private func placeSoon() { view.needsLayout = true }

    /// The chip width each gap was made for. The room is built when TextKit
    /// asks for the paragraph; the chip's font may be another one by the time
    /// it is placed (the page is styled or resized in between), and then the
    /// room is too narrow and the chip would lie on the next words.
    var roomFor: [HeldKey: CGFloat] = [:]
    private var isRedrawingRooms = false
    /// How often a stale room was sent to be made again (for tests).
    private(set) var roomRedraws = 0

    /// They move with the page. What came into sight isn't laid out yet.
    @objc private func scrolled() {
        placeChips(isLaidOut: false)
        placeSoon()
    }

    /// Puts each chip where the paragraph on screen has room for it. Those out
    /// of sight are laid out by guess, so they wait.
    func placeChips(isLaidOut: Bool = true) {
        guard let layout = view.textLayoutManager, let storage = view.textStorage else { return }
        if abs(width - lineWidth) > 0.5 || hadMargin != hasMargin {
            // Another width: what was beside may have to go below, or back.
            (width, hadMargin) = (lineWidth, hasMargin)
            for chip in chips.values { chip.looked = [] }
            let all = marks.map(\.old)
            RunLoop.main.perform(inModes: [.common]) { [weak self] in MainActor.assumeIsolated { self?.redraw(all) } }
        }
        if theme != ContextTheme.current {
            theme = ContextTheme.current
            for part in chips.values.flatMap({ [$0, $0.flag].compactMap { $0 } }) + Array(reasons.values) + [card].compactMap({ $0 }) { part.needsDisplay = true }
        }
        let origin = view.textContainerOrigin, padding = view.textContainer?.lineFragmentPadding ?? 0
        let shown = layout.textViewportLayoutController.viewportRange.map { range in
            let start = layout.offset(from: layout.documentRange.location, to: range.location)
            return start...(start + layout.offset(from: range.location, to: range.endLocation))
        }
        func location(_ index: Int) -> (any NSTextLocation)? { layout.location(layout.documentRange.location, offsetBy: index) }
        func isShown(_ range: NSRange) -> Bool {
            shown.map { range.location <= $0.upperBound && NSMaxRange(range) >= $0.lowerBound } ?? true
        }
        func segments(_ range: NSRange) -> [(frame: NSRect, baseline: CGFloat)] {
            guard let start = location(range.location), let end = location(NSMaxRange(range)), let there = NSTextRange(location: start, end: end) else { return [] }
            var out: [(NSRect, CGFloat)] = []
            layout.enumerateTextSegments(in: there, type: .standard, options: []) { _, frame, baseline, _ in
                out.append((frame.offsetBy(dx: origin.x, dy: origin.y), baseline))
                return true
            }
            return out
        }

        var barFrames: [(frame: NSRect, color: ThemeToken)] = [], lowest: CGFloat = 0, staleRooms: [NSRange] = [], beside: [MarginNotes.Note] = []
        oldFrames = [:]
        defer {
            if !staleRooms.isEmpty, view.hasMarkedText() || storage.length != pageLength {
                // Composing, or an edit not yet counted: asking again now would
                // only be turned away and asked again. `catchUp` does it.
                waits += staleRooms.filter { room in !waits.contains(room) }
            } else if !staleRooms.isEmpty, !isRedrawingRooms {
                isRedrawingRooms = true
                let again = staleRooms
                RunLoop.main.perform(inModes: [.common]) { [weak self] in
                    MainActor.assumeIsolated {
                        self?.isRedrawingRooms = false
                        self?.roomRedraws += 1
                        self?.redraw(again)
                    }
                }
            }
        }
        let faded = view.extensions.lazy.compactMap { $0 as? WriterExtension }.first?.below
        /// How much lower what is below a paragraph goes, for the writer's
        /// words behind it: from its last line, and from the end of its room.
        func lower(_ fragment: NSTextLayoutFragment) -> (fromLine: CGFloat, fromRoom: CGFloat) {
            guard let faded, layout.offset(from: layout.documentRange.location, to: fragment.rangeInElement.location) == faded.line else { return (0, 0) }
            return (faded.height, max(0, faded.height - faded.made))
        }
        func addBar(_ rects: [NSRect], _ color: ThemeToken) {
            guard let first = rects.first else { return }
            let all = rects.dropFirst().reduce(first) { $0.union($1) }
            barFrames.append((NSRect(x: max(2, origin.x + padding - HeldBar.gap), y: all.minY, width: 3, height: all.height), color))
        }
        for mark in marks {
            guard let chip = chips[mark.key] else { continue }
            guard isShown(find(mark.old) ?? mark.old) else {
                if isLaidOut { chip.isHidden = true }
                continue
            }
            guard let place = place(of: mark) else {
                chip.isHidden = true
                continue
            }
            let font = place.old.location < storage.length
                ? storage.attribute(.font, at: max(0, min(place.end, storage.length) - (place.end > place.old.location ? 1 : 0)), effectiveRange: nil) as? NSFont : nil
            chip.font = font ?? ContextTheme.bodyFont
            if case .gap = place.spot, let made = roomFor[mark.key], abs(made - chip.width) > 0.5 {
                // The room was made for another width: make it again, and keep
                // the chip off the text until it is right.
                chip.isHidden = true
                staleRooms.append(mark.old)
                continue
            }
            var frames = place.old.length > 0 ? segments(NSRange(location: place.old.location, length: max(0, place.end - place.old.location))).map(\.frame) : []
            if case .gap(let index) = place.spot {
                let one = NSRange(location: index, length: 1)
                guard let gap = segments(one).first else {
                    chip.isHidden = true
                    continue
                }
                let letter = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: one))
                letter.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: 1))
                chip.putBeside(gap.frame, baseline: gap.baseline, letter: letter)
                if !mark.why.isEmpty, !hasMargin, let start = location(index), let fragment = layout.textLayoutFragment(for: start) as? HeldFragment, let top = fragment.reasonTop(mark.key) {
                    putReason(mark, at: NSRect(x: origin.x + padding, y: top + origin.y + lower(fragment).fromRoom, width: lineWidth, height: chip.reasonHeight(lineWidth)), &lowest)
                }
            } else {
                // The last character's paragraph; behind the last line break
                // there is none.
                let index = place.end == storage.length && place.end > 0 ? place.end - 1 : place.end
                guard let start = location(index), let fragment = layout.textLayoutFragment(for: start) as? HeldFragment,
                      let own = fragment.chips.firstIndex(where: { $0.key == mark.key }), let last = fragment.textLineFragments.last(where: { $0.characterRange.length > 0 }) ?? fragment.textLineFragments.last else {
                    chip.isHidden = true
                    continue
                }
                let frame = fragment.layoutFragmentFrame, down = lower(fragment)
                if fragment.chips[own].isBeside {
                    let line = last.typographicBounds
                    chip.putBeside(NSRect(x: frame.minX + line.maxX + origin.x, y: frame.minY + line.minY + origin.y, width: chip.width, height: line.height), baseline: last.glyphOrigin.y, letter: nil)
                } else {
                    let above = fragment.chips[own...].reduce(0) { $0 + $1.height + $1.reason }
                    if let filled = chip.filled {
                        let indent = filledIndent(mark), width = lineWidth - indent
                        // Right below its line, and the space after the line below both.
                        let top = fragment.chips.count == 1 ? frame.minY + last.typographicBounds.maxY + down.fromLine + FilledText.above : frame.maxY - above + down.fromRoom + FilledText.above
                        let text = NSPoint(x: origin.x + padding + indent, y: top + origin.y)
                        chip.putFilled(filled.frame(text, width: width), text: text, width: width)
                    } else {
                        chip.putBelow(NSRect(x: origin.x + padding, y: frame.maxY - above + down.fromRoom + origin.y + HeldChip.gap / 2, width: lineWidth, height: fragment.chips[own].height - HeldChip.gap))
                    }
                    lowest = max(lowest, chip.frame.maxY)
                }
                if !hasMargin, let top = fragment.reasonTop(mark.key) {
                    putReason(mark, at: NSRect(x: origin.x + padding, y: top + down.fromRoom + origin.y, width: lineWidth, height: chip.reasonHeight(lineWidth)), &lowest)
                }
            }
            // The name goes in the line only when it can't stand above it, and
            // that is decided once: nothing may move later for a name.
            if !chip.isPlaced {
                chip.isPlaced = true
                if chip.isNewest, !chip.isBelow, nameFrame(chip) == nil {
                    chip.hasNameInLine = true
                    chip.isHidden = true
                    staleRooms.append(mark.old)
                    continue
                }
            }
            chip.isHidden = false
            oldFrames[mark.key] = frames
            if chip.filled != nil { continue }
            frames.append(chip.frame)
            // Where the AI is writing right now its caret and name say so. The
            // bar is for what it has written.
            if chip.isBelow || !atCaret.contains(mark.key) { addBar(frames, HeldAgent.token(mark.agent)) }
            if !mark.why.isEmpty { beside.append(.init(key: mark.key, agent: mark.agent, why: mark.why, y: chip.frame.midY)) }
        }
        let savedColor = view.heldPage?.savedAgent.map(HeldAgent.token) ?? .accent
        for range in saved where isShown(range) { addBar(segments(range).map(\.frame), savedColor) }
        for (key, reason) in reasons where hasMargin || marks.first(where: { $0.key == key })?.why.isEmpty != false || chips[key]?.isHidden != false {
            reason.removeFromSuperview()
            reasons[key] = nil
        }
        margin?.show(beside, from: .page)
        // A gap whose mark is gone is forgotten.
        if !roomFor.isEmpty { let keys = Set(marks.map(\.key)); if roomFor.keys.contains(where: { !keys.contains($0) }) { roomFor = roomFor.filter { keys.contains($0.key) } } }
        while bars.count > barFrames.count { bars.removeLast().removeFromSuperview() }
        while bars.count < barFrames.count {
            let bar = HeldBar()
            bars.append(bar)
            view.addSubview(bar)
        }
        for (bar, place) in zip(bars, barFrames) {
            if bar.frame != place.frame { bar.frame = place.frame }
            bar.color = place.color
        }
        placeFlags()
        // AppKit doesn't count the room below the last paragraph.
        bottom = lowest
        let height = bottom > 0 ? bottom + view.textContainerInset.height : 0
        if view.heightForChips != height { view.heightForChips = height }
    }

    private func putReason(_ mark: HeldMark, at frame: NSRect, _ lowest: inout CGFloat) {
        let reason = reasons[mark.key].flatMap { $0.why == mark.why ? $0 : nil } ?? HeldReason(agent: mark.agent, why: mark.why)
        if reasons[mark.key] !== reason {
            reasons[mark.key]?.removeFromSuperview()
            view.addSubview(reason)
            reasons[mark.key] = reason
        }
        if reason.frame != frame {
            reason.frame = frame
            reason.needsDisplay = true
        }
        lowest = max(lowest, frame.maxY)
    }

    // MARK: Names

    private func placeFlags() {
        defer { placeCard() }
        for (key, chip) in chips {
            chip.isPointed = key == pointed
            let isOpen = key == chosen || key == pointed && chip.filled == nil
            // Words may have come above it since, and it covers none.
            let name = !chip.isHidden && chip.isNewest && !chip.isBelow && !chip.hasNameInLine ? nameFrame(chip) : nil
            guard !chip.isHidden, isOpen || name != nil else {
                chip.flag?.isOpen = false
                chip.flag?.isHidden = true
                continue
            }
            let flag = chip.flag ?? HeldFlag(chip.mark.agent, isPlain: chip.filled != nil)
            if chip.flag == nil {
                flag.decide = decide(key)
                chip.flag = flag
            }
            // Above the chips and tables that came since.
            if flag.superview == nil || isOpen && !flag.isOpen && !isOnTop(flag) { view.addSubview(flag) }
            flag.isOpen = isOpen
            flag.isHidden = false
            var frame = name ?? flagFrame(chip, open: isOpen)
            if isOpen, let name {
                // It opens where it stands.
                let size = chip.flagSize(open: true)
                frame = NSRect(x: max(2, min(name.minX, view.bounds.width - size.width - 8)), y: name.minY, width: size.width, height: size.height)
                if frame.minY < view.visibleRect.minY { frame = flagFrame(chip, open: true) }
            }
            if flag.frame != frame {
                flag.frame = frame
                flag.needsDisplay = true
            }
        }
    }

    /// What a filled in sentence is from, below it, or above it where the page
    /// ends. Over the page's words, and gone with the pointer.
    private func placeCard() {
        let key = pointed.flatMap { chips[$0]?.filled != nil ? $0 : nil } ?? chosen
        guard let key, let chip = chips[key], let filled = chip.filled, !chip.isHidden, case let sources = filled.sources(of: key == pointed ? pointedSentence : nil), !sources.isEmpty else {
            card?.removeFromSuperview()
            card = nil
            return
        }
        let card = card.flatMap { $0.sources == sources ? $0 : nil } ?? FilledCard(sources)
        let left = chip.frame.minX + filled.start.x + 20, width = min(520, view.bounds.width - left - 12)
        let height = card.height(width), seen = view.visibleRect, bottom = seen.maxY - (view.enclosingScrollView?.contentInsets.bottom ?? 0)
        var top = chip.frame.maxY + 8
        if top + height > bottom { top = chip.frame.minY - 8 - height }
        // All of it can be read, if it has to lie on the line itself for that.
        top = max(seen.minY + 4, min(top, bottom - 4 - height))
        let frame = NSRect(x: left, y: top, width: width, height: height).insetBy(dx: -FilledCard.shade, dy: -FilledCard.shade)
        if self.card !== card {
            self.card?.removeFromSuperview()
            self.card = card
        }
        if !isOnTop(card, butFor: chip.flag) {
            view.addSubview(card)
            // Undo and Keep stay in sight where the card reaches them.
            if let flag = chip.flag, flag.superview === view { view.addSubview(flag) }
        }
        if card.frame != frame {
            card.frame = frame
            card.needsDisplay = true
        }
    }

    /// Whether nothing of ours lies above it. AppKit's caret is a view of the
    /// page too, and it comes back on top each time one is added: to go above
    /// that would lay the page out without end.
    private func isOnTop(_ part: NSView, butFor other: NSView? = nil) -> Bool {
        guard let at = view.subviews.lastIndex(of: part) else { return false }
        return !view.subviews[(at + 1)...].contains { $0 !== other && ($0 is HeldChip || $0 is HeldFlag || $0 is HeldBar || $0 is HeldReason || $0 is PageLayer) }
    }

    /// Where a closed name stands: free, up and to the right of the AI's
    /// caret, or closer to it where only that covers no words. Nil when both would.
    private func nameFrame(_ chip: HeldChip) -> NSRect? {
        [true, false].lazy.map { self.flagFrame(chip, open: false, isFree: $0) }.first { self.canStand($0, chip) }
    }

    /// On the end of the new words, where the AI's caret is, or free of it.
    private func flagFrame(_ chip: HeldChip, open isOpen: Bool, isFree: Bool = false) -> NSRect {
        let size = chip.flagSize(open: isOpen)
        if let filled = chip.filled {
            // In the outline, or on its edge when the words reach that far.
            let x = max(2, min(chip.frame.maxX, view.bounds.width - 8) - size.width - 5)
            let isFree = chip.frame.minX + filled.end + 12 < x
            return NSRect(x: x, y: isFree ? (chip.frame.maxY - (size.height + 32) / 2).rounded() : chip.frame.minY - size.height + 5, width: size.width, height: size.height)
        }
        let x = max(2, min(chip.frame.minX + chip.end + (isFree ? 30 : 0), view.bounds.width - size.width - 8))
        var y = chip.isBelow ? chip.frame.maxY - size.height : chip.frame.minY + (isFree ? -1 : 4) - size.height
        if isOpen, y < view.visibleRect.minY { y = chip.frame.maxY - 2 }
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// Whether a name there covers no words, but for the tails of letters.
    private func canStand(_ flag: NSRect, _ chip: HeldChip) -> Bool {
        guard flag.minY >= 0, isFree(flag, chip) else { return false }
        let others = chips.values.filter { !$0.isHidden && $0.isPlaced && $0.frame.maxY - 5 > flag.minY && $0.frame.minY < flag.minY }.map(\.frame)
            + view.subviews.compactMap { $0 as? PageLayer }.flatMap(\.subviews).filter { $0 is PageHost && !$0.isHidden && $0.alphaValue > 0 }.map(\.frame)
        return !others.contains { $0.intersects(flag.insetBy(dx: 0, dy: 3)) }
    }

    /// Whether no line of the text is there. What was found holds until those
    /// lines change (`edited`): looking takes a while in a long note, and
    /// this is asked several times for each key.
    private func isFree(_ flag: NSRect, _ chip: HeldChip) -> Bool {
        if let known = chip.looked.first(where: { $0.place == flag }) { return known.isFree }
        guard let layout = view.textLayoutManager else { return false }
        looks += 1
        let origin = view.textContainerOrigin, box = flag.offsetBy(dx: -origin.x, dy: -origin.y)
        var isFree = true, isSure = true, end: (any NSTextLocation)?
        // From the paragraph above the name's own line, at most two.
        let first = layout.textLayoutFragment(for: NSPoint(x: 1, y: max(0, box.minY)))?.rangeInElement.location ?? layout.documentRange.location
        layout.enumerateTextLayoutFragments(from: first, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame
            end = fragment.rangeInElement.endLocation
            isSure = isSure && fragment.state == .layoutAvailable
            guard frame.minY < box.maxY else { return false }
            for line in fragment.textLineFragments where line.characterRange.length > 0 {
                let words = line.typographicBounds.offsetBy(dx: frame.minX, dy: frame.minY)
                // The line the name belongs to is right below it.
                if words.minY < box.minY, words.maxY - 5 > box.minY, words.maxX > box.minX { isFree = false }
            }
            if let held = fragment as? HeldFragment, held.chips.contains(where: { $0.height + $0.reason > 0 }), frame.maxY > box.minY, frame.minY < box.minY { isFree = false }
            return isFree
        }
        if isSure, let end {
            let start = layout.offset(from: layout.documentRange.location, to: first)
            chip.looked = chip.looked.suffix(3) + [.init(place: flag, lines: NSRange(location: start, length: layout.offset(from: first, to: end)), isFree: isFree)]
        }
        return isFree
    }

    /// How often the lines around a name were looked at (for tests).
    private(set) var looks = 0

    /// Letters or how they look changed. Called in the middle of it.
    @objc private func edited(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage else { return }
        let now = storage.editedRange, growth = storage.changeInLength
        for chip in chips.values where !chip.looked.isEmpty {
            chip.looked = chip.looked.compactMap { look in
                var look = look
                if now.location >= NSMaxRange(look.lines) { return look }
                guard NSMaxRange(now) - growth <= look.lines.location else { return nil }
                look.lines.location += growth
                return look
            }
        }
    }

    /// Chips on the page, for VoiceOver.
    var elements: [NSView] { marks.compactMap { chips[$0.key] }.filter { !$0.isHidden } }

    /// Where Vim's block goes on a character that makes room: over the letter
    /// itself, which the chip draws.
    func letterFrame(at index: Int, in gap: NSRect, width: CGFloat) -> NSRect? {
        guard marks.contains(where: { place(of: $0)?.spot == .gap(index) }) else { return nil }
        return NSRect(x: gap.maxX - width, y: gap.minY, width: width, height: gap.height)
    }

    fileprivate static var struck: [NSAttributedString.Key: Any] {
        [.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: ContextTheme.color(.tertiary), .strikethroughColor: ContextTheme.color(.tertiary)]
    }
}

// MARK: - The paragraph on screen

extension EditorHeld: @preconcurrency NSTextContentStorageDelegate, @preconcurrency NSTextLayoutManagerDelegate {
    func textContentStorage(_ content: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        guard let storage = content.textStorage, NSMaxRange(range) <= storage.length else { return nil }
        var copy: NSMutableAttributedString?
        func paragraph() -> NSMutableAttributedString {
            let text = copy ?? NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
            copy = text
            return text
        }
        func local(_ other: NSRange) -> NSRange? {
            let part = NSIntersectionRange(other, range)
            return part.length > 0 ? NSRange(location: part.location - range.location, length: part.length) : nil
        }
        for range in saved {
            if let there = find(range).flatMap(local) { paragraph().addAttribute(.backgroundColor, value: ContextTheme.color(.good).withAlphaComponent(0.16), range: there) }
        }
        for mark in marks(near: range) {
            guard let place = place(of: mark), let chip = chips[mark.key] else { continue }
            if let there = local(place.old) {
                paragraph().removeAttribute(.link, range: there)
                paragraph().addAttributes(Self.struck, range: there)
            }
            guard case .gap(let index) = place.spot, let there = local(NSRange(location: index, length: 1)) else { continue }
            let text = paragraph()
            var attributes = text.attributes(at: there.location, effectiveRange: nil)
            chip.font = storage.attribute(.font, at: max(0, index - 1), effectiveRange: nil) as? NSFont ?? ContextTheme.bodyFont
            let letter = storage.attributedSubstring(from: NSRange(location: index, length: 1)).size().width
            let room = NSTextAttachment()
            room.image = NSImage(size: NSSize(width: 1, height: 1))
            room.bounds = NSRect(x: 0, y: 0, width: chip.width + letter, height: 1)
            roomFor[mark.key] = chip.width
            attributes[.attachment] = room
            attributes[.link] = nil
            text.replaceCharacters(in: there, with: NSAttributedString(string: "\u{FFFC}", attributes: attributes))
        }
        return copy.map { NSTextParagraph(attributedString: $0) }
    }

    func textLayoutManager(_ layout: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation, in element: NSTextElement) -> NSTextLayoutFragment {
        guard let range = element.elementRange else { return NSTextLayoutFragment(textElement: element, range: nil) }
        let start = layout.offset(from: layout.documentRange.location, to: range.location)
        let paragraph = NSRange(location: start, length: layout.offset(from: range.location, to: range.endLocation))
        let tail = tail(of: paragraph) { lineEnd(of: (element as? NSTextParagraph)?.attributedString ?? NSAttributedString()) }
        guard !tail.isEmpty else { return NSTextLayoutFragment(textElement: element, range: range) }
        let fragment = HeldFragment(textElement: element, range: range)
        fragment.chips = tail
        return fragment
    }
}

/// A paragraph with chips behind it or below, and room for those below.
private final class HeldFragment: TableFragment {
    struct Chip {
        var key: HeldKey
        var isBeside: Bool
        /// Of the room it needs below.
        var height: CGFloat
        /// And of the room for the AI's reason, below that.
        var reason: CGFloat = 0
    }

    var chips: [Chip] = []

    override var bottomMargin: CGFloat { super.bottomMargin + chips.reduce(0) { $0 + $1.height + $1.reason } }

    /// In the page, without its inset. Nil when there is no room for one.
    func reasonTop(_ key: HeldKey) -> CGFloat? {
        guard let own = chips.firstIndex(where: { $0.key == key }), chips[own].reason > 0 else { return nil }
        return layoutFragmentFrame.maxY - chips[own...].reduce(0) { $0 + $1.height + $1.reason } + chips[own].height
    }
}

extension TextEdit {
    /// Whether it changes any of these words. Text put in right beside them
    /// doesn't, as `TextMerge` has it.
    func touches(_ range: NSRange) -> Bool {
        let end = NSMaxRange(range)
        return changes.contains { change in
            if range.length == 0 { return change.at <= range.location && range.location <= change.end && (change.old.isEmpty ? change.at == range.location : true) }
            if change.old.isEmpty { return range.location < change.at && change.at < end }
            return change.at < end && range.location < change.end
        }
    }
}
