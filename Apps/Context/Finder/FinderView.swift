import AppKit
import ContextDomain
import ContextIndex

/// The finder as it is drawn: the field, the list, the preview and one quiet
/// line of keys. AppKit, because a letter may not hold the main thread: only
/// the rows in sight are made, and they are used again.
@MainActor
final class FinderView: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    let model: FinderModel
    private let actions: FinderActions
    /// The controller closes the finder first, then does this.
    var onOpen: (_ item: FinderItem, _ beside: Bool) -> Void = { _, _ in }
    var onAsk: (String) -> Void = { _ in }
    var onNewNote: (String) -> Void = { _ in }
    var onClose: () -> Void = {}
    /// Is the file still where the list says?
    var isThere: (FinderItem) -> Bool = { _ in true }

    let field = NSTextField()
    let table = NSTableView()
    let chip = FinderChip()
    /// "For my AIs": only skills, prompts, voices, packs and rules.
    let aiChip = FinderChip()
    let keys = NSTextField(labelWithString: "")
    let message = NSTextField(wrappingLabelWithString: "")
    let notice = NSTextField(labelWithString: "")
    let previewText = NSTextView(usingTextLayoutManager: false)
    private let glass = NSImageView()
    private let list = NSScrollView()
    private let previewScroll = NSScrollView()
    let kinds = FinderKindPane()
    private var drawn: [FinderRow] = []
    private var filling: Task<Void, Never>?
    private var isMarking = false
    private var themes: WhiteboardThemeWatch?

    static let top: CGFloat = 62
    static let listGap: CGFloat = 12
    static let foot: CGFloat = 46
    /// The list is 430 of a 960 wide panel.
    static func split(of width: CGFloat) -> CGFloat { (width * 430 / 960).rounded() }
    /// The panel as drawn, in a window big enough.
    static let size = NSSize(width: 960, height: 610)

    init(model: FinderModel, actions: FinderActions) {
        self.model = model
        self.actions = actions
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        build()
        model.onChange = { [weak self] in self?.show($0) }
        model.onReady = { [weak self] in self?.open($0, beside: $1) }
        themes = WhiteboardThemeWatch { [weak self] in self?.themeChanged() }
        // The hint for ⌘⌫ depends on where the cursor is.
        NotificationCenter.default.addObserver(self, selector: #selector(cursorMoved), name: NSTextView.didChangeSelectionNotification, object: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    // MARK: - Building

    private func build() {
        setAccessibilityRole(.group)
        setAccessibilityLabel("Find")

        glass.image = KindIcon.search.image(20)
        glass.setAccessibilityElement(false)

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 20)
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        field.setAccessibilityLabel("Find")
        field.setAccessibilityIdentifier("finder.field")

        chip.isBordered = false
        chip.font = .systemFont(ofSize: 13)
        chip.target = self
        chip.action = #selector(widen)
        chip.refusesFirstResponder = true
        chip.setAccessibilityIdentifier("finder.project")

        aiChip.isBordered = false
        aiChip.font = .systemFont(ofSize: 13)
        aiChip.target = self
        aiChip.action = #selector(toggleForMyAIs)
        aiChip.refusesFirstResponder = true
        aiChip.setAccessibilityIdentifier("finder.forMyAIs")

        let column = NSTableColumn(identifier: .init("item"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 4)
        table.refusesFirstResponder = true
        table.allowsEmptySelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openClicked)
        table.setAccessibilityLabel("Found")
        table.setAccessibilityIdentifier("finder.list")
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        list.documentView = table
        list.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)

        previewText.isEditable = false
        previewText.isRichText = true
        previewText.drawsBackground = false
        previewText.textContainerInset = NSSize(width: 26, height: 27)
        previewText.isVerticallyResizable = true
        previewText.autoresizingMask = .width
        previewText.textContainer?.widthTracksTextView = true
        previewText.layoutManager?.allowsNonContiguousLayout = true
        previewText.setAccessibilityLabel("Preview")
        previewText.setAccessibilityIdentifier("finder.preview")
        previewScroll.documentView = previewText
        for scroll in [list, previewScroll] {
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.scrollerStyle = .overlay
            scroll.automaticallyAdjustsContentInsets = false
        }

        message.alignment = .center
        message.setAccessibilityIdentifier("finder.message")
        for label in [keys, notice] {
            label.font = .systemFont(ofSize: 13)
            label.lineBreakMode = .byTruncatingTail
        }
        notice.alignment = .right
        notice.setAccessibilityIdentifier("finder.notice")
        [glass, field, chip, aiChip, list, message, previewScroll, kinds, keys, notice].forEach(addSubview)
        kinds.isHidden = true
        paint()
    }

    /// The colors that a control keeps. The finder is made once, and the
    /// person may choose another theme after that.
    private func paint() {
        glass.contentTintColor = ContextTheme.color(.secondary)
        field.textColor = ContextTheme.ink
        field.placeholderAttributedString = NSAttributedString(string: actions.ask == nil ? "Find" : "Find or ask", attributes: [
            .font: NSFont.systemFont(ofSize: 20), .foregroundColor: ContextTheme.color(.tertiary),
        ])
        for label in [message, keys] { label.textColor = ContextTheme.color(.secondary) }
        notice.textColor = ContextTheme.color(model.isMissingSome ? .warn : .secondary)
        for chip in [chip, aiChip] { chip.contentTintColor = ContextTheme.ink }
    }

    private func themeChanged() {
        paint()
        needsDisplay = true
        kinds.needsDisplay = true
        table.enumerateAvailableRowViews { row, _ in
            row.needsDisplay = true
            row.subviews.forEach { $0.needsDisplay = true }
        }
        showKeys()
        showPreview()
    }

    override func layout() {
        super.layout()
        let (width, height) = (bounds.width, bounds.height)
        let split = Self.split(of: width)
        let body = NSRect(x: 0, y: Self.top + 1, width: width, height: height - Self.top - Self.foot - 2)
        glass.frame = NSRect(x: 22, y: 21, width: 20, height: 20)
        let chipWidth = chip.isHidden ? 0 : min(chip.intrinsicContentSize.width, 220)
        let aiWidth = aiChip.isHidden ? 0 : min(aiChip.intrinsicContentSize.width, 220)
        let gap: CGFloat = chipWidth > 0 && aiWidth > 0 ? 8 : 0
        chip.frame = NSRect(x: width - 22 - chipWidth, y: 16, width: chipWidth, height: 30)
        aiChip.frame = NSRect(x: width - 22 - chipWidth - gap - aiWidth, y: 16, width: aiWidth, height: 30)
        field.frame = NSRect(x: 56, y: 19, width: max(0, width - 56 - 36 - chipWidth - gap - aiWidth), height: 30)
        // The board leaves 12 above the first day. A scroll view will not rest
        // at a top inset when its content is short, so the frame starts lower.
        list.frame = NSRect(x: 0, y: body.minY + Self.listGap, width: split, height: max(0, body.height - Self.listGap))
        message.frame = NSRect(x: 24, y: body.minY + 40, width: split - 48, height: 140)
        previewScroll.frame = NSRect(x: split + 1, y: body.minY, width: width - split - 2, height: body.height)
        kinds.frame = previewScroll.frame
        let noticeWidth = notice.stringValue.isEmpty ? 0 : min(notice.intrinsicContentSize.width + 4, width * 0.6)
        notice.frame = NSRect(x: width - 22 - noticeWidth, y: height - 33, width: noticeWidth, height: 20)
        keys.frame = NSRect(x: 22, y: height - 33, width: max(0, width - 66 - noticeWidth), height: 20)
        // A narrower window may no longer fit every hint (see showKeys).
        if hintSpace != shownHintWidth { showKeys() }
    }

    /// Room for the hint line: the keys frame in `layout`, before it is set.
    private var hintSpace: CGFloat {
        let noticeWidth = notice.stringValue.isEmpty ? 0 : min(notice.intrinsicContentSize.width + 4, bounds.width * 0.6)
        return max(0, bounds.width - 66 - noticeWidth)
    }

    private var shownHintWidth: CGFloat = -1

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
        Self.card.setFill()
        shape.fill()
        ContextTheme.color(.faint).setStroke()
        shape.stroke()
        ContextTheme.color(.line).setFill()
        let bottom = bounds.height - Self.foot - 1
        NSRect(x: 1, y: Self.top, width: bounds.width - 2, height: 1).fill(using: .sourceOver)
        NSRect(x: 1, y: bottom, width: bounds.width - 2, height: 1).fill(using: .sourceOver)
        NSRect(x: Self.split(of: bounds.width), y: Self.top + 1, width: 1, height: bottom - Self.top - 1).fill(using: .sourceOver)
    }

    /// The panel sits between the page and a raised surface.
    static var card: NSColor { ContextTheme.color(.window).blended(withFraction: 0.5, of: ContextTheme.color(.panel)) ?? ContextTheme.color(.panel) }
    /// The marked row, between the chosen row and a raised surface.
    static var mark: NSColor { ContextTheme.color(.selected).blended(withFraction: 0.5, of: ContextTheme.color(.panelRaised)) ?? ContextTheme.color(.selected) }

    // MARK: - Showing the model

    /// When the finder opens.
    func reset() {
        field.stringValue = model.text
        showPreview()
        show(.list)
    }

    private func show(_ change: FinderModel.Change) {
        switch change {
        case .list:
            if model.rows != drawn {
                drawn = model.rows
                table.reloadData()
            }
            showWords()
            let project = model.project
            chip.isHidden = project == nil
            if let project, chip.title != "\(project) ×" {
                chip.title = "\(project) ×"
                chip.setAccessibilityLabel("In \(project). Search everything.")
            }
            // Off, it is no chip: the board draws it only while it filters.
            aiChip.isHidden = !model.forMyAIs
            let aiTitle = model.forMyAIs ? "For my AIs ×" : "For my AIs"
            if aiChip.title != aiTitle || aiChip.isOn != model.forMyAIs {
                aiChip.title = aiTitle
                aiChip.isOn = model.forMyAIs
                aiChip.setAccessibilityLabel(model.forMyAIs
                    ? "For my AIs, on. Search everything."
                    : "For my AIs, off. Show only skills, prompts, voices, packs and rules.")
            }
            showMark()
            showKeys()
            needsLayout = true
        case .more:
            addRows()
            showWords()
            // Where the person scrolled to, the list stays.
            if table.selectedRow != model.marked ?? -1 { showMark() }
            showKeys()
            needsLayout = true
        case .selection:
            showMark()
            showKeys()
            // The cursor stays in the field, so VoiceOver has to be told.
            if let item = model.markedItem, NSWorkspace.shared.isVoiceOverEnabled { announce(item.spoken) }
        case .preview:
            showPreview()
            showKeys()
        }
    }

    private func showWords() {
        message.stringValue = model.message ?? ""
        message.isHidden = model.message == nil
        notice.stringValue = model.warning ?? model.notice ?? ""
        notice.textColor = ContextTheme.color(model.isMissingSome ? .warn : .secondary)
        // The whole of it, where it has to be cut.
        notice.toolTip = notice.stringValue.isEmpty ? nil : notice.stringValue
    }

    /// Only the rows from the first new one on. Those above it are not touched:
    /// not the marked one, not where the list is scrolled to.
    private func addRows() {
        let rows = model.rows
        guard rows != drawn else { return }
        let same = zip(rows, drawn).prefix { $0 == $1 }.count, old = drawn.count
        drawn = rows
        isMarking = true
        defer { isMarking = false }
        table.beginUpdates()
        if same < old { table.removeRows(at: IndexSet(same..<old), withAnimation: []) }
        if same < rows.count { table.insertRows(at: IndexSet(same..<rows.count), withAnimation: []) }
        table.endUpdates()
    }

    private func announce(_ text: String) {
        NSAccessibility.post(element: window ?? self, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    private func showMark() {
        isMarking = true
        defer { isMarking = false }
        guard let row = model.marked else { return table.deselectAll(nil) }
        table.selectRowIndexes([row], byExtendingSelection: false)
        // The day above the first item belongs in sight too.
        table.scrollRowToVisible(row == 1 ? 0 : row)
    }

    private func showKeys() {
        var hints: [(key: String, does: String)] = []
        if model.markedItem != nil {
            hints.append(("↵", place.map { "open at \($0.name.prefix(1).lowercased() + $0.name.dropFirst())" } ?? "open"))
            if actions.openBeside != nil { hints.append(("⌥↵", "open beside")) }
        } else if (model.project != nil || model.forMyAIs), model.message != nil {
            hints.append(("↵", model.forMyAIs && model.project == nil ? "show everything" : "search everything"))
        }
        if wouldTrash { hints.append(("⌘⌫", "move to trash")) }
        if actions.ask != nil { hints.append(("⇥", "ask")) }
        func line(_ hints: [(key: String, does: String)]) -> NSAttributedString {
            let line = NSMutableAttributedString()
            for (index, hint) in hints.enumerated() {
                line.append(NSAttributedString(string: hint.key, attributes: [.foregroundColor: ContextTheme.ink]))
                line.append(NSAttributedString(string: " \(hint.does)\(index < hints.count - 1 ? "      " : "")", attributes: [.foregroundColor: ContextTheme.color(.secondary)]))
            }
            line.addAttribute(.font, value: NSFont.systemFont(ofSize: 13), range: NSRange(location: 0, length: line.length))
            return line
        }
        // The newest hint is the first to go: at the narrowest window, and
        // with a notice taking its share, it would otherwise be cut in half.
        shownHintWidth = hintSpace
        let line = line(hints)
        // Whom it didn't ask stands before the keys, where there is room for both.
        if let skipped = model.skipped {
            let whole = NSMutableAttributedString(string: skipped + (hints.isEmpty ? "" : "      "), attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ContextTheme.color(.secondary)])
            whole.append(line)
            if hints.isEmpty || whole.size().width + 4 <= hintSpace { return keys.attributedStringValue = whole }
        }
        keys.attributedStringValue = line
    }

    /// Of the marked item, if its preview has found it yet.
    var place: FinderPreview.Place? {
        model.preview?.id == model.markedItem?.id ? model.preview?.place : nil
    }

    // MARK: - Preview

    /// The first piece now, the rest one at a time, so a long note never holds
    /// the main thread.
    private func showPreview() {
        filling?.cancel()
        guard let storage = previewText.textStorage else { return }
        storage.setAttributedString(NSAttributedString())
        previewText.scroll(NSPoint(x: 0, y: 0))
        guard let preview = model.preview else {
            kinds.isHidden = true
            previewScroll.isHidden = false
            return
        }
        if case .kind(let facts) = preview.body {
            let kind = model.markedItem?.id == preview.id ? model.markedItem?.kindName ?? "" : ""
            kinds.show(title: preview.title, kind: kind, facts)
            (kinds.isHidden, previewScroll.isHidden) = (false, true)
            return
        }
        (kinds.isHidden, previewScroll.isHidden) = (true, false)
        let (pieces, style): ([FinderPreview.Piece], FinderType.Style) = switch preview.body {
        case .note(let pieces): (pieces, .note)
        case .plain(let pieces): (pieces, .plain)
        case .passage(let piece): ([piece], .page)
        case .facts(let text): ([.init(text: text, found: [])], .facts)
        case .kind: ([], .facts)
        }
        storage.append(FinderType.heading(preview.title, preview.detail, isNote: style == .note, isElsewhere: preview.source != nil))
        storage.append(FinderType.table(of: preview.properties))
        var hasShownWord = false
        func add(_ piece: FinderPreview.Piece) {
            let start = storage.length
            storage.append(FinderType.body(piece, style))
            guard !hasShownWord, let first = piece.found.first else { return }
            hasShownWord = true
            previewText.scrollRangeToVisible(NSRange(location: start + first.location, length: first.length))
        }
        if let first = pieces.first { add(first) }
        guard pieces.count > 1 else { return }
        filling = Task {
            for piece in pieces.dropFirst() {
                guard (try? await Task.sleep(for: .milliseconds(2))) != nil, !Task.isCancelled else { return }
                add(piece)
            }
        }
    }

    // MARK: - Keys

    func controlTextDidChange(_ notification: Notification) {
        // Text an input method is still composing is not typed yet.
        if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
        model.type(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // Return, Esc and the arrows belong to the input method until it's done.
        guard !textView.hasMarkedText() else { return false }
        return handle(selector)
    }

    func handle(_ selector: Selector) -> Bool {
        model.dropPress()
        switch selector {
        case #selector(moveUp(_:)): model.move(-1)
        case #selector(moveDown(_:)): model.move(1)
        case #selector(moveToBeginningOfDocument(_:)): model.moveToEnd(false)
        case #selector(moveToEndOfDocument(_:)): model.moveToEnd(true)
        case #selector(scrollPageUp(_:)), #selector(pageUp(_:)): previewText.pageUp(nil)
        case #selector(scrollPageDown(_:)), #selector(pageDown(_:)): previewText.pageDown(nil)
        case #selector(insertNewline(_:)): openMarked(beside: false)
        case #selector(insertNewlineIgnoringFieldEditor(_:)): openMarked(beside: true)
        // ⌃↵ is the menu key of a Mac.
        case #selector(insertLineBreak(_:)): showMenuForMarked()
        case #selector(cancelOperation(_:)): onClose()
        case #selector(deleteBackward(_:)) where field.stringValue.isEmpty && (model.project != nil || model.forMyAIs): clearFilter()
        case #selector(insertTab(_:)):
            if actions.ask != nil { onAsk(model.text) }
        case #selector(insertBacktab(_:)): break
        default: return false
        }
        return true
    }

    private func openMarked(beside: Bool) {
        // Never what an earlier text found.
        guard model.isCurrent, !model.isStillComing else { return model.openWhenReady(beside: beside) }
        if let item = model.markedItem { open(item, beside: beside) } else if model.message != nil { clearFilter() }
    }

    private func open(_ item: FinderItem, beside: Bool) {
        guard !beside || can(.openBeside, item) else { return NSSound.beep() }
        withFile(item) { onOpen(item, beside) }
    }

    /// An action is for this path only, never for what has its row now.
    private func withFile(_ item: FinderItem, _ run: () -> Void) {
        guard isThere(item) else { return model.warn("That file was moved, renamed or deleted.") }
        run()
    }

    /// The cursor in the field, unless an input method is composing.
    private var cursor: NSTextView? {
        guard let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() else { return nil }
        return editor
    }

    private var wouldTrash: Bool {
        guard model.isCurrent, let item = model.markedItem, let cursor else { return false }
        return NSMaxRange(cursor.selectedRange()) == 0 && can(.trash, item)
    }

    @objc private func cursorMoved(_ notification: Notification) {
        if let editor = notification.object as? NSTextView, editor === field.currentEditor() { showKeys() }
    }

    /// ⌘⌫ deletes to the start of the line, as everywhere. With nothing before
    /// the cursor it is for the marked item, but holding the key down never
    /// goes on from the one to the other.
    func commandDelete(isRepeat: Bool) {
        guard let cursor else { return }
        if NSMaxRange(cursor.selectedRange()) > 0 {
            cursor.deleteToBeginningOfLine(nil)
        } else if !isRepeat, model.isCurrent, let item = model.markedItem {
            trash(item)
        }
    }

    private func trash(_ item: FinderItem) {
        guard can(.trash, item) else { return NSSound.beep() }
        withFile(item) {
            guard let undo = actions.trash?(item) else { return NSSound.beep() }
            model.didTrash(item, undo: undo)
        }
    }

    private func can(_ action: FinderActions.Kind, _ item: FinderItem) -> Bool {
        let isThere = switch action {
        case .openBeside: actions.openBeside != nil
        case .trash: actions.trash != nil
        case .rename: actions.rename != nil
        case .move: actions.move != nil
        }
        // A linked vault's own app moves, renames and deletes there.
        let isItsOwn = item.source == nil || action == .openBeside
        return isThere && isItsOwn && actions.allows(action, item)
    }

    @objc private func widen() { model.widen() }

    @objc private func toggleForMyAIs() { model.setForMyAIs(!model.forMyAIs) }

    /// ⌫ at the start, or ↵ with nothing found: the AI filter comes off
    /// first, then the project.
    private func clearFilter() {
        if model.forMyAIs { model.setForMyAIs(false) } else { model.widen() }
    }

    // MARK: - Mouse and menu

    @objc private func openClicked() {
        if let item = item(at: table.clickedRow) { open(item, beside: false) }
    }

    private func item(at row: Int) -> FinderItem? { drawn.indices.contains(row) ? drawn[row].item : nil }

    private func showMenuForMarked() {
        guard model.isCurrent, let row = model.marked, let item = item(at: row) else { return }
        let menu = NSMenu()
        fill(menu, for: item)
        let frame = table.rect(ofRow: row)
        menu.popUp(positioning: nil, at: NSPoint(x: 54, y: frame.maxY), in: table)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if model.isCurrent, let item = item(at: table.clickedRow) { fill(menu, for: item) }
    }

    func fill(_ menu: NSMenu, for item: FinderItem) {
        func add(_ title: String, _ identifier: String, _ run: @escaping @MainActor () -> Void) {
            menu.addItem(ActionMenuItem(title, identifier: identifier, run))
        }
        add("Open", "finder.open") { [weak self] in self?.open(item, beside: false) }
        if can(.openBeside, item) { add("Open Beside", "finder.openBeside") { [weak self] in self?.open(item, beside: true) } }
        menu.addItem(.separator())
        if can(.rename, item), let rename = actions.rename { add("Rename…", "finder.rename") { [weak self] in self?.withFile(item) { rename(item) } } }
        if can(.move, item), let move = actions.move { add("Move…", "finder.move") { [weak self] in self?.withFile(item) { move(item) } } }
        if let reveal = actions.reveal, item.source?.kind != .anytype { add("Show in Finder", "finder.reveal") { [weak self] in self?.withFile(item) { reveal(item) } } }
        if can(.trash, item) { add("Move to Trash", "finder.trash") { [weak self] in self?.trash(item) } }
        if actions.newNote != nil {
            menu.addItem(.separator())
            add("New Note", "finder.newNote") { [weak self] in self.map { $0.onNewNote($0.model.text) } }
        }
    }

    // MARK: - Rows

    func numberOfRows(in tableView: NSTableView) -> Int { drawn.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch drawn[row] {
        case .day: 26
        case .waiting: 58
        case .item(let item): item.snippet.isEmpty ? 38 : 58
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { item(at: row) != nil }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !isMarking, table.selectedRow >= 0 { model.mark(table.selectedRow) }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        tableView.makeView(withIdentifier: FinderRowView.name, owner: nil) as? FinderRowView ?? FinderRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: FinderCell.name, owner: nil) as? FinderCell ?? FinderCell()
        cell.show(drawn[row])
        return cell
    }
}

/// "Marsh ×": the project it searches in. A chip that is off
/// (`isOn == false`, only "For my AIs") draws no fill at all.
final class FinderChip: NSButton {
    var isOn = true {
        didSet {
            if oldValue != isOn { needsDisplay = true }
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(attributedTitle.size().width) + 24, height: 30)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isOn {
            ContextTheme.color(.panel).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
            if isHighlighted {
                ContextTheme.ink.withAlphaComponent(0.1).setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
            }
        }
        super.draw(dirtyRect)
    }
}

private final class FinderRowView: NSTableRowView {
    static let name = NSUserInterfaceItemIdentifier("row")

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.name
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override var isEmphasized: Bool { get { false } set {} }
    override var isSelected: Bool {
        didSet { if oldValue != isSelected { subviews.forEach { $0.needsDisplay = true } } }
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        FinderView.mark.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 0), xRadius: 8, yRadius: 8).fill()
    }
}

/// One row: the kind's sign, name, day, and the words found. Drawn as one
/// picture: a view for each part took 7 ms a letter.
final class FinderCell: NSView {
    static let name = NSUserInterfaceItemIdentifier("cell")

    private var row: FinderRow = .day("")

    init() {
        super.init(frame: .zero)
        identifier = Self.name
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    func show(_ row: FinderRow) {
        self.row = row
        let spoken = switch row {
        case .day(let name): name
        case .item(let item): item.spoken
        case .waiting(let card): "\(card.name), still answering"
        }
        setAccessibilityLabel(spoken)
        setAccessibilityValue(spoken)
        needsDisplay = true
    }

    override func setFrameSize(_ size: NSSize) {
        if size != frame.size { needsDisplay = true }
        super.setFrameSize(size)
    }

    override func draw(_ dirtyRect: NSRect) {
        // Nothing of a row is ever drawn outside it, however narrow.
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.clip(to: bounds)
            defer { context.restoreGState() }
            drawRow()
            return
        }
        drawRow()
    }

    private func drawRow() {
        switch row {
        case .day(let name):
            let dayWidth = bounds.width - 44
            if dayWidth > 0 {
                Self.text(name, 13, ContextTheme.color(.secondary)).draw(with: NSRect(x: 22, y: 4, width: dayWidth, height: 20), options: Self.oneLine)
            }
        case .item(let item):
            draw(item)
        case .waiting(let card):
            KindIcon.note.draw(in: NSRect(x: 24, y: 7, width: KindIcon.size, height: KindIcon.size), ContextTheme.color(.secondary))
            let width = bounds.width - 54 - 26
            guard width > 0 else { return }
            Self.text(card.name, 16, ContextTheme.ink).draw(with: NSRect(x: 54, y: 6, width: width, height: 24), options: Self.oneLine)
            Self.text(card.place, 14, ContextTheme.color(.secondary)).draw(with: NSRect(x: 54, y: 29, width: width, height: 21), options: Self.oneLine)
        }
    }

    private var isMarked: Bool { (superview as? NSTableRowView)?.isSelected == true }

    private func draw(_ item: FinderItem) {
        let color = item.aiKind.map(Self.color) ?? (isMarked ? ContextTheme.accent : ContextTheme.color(.secondary))
        KindIcon.of(item).draw(in: NSRect(x: 24, y: 7, width: KindIcon.size, height: KindIcon.size), color)
        // A file for the person's AIs says which kind, where the day would be.
        let when = Self.text(item.aiKind != nil ? item.kindName : item.day.replacingOccurrences(of: "\u{202F}", with: " "), 13, ContextTheme.color(.secondary))
        let whenWidth = ceil(when.size().width)
        // The day gives way before it would reach the title: a narrow list
        // keeps the name readable.
        var limit = bounds.width - 26
        if limit - whenWidth >= 54 + 24 {
            let right = limit - whenWidth
            when.draw(with: NSRect(x: right, y: 7, width: whenWidth + 1, height: 20), options: Self.oneLine)
            limit = right
        }

        let title = Self.text(item.name, 16, ContextTheme.ink)
        let width = max(0, min(ceil(title.size().width) + 1, limit - 54 - 10 - (item.isPrivate ? 18 : 0)))
        // A width of 0 still draws the whole string: draw nothing.
        if width > 0 {
            title.draw(with: NSRect(x: 54, y: 6, width: width, height: 24), options: Self.oneLine)
            if item.isPrivate { Self.lock.map { Self.draw($0, centeredIn: NSRect(x: 54 + width + 4, y: 12, width: 12, height: 13)) } }
        }

        guard !item.snippet.isEmpty else { return }
        let snippetWidth = bounds.width - 54 - 26
        guard snippetWidth > 0 else { return }
        let snippet = Self.text(item.snippet, 14, ContextTheme.color(.secondary))
        for range in FinderType.merged(item.found, in: item.snippet) { snippet.addAttributes(FinderType.mark, range: range) }
        snippet.draw(with: NSRect(x: 54, y: 29, width: snippetWidth, height: 21), options: Self.oneLine)
    }

    /// One color for each kind of thing for the person's AIs.
    private static func color(_ kind: AIFileKind) -> NSColor {
        switch kind {
        case .skill: ContextTheme.color(.strategy)
        case .voice: ContextTheme.color(.live)
        case .prompt: ContextTheme.accent
        case .rules: ContextTheme.color(.good)
        case .pack: ContextTheme.color(.warn)
        }
    }

    private static let oneLine: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
    private static let truncated: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    private static func text(_ text: String, _ size: CGFloat, _ color: NSColor) -> NSMutableAttributedString {
        NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size), .foregroundColor: color, .paragraphStyle: truncated,
        ])
    }

    private static func draw(_ image: NSImage, centeredIn frame: NSRect) {
        let size = image.size
        image.draw(
            in: NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height),
            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private static var locks: [ColorTheme: NSImage] = [:]

    /// Made once for each theme.
    private static var lock: NSImage? {
        let theme = ContextTheme.current
        if let known = locks[theme] { return known }
        let image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)?.withSymbolConfiguration(
            .init(pointSize: 10, weight: .regular).applying(.init(hierarchicalColor: ContextTheme.color(.secondary))))
        locks[theme] = image
        return image
    }
}

/// How the preview sets its type.
@MainActor
enum FinderType {
    enum Style { case note, plain, page, facts }

    static var mark: [NSAttributedString.Key: Any] {
        [.backgroundColor: ContextTheme.accent.withAlphaComponent(0.32), .foregroundColor: ContextTheme.ink]
    }

    /// A note's title is set in the serif, 24 on a 32 line. Anything else
    /// has a plain, bold name.
    /// Where a note of a linked vault is stands out from a day.
    static func heading(_ title: String, _ detail: String, isNote: Bool, isElsewhere: Bool = false) -> NSAttributedString {
        let titleFont: NSFont
        let titleStyle: NSParagraphStyle
        if isNote {
            let sans = NSFont.systemFont(ofSize: 24, weight: .regular)
            titleFont = sans.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 24) } ?? sans
            titleStyle = line(titleFont, 32, after: 6)
        } else {
            titleFont = .systemFont(ofSize: 18, weight: .semibold)
            let plain = NSMutableParagraphStyle()
            plain.setParagraphStyle(line(titleFont, 25, after: 1))
            plain.paragraphSpacingBefore += 3
            titleStyle = plain
        }
        let out = NSMutableAttributedString(string: title + "\n", attributes: [
            .font: titleFont, .foregroundColor: ContextTheme.ink, .paragraphStyle: titleStyle,
        ])
        let small = NSFont.systemFont(ofSize: 13)
        out.append(NSAttributedString(string: detail + "\n", attributes: [
            .font: small, .foregroundColor: ContextTheme.color(isElsewhere ? .live : .secondary), .paragraphStyle: line(small, 20, after: isNote ? 22 : 16),
        ]))
        return out
    }

    /// What a note says of itself, a line above each: "Stage   Contract signed".
    static func table(of properties: [FinderPreview.Property]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        guard !properties.isEmpty else { return out }
        let table = NSTextTable(), font = NSFont.systemFont(ofSize: 15)
        table.numberOfColumns = 2
        table.setContentWidth(100, type: .percentageValueType)
        for (row, property) in properties.enumerated() {
            for (column, text) in [property.name, property.value].enumerated() {
                let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                cell.setContentWidth(column == 0 ? 28 : 72, type: .percentageValueType)
                cell.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
                cell.setBorderColor(ContextTheme.color(.line), for: .minY)
                for edge in [NSRectEdge.minY, .maxY] { cell.setWidth(10, type: .absoluteValueType, for: .padding, edge: edge) }
                let style = NSMutableParagraphStyle()
                style.setParagraphStyle(line(font, 21, after: 0))
                style.textBlocks = [cell]
                out.append(NSAttributedString(string: text + "\n", attributes: [
                    .font: font, .foregroundColor: column == 0 ? ContextTheme.color(.secondary) : ContextTheme.ink, .paragraphStyle: style,
                ]))
            }
        }
        let small = NSFont.systemFont(ofSize: 6)
        out.append(NSAttributedString(string: "\n", attributes: [.font: small, .paragraphStyle: line(small, 14, after: 0)]))
        return out
    }

    /// "jump box" is marked as one phrase, not as two words with a gap.
    static func merged(_ ranges: [NSRange], in text: String) -> [NSRange] {
        let string = text as NSString
        var out: [NSRange] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) {
            if let last = out.last, range.location >= NSMaxRange(last), range.location - NSMaxRange(last) <= 1,
               range.location == NSMaxRange(last) || string.substring(with: NSRange(location: NSMaxRange(last), length: range.location - NSMaxRange(last))) == " " {
                out[out.count - 1] = NSRange(location: last.location, length: NSMaxRange(range) - last.location)
            } else {
                out.append(range)
            }
        }
        return out
    }

    /// A short first line without a full stop is the page's own heading.
    private static func heading(of text: NSMutableAttributedString) {
        let string = text.string as NSString
        let line = string.lineRange(for: NSRange(location: 0, length: 0))
        let words = string.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, words.count <= 40, !".:;,".contains(words.last ?? "."), line.length < string.length else { return }
        let style = NSMutableParagraphStyle()
        style.textBlocks = (text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks ?? []
        style.minimumLineHeight = 28
        style.maximumLineHeight = 28
        style.paragraphSpacing = 10
        text.addAttributes([.font: NSFont.systemFont(ofSize: 19, weight: .semibold), .paragraphStyle: style], range: line)
    }

    /// A blank line takes no room (the paragraph spacing is the space between
    /// two paragraphs), and the marks of bold and italics are not drawn.
    private static func squeeze(_ text: NSMutableAttributedString) {
        let string = text.string as NSString
        var start = 0
        while start < string.length {
            let line = string.lineRange(for: NSRange(location: start, length: 0))
            start = NSMaxRange(line)
            guard string.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = 1
            style.maximumLineHeight = 1
            text.addAttributes([.font: NSFont.systemFont(ofSize: 1), .paragraphStyle: style], range: line)
        }
        guard let marks = try? NSRegularExpression(pattern: #"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#) else { return }
        for match in marks.matches(in: text.string, range: NSRange(location: 0, length: string.length)).reversed() {
            for range in [NSRange(location: match.range.location, length: 2), NSRange(location: NSMaxRange(match.range) - 2, length: 2)] {
                text.addAttributes([.foregroundColor: NSColor.clear, .font: NSFont.systemFont(ofSize: 0.01)], range: range)
            }
        }
    }

    /// A line `height` high, with the text in the middle of it.
    private static func line(_ font: NSFont, _ height: CGFloat, after: CGFloat) -> NSParagraphStyle {
        ContextTheme.rhythm(font: font, lineHeight: height, after: after)
    }

    /// The preview's own size: 16 on a 24 line, whatever the page's text size.
    private static let previewSize: CGFloat = 16

    static func body(_ piece: FinderPreview.Piece, _ style: Style) -> NSAttributedString {
        let whole = NSRange(location: 0, length: (piece.text as NSString).length)
        let text = NSTextStorage(string: piece.text)
        switch style {
        case .note:
            let font = NSFont.systemFont(ofSize: previewSize)
            text.setAttributes([
                .font: font, .foregroundColor: ContextTheme.ink, .paragraphStyle: line(font, 24, after: 9),
            ], range: whole)
            MarkdownStyling.apply(to: text)
            // The editor's sizes follow the text size; here they follow 16.
            let scale = previewSize / ContextTheme.bodyFont.pointSize
            if scale != 1 {
                text.enumerateAttribute(.font, in: whole) { value, range, _ in
                    if let font = value as? NSFont, font.pointSize != previewSize {
                        text.addAttribute(.font, value: NSFont(descriptor: font.fontDescriptor, size: (font.pointSize * scale).rounded()) ?? font, range: range)
                    }
                }
            }
            squeeze(text)
        case .plain:
            text.setAttributes([.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), .foregroundColor: ContextTheme.ink], range: whole)
        case .page:
            text.setAttributes([.font: NSFont.systemFont(ofSize: 15), .foregroundColor: pageInk, .paragraphStyle: page], range: whole)
        case .facts:
            text.setAttributes([.font: NSFont.systemFont(ofSize: 15), .foregroundColor: ContextTheme.color(.secondary)], range: whole)
        }
        for range in merged(piece.found, in: piece.text) {
            text.addAttributes(style == .page ? [.backgroundColor: pageMark] : mark, range: range)
        }
        if style == .page { heading(of: text) }
        return text
    }

    /// Paper is paper, in the dark too: navy's colors, whatever the theme.
    private static var pageInk: NSColor { ContextTheme.resolved(.window, in: .navy, dark: true) }
    private static var pageMark: NSColor { ContextTheme.resolved(.warn, in: .navy, dark: true) }
    private static var page: NSParagraphStyle {
        let sheet = NSTextBlock()
        sheet.setContentWidth(100, type: .percentageValueType)
        sheet.backgroundColor = ContextTheme.resolved(.paperPage, in: .navy, dark: true)
        sheet.setWidth(24, type: .absoluteValueType, for: .padding, edge: .minY)
        sheet.setWidth(24, type: .absoluteValueType, for: .padding, edge: .maxY)
        sheet.setWidth(34, type: .absoluteValueType, for: .padding, edge: .minX)
        sheet.setWidth(34, type: .absoluteValueType, for: .padding, edge: .maxX)
        let style = NSMutableParagraphStyle()
        style.textBlocks = [sheet]
        style.minimumLineHeight = 24
        style.maximumLineHeight = 24
        style.paragraphSpacing = 14
        return style
    }
}
