import AppKit
import ContextDomain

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
    private var drawn: [FinderRow] = []
    private var filling: Task<Void, Never>?
    private var isMarking = false

    private static let top: CGFloat = 62
    private static let foot: CGFloat = 46

    init(model: FinderModel, actions: FinderActions) {
        self.model = model
        self.actions = actions
        super.init(frame: NSRect(x: 0, y: 0, width: 960, height: 610))
        build()
        model.onChange = { [weak self] in self?.show($0) }
        model.onReady = { [weak self] in self?.open($0, beside: $1) }
        // The hint for ⌘⌫ depends on where the cursor is.
        NotificationCenter.default.addObserver(self, selector: #selector(cursorMoved), name: NSTextView.didChangeSelectionNotification, object: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    // MARK: - Building

    private func build() {
        setAccessibilityRole(.group)
        setAccessibilityLabel("Find")

        glass.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .regular))
        glass.contentTintColor = .secondaryLabelColor
        glass.setAccessibilityElement(false)

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 20)
        field.textColor = ContextTheme.ink
        field.placeholderString = actions.ask == nil ? "Find" : "Find or ask"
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
        list.contentInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)

        previewText.isEditable = false
        previewText.isRichText = true
        previewText.drawsBackground = false
        previewText.textContainerInset = NSSize(width: 27, height: 22)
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

        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.setAccessibilityIdentifier("finder.message")
        for label in [keys, notice] {
            label.font = .systemFont(ofSize: 13)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
        }
        notice.alignment = .right
        notice.setAccessibilityIdentifier("finder.notice")
        [glass, field, chip, aiChip, list, message, previewScroll, keys, notice].forEach(addSubview)
    }

    override func layout() {
        super.layout()
        let (width, height) = (bounds.width, bounds.height)
        let split = (width * 0.45).rounded()
        let body = NSRect(x: 0, y: Self.top + 1, width: width, height: height - Self.top - Self.foot - 2)
        glass.frame = NSRect(x: 20, y: 21, width: 22, height: 20)
        let chipWidth = chip.isHidden ? 0 : min(chip.intrinsicContentSize.width, 220)
        let aiWidth = aiChip.isHidden ? 0 : min(aiChip.intrinsicContentSize.width, 220)
        let gap: CGFloat = chipWidth > 0 && aiWidth > 0 ? 8 : 0
        chip.frame = NSRect(x: width - 22 - chipWidth, y: 19, width: chipWidth, height: 26)
        aiChip.frame = NSRect(x: width - 22 - chipWidth - gap - aiWidth, y: 19, width: aiWidth, height: 26)
        field.frame = NSRect(x: 54, y: 18, width: width - 54 - 36 - chipWidth - gap - aiWidth, height: 26)
        list.frame = NSRect(x: 0, y: body.minY, width: split, height: body.height)
        message.frame = NSRect(x: 24, y: body.minY + 40, width: split - 48, height: 80)
        previewScroll.frame = NSRect(x: split + 1, y: body.minY, width: width - split - 2, height: body.height)
        let noticeWidth = notice.stringValue.isEmpty ? 0 : min(notice.intrinsicContentSize.width + 4, width * 0.6)
        notice.frame = NSRect(x: width - 22 - noticeWidth, y: height - 33, width: noticeWidth, height: 20)
        keys.frame = NSRect(x: 20, y: height - 33, width: width - 60 - noticeWidth, height: 20)
        // A narrower window may no longer fit every hint (see showKeys).
        if hintSpace != shownHintWidth { showKeys() }
    }

    /// Room for the hint line: the keys frame in `layout`, before it is set.
    private var hintSpace: CGFloat {
        let noticeWidth = notice.stringValue.isEmpty ? 0 : min(notice.intrinsicContentSize.width + 4, bounds.width * 0.6)
        return max(0, bounds.width - 60 - noticeWidth)
    }

    private var shownHintWidth: CGFloat = -1

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
        ContextTheme.editorBackground.setFill()
        shape.fill()
        NSColor.separatorColor.setStroke()
        shape.stroke()
        NSColor.separatorColor.setFill()
        let bottom = bounds.height - Self.foot - 1
        NSRect(x: 1, y: Self.top, width: bounds.width - 2, height: 1).fill(using: .sourceOver)
        NSRect(x: 1, y: bottom, width: bounds.width - 2, height: 1).fill(using: .sourceOver)
        NSRect(x: (bounds.width * 0.45).rounded(), y: Self.top + 1, width: 1, height: bottom - Self.top - 1).fill(using: .sourceOver)
    }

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
            message.stringValue = model.message ?? ""
            message.isHidden = model.message == nil
            notice.stringValue = model.warning ?? model.notice ?? ""
            let project = model.project
            chip.isHidden = project == nil
            if let project, chip.title != "\(project) ×" {
                chip.title = "\(project) ×"
                chip.contentTintColor = ContextTheme.ink
                chip.setAccessibilityLabel("In \(project). Search everything.")
            }
            let aiTitle = model.forMyAIs ? "For my AIs ×" : "For my AIs"
            if aiChip.title != aiTitle || aiChip.isOn != model.forMyAIs {
                aiChip.title = aiTitle
                aiChip.isOn = model.forMyAIs
                // Off is quiet: secondary text, no fill. On keeps the ink fill.
                aiChip.contentTintColor = model.forMyAIs ? ContextTheme.ink : .secondaryLabelColor
                aiChip.setAccessibilityLabel(model.forMyAIs
                    ? "For my AIs, on. Search everything."
                    : "For my AIs, off. Show only skills, prompts, voices, packs and rules.")
            }
            showMark()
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
        hints.append(("⌥⌘A", model.forMyAIs ? "everything" : "For my AIs"))
        func line(_ hints: [(key: String, does: String)]) -> NSAttributedString {
            let line = NSMutableAttributedString()
            for (index, hint) in hints.enumerated() {
                line.append(NSAttributedString(string: hint.key, attributes: [.foregroundColor: ContextTheme.ink]))
                line.append(NSAttributedString(string: " \(hint.does)\(index < hints.count - 1 ? "      " : "")", attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
            }
            line.addAttribute(.font, value: NSFont.systemFont(ofSize: 13), range: NSRange(location: 0, length: line.length))
            return line
        }
        // The newest hint is the first to go: at the narrowest window, and
        // with a notice taking its share, it would otherwise be cut in half.
        shownHintWidth = hintSpace
        if line(hints).size().width > hintSpace, hints.last?.key == "⌥⌘A" {
            hints.removeLast()
        }
        keys.attributedStringValue = line(hints)
    }

    /// Of the marked item, if its preview has found it yet.
    var place: FinderPreview.Place? {
        model.preview?.path == model.markedItem?.path ? model.preview?.place : nil
    }

    // MARK: - Preview

    /// The first piece now, the rest one at a time, so a long note never holds
    /// the main thread.
    private func showPreview() {
        filling?.cancel()
        guard let storage = previewText.textStorage else { return }
        storage.setAttributedString(NSAttributedString())
        previewText.scroll(NSPoint(x: 0, y: 0))
        guard let preview = model.preview else { return }
        let (pieces, style): ([FinderPreview.Piece], FinderType.Style) = switch preview.body {
        case .note(let pieces): (pieces, .note)
        case .plain(let pieces): (pieces, .plain)
        case .passage(let piece): ([piece], .page)
        case .facts(let text): ([.init(text: text, found: [])], .facts)
        }
        storage.append(FinderType.heading(preview.title, preview.detail, isNote: style == .note))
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
        guard model.isCurrent else { return model.openWhenReady(beside: beside) }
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
        return isThere && actions.allows(action, item)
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
        if let reveal = actions.reveal { add("Show in Finder", "finder.reveal") { [weak self] in self?.withFile(item) { reveal(item) } } }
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
        case .day: 30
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
        NSSize(width: ceil(attributedTitle.size().width) + 24, height: 26)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isOn {
            ContextTheme.ink.withAlphaComponent(isHighlighted ? 0.18 : 0.09).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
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
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        ContextTheme.ink.withAlphaComponent(0.1).setFill()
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
                Self.text(name, 13, .secondaryLabelColor).draw(with: NSRect(x: 22, y: bounds.height - 22, width: dayWidth, height: 18), options: Self.oneLine)
            }
        case .item(let item):
            draw(item)
        }
    }

    private func draw(_ item: FinderItem) {
        Self.sign(of: item.kind).map { Self.draw($0, centeredIn: NSRect(x: 22, y: 9, width: 20, height: 20)) }
        let day = Self.text(item.day, 13, .secondaryLabelColor)
        let dayWidth = ceil(day.size().width)
        // The day, then the kind word, give way before they would
        // reach the title: a narrow list keeps the name readable.
        var limit = bounds.width - 26
        if limit - dayWidth >= 54 + 24 {
            let right = limit - dayWidth
            day.draw(with: NSRect(x: right, y: 11, width: dayWidth + 1, height: 18), options: Self.oneLine)
            limit = right
        }

        // A file for the person's AIs says which kind, in one word.
        if item.aiKind != nil {
            let kindText = Self.text(item.kindName, 13, .secondaryLabelColor)
            let kindWidth = ceil(kindText.size().width)
            if limit - 8 - kindWidth >= 54 + 24 {
                kindText.draw(with: NSRect(x: limit - 8 - kindWidth, y: 11, width: kindWidth + 1, height: 18), options: Self.oneLine)
                limit -= 8 + kindWidth
            }
        }

        let title = Self.text(item.name, 16, ContextTheme.ink)
        let width = max(0, min(ceil(title.size().width) + 1, limit - 54 - 10 - (item.isPrivate ? 18 : 0)))
        // A width of 0 still draws the whole string: draw nothing.
        if width > 0 {
            title.draw(with: NSRect(x: 54, y: 8, width: width, height: 21), options: Self.oneLine)
            if item.isPrivate { Self.lock.map { Self.draw($0, centeredIn: NSRect(x: 54 + width + 4, y: 12, width: 12, height: 13)) } }
        }

        guard !item.snippet.isEmpty else { return }
        let snippetWidth = bounds.width - 54 - 26
        guard snippetWidth > 0 else { return }
        let snippet = Self.text(item.snippet, 14, .secondaryLabelColor)
        for range in item.found { snippet.addAttributes(FinderType.mark, range: range) }
        snippet.draw(with: NSRect(x: 54, y: 31, width: snippetWidth, height: 19), options: Self.oneLine)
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

    private static func symbol(_ name: String, _ size: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(
            .init(pointSize: size, weight: .regular).applying(.init(paletteColors: [.secondaryLabelColor])))
    }

    private static let lock = symbol("lock.fill", 10)
    private static var signs: [DocumentKind: NSImage] = [:]

    private static func sign(of kind: DocumentKind) -> NSImage? {
        if let known = signs[kind] { return known }
        let name = switch kind {
        case .note: "note.text"
        case .text: "doc.plaintext"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .word: "doc.text"
        case .table: "tablecells"
        case .board: "scribble"
        case .other: "doc"
        }
        let image = symbol(name, 14)
        signs[kind] = image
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

    static func heading(_ title: String, _ detail: String, isNote: Bool) -> NSAttributedString {
        let out = NSMutableAttributedString(string: title + "\n", attributes: [
            .font: isNote ? ContextTheme.titleFont : NSFont.systemFont(ofSize: 18, weight: .semibold), .foregroundColor: ContextTheme.ink,
        ])
        let below = NSMutableParagraphStyle()
        below.paragraphSpacingBefore = 4
        below.paragraphSpacing = 18
        out.append(NSAttributedString(string: detail + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: below,
        ]))
        return out
    }

    static func body(_ piece: FinderPreview.Piece, _ style: Style) -> NSAttributedString {
        let whole = NSRange(location: 0, length: (piece.text as NSString).length)
        let text = NSTextStorage(string: piece.text)
        switch style {
        case .note:
            text.setAttributes([
                .font: ContextTheme.bodyFont, .foregroundColor: ContextTheme.ink, .paragraphStyle: ContextTheme.bodyParagraph(prose: true),
            ], range: whole)
            MarkdownStyling.apply(to: text)
        case .plain:
            text.setAttributes([.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), .foregroundColor: ContextTheme.ink], range: whole)
        case .page:
            text.setAttributes([.font: NSFont.systemFont(ofSize: 15), .foregroundColor: pageInk, .paragraphStyle: page], range: whole)
        case .facts:
            text.setAttributes([.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.secondaryLabelColor], range: whole)
        }
        for range in piece.found {
            text.addAttributes(style == .page ? [.backgroundColor: ContextTheme.hex("F9D698")] : mark, range: range)
        }
        return text
    }

    /// Paper is paper, in the dark too.
    private static let pageInk = ContextTheme.hex("23242C")
    private static let page: NSParagraphStyle = {
        let sheet = NSTextBlock()
        sheet.setContentWidth(100, type: .percentageValueType)
        sheet.backgroundColor = ContextTheme.hex("F4F3EF")
        sheet.setWidth(24, type: .absoluteValueType, for: .padding)
        sheet.setBorderColor(ContextTheme.hex("D9D6CC"))
        sheet.setWidth(1, type: .absoluteValueType, for: .border)
        let style = NSMutableParagraphStyle()
        style.textBlocks = [sheet]
        style.lineSpacing = 4
        style.paragraphSpacing = 12
        return style
    }()
}
