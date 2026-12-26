import AppKit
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
///    the paragraph (`HeldFragment`).
///
/// A page with nothing held has no delegates, and AppKit asks nobody.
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
    private var chosen: HeldKey?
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
        view.textContentStorage?.delegate = self
        view.textLayoutManager?.delegate = self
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
        chips.values.forEach { $0.removeFromSuperview() }
        bars.forEach { $0.removeFromSuperview() }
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
        pageLength = (view.page as NSString).length
        guard old != next || oldSaved != nextSaved else { return dressChips() }
        // Beside words being typed right now nothing may shift, so there the
        // new words go below, and stay there.
        let caret = view.window?.isKeyWindow == true && view.window?.firstResponder === view ? view.selectedRange().location : nil
        let line = caret.flatMap { $0 <= text.length ? text.paragraphRange(for: NSRange(location: $0, length: 0)) : nil }
        marks = next
        saved = nextSaved
        var kept: [HeldKey: HeldChip] = [:]
        for mark in next {
            let chip = chips[mark.key].flatMap { $0.mark.new == mark.new && $0.mark.agent == mark.agent ? $0 : nil } ?? makeChip(mark)
            if chip.superview == nil, let line, let caret, NSIntersectionRange(mark.old, line).length > 0 || NSLocationInRange(mark.old.location, line), caret >= mark.old.location {
                chip.staysBelow = true
            }
            chip.mark = mark
            kept[mark.key] = chip
        }
        for (key, chip) in chips where kept[key] !== chip { chip.removeFromSuperview() }
        chips = kept
        for chip in kept.values where chip.superview == nil { view.addSubview(chip) }
        dressChips()
        let changed = (old.filter { !next.contains($0) } + next.filter { !old.contains($0) }).map(\.old)
            + oldSaved.filter { !nextSaved.contains($0) } + nextSaved.filter { !oldSaved.contains($0) }
        redraw(changed)
    }

    func choose(_ key: HeldKey?) {
        chosen = key
        dressChips()
    }

    private func dressChips() {
        for (key, chip) in chips { chip.isChosen = key == chosen }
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
        marks = marks.compactMap { mark in
            var mark = mark
            guard !edit.touches(mark.whole) else {
                chips.removeValue(forKey: mark.key)?.removeFromSuperview()
                gone.append(NSRange(location: edit.place(of: mark.old.location, lineStart: false), length: 0))
                return nil
            }
            // Typing right behind it goes on without the chip in between.
            if edit.changes.contains(where: { $0.at == NSMaxRange(mark.old) && !$0.new.isEmpty }) { chips[mark.key]?.staysBelow = true }
            let shift = shift(mark.whole)
            mark.whole.location += shift
            mark.old.location += shift
            chips[mark.key]?.mark = mark
            return mark
        }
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
        for shift in ahead == 0 ? [0] : [0, ahead] {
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
            if case .gap = place.spot { return nil }
            var isBeside = false
            if place.spot == .lineEnd {
                isBeside = chip.width <= free ?? (lineWidth - lineEnd())
                free = 0
            }
            return .init(key: mark.key, isBeside: isBeside, height: isBeside ? 0 : chip.height(below: lineWidth) + HeldChip.gap)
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

    // MARK: - Chips and bars

    private func makeChip(_ mark: HeldMark) -> HeldChip {
        let chip = HeldChip(mark)
        chip.decide = { [weak view] keep in
            if keep { view?.heldPage?.keep(mark.key) } else { view?.heldPage?.undo(mark.key) }
        }
        return chip
    }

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
        if abs(width - lineWidth) > 0.5 {
            // Another width: what was beside may have to go below, or back.
            width = lineWidth
            let all = marks.map(\.old)
            RunLoop.main.perform(inModes: [.common]) { [weak self] in MainActor.assumeIsolated { self?.redraw(all) } }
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

        var barFrames: [NSRect] = [], bottom: CGFloat = 0, staleRooms: [NSRange] = []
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
        func addBar(_ rects: [NSRect]) {
            guard let first = rects.first else { return }
            let all = rects.dropFirst().reduce(first) { $0.union($1) }
            barFrames.append(NSRect(x: max(2, origin.x + padding - 14), y: all.minY, width: 3, height: all.height))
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
            } else {
                // The last character's paragraph; behind the last line break
                // there is none.
                let index = place.end == storage.length && place.end > 0 ? place.end - 1 : place.end
                guard let start = location(index), let fragment = layout.textLayoutFragment(for: start) as? HeldFragment,
                      let own = fragment.chips.firstIndex(where: { $0.key == mark.key }), let last = fragment.textLineFragments.last(where: { $0.characterRange.length > 0 }) ?? fragment.textLineFragments.last else {
                    chip.isHidden = true
                    continue
                }
                let frame = fragment.layoutFragmentFrame
                if fragment.chips[own].isBeside {
                    let line = last.typographicBounds
                    chip.putBeside(NSRect(x: frame.minX + line.maxX + origin.x, y: frame.minY + line.minY + origin.y, width: chip.width, height: line.height), baseline: last.glyphOrigin.y, letter: nil)
                } else {
                    let above = fragment.chips[own...].reduce(0) { $0 + $1.height }
                    chip.putBelow(NSRect(x: origin.x + padding, y: frame.maxY - above + origin.y + HeldChip.gap / 2, width: lineWidth, height: fragment.chips[own].height - HeldChip.gap))
                    bottom = max(bottom, chip.frame.maxY)
                }
            }
            chip.isHidden = false
            frames.append(chip.frame)
            addBar(frames)
        }
        for range in saved where isShown(range) { addBar(segments(range).map(\.frame)) }
        // A gap whose mark is gone is forgotten.
        if !roomFor.isEmpty { let keys = Set(marks.map(\.key)); if roomFor.keys.contains(where: { !keys.contains($0) }) { roomFor = roomFor.filter { keys.contains($0.key) } } }
        while bars.count > barFrames.count { bars.removeLast().removeFromSuperview() }
        while bars.count < barFrames.count {
            let bar = HeldBar()
            bars.append(bar)
            view.addSubview(bar)
        }
        for (bar, frame) in zip(bars, barFrames) where bar.frame != frame { bar.frame = frame }
        // AppKit doesn't count the room below the last paragraph.
        let height = bottom > 0 ? bottom + view.textContainerInset.height : 0
        if view.heightForChips != height { view.heightForChips = height }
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
        [.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: NSColor.secondaryLabelColor, .strikethroughColor: NSColor.secondaryLabelColor]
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
            if let there = find(range).flatMap(local) { paragraph().addAttribute(.backgroundColor, value: ContextTheme.accent.withAlphaComponent(0.16), range: there) }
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
private final class HeldFragment: NSTextLayoutFragment {
    struct Chip {
        var key: HeldKey
        var isBeside: Bool
        /// Of the room it needs below.
        var height: CGFloat
    }

    var chips: [Chip] = []

    override var bottomMargin: CGFloat { super.bottomMargin + chips.reduce(0) { $0 + $1.height } }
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

// MARK: - Views

/// The mark in the margin beside a change.
final class HeldBar: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        ContextTheme.accent.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 1.5, yRadius: 1.5).fill()
    }
}

/// The new words of one change, who wrote them, and Undo and Keep in the
/// name's place while the pointer is there or the keys are on it. A click
/// anywhere else goes to the page.
final class HeldChip: NSView {
    static let gap: CGFloat = 6
    private static let pad: CGFloat = 5, inner: CGFloat = 3, tailGap: CGFloat = 7

    var mark: HeldMark
    /// Never beside the old words, however short.
    var staysBelow = false
    var isChosen = false { didSet { if isChosen != oldValue { dress() } } }
    var decide: ((_ keep: Bool) -> Void)?
    var font = ContextTheme.bodyFont { didSet { if font != oldValue { heights = [:] } } }

    private let words: String
    private let undo = NSButton(title: "Undo", target: nil, action: nil)
    private let keep = NSButton(title: "Keep", target: nil, action: nil)
    private var isPointedAt = false { didSet { if isPointedAt != oldValue { dress() } } }
    private var heights: [CGFloat: CGFloat] = [:]
    private var letter: NSAttributedString?
    private var baseline: CGFloat = 0
    private var isBelow = false

    init(_ mark: HeldMark) {
        self.mark = mark
        words = Self.shown(mark.new)
        super.init(frame: .zero)
        for (button, id) in [(undo, "held.undo"), (keep, "held.keep")] {
            button.isBordered = false
            button.refusesFirstResponder = true
            button.target = self
            button.action = #selector(pressed(_:))
            button.attributedTitle = NSAttributedString(string: button.title, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: ContextTheme.accent,
            ])
            button.setAccessibilityIdentifier(id)
            button.isHidden = true
            addSubview(button)
        }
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
        let what: String
        switch (mark.oldText.isEmpty, mark.new.isEmpty) {
        case (true, _): what = "add \(said(mark.new))"
        case (_, true): what = "remove \(said(mark.oldText))"
        default: what = "change \(said(mark.oldText)) to \(said(mark.new))"
        }
        return "\(mark.agent) would \(what)" + (mark.why.isEmpty ? "" : ". \(mark.why)")
    }

    override var isFlipped: Bool { true }

    // MARK: Measures

    private var name: NSAttributedString {
        NSAttributedString(string: CleanText.line(mark.agent, limit: 24), attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
        ])
    }

    private var styledWords: NSAttributedString {
        NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: ContextTheme.ink])
    }

    private lazy var tailWidth = max(name.size().width, undo.attributedTitle.size().width + 10 + keep.attributedTitle.size().width).rounded(.up)
    private var wordsWidth: CGFloat { words.isEmpty ? 0 : styledWords.size().width.rounded(.up) + 2 * Self.inner }

    /// Beside the old words, without the character that makes the room.
    var width: CGFloat { Self.pad + wordsWidth + (words.isEmpty ? 0 : Self.tailGap) + tailWidth + Self.pad }

    func height(below width: CGFloat) -> CGFloat {
        if let known = heights[width] { return known }
        let line = (font.ascender - font.descender).rounded(.up)
        let height = words.isEmpty ? line : styledWords.boundingRect(with: blockSize(width), options: [.usesLineFragmentOrigin]).height.rounded(.up)
        heights[width] = height + 4
        return height + 4
    }

    private func blockSize(_ width: CGFloat) -> NSSize {
        NSSize(width: max(40, width - tailWidth - Self.tailGap - 2 * Self.inner), height: .greatestFiniteMagnitude)
    }

    // MARK: Placing

    func putBeside(_ gap: NSRect, baseline: CGFloat, letter: NSAttributedString?) {
        let ascent = font.ascender.rounded(.up), height = ascent - font.descender.rounded(.down)
        self.letter = letter
        self.baseline = ascent + 1
        isBelow = false
        move(to: NSRect(x: gap.minX, y: gap.minY + baseline - ascent - 1, width: gap.width, height: height + 2))
        putButtons(end: width - Self.pad, baseline: self.baseline)
    }

    func putBelow(_ frame: NSRect) {
        letter = nil
        isBelow = true
        baseline = frame.height - 2 + font.descender.rounded(.down)
        move(to: frame)
        // Right behind the words when they are one short line.
        let width = words.isEmpty ? 0 : min(blockSize(frame.width).width, styledWords.boundingRect(with: blockSize(frame.width), options: [.usesLineFragmentOrigin]).width.rounded(.up)) + 2 * Self.inner + Self.tailGap
        putButtons(end: width + tailWidth, baseline: baseline)
    }

    private func move(to next: NSRect) {
        if frame != next { frame = next }
        needsDisplay = true
    }

    private var tailEnd: CGFloat = 0

    private func putButtons(end: CGFloat, baseline: CGFloat) {
        tailEnd = end
        let keepSize = keep.attributedTitle.size(), undoSize = undo.attributedTitle.size()
        let ascent = NSFont.systemFont(ofSize: 11, weight: .semibold).ascender
        keep.frame = NSRect(x: end - keepSize.width - 4, y: baseline - ascent - 3, width: keepSize.width + 8, height: keepSize.height + 6)
        undo.frame = NSRect(x: keep.frame.minX - undoSize.width - 10, y: keep.frame.minY, width: undoSize.width + 8, height: undoSize.height + 6)
    }

    // MARK: Drawing

    private func dress() {
        let isOpen = isChosen || isPointedAt
        undo.isHidden = !isOpen
        keep.isHidden = !isOpen
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if let letter {
            letter.draw(with: NSRect(x: bounds.width - letter.size().width, y: baseline, width: 0, height: 0), options: [])
        }
        let wash = ContextTheme.accent.withAlphaComponent(isChosen ? 0.32 : 0.16)
        if !words.isEmpty {
            wash.setFill()
            if isBelow {
                let size = blockSize(bounds.width)
                let text = styledWords.boundingRect(with: size, options: [.usesLineFragmentOrigin])
                let box = NSRect(x: 0, y: 0, width: min(size.width, text.width.rounded(.up)) + 2 * Self.inner, height: bounds.height)
                NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3).fill()
                styledWords.draw(with: NSRect(x: Self.inner, y: 2, width: size.width, height: bounds.height), options: [.usesLineFragmentOrigin])
            } else {
                NSBezierPath(roundedRect: NSRect(x: Self.pad, y: 0, width: wordsWidth, height: bounds.height), xRadius: 3, yRadius: 3).fill()
                styledWords.draw(with: NSRect(x: Self.pad + Self.inner, y: baseline, width: 0, height: 0), options: [])
            }
        }
        if undo.isHidden {
            let name = name
            name.draw(with: NSRect(x: tailEnd - tailWidth, y: baseline, width: 0, height: 0), options: [])
        }
    }

    // MARK: Pointer

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === undo || hit === keep ? hit : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isPointedAt = true }
    override func mouseExited(with event: NSEvent) { isPointedAt = false }

    override func resetCursorRects() {
        if !undo.isHidden { addCursorRect(undo.frame.union(keep.frame), cursor: .arrow) }
    }

    @objc private func pressed(_ button: NSButton) { decide?(button === keep) }
}
