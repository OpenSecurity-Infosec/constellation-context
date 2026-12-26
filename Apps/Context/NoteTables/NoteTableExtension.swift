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
        var table: Int?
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
    private var propertyHeight: CGFloat = 0
    private var tableHeights: [CGFloat] = []
    private var drawn: (scale: CGFloat, width: CGFloat, theme: ColorTheme)?
    private var willSync = false
    private var linking: Task<Void, Never>?
    private let undo: UndoManager = {
        let manager = UndoManager()
        manager.groupsByEvent = false
        return manager
    }()
    private let pointer = PointerWatch()
    private var watch = WatchBox()
    private var lastKey: TimeInterval = 0
    private(set) var isWriting = false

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
        watch.token = NotificationCenter.default.addObserver(forName: AppIndex.changed, object: nil, queue: .main) { [weak self] note in
            let index = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { self?.indexChanged(index) }
        }
    }

    /// Not in code, and not in the clipboard's entries: those are shown as they are.
    private var isOn: Bool { textView.map { $0.stylesAsMarkdown && $0.titlesFirstLine } ?? false }

    func styling(storage: NSTextStorage, lines: NSRange?) {
        guard let view = textView else { return }
        let before = parts, wasOpen = now
        parts = isOn ? PageParts(storage.mutableString) : PageParts()
        now = whatIsOpen(view.selectedRange())
        apply(to: storage, in: lines)
        // Only the lines of the edit were set plain. Others may have been part
        // of a table a moment ago, or have become one.
        if lines != nil, !parts.hasShape(of: before) || wasOpen != now { restyleSoon() }
        syncSoon()
    }

    func textChanged(edit: TextEdit) {
        if ProcessInfo.processInfo.systemUptime - lastKey < 1 { write(true) }
    }

    func selectionChanged(_ range: NSRange) {
        guard let view = textView, let length = view.textStorage?.length else { return }
        if range.location != length || range.length > 0 { opensLast = false }
        guard isOn, !parts.isEmpty else { return }
        setTyping()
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
            if let header = parts.header, !now.header, caret.location == NSMaxRange(header), header.length > 1 {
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
        var open = Open(title: parts.title.map(holds) ?? false)
        if let header = parts.header {
            // What an AI would change there has to be seen.
            open.header = holds(header) || view.held?.marks.contains { $0.old.location < NSMaxRange(header) } == true
        }
        if isShowingTables, let table = parts.tables.firstIndex(where: { holds($0.lines) }) {
            let isBehind = range.length == 0 && isLastTable(at: range.location, length) && !opensLast
            if !isBehind { open.table = table }
        }
        return open
    }

    // MARK: - How the lines look

    private var scale: CGFloat { ContextSettings.shared.fontSize / CanvasTypography.referenceSize }
    private var metrics: NoteTableMetrics { NoteTableMetrics(scale: scale, width: width) }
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
        return [.font: NSFont.systemFont(ofSize: 0.5), .foregroundColor: NSColor.clear, .paragraphStyle: style]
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

    private func apply(to storage: NSTextStorage, in lines: NSRange?) {
        guard !parts.isEmpty else { return }
        let whole = NSRange(location: 0, length: storage.length)
        func concerns(_ range: NSRange) -> Bool { lines.map { NSIntersectionRange($0, range).length > 0 } ?? true }
        storage.beginEditing()
        defer { storage.endEditing() }
        if let header = parts.header { style(header: header, storage, whole, concerns) }
        guard isShowingTables else { return }
        for (index, table) in parts.tables.enumerated() where concerns(table.lines) && NSMaxRange(table.lines) <= whole.length {
            style(table: index, table.lines, storage)
        }
    }

    private func style(header: NSRange, _ storage: NSTextStorage, _ whole: NSRange, _ concerns: (NSRange) -> Bool) {
        guard NSMaxRange(header) <= whole.length else { return }
        if concerns(header) {
            storage.setAttributes(now.header ? opened() : hidden(), range: header)
            // The last line, before the title or where the title will be.
            let last = storage.mutableString.lineRange(for: NSRange(location: NSMaxRange(header) - 1, length: 0))
            if now.header {
                storage.setAttributes(opened(after: 18 * scale), range: last)
            } else if parts.title == nil, propertyHeight > 0 {
                storage.setAttributes(hidden(height: propertyHeight + 12 * scale), range: last)
            }
        }
        guard let title = parts.title, concerns(title) else { return styleBlank(storage, concerns) }
        let paragraph = ContextTheme.titleParagraph.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        // The line of properties stands in the space below the title. The
        // first of its lines needs 20 more than there is.
        let more = propertyHeight > 0 ? propertyHeight - 21 * scale : 0
        // The first line of a page has no space above it, and the title is
        // where it would be without the front matter.
        paragraph.paragraphSpacing += paragraph.paragraphSpacingBefore
        (paragraph.paragraphSpacingBefore, paragraph.lineSpacing) = (0, 0)
        paragraph.paragraphSpacing += more + (propertyHeight > 0 && parts.blankAfterTitle == nil ? 20 * scale : 0)
        storage.setAttributes([.font: ContextTheme.titleFont, .foregroundColor: ContextTheme.ink, .paragraphStyle: paragraph], range: title)
        let hashes = MarkdownMark.heading(storage.mutableString, title)
        if hashes > 0 {
            let marks = NSRange(location: title.location, length: hashes)
            if now.title {
                storage.addAttribute(.foregroundColor, value: ContextTheme.color(.tertiary), range: marks)
            } else {
                storage.addAttributes([.font: NSFont.systemFont(ofSize: 0.5), .foregroundColor: NSColor.clear], range: marks)
            }
        }
        styleBlank(storage, concerns)
    }

    /// An empty line below the title is 20 high while the properties stand
    /// there, so that the text starts where it would without it.
    private func styleBlank(_ storage: NSTextStorage, _ concerns: (NSRange) -> Bool) {
        guard propertyHeight > 0, let blank = parts.blankAfterTitle, concerns(blank), NSMaxRange(blank) <= storage.length else { return }
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 20 * scale
        style.maximumLineHeight = 20 * scale
        storage.addAttributes([.paragraphStyle: style, .font: NSFont.systemFont(ofSize: 14 * scale)], range: blank)
    }

    /// The table stands above its own line, in the space before it. That space
    /// is there also for the last line of a note, and the caret behind the
    /// table is then below it.
    private func style(table index: Int, _ lines: NSRange, _ storage: NSTextStorage) {
        let text = storage.mutableString
        let height = tableHeights.indices.contains(index) ? tableHeights[index] : 0
        let room = gapAbove(lines, text) + height + gapBelow(lines, text)
        let isOpen = now.table == index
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

    private func gapAbove(_ lines: NSRange, _ text: NSString) -> CGFloat {
        guard lines.location > 0 else { return 0 }
        let before = text.lineRange(for: NSRange(location: lines.location - 1, length: 0))
        return (PageParts.isBlank(text, before) ? 7 : 45) * scale
    }

    private func gapBelow(_ lines: NSRange, _ text: NSString) -> CGFloat {
        guard NSMaxRange(lines) < text.length else { return 8 * scale }
        let next = text.lineRange(for: NSRange(location: NSMaxRange(lines), length: 0))
        return PageParts.isBlank(text, next) ? 6 * scale : 38 * scale
    }

    /// What is typed behind small and clear letters is not small and clear.
    private func setTyping() {
        guard let view = textView, let length = view.textStorage?.length, length > 0, view.selectedRange() == NSRange(location: length, length: 0) else { return }
        if let header = parts.header, parts.title == nil, NSMaxRange(header) == length, !now.header {
            view.typingAttributes = [.font: ContextTheme.titleFont, .foregroundColor: ContextTheme.ink, .paragraphStyle: ContextTheme.titleParagraph]
        } else if isShowingTables, let last = parts.tables.last, NSMaxRange(last.lines) == length, now.table == nil {
            view.typingAttributes = [.font: ContextTheme.bodyFont, .foregroundColor: ContextTheme.ink, .paragraphStyle: ContextTheme.bodyParagraph(prose: true)]
        }
    }

    private var willRestyle = false

    /// Not at once: this can be asked for in the middle of an edit.
    private func restyleSoon() {
        guard !willRestyle else { return }
        willRestyle = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.willRestyle = false
                self.restyle()
            }
        }
    }

    private func restyle() {
        guard let view = textView, !view.hasMarkedText() else { return }
        view.standStill(from: 0) { view.refreshStyling() }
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
        drawn = (scale, width, ContextTheme.current)
        var needsRoom = wasShowing != isShowingTables

        let height = showProperties()
        if abs(height - propertyHeight) > 0.5 { (propertyHeight, needsRoom) = (height, true) }
        syncTables()
        let heights = tables.map { metrics.height($0.model) }
        if heights != tableHeights { (tableHeights, needsRoom) = (heights, true) }
        showLinks()
        if needsRoom { restyle() }
        view.needsLayout = true
    }

    private func showProperties() -> CGFloat {
        guard !parts.properties.isEmpty else {
            properties.isHidden = true
            return 0
        }
        let line = PropertyLine(properties: parts.properties, scale: scale, width: width) { [weak self] in self?.goTo($0) }
        properties.isHidden = false
        return properties.show(line, width: width)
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
        while tables.count > wanted.count { tables.removeLast().host.removeFromSuperview() }
        for (index, table) in wanted.enumerated() {
            if index == tables.count {
                let made = (host: PageHost(), model: NoteTableModel(table.source))
                // Not in anybody's way until it has a place.
                made.host.isHidden = true
                layer?.addSubview(made.host)
                connect(made.model, made.host)
                tables.append(made)
            }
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

    private func connect(_ model: NoteTableModel, _ host: PageHost) {
        model.onChange = { [weak self] in self?.syncSoon() }
        model.open = { [weak self] path in
            guard let self, let source = self.source else { return }
            source.open(path, self.isInLibrary)
        }
        model.onDone = { [weak self] in
            guard let view = self?.textView else { return }
            view.window?.makeFirstResponder(view)
        }
        model.onStep = { [weak self, weak model] name, takeBack in
            self?.remember(name) {
                do { try takeBack() } catch {
                    model?.notice = "That was changed again since, so it was left as it is."
                }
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
        for value in model.choices(column) {
            let item = ActionMenuItem(isSwitch ? (value == "true" ? "Yes" : "No") : CellText.shown(value), isOn: value == now) { model.set(value, cell) }
            if isRanked, let rank = CellText.rank(value) { item.image = Self.dot(rank) }
            menu.addItem(item)
        }
        guard !isSwitch else { return menu }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Another Word…") { model.editing = cell })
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
    private var roomTried: CGFloat = 0

    private func showLinks() {
        guard let view = textView else { return }
        if links.isEmpty { linked.isHidden = true } else {
            linkedHeight = linked.show(LinkedFromLine(paths: links, scale: scale, width: width) { [weak self] path in
                guard let self else { return }
                self.source?.open(path, self.isInLibrary)
            }, width: width)
        }
        // Room below the last line, which the page has for this already.
        let hangs = parts.tables.last.map { isShowingTables && $0.lines.location == 0 && NSMaxRange($0.lines) == view.textStorage?.length } == true
        let extra = ZenMetrics.textBottomExtra + (hangs ? (tableHeights.last ?? 0) + 8 * scale : 0) + (links.isEmpty ? 0 : (38 + 12) * scale + linkedHeight)
        if view.stylesAsMarkdown, abs(view.bottomExtra - extra) > 0.5 {
            view.bottomExtra = extra
            view.placePage()
        }
    }

    // MARK: - Where it goes

    func laidOut() {
        guard let view = textView, view.window != nil else { return }
        if let drawn, drawn != (scale, width, ContextTheme.current) || whatIsOpen(view.selectedRange()) != now {
            if drawn != (scale, width, ContextTheme.current) { syncSoon() } else { restyleSoon() }
        }
        let left = view.textContainerOrigin.x
        if !properties.isHidden, let y = propertyTop(view) { properties.place(NSRect(x: left, y: y, width: width, height: propertyHeight)) }
        guard let text = view.textStorage?.mutableString else { return }
        for (index, table) in tables.enumerated() where parts.tables.indices.contains(index) && tableHeights.indices.contains(index) {
            let lines = parts.tables[index].lines
            guard NSMaxRange(lines) <= text.length, let top = view.top(of: lines.location) else { continue }
            let height = tableHeights[index]
            var y = top - gapBelow(lines, text) - height
            if lines.location == 0 {
                let isEnd = NSMaxRange(lines) == text.length && !endsWithBreak
                y = now.table == index || isEnd ? view.rect(forCharacterRange: lines).map { max($0.maxY, top + 28 * scale) + 8 * scale } ?? top : top
            }
            table.host.isHidden = false
            table.host.place(NSRect(x: left - metrics.inset, y: y, width: width + 2 * metrics.inset, height: height))
        }
        placeLinks(view, text, left)
        makeRoom(view)
    }

    /// The page's height is known only after its lines are set, and it isn't
    /// asked again when only their spaces changed.
    private func makeRoom(_ view: ContextTextView) {
        let bottom = max(linked.isHidden ? 0 : linked.frame.maxY, tables.map { $0.host.isHidden ? 0 : $0.host.frame.maxY }.max() ?? 0)
        guard bottom > view.bounds.height + 0.5, roomTried != bottom else { return }
        roomTried = bottom
        RunLoop.main.perform(inModes: [.common]) { [weak view] in
            MainActor.assumeIsolated { view?.sizeToFit() }
        }
    }

    private func propertyTop(_ view: ContextTextView) -> CGFloat? {
        guard let title = parts.title else {
            guard let header = parts.header, NSMaxRange(header) > 0 else { return nil }
            return view.top(of: NSMaxRange(header) - 1)
        }
        guard let box = view.rect(forCharacterRange: NSRange(location: title.location, length: max(1, title.length - 1))) else { return nil }
        return box.maxY + 9 * scale
    }

    private func placeLinks(_ view: ContextTextView, _ text: NSString, _ left: CGFloat) {
        guard !links.isEmpty else { return }
        var end = view.textContainerOrigin.y
        // The last line with something on it, or the table that stands there.
        var last = text.length
        while last > 0, [0x20, 0x09, 0x0A, 0x0D].contains(text.character(at: last - 1)) { last -= 1 }
        if let index = parts.tables.indices.last(where: { NSLocationInRange(last - 1, parts.tables[$0].lines) }), tables.indices.contains(index), now.table != index {
            end = tables[index].host.frame.maxY
        } else if last > 0 {
            guard let box = view.rect(forCharacterRange: NSRange(location: last - 1, length: 1)) else { return linked.isHidden = true }
            end = max(box.maxY, properties.isHidden ? 0 : properties.frame.maxY)
        }
        // Never on the empty lines the person has made at the end.
        let caret = (view.top(of: text.length) ?? end) + (text.length > last || now.table == nil ? 28 : 0) * scale
        linked.isHidden = false
        linked.place(NSRect(x: left, y: max(end + 38 * scale, caret + 6 * scale), width: width, height: linkedHeight))
    }

    // MARK: - While writing

    /// What the note is and what links to it go out of sight while words are
    /// typed, and come back with the pointer. The words don't move.
    private func write(_ now: Bool, animated: Bool = true) {
        guard isWriting != now else { return }
        isWriting = now
        let value: CGFloat = now ? 0 : 1
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            for host in [properties, linked] { host.alphaValue = value }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            for host in [properties, linked] { host.animator().alphaValue = value }
        }
    }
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

/// `# ` in front of a heading, up to six.
private enum MarkdownMark {
    static func heading(_ text: NSString, _ line: NSRange) -> Int {
        var count = 0
        while count < 7, line.location + count < NSMaxRange(line), text.character(at: line.location + count) == 0x23 { count += 1 }
        guard (1...6).contains(count), line.location + count < NSMaxRange(line), text.character(at: line.location + count) == 0x20 else { return 0 }
        return count + 1
    }
}
