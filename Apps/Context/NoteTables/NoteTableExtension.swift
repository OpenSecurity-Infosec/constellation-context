import AppKit
import ContextDomain
import SwiftUI

/// Shows a note as it was meant (board 3): the front matter as one quiet line
/// under the title, a table of notes where the note names one, and below the
/// text the notes that link here.
///
/// The text stays what the file says. Lines that are shown as something else
/// are made small and clear with display attributes, and come back as text
/// when the caret goes into them. What is drawn over the page is made room for
/// in the same way, so nothing of it can be saved, copied, or read by an AI.
@MainActor
final class NoteTableExtension: EditorExtension {
    private let lookUp: (OpenNotes) -> NoteTableSource?
    private weak var textView: ContextTextView?
    private var layer: PageLayer?

    private(set) var parts = PageParts()
    /// What is shown as text, because the caret is in it.
    struct Open: Equatable {
        var header = false
        var title = false
        var tables: Set<Int> = []
        /// See `tail`.
        var hasTail = false
    }
    private(set) var now = Open()
    /// ⌫ right behind the last table opens it, though the caret is at its end.
    private var opensLast = false

    let properties = PageHost()
    let linked = PageHost()
    private(set) var tables: [(host: PageHost, model: NoteTableModel)] = []
    private(set) var links: [String] = []

    /// The note's place in the vault, and where its rows come from. Nil until
    /// the index is there, and for notes of other vaults: then the lines that
    /// name a table stay text.
    private var source: NoteTableSource?
    private var path: String?
    private var note: LibraryItemID?
    private var propertyHeight: CGFloat = 0
    private var tableHeights: [CGFloat] = []
    private var drawn: (scale: CGFloat, width: CGFloat, theme: ColorTheme, hasMargin: Bool)?
    /// Beside the rows an AI would change.
    private var bars: [HeldBar] = []
    private var willSync = false
    private var linking: Task<Void, Never>?
    private let undo: UndoManager = {
        let manager = UndoManager()
        manager.groupsByEvent = false
        return manager
    }()
    private let pointer = PointerWatch()
    private var watch = WatchBox(), scrolled = WatchBox()
    private var lastKey: TimeInterval = 0
    private(set) var isWriting = false

    /// How a part was styled last, to know which of them have to be again.
    private struct Dress: Equatable {
        var isOpen = false
        var height: CGFloat = 0
        /// The line above has the room for this table.
        var isBelowTail = false
    }

    private enum Piece: Hashable { case header, title, untitled, blank, table(Int), tail }
    private var dressed: [Piece: Dress] = [:]
    /// The pills at the foot of the page would lie over what links here.
    private var isUnderPills = false
    private var length = 0
    private var needsWhole = false
    private var hasAttribution = false
    /// How often the note was read, and all of it styled, for this (for tests).
    private(set) var reads = 0, wholeStyles = 0

    init(_ lookUp: @escaping (OpenNotes) -> NoteTableSource? = { NoteTableSource.of($0) }) { self.lookUp = lookUp }

    // MARK: - What the page tells it

    func install(textView: ContextTextView, scroll: NSScrollView) {
        self.textView = textView
        let layer = PageLayer(over: textView)
        self.layer = layer
        for host in [properties, linked] {
            host.isHidden = true
            layer.addSubview(host)
        }
        pointer.moved = { [weak self] in self?.write(false) }
        textView.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: pointer))
        scroll.contentView.postsBoundsChangedNotifications = true
        scrolled.token = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.makeWay() }
        }
        watch.token = NotificationCenter.default.addObserver(forName: AppIndex.changed, object: nil, queue: .main) { [weak self] note in
            let index = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { self?.indexChanged(index) }
        }
    }

    /// Not in code, and not in the clipboard's entries: those are shown as they are.
    private var isOn: Bool { textView.map { $0.stylesAsMarkdown && $0.titlesFirstLine } ?? false }

    func styling(storage: NSTextStorage, lines: NSRange?) {
        guard let view = textView else { return }
        let before = parts, text = storage.mutableString
        if lines == nil {
            dressed = [:]
            forgetOtherNote(view)
        }
        if lines == nil || lines?.location == 0 || parts.header.map({ (lines?.location ?? 0) < NSMaxRange($0) }) == true {
            hasAttribution = view.hidesMadeHeader && (view.collapsedHeader > 0 || NoteOrigin.hiddenLength(in: text) > 0)
        }
        if !isOn { parts = PageParts() } else if let lines, let next = before.followed(text, lines, lengthBefore: length) { parts = next } else {
            parts = read(text, view, after: before)
        }
        // MadePage owns this header and its title. Keep tables and backlinks,
        // but never offer a second row of links into inaccessible YAML.
        if hasAttribution {
            parts.properties = []
            properties.isHidden = true
        }
        length = storage.length
        if parts.tables.count != before.tables.count { dressed = dressed.filter { if case .table = $0.key { false } else { true } } }
        let hadTail = now.hasTail
        now = whatIsOpen(view.selectedRange())
        dress(storage, in: lines)
        // At once, or the table would move for a moment.
        if hadTail != now.hasTail { dress(storage, in: nil) }
        // Only the lines of the edit were set plain. Others may have been part
        // of the front matter a moment ago.
        if lines != nil {
            if !parts.hasShape(of: before) { restyleSoon(whole: true) } else if !stale.isEmpty { restyleSoon() }
        } else if parts.header != nil, let title = parts.title, !parts.tables.isEmpty,
                  let layout = view.textLayoutManager, view.window != nil {
            // A full restyle briefly gave the collapsed lines ordinary heights.
            // When scrolled, TextKit can then place the body as if the title
            // itself were collapsed. Lay out the join in document order before
            // measuring the table. Never walk the rest of a long note here.
            let start = layout.documentRange.location
            let body = NSMaxRange(parts.blankAfterTitle ?? title)
            if body < length, let end = layout.location(start, offsetBy: body + 1),
               let prefix = NSTextRange(location: start, end: end) {
                layout.invalidateLayout(for: layout.documentRange)
                layout.ensureLayout(for: prefix)
            }
        }
        syncSoon()
    }

    private func read(_ text: NSString, _ view: ContextTextView, after before: PageParts) -> PageParts {
        reads += 1
        // An empty line above the title that was there when the note was
        // opened is not shown. One made since is.
        let hidesBlank = view.stepCount == 0 || before.header == nil || before.hidesBlank
        var blank: Int?
        if let title = before.title, title.location < text.length {
            let line = text.lineRange(for: NSRange(location: title.location, length: 0)), caret = view.selectedRange()
            if line.location == title.location, PageParts.isBlank(text, line), caret.length == 0, NSLocationInRange(caret.location, line) { blank = title.location }
        }
        return PageParts(text, hidesBlank: hidesBlank, titleAt: blank)
    }

    /// ⌘Z takes back what was done on this page, and that ends with the note:
    /// a cell changed from another note must not change behind the person's back.
    private func forgetOtherNote(_ view: ContextTextView) {
        let next = view.heldPage?.openEditor.note
        // A note that only goes by another name now has its steps still.
        if next != note, view.stepCount == 0 { view.undoElsewhere?.removeAllActions(withTarget: self) }
        note = next
    }

    func textChanged(edit: TextEdit) {
        if ProcessInfo.processInfo.systemUptime - lastKey < 1 { write(true) }
    }

    func selectionChanged(_ range: NSRange) {
        guard let view = textView, let length = view.textStorage?.length else { return }
        if range.location != length || range.length > 0 { opensLast = false }
        guard isOn, !parts.isEmpty else { return }
        setTyping()
        if parts.isTitleBlank, let title = parts.title, !(range.length == 0 && NSLocationInRange(range.location, title)) { restyleSoon(whole: true) }
        if whatIsOpen(range) != now { restyleSoon() }
    }

    func keyDown(_ event: NSEvent) -> Bool {
        lastKey = event.timestamp
        guard isOn, let view = textView, let length = view.textStorage?.length else { return false }
        let caret = view.selectedRange()
        guard caret.length == 0 else { return false }
        if event.keyCode == 51 {
            // ⌫ would take the line break that ends the front matter, out of
            // sight. The first press shows it instead.
            if view.collapsedHeader == 0, let header = parts.header, !now.header, caret.location == NSMaxRange(header), header.length > 1 {
                view.setSelectedRange(NSRange(location: NSMaxRange(header) - 1, length: 0))
                return true
            }
            if isLastTable(at: caret.location, length), !opensLast {
                opensLast = true
                restyleSoon()
                return true
            }
            return false
        }
        // Behind the last table is the line below it, though the note has none
        // yet: what is typed there must not become part of the table's line.
        if isLastTable(at: caret.location, length), !opensLast, event.modifierFlags.intersection([.command, .control]).isEmpty,
           let letter = event.characters?.unicodeScalars.first, letter.value >= 0x20, letter.value != 0x7F, !(0xF700...0xF8FF).contains(letter.value) {
            view.insertText("\n", replacementRange: view.selectedRange())
        }
        return false
    }

    /// The note ends with a table's line, and the caret is at that end.
    private func isLastTable(at caret: Int, _ length: Int) -> Bool {
        isShowingTables && caret == length && parts.tables.last.map { NSMaxRange($0.lines) == length } == true && !endsWithBreak
    }

    private var endsWithBreak: Bool {
        guard let text = textView?.textStorage?.mutableString, text.length > 0 else { return true }
        return text.character(at: text.length - 1) == 0x0A
    }

    // MARK: - What is open

    private var isShowingTables: Bool { source != nil && path != nil }

    private func whatIsOpen(_ range: NSRange) -> Open {
        guard let view = textView, let length = view.textStorage?.length else { return Open() }
        func holds(_ lines: NSRange) -> Bool {
            guard range.location >= lines.location else { return false }
            let end = NSMaxRange(range), last = NSMaxRange(lines)
            // The end of the text belongs to the last line only without a break after it.
            return end < last || end == last && last == length && !endsWithBreak
        }
        // What an AI would change there has to be seen.
        let marks = (view.held?.marks ?? []).map(\.old)
        func isHeld(_ lines: NSRange) -> Bool {
            marks.contains { old in
                if old.length > 0 { return NSIntersectionRange(old, lines).length > 0 }
                return NSLocationInRange(old.location, lines) || old.location == length && NSMaxRange(lines) == length && !endsWithBreak
            }
        }
        var open = Open(title: parts.title.map { holds($0) || isHeld($0) } ?? false)
        if let header = parts.header {
            // Also when all is selected: the next letter takes the front matter
            // with it, and `private: true` may be in there.
            open.header = holds(header) || isHeld(header) || range.length > 0 && range.location < NSMaxRange(header)
        }
        if isShowingTables {
            let isBehind = range.length == 0 && isLastTable(at: range.location, length) && !opensLast
            for (index, table) in parts.tables.enumerated() {
                // Reveal the source before a Vim selection can replace it.
                let crosses = view.vim != nil && NSIntersectionRange(range, table.lines).length > 0
                guard crosses || isHeld(table.lines) || holds(table.lines) && !(isBehind && index == parts.tables.count - 1) else { continue }
                open.tables.insert(index)
            }
            // What an AI would add below the line above needs that place.
            if let tail { open.hasTail = !marks.contains { $0.location < NSMaxRange(tail) && NSMaxRange($0) >= tail.location } }
        }
        return open
    }

    /// The line above a table that ends the note, with the empty line behind
    /// it. The room for that table is below this line. TextKit gives the empty
    /// line the look of the one before it, and with the room above that, the
    /// caret would stand far below the table.
    private var tail: NSRange? {
        guard isShowingTables, let text = textView?.textStorage?.mutableString, let table = parts.tables.last?.lines, table.location > 0, NSMaxRange(table) == text.length, endsWithBreak else { return nil }
        return text.lineRange(for: NSRange(location: table.location - 1, length: 0))
    }

    // MARK: - How the lines look

    private var scale: CGFloat { ContextSettings.shared.fontSize / CanvasTypography.referenceSize }
    private var metrics: NoteTableMetrics { NoteTableMetrics(scale: scale, width: width, hasReasons: !hasMargin && tables.contains { $0.model.held.values.contains { !$0.why.isEmpty } }) }
    private var margin: MarginNotes? { textView.flatMap(MarginNotes.of) }
    private var hasMargin: Bool { margin?.room != nil }
    private var width: CGFloat {
        guard let view = textView else { return 0 }
        return max(120, view.textContainer?.size.width ?? view.bounds.width - 2 * view.textContainerOrigin.x)
    }

    /// A line nobody sees and that takes no room, or `height` of it.
    private func hidden(height: CGFloat = 0.01, before: CGFloat = 0, after: CGFloat = 0) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        style.lineBreakMode = .byClipping
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        return [.font: NSFont.systemFont(ofSize: 0.5), .foregroundColor: NSColor.clear, .paragraphStyle: style, .collapsedSource: true]
    }

    /// The same line as text, for changing it.
    private func opened(before: CGFloat = 0, after: CGFloat = 0) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4 * scale
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        return [
            .font: NSFont.monospacedSystemFont(ofSize: 14 * scale, weight: .regular), .foregroundColor: ContextTheme.color(.secondary), .paragraphStyle: style,
        ]
    }

    /// While the front matter is there as text, it isn't said again below the title.
    private var shownHeight: CGFloat { now.header ? 0 : propertyHeight }
    /// The note is front matter so far, and what comes next is its title.
    private var isTitleDue: Bool { parts.header.map { NSMaxRange($0) == length } ?? false }

    private var pieces: [(piece: Piece, range: NSRange)] {
        var all: [(Piece, NSRange)] = []
        if let view = textView, view.collapsedHeader == 0 {
            if let header = parts.header { all.append((.header, header)) }
            // Revealing the attribution for Vim or a proposal changes only
            // the header. The body keeps its title and empty-line styling.
            if !hasAttribution {
                if let title = parts.title { all.append((.title, title)) }
                if let words = parts.untitled { all.append((.untitled, words)) }
                if let blank = parts.blankAfterTitle { all.append((.blank, blank)) }
            }
        }
        if isShowingTables { all += parts.tables.enumerated().map { (.table($0.offset), $0.element.lines) } }
        // After the others: it only adds to how they look.
        if now.hasTail, let tail { all.append((.tail, tail)) }
        return all
    }

    private func wanted(_ piece: Piece) -> Dress {
        switch piece {
        case .header: Dress(isOpen: now.header, height: parts.title == nil && !isTitleDue ? shownHeight : 0)
        case .title: Dress(isOpen: now.title, height: shownHeight)
        case .untitled: Dress()
        case .blank: Dress(height: shownHeight)
        case .table(let index): Dress(isOpen: now.tables.contains(index), height: height(ofTable: index), isBelowTail: now.hasTail && index == parts.tables.count - 1)
        case .tail: Dress(height: height(ofTable: parts.tables.count - 1))
        }
    }

    private func height(ofTable index: Int) -> CGFloat { tableHeights.indices.contains(index) ? tableHeights[index] : 0 }

    /// The parts that don't look as they should by now.
    private var stale: [(piece: Piece, range: NSRange)] { pieces.filter { dressed[$0.piece] != wanted($0.piece) } }

    /// Those in `lines`, which were just set plain; without lines the stale
    /// ones. Never the rest of the note, however long it is.
    private func dress(_ storage: NSTextStorage, in lines: NSRange?) {
        var some = lines.map { lines in pieces.filter { NSIntersectionRange($0.range, lines).length > 0 } } ?? stale
        // Its line may be one of these, and has just lost what was added.
        if now.hasTail, let last = pieces.last, !some.contains(where: { $0.piece == .tail }), some.contains(where: { NSIntersectionRange($0.range, last.range).length > 0 }) { some.append(last) }
        let losesTail = !now.hasTail && dressed[.tail] != nil
        guard !some.isEmpty || losesTail else { return }
        storage.beginEditing()
        defer { storage.endEditing() }
        if losesTail {
            dressed[.tail] = nil
            storage.enumerateAttribute(.tableRoom, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                if value != nil { style(tail: range, room: 0, storage) }
            }
        }
        for (piece, range) in some where NSMaxRange(range) <= storage.length {
            let look = wanted(piece)
            switch piece {
            case .header: style(header: range, look, storage)
            case .title: style(title: range, look, storage)
            case .untitled:
                // The page may have taken it for the title.
                if let header = parts.header, CanvasTypography.titleRange(in: storage.mutableString, afterProperties: NSMaxRange(header)) == range {
                    storage.removeAttribute(.tableRoom, range: range)
                    storage.addAttributes([.font: type.bodyFont, .paragraphStyle: type.bodyParagraph], range: range)
                    MarkdownStyling.apply(to: storage, lines: range, look: type)
                }
            case .blank: style(blank: range, look, storage)
            case .table: style(table: range, look, storage)
            case .tail: style(tail: range, room: gapAbove + look.height + gapBelow, storage)
            }
            dressed[piece] = look
        }
    }

    /// The type of the page's words.
    private var type: PageLook { textView?.look ?? .plain }

    private func style(header: NSRange, _ look: Dress, _ storage: NSTextStorage) {
        storage.setAttributes(look.isOpen ? opened() : hidden(), range: header)
        // The last line, before the title or where the title will be.
        let last = storage.mutableString.lineRange(for: NSRange(location: NSMaxRange(header) - 1, length: 0))
        if look.isOpen { storage.setAttributes(opened(after: 18 * scale), range: last) } else if look.height > 0 {
            storage.setAttributes(hidden(height: look.height + 12 * scale), range: last)
        }
    }

    /// The text below the title starts 20 below the properties, as the board
    /// has it: a part of that is an empty line where there is one, and the rest
    /// is always there. So the line stays where it is when it gets words.
    private static let blankLine: CGFloat = 14, spaceBelowProperties: CGFloat = 6

    private func style(title: NSRange, _ look: Dress, _ storage: NSTextStorage) {
        let paragraph = type.titleParagraph.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        // The first line of a page has no space above it, and the title is
        // where it would be without the front matter.
        paragraph.paragraphSpacing += paragraph.paragraphSpacingBefore
        (paragraph.paragraphSpacingBefore, paragraph.lineSpacing) = (0, 0)
        // The line of properties stands in the space below the title. A page of
        // finished writing has enough of it.
        if look.height > 0 { paragraph.paragraphSpacing += look.height - 21 * scale + (type.isWriting ? 0 : Self.spaceBelowProperties * scale) }
        // Leave emphasis and paired marks to MarkdownStyling and QuietMarks.
        // Replacing the paragraph also removes its table reservation. The
        // tail pass below will add it back if this line precedes a table.
        storage.removeAttribute(.tableRoom, range: title)
        storage.addAttribute(.paragraphStyle, value: paragraph, range: title)
        // A title that was just erased stays title-sized until the caret leaves.
        if parts.isTitleBlank { storage.addAttribute(.font, value: ContextTheme.titleFont, range: title) }
    }

    private func style(blank: NSRange, _ look: Dress, _ storage: NSTextStorage) {
        storage.removeAttribute(.tableRoom, range: blank)
        guard look.height > 0 else {
            return storage.addAttributes([.paragraphStyle: type.bodyParagraph, .font: type.bodyFont], range: blank)
        }
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = Self.blankLine * scale
        style.maximumLineHeight = Self.blankLine * scale
        storage.addAttributes([.paragraphStyle: style, .font: NSFont.systemFont(ofSize: 11 * scale)], range: blank)
    }

    private func style(tail: NSRange, room: CGFloat, _ storage: NSTextStorage) {
        guard tail.length > 0 else { return }
        let paragraph = (storage.attribute(.paragraphStyle, at: tail.location, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        paragraph.paragraphSpacing += room - (storage.attribute(.tableRoom, at: tail.location, effectiveRange: nil) as? CGFloat ?? 0)
        storage.addAttribute(.paragraphStyle, value: paragraph, range: tail)
        if room > 0 { storage.addAttribute(.tableRoom, value: room, range: tail) } else { storage.removeAttribute(.tableRoom, range: tail) }
    }

    /// The table stands above its own line, in the space before it. That space
    /// is there also for the last line of a note, and the caret behind the
    /// table is then below it.
    private func style(table lines: NSRange, _ look: Dress, _ storage: NSTextStorage) {
        let text = storage.mutableString, isOpen = look.isOpen
        let room = look.isBelowTail ? 0 : (lines.location > 0 ? gapAbove : 0) + look.height + gapBelow
        storage.setAttributes(isOpen ? opened() : hidden(), range: lines)
        let first = text.lineRange(for: NSRange(location: lines.location, length: 0)), last = text.lineRange(for: NSRange(location: NSMaxRange(lines) - 1, length: 0))
        let isEnd = NSMaxRange(lines) == text.length && !endsWithBreak
        // The first line of a page has no space before it. The line itself is
        // as high as the table then.
        if lines.location == 0 {
            if isOpen { storage.setAttributes(opened(after: room), range: last) }
            else if isEnd { storage.setAttributes(hidden(height: 28 * scale, after: room), range: last) }
            else { storage.setAttributes(hidden(height: room), range: first) }
            return
        }
        if isOpen {
            storage.setAttributes(opened(before: room), range: first)
        } else if first == last {
            storage.setAttributes(hidden(height: isEnd ? 28 * scale : 0.01, before: room), range: first)
        } else {
            storage.setAttributes(hidden(before: room), range: first)
            if isEnd { storage.setAttributes(hidden(height: 28 * scale), range: last) }
        }
    }

    /// The same with an empty line beside the table and without one: that
    /// changes with a letter typed there, and the table must not move then.
    private var gapAbove: CGFloat { 7 * scale }
    private var gapBelow: CGFloat { 10 * scale }

    /// What is typed behind small and clear letters is not small and clear.
    private func setTyping() {
        guard let view = textView, let length = view.textStorage?.length, length > 0, view.selectedRange() == NSRange(location: length, length: 0) else { return }
        if let header = parts.header, parts.title == nil, NSMaxRange(header) == length, !now.header {
            view.typingAttributes = [.font: ContextTheme.titleFont, .foregroundColor: ContextTheme.ink, .paragraphStyle: view.look.titleParagraph]
        } else if isShowingTables, let last = parts.tables.last, NSMaxRange(last.lines) == length, now.tables.isEmpty {
            view.typingAttributes = [.font: view.look.bodyFont, .foregroundColor: ContextTheme.ink, .paragraphStyle: view.look.bodyParagraph]
        }
    }

    private var willRestyle = false

    /// Not at once: this can be asked for in the middle of an edit. And not
    /// while the mouse is selecting: the lines would move away under it.
    private func restyleSoon(whole: Bool = false) {
        if whole { needsWhole = true }
        guard !willRestyle else { return }
        willRestyle = true
        RunLoop.main.perform(inModes: [textView?.isMouseBusy == true ? .default : .common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.willRestyle = false
                self.restyle()
            }
        }
    }

    private func restyle() {
        guard let view = textView, let storage = view.textStorage, !view.hasMarkedText() else { return }
        if needsWhole {
            needsWhole = false
            wholeStyles += 1
            view.standStill(from: 0) { view.refreshStyling() }
        } else {
            now = whatIsOpen(view.selectedRange())
            guard let first = stale.map(\.range.location).min() else { return }
            view.standStill(from: first) { dress(storage, in: nil) }
            setTyping()
        }
        view.needsLayout = true
    }

    // MARK: - What is drawn over the page

    private func syncSoon() {
        guard !willSync else { return }
        willSync = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.willSync = false
                self.sync()
            }
        }
    }

    private func indexChanged(_ index: ObjectIdentifier?) {
        if let source, let index, ObjectIdentifier(source.index) != index { return }
        if source == nil { return syncSoon() }
        for table in tables { table.model.load() }
        lookForLinks()
    }

    /// Brings what is drawn in line with the note, its place and the look.
    private func sync() {
        guard let view = textView else { return }
        let wasShowing = isShowingTables, oldPath = path
        let editor = view.heldPage?.openEditor
        source = isOn ? editor.flatMap { lookUp($0.notes) } : nil
        path = editor?.note.flatMap { source?.path(of: $0) }
        if path != oldPath {
            links = []
            write(false, animated: false)
            lookForLinks()
        }
        drawn = (scale, width, ContextTheme.current, hasMargin)
        // Their lines are text again.
        if wasShowing, !isShowingTables, !parts.tables.isEmpty { needsWhole = true }

        propertyHeight = showProperties()
        syncTables()
        // Other rows may have what an AI would change.
        view.heldPage?.tablesChanged()
        tableHeights = tables.map { metrics.height($0.model) }
        showLinks()
        now = whatIsOpen(view.selectedRange())
        if needsWhole || !stale.isEmpty { restyle() }
        view.needsLayout = true
    }

    private func showProperties() -> CGFloat {
        guard !parts.properties.isEmpty else {
            properties.isHidden = true
            properties.key = nil
            return 0
        }
        properties.isHidden = now.header
        // Measured again only for other words or another look: this is on each key.
        let key = LineKey(texts: parts.properties.map { [$0.key, $0.text] }, scale: scale, width: width, theme: ContextTheme.current)
        if properties.key as? LineKey == key { return propertyHeight }
        properties.key = key
        return properties.show(PropertyLine(properties: parts.properties, scale: scale, width: width) { [weak self] in self?.goTo($0) }, width: width)
    }

    private struct LineKey: Equatable {
        var texts: [[String]]
        var scale: CGFloat
        var width: CGFloat
        var theme: ColorTheme
    }

    /// The property itself, in the note, with the caret behind its value.
    private func goTo(_ property: ShownProperty) {
        guard let view = textView else { return }
        let place = parts.properties.first { $0.key == property.key }?.place ?? property.place
        guard place <= (view.string as NSString).length else { return }
        view.window?.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: place, length: 0))
        view.scrollRangeToVisible(view.selectedRange())
    }

    private func syncTables() {
        let wanted = isShowingTables ? parts.tables : []
        // Each keeps its rows, and what is being done in it, when another one
        // comes or goes above it. One whose line is changed stays the same too.
        var left = tables
        var kept = wanted.map { table in left.firstIndex { $0.model.source == table.source }.map { left.remove(at: $0) } }
        for index in kept.indices where kept[index] == nil && !left.isEmpty { kept[index] = left.removeFirst() }
        left.forEach { $0.host.removeFromSuperview() }
        tables = zip(kept, wanted).map { $0 ?? newTable($1.source) }
        for (index, table) in wanted.enumerated() {
            tables[index].model.follow(table.source, in: path ?? "", data: source)
            let model = tables[index].model, host = tables[index].host, metrics = metrics
            if host.key as? NoteTableMetrics != metrics {
                host.key = metrics
                host.show(NoteTableView(model: model, metrics: metrics) { [weak self, weak host] cell in
                    guard let self, let host else { return }
                    self.choices(for: cell, in: model).popUp(positioning: nil, at: NSPoint(x: metrics.frame(of: cell, in: model)?.minX ?? 0, y: metrics.frame(of: cell, in: model)?.maxY ?? 0), in: host)
                })
            }
        }
    }

    private func newTable(_ source: PageParts.Source) -> (host: PageHost, model: NoteTableModel) {
        let made = (host: PageHost(), model: NoteTableModel(source))
        // Not in anybody's way until it has a place.
        made.host.isHidden = true
        layer?.addSubview(made.host)
        connect(made.model, made.host)
        return made
    }

    private func connect(_ model: NoteTableModel, _ host: PageHost) {
        model.onChange = { [weak self] in self?.syncSoon() }
        model.decide = { [weak self] key, keep in
            if keep { self?.textView?.heldPage?.keep(key) } else { self?.textView?.heldPage?.undo(key) }
        }
        model.open = { [weak self] path in
            guard let self, let source = self.source else { return }
            source.open(path, self.isInLibrary)
        }
        model.onDone = { [weak self] in
            guard let view = self?.textView else { return }
            view.window?.makeFirstResponder(view)
        }
        model.onStep = { [weak self, weak model] name, again, takeBack in
            let source = model?.source
            self?.remember(name) {
                do { try takeBack() } catch {
                    model?.notice = "That was changed again since, so it was left as it is."
                    return
                }
                guard let again else { return }
                self?.textView?.again = StepAgain { self?.tables.first { $0.model.source == source }.map { again($0.model) } }
            }
        }
    }

    /// The overlay is the panel; everything else is the Library's.
    private var isInLibrary: Bool { textView !== ContextTextView.active }

    /// One ⌘Z of its own, in the order it was done among what was typed.
    private func remember(_ name: String, _ takeBack: @escaping @MainActor () -> Void) {
        guard let view = textView else { return }
        if view.undoElsewhere == nil { view.undoElsewhere = undo }
        guard let manager = view.undoElsewhere else { return }
        manager.beginUndoGrouping()
        manager.registerUndo(withTarget: self) { _ in MainActor.assumeIsolated { takeBack() } }
        manager.setActionName(name)
        manager.endUndoGrouping()
        view.recordElsewhere(name)
    }

    /// The words the column goes by, and one to type another.
    func choices(for cell: NoteTableModel.Cell, in model: NoteTableModel) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let column = model.columns.first(where: { $0.key == cell.column }), let row = model.rows.first(where: { $0.path == cell.path }) else { return menu }
        let now = row.values[column.key]?.first ?? "", isRanked = model.isRanked(column), isSwitch = model.choices(column) == ["true", "false"]
        if !now.isEmpty, model.isGuess(row, column) {
            menu.addItem(ActionMenuItem("Keep “\(model.text(row, column))”") { model.set(now, cell) })
            menu.addItem(.separator())
        }
        for value in model.choices(column) {
            let item = ActionMenuItem(isSwitch ? (value == "true" ? "Yes" : "No") : CellText.shown(value), isOn: value == now) { model.set(value, cell) }
            if isRanked, let rank = CellText.rank(value) { item.image = Self.dot(rank) }
            menu.addItem(item)
        }
        guard !isSwitch else { return menu }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Another Word…") { model.edit(cell) })
        if !now.isEmpty { menu.addItem(ActionMenuItem("Clear") { model.set("", cell) }) }
        return menu
    }

    private static func dot(_ rank: CellText.Rank) -> NSImage {
        NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
            ContextTheme.color(rank.token).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }

    // MARK: Linked from

    private func lookForLinks() {
        linking?.cancel()
        guard let source, let path else { return showLinks() }
        linking = Task { [weak self] in
            let found = await source.linksIn(to: path)
            guard !Task.isCancelled, let self, self.path == path, found != self.links else { return }
            self.links = found
            self.showLinks()
            self.textView?.needsLayout = true
        }
    }

    private var linkedHeight: CGFloat = 0
    /// What an AI would add below the last line.
    private var heldRoom: CGFloat = 0
    private var roomTried: CGFloat = 0

    private func showLinks() {
        guard let view = textView else { return }
        let key = LineKey(texts: [links], scale: scale, width: width, theme: ContextTheme.current)
        if links.isEmpty { linked.isHidden = true } else if linked.key as? LineKey != key {
            linked.key = key
            linkedHeight = linked.show(LinkedFromLine(paths: links, scale: scale, width: width) { [weak self] path in
                guard let self else { return }
                self.source?.open(path, self.isInLibrary)
            }, width: width)
        }
        // Room below the last line, which the page has for this already.
        let hangs = parts.tables.last.map { isShowingTables && $0.lines.location == 0 && NSMaxRange($0.lines) == view.textStorage?.length } == true
        let extra = ZenMetrics.textBottomExtra + (hangs ? (tableHeights.last ?? 0) + 8 * scale : 0) + (links.isEmpty ? 0 : (38 + 12) * scale + linkedHeight + heldRoom)
        if view.stylesAsMarkdown, abs(view.bottomExtra - extra) > 0.5 {
            view.bottomExtra = extra
            view.placePage()
        }
    }

    // MARK: - Where it goes

    func laidOut() {
        guard let view = textView, view.window != nil else { return }
        let look = (scale, width, ContextTheme.current, hasMargin)
        if let drawn, drawn != look || whatIsOpen(view.selectedRange()) != now {
            if drawn != look { syncSoon() } else { restyleSoon() }
        }
        place(view)
        placeAgain(times: 4)
    }

    private var frames: [NSRect] { [properties.frame, linked.frame] + tables.map(\.host.frame) }
    private var willPlace = false

    /// TextKit moves lines it had only guessed at after the page was laid out,
    /// and tells nobody. So the places are looked at again until they are the
    /// same twice.
    private func placeAgain(times: Int) {
        guard !willPlace, times > 0 else { return }
        willPlace = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.willPlace = false
                guard let view = self.textView, view.window != nil else { return }
                let before = self.frames
                self.place(view)
                if self.frames != before {
                    view.overlaysMoved()
                    self.placeAgain(times: times - 1)
                }
            }
        }
    }

    private func place(_ view: ContextTextView) {
        let left = view.textContainerOrigin.x, metrics = metrics
        properties.isHidden = parts.properties.isEmpty || now.header
        if !properties.isHidden, let y = propertyTop(view) { properties.place(NSRect(x: left, y: y, width: width, height: propertyHeight)) }
        guard let text = view.textStorage?.mutableString else { return }
        for (index, table) in tables.enumerated() where parts.tables.indices.contains(index) && tableHeights.indices.contains(index) {
            let lines = parts.tables[index].lines
            guard NSMaxRange(lines) <= text.length, let top = view.top(of: lines.location) else { continue }
            let height = tableHeights[index]
            var y = top - gapBelow - height
            if lines.location == 0 {
                let isEnd = NSMaxRange(lines) == text.length && !endsWithBreak
                y = now.tables.contains(index) || isEnd ? view.rect(forCharacterRange: lines).map { max($0.maxY, top + 28 * scale) + 8 * scale } ?? top : top
            }
            table.host.isHidden = false
            // An AI would take the table away: its line is struck, and it is faint.
            let isGoing = view.held?.marks.contains { $0.old.location <= lines.location && NSMaxRange($0.old) >= NSMaxRange(lines) - 1 && !$0.new.contains(".base") } == true
            table.host.alphaValue = isGoing ? 0.4 : 1
            table.host.place(NSRect(x: left - metrics.inset, y: y, width: width + 2 * metrics.inset, height: height))
        }
        placeHeld(view, left, metrics)
        placeLinks(view, text, left)
        makeRoom(view)
    }

    /// The marks beside the rows an AI would change, and its reasons.
    private func placeHeld(_ view: ContextTextView, _ left: CGFloat, _ metrics: NoteTableMetrics) {
        var places: [(frame: NSRect, color: ThemeToken)] = [], notes: [MarginNotes.Note] = []
        for table in tables where !table.model.held.isEmpty && !table.host.isHidden {
            for row in table.model.shown {
                for (cell, change) in table.model.heldCells(in: row.path) {
                    guard let frame = metrics.frame(of: cell, in: table.model) else { continue }
                    let middle = table.host.frame.minY + frame.midY
                    places.append((NSRect(x: max(2, left - HeldBar.gap), y: (middle - 15 * scale).rounded(), width: 3, height: 30 * scale), HeldAgent.token(change.agent)))
                    if !change.why.isEmpty { notes.append(.init(key: change.key, agent: change.agent, why: change.why, y: middle)) }
                }
            }
        }
        while bars.count > places.count { bars.removeLast().removeFromSuperview() }
        while bars.count < places.count {
            let bar = HeldBar()
            bars.append(bar)
            layer?.addSubview(bar)
        }
        for (bar, place) in zip(bars, places) {
            if bar.frame != place.frame { bar.frame = place.frame }
            bar.color = place.color
        }
        margin?.show(notes, from: .tables)
    }

    /// The page's height is known only after its lines are set, and it isn't
    /// asked again when only their spaces changed.
    private func makeRoom(_ view: ContextTextView) {
        let bottom = max(linked.isHidden ? 0 : linked.frame.maxY, properties.isHidden ? 0 : properties.frame.maxY, tables.map { $0.host.isHidden ? 0 : $0.host.frame.maxY }.max() ?? 0)
        guard bottom > view.bounds.height + 0.5, roomTried != bottom else { return }
        roomTried = bottom
        RunLoop.main.perform(inModes: [.common]) { [weak view] in
            MainActor.assumeIsolated { view?.sizeToFit() }
        }
    }

    private func propertyTop(_ view: ContextTextView) -> CGFloat? {
        guard let title = parts.title else {
            guard let header = parts.header, NSMaxRange(header) > 0 else { return nil }
            // Below the title that will be typed there, where they will be then.
            if isTitleDue { return view.top(of: length).map { $0 + ContextTheme.naturalLine(ContextTheme.titleFont) + 9 * scale } }
            return view.top(of: NSMaxRange(header) - 1)
        }
        guard let box = view.rect(forCharacterRange: NSRange(location: title.location, length: max(1, title.length - 1))) else { return nil }
        return box.maxY + 9 * scale
    }

    private func placeLinks(_ view: ContextTextView, _ text: NSString, _ left: CGFloat) {
        guard !links.isEmpty else { return }
        var end = view.textContainerOrigin.y, isLastTable = false
        // The last line with something on it, or the table that stands there.
        var last = text.length
        while last > 0, [0x20, 0x09, 0x0A, 0x0D].contains(text.character(at: last - 1)) { last -= 1 }
        if let index = parts.tables.indices.last(where: { NSLocationInRange(last - 1, parts.tables[$0].lines) }), tables.indices.contains(index), !now.tables.contains(index) {
            end = tables[index].host.frame.maxY
            isLastTable = NSMaxRange(parts.tables[index].lines) == text.length
        } else if last > 0 {
            guard let box = view.rect(forCharacterRange: NSRange(location: last - 1, length: 1)) else { return linked.isHidden = true }
            end = max(box.maxY, properties.isHidden ? 0 : properties.frame.maxY)
        }
        // Never on the empty lines the person has made at the end.
        let caret = isLastTable ? end + gapBelow + 28 * scale : (view.top(of: text.length) ?? end) + (text.length > last || now.tables.isEmpty ? 28 : 0) * scale
        let held = view.held?.bottom ?? 0, room = max(0, held - end)
        if abs(room - heldRoom) > 0.5 {
            heldRoom = room
            syncSoon()
        }
        linked.isHidden = false
        linked.place(NSRect(x: left, y: max(end + 38 * scale, caret + 2 * scale, held + 20 * scale), width: width, height: linkedHeight))
        makeWay()
    }

    /// What links here is not shown half under the pills. The page can be
    /// scrolled on by as much as they need, and there it is.
    private func makeWay() {
        guard !linked.isHidden, let clip = textView?.enclosingScrollView?.contentView else { return }
        let room = textView?.heldPage?.room ?? 0, bottom = clip.bounds.maxY
        let isUnder = room > 0 && linked.frame.maxY > bottom - room + 0.5 && linked.frame.minY < bottom
        guard isUnder != isUnderPills else { return }
        isUnderPills = isUnder
        linked.alphaValue = isWriting || isUnder ? 0 : 1
    }

    // MARK: - While writing

    /// What the note is and what links to it go out of sight while words are
    /// typed, and come back with the pointer. The words don't move.
    private func write(_ now: Bool, animated: Bool = true) {
        guard isWriting != now else { return }
        isWriting = now
        let values: [(PageHost, CGFloat)] = [(properties, now ? 0 : 1), (linked, now || isUnderPills ? 0 : 1)]
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            for (host, value) in values { host.alphaValue = value }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            for (host, value) in values { host.animator().alphaValue = value }
        }
    }
}

// MARK: - What an AI would change in a row

extension NoteTableExtension: HeldFollower {
    func follow(_ cells: [HeldCell], on page: HeldPage) -> HeldShown {
        let next = tables.map { $0.model.cells(for: cells) }, seen = Set(next.flatMap(\.values))
        // One the page shows only a part of still counts as another note's.
        let partly = Set(cells.filter { $0.hasMore || !seen.contains($0) }.map(\.key)), keys = Set(seen.map(\.key))
        let shown = HeldShown(full: keys.subtracting(partly), partly: keys.intersection(partly))
        var isNew = false
        for (table, held) in zip(tables, next) {
            if table.model.heldPartly != shown.partly { table.model.heldPartly = shown.partly }
            if table.model.held != held {
                table.model.held = held
                isNew = true
            }
        }
        if isNew { syncSoon() }
        return shown
    }

    var paths: Set<String> { Set(tables.flatMap { $0.model.shown.map(\.path) }) }

    func kept(_ keys: Set<HeldKey>, takeBack: @escaping @MainActor (Set<HeldKey>) throws -> Void) {
        var was: [(model: NoteTableModel, cells: [NoteTableModel.Cell: [String]])] = [], mine = Set<HeldKey>()
        for table in tables {
            let model = table.model, changes = model.held.filter { keys.contains($0.value.key) }
            guard !changes.isEmpty else { continue }
            var cells: [NoteTableModel.Cell: [String]] = [:]
            for (cell, change) in changes {
                cells[cell] = model.rows.first { $0.path == cell.path }?.values[cell.column] ?? []
                model.kept(cell, change.new)
            }
            was.append((model, cells))
            mine.formUnion(changes.values.map(\.key))
        }
        guard !was.isEmpty else { return }
        // The words of this page have a step of their own.
        remember("Keep") { [mine] in
            do {
                try takeBack(mine)
                for (model, cells) in was { model.tookBack(cells) }
            } catch {
                was.first?.model.notice = "That was changed again since, so it was left as it is."
            }
        }
    }
}

extension NSAttributedString.Key {
    /// How much of the space below a line is the room for a table.
    fileprivate static let tableRoom = NSAttributedString.Key("ContextTableRoom")
}

extension NSAttributedString.Key {
    /// Set on the actual runs so sharing follows the drawing even while a
    /// change of selection is waiting for the next layout pass.
    static let collapsedSource = NSAttributedString.Key("ContextCollapsedSource")
}

extension PageParts {
    var isEmpty: Bool { header == nil && tables.isEmpty }
}

/// A view of SwiftUI over the text. Keys and clicks that nothing in it takes
/// end here, or the text below would have them.
@MainActor
final class PageHost: NSView {
    private var hosting: NSHostingView<AnyView>?
    /// What the shown view was made for, to know when to make it again.
    var key: Any?

    override var isFlipped: Bool { true }

    func show(_ view: some View) {
        if let hosting { return hosting.rootView = AnyView(view) }
        let hosting = NSHostingView(rootView: AnyView(view))
        hosting.sizingOptions = []
        hosting.frame = bounds
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
        self.hosting = hosting
    }

    /// Gives back the height the view wants at this width.
    func show(_ view: some View, width: CGFloat) -> CGFloat {
        show(view)
        let measured = NSHostingController(rootView: AnyView(view)).sizeThatFits(in: NSSize(width: width, height: 10_000))
        return ceil(measured.height)
    }

    func place(_ frame: NSRect) {
        let frame = NSRect(x: frame.minX.rounded(), y: frame.minY.rounded(), width: frame.width.rounded(), height: frame.height.rounded())
        if self.frame != frame { self.frame = frame }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { alphaValue < 0.1 ? nil : super.hitTest(point) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with event: NSEvent) {}
    override func keyDown(with event: NSEvent) {}
    override func isAccessibilityElement() -> Bool { false }
}

/// Hears that the pointer moved over the page.
private final class PointerWatch: NSResponder {
    var moved: (@MainActor () -> Void)?
    override func mouseMoved(with event: NSEvent) { moved?() }
}

/// Stops listening when the page goes.
private final class WatchBox: @unchecked Sendable {
    var token: NSObjectProtocol?
    deinit { if let token { NotificationCenter.default.removeObserver(token) } }
}
