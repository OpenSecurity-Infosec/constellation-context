import AppKit
import ContextDomain
import SwiftUI

/// Code mode for the editor page: colors, the line ruler, problem marks and
/// the Format action. It uses the page's `EditorExtension` points and
/// nothing else of it; what it does to the text is display attributes, and
/// the one edit the person asks for, Format.
///
/// Colors cover the lines on screen and a margin; `CodeHighlighter` reads the
/// rest a little at a time, once per turn of the run loop, so a large file
/// opens at once and is never colored in one go.
@MainActor
final class CodeExtension: NSObject, EditorExtension {
    let model: CodeFileModel
    private(set) var highlighter: CodeHighlighter
    private(set) weak var textView: ContextTextView!
    private weak var scroll: NSScrollView?
    private var ruler: LineRuler?
    private var observers: [NSObjectProtocol] = []
    private var isWaiting = false
    private var isClosed = false
    /// The colors on screen need nothing more from the reader.
    private var screenIsFinal = true
    private var popover: NSPopover?
    /// What `paint` last colored.
    private var painted = NSRange(location: NSNotFound, length: 0)
    private var announced: String?
    /// The first error of the last answer, and where it is now. It moves along
    /// with typing until there is a new answer.
    private(set) var shownProblem: (problem: CodeProblem, at: Int)?
    private let band = ProblemBand()
    private let row = ProblemRow()
    /// How wide the page was when the sentence went to the foot. It stays there
    /// until that, the text or the answer changes: taking its room away can
    /// hide the scroller, which makes the page wider, which could give it room again.
    private var footWidth: CGFloat?
    /// How many times the reader was made again from the whole text: on a new
    /// text, or when it fell behind. Typing must not add to it.
    private(set) var rebuilds = 0
    /// This is measuring or painting the page right now, see `moved`.
    private var isBusy = false
    private var willLookAgain = false
    /// How many times the page moved or grew and was looked at again; for tests.
    private(set) var looks = 0
    /// The part of the page that is painted around what is on screen.
    static let margin = 3000
    private static let longestPainted = 150_000

    init(model: CodeFileModel) {
        self.model = model
        highlighter = CodeHighlighter(language: model.language, text: "")
        super.init()
    }

    var lineCount: Int { highlighter.lines.count }
    var isShowingProblems: Bool { popover?.isShown == true }
    /// The colors on screen are the reader's last word; for tests and for a repaint.
    var isFinished: Bool { highlighter.isFinished }

    // MARK: - The page

    func install(textView: ContextTextView, scroll: NSScrollView) {
        self.textView = textView
        self.scroll = scroll
        let ruler = LineRuler(scroll: scroll, code: self)
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        self.ruler = ruler
        band.isHidden = true
        scroll.addSubview(band, positioned: .below, relativeTo: scroll.contentView)
        row.isHidden = true
        row.onFix = { [weak self] in self?.fix() }
        textView.addSubview(row)
        scroll.contentView.postsBoundsChangedNotifications = true
        textView.postsFrameChangedNotifications = true
        let moved: (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.moved() } }
        observers = [
            NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main, using: moved),
            NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: textView, queue: .main, using: moved),
        ]
    }

    /// Lets go of what it watches. Safe to call twice.
    func close() {
        isClosed = true
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        popover?.close()
        popover = nil
    }

    func textChanged(edit: TextEdit) {
        // From the last change to the first, so that each `at` is still right.
        for change in edit.changes.reversed() {
            highlighter.edit(NSRange(location: change.at, length: change.old.count), with: String(decoding: change.new, as: UTF16.self))
        }
        if let shown = shownProblem { shownProblem?.at = edit.place(of: shown.at, lineStart: false) }
        footWidth = nil
        paint()
        refreshSides()
        scheduleMore()
    }

    /// After an edit the page tells the extension through `textChanged`; a
    /// call for the whole page is a new text, or a new look.
    func styling(storage: NSTextStorage, lines: NSRange?) {
        guard lines == nil else { return }
        highlighter = CodeHighlighter(language: model.language, text: storage.string)
        rebuilds += 1
        footWidth = nil
        storage.beginEditing()
        storage.setAttributes(CodeLook.base(), range: NSRange(location: 0, length: storage.length))
        storage.endEditing()
        textView?.typingAttributes = CodeLook.base()
        paint()
        refreshSides()
        scheduleMore()
    }

    /// The text or the look changed (a theme, a text size): colors again.
    func restyle() {
        guard let textView else { return }
        textView.font = CodeLook.font
        textView.textContainerInset = Self.inset
        textView.refreshStyling()
    }

    // MARK: - Painting

    /// The page moved or grew. Scrolling inside what is painted needs only the
    /// ruler. Asking AppKit where a letter is lays out more of a large file,
    /// which gives the page another height, which calls this again: answered
    /// at once, that never ended and the app hung. So a call from inside its
    /// own work is answered once, on the next turn of the run loop.
    private func moved() {
        guard !isBusy else {
            guard !willLookAgain else { return }
            willLookAgain = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.willLookAgain = false
                    self?.moved()
                }
            }
            return
        }
        guard !isClosed else { return }
        looks += 1
        isBusy = true
        defer { isBusy = false }
        if let shown = textView?.shownRange, painted.location != NSNotFound,
           NSIntersectionRange(shown, painted) == shown, screenIsFinal {
            refreshSides()
            return
        }
        paint()
        refreshSides()
    }

    /// The characters to color: the screen, a margin, whole lines.
    private func paintedRange(in storage: NSTextStorage) -> NSRange {
        let whole = NSRange(location: 0, length: storage.length)
        let shown = textView?.shownRange ?? NSRange(location: 0, length: min(storage.length, 4000))
        let wide = NSIntersectionRange(
            NSRange(location: max(0, shown.location - Self.margin), length: shown.length + 2 * Self.margin), whole)
        let lines = storage.mutableString.lineRange(for: wide)
        // A line of a million letters is painted by the piece around the screen.
        return lines.length <= Self.longestPainted ? lines : NSRange(location: wide.location, length: min(wide.length, Self.longestPainted))
    }

    /// Sets the colors of what is on screen. Display attributes only.
    func paint() {
        let wasBusy = isBusy
        isBusy = true
        defer { isBusy = wasBusy }
        // What an input method is composing has its own look, and isn't text yet.
        guard !isClosed, let textView, !textView.hasMarkedText(), let storage = textView.textStorage else { return }
        // The reader and the page must agree, or colors land on the wrong text.
        if highlighter.lines.utf16Length != storage.length {
            highlighter = CodeHighlighter(language: model.language, text: storage.string)
            rebuilds += 1
        }
        guard storage.length > 0 else { return }
        let range = paintedRange(in: storage)
        painted = range
        let colors = highlighter.colors(in: range)
        screenIsFinal = colors.isFinal
        let tokens = colors.tokens(for: highlighter) ?? []
        storage.beginEditing()
        storage.setAttributes(CodeLook.base(), range: range)
        if !model.problemIsInFoot, let line = problemLine(in: storage), NSIntersectionRange(line, range).length > 0,
           let style = CodeLook.base(room: CodeLook.problemRoom)[.paragraphStyle] {
            storage.addAttribute(.paragraphStyle, value: style, range: line)
        }
        for token in tokens {
            let part = NSIntersectionRange(token.range, NSRange(location: 0, length: storage.length))
            guard part.length > 0, token.kind != .plain else { continue }
            storage.addAttribute(.foregroundColor, value: CodeLook.color(token.kind), range: part)
        }
        for mark in model.report.marks {
            guard let under = CodeLook.underline(mark.problem.range, textLength: storage.length),
                  NSIntersectionRange(under, range).length > 0 else { continue }
            let style = NSUnderlineStyle.single.rawValue | (mark.isError ? 0 : NSUnderlineStyle.patternDash.rawValue)
            storage.addAttributes([.underlineStyle: style, .underlineColor: ContextTheme.color(mark.isError ? .bad : .warn)], range: under)
        }
        storage.endEditing()
    }

    private func scheduleMore() {
        guard !isWaiting, !isClosed, !highlighter.isFinished else { return }
        isWaiting = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.readMore() } }
    }

    /// One bounded step of reading, then back to the run loop.
    private func readMore() {
        isWaiting = false
        guard !isClosed else { return }
        _ = highlighter.colorMore()
        if !screenIsFinal { paint() }
        scheduleMore()
    }

    // MARK: - The problem's own line

    private func problemLine(in storage: NSTextStorage) -> NSRange? {
        guard let shownProblem, storage.length > 0 else { return nil }
        return storage.mutableString.lineRange(for: NSRange(location: min(shownProblem.at, storage.length - 1), length: 0))
    }

    /// Everything beside and under the text: numbers, marks, the tint behind
    /// the problem's row and the sentence under it.
    func refreshSides() {
        let wasBusy = isBusy
        isBusy = true
        defer { isBusy = wasBusy }
        ruler?.refresh()
        placeProblem()
    }

    private func placeProblem() {
        guard !isClosed, let tv = textView, let scroll, let storage = tv.textStorage else { return }
        guard let shownProblem, let line = problemLine(in: storage), line.length > 0,
              // Far away its place is only a guess, and nobody sees it.
              NSIntersectionRange(line, paintedRange(in: storage)).length > 0,
              let letters = letterTop(at: min(shownProblem.at, storage.length - 1)), let last = letterTop(at: NSMaxRange(line) - 1) else {
            band.isHidden = true
            hideRow()
            if shownProblem == nil, model.problemIsInFoot { model.problemIsInFoot = false }
            return
        }
        // Of a line that wraps only the row with the problem, or a file that
        // is one long line would be tinted from top to bottom.
        let top = letters - CodeLook.spareRoom / 2, bottom = top + CodeLook.lineHeight
        band.frame = NSRect(x: 0, y: scroll.convert(NSPoint(x: 0, y: top), from: tv).y, width: scroll.bounds.width, height: bottom - top)
        band.needsDisplay = true
        band.isHidden = false
        // Room can be made below a line, not between its rows.
        // Before the page has its width every line seems to wrap.
        if scroll.contentView.bounds.width > CodeLook.scaled(100) {
            let isInFoot = last - letters > 1 || (model.problemIsInFoot && footWidth == scroll.bounds.width)
            footWidth = isInFoot ? scroll.bounds.width : nil
            if isInFoot != model.problemIsInFoot {
                model.problemIsInFoot = isInFoot
                if isInFoot, let plain = CodeLook.base()[.paragraphStyle] { storage.addAttribute(.paragraphStyle, value: plain, range: line) }
                paint()
            }
        }
        guard !model.problemIsInFoot else { return hideRow() }
        row.show(shownProblem.problem, canFix: model.isEditable && shownProblem.problem.fix != nil)
        let left = tv.textContainerOrigin.x
        row.frame = NSRect(
            x: left, y: bottom + CodeLook.scaled(7), width: max(0, min(row.fittingSize.width, tv.bounds.width - 2 * left)),
            height: CodeLook.scaled(30))
        row.isHidden = false
        // Under the last line the page itself keeps no room.
        let needed = row.frame.maxY + CodeLook.scaled(7)
        if abs(tv.heightForChips - needed) > 0.5 { tv.heightForChips = needed }
    }

    private func hideRow() {
        row.isHidden = true
        if let tv = textView, tv.heightForChips != 0 { tv.heightForChips = 0 }
    }

    /// Does what the sentence says, as one step that ⌘Z takes back. Nothing
    /// while the text is newer than the answer.
    @discardableResult
    func fix() -> Bool {
        guard let tv = textView, tv.isEditable, model.isChecked, let fix = model.report.error?.fix,
              NSMaxRange(fix.range) <= (tv.string as NSString).length else { return false }
        let caret = tv.selectedRange().location
        tv.breakUndoCoalescing()
        tv.insertText(fix.text, replacementRange: fix.range)
        tv.nameLastStep("Fix")
        tv.breakUndoCoalescing()
        let growth = (fix.text as NSString).length - fix.range.length
        tv.setSelectedRange(NSRange(location: caret > fix.range.location ? max(fix.range.location, caret + growth) : caret, length: 0))
        return true
    }

    // MARK: - Lines on screen

    /// `top` and `height` are of the letters, without the room between lines.
    struct Row { let line: Int; let top: CGFloat; let height: CGFloat }

    /// Where the letters of the row with this character begin. The box AppKit
    /// gives for an empty line has the room between lines above it as well,
    /// and the one of the last line break has the line after it: a line that
    /// has letters is measured by those.
    private func letterTop(at index: Int) -> CGFloat? {
        guard let tv = textView, let text = tv.textStorage?.mutableString, index < text.length else { return nil }
        var start = 0, end = 0
        text.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: index, length: 0))
        let place = end > start ? text.rangeOfComposedCharacterSequence(at: min(index, end - 1)) : NSRange(location: start, length: 1)
        guard let box = tv.rect(forCharacterRange: place) else { return nil }
        return max(box.minY, box.maxY - ContextTheme.naturalLine(CodeLook.font))
    }

    /// Where each line on screen starts, in the page's coordinates. A line
    /// that wraps has the place of its first row.
    func visibleLines(limit: Int = 400) -> [Row] {
        let wasBusy = isBusy
        isBusy = true
        defer { isBusy = wasBusy }
        guard let tv = textView, let storage = tv.textStorage else { return [] }
        let lines = highlighter.lines
        guard lines.utf16Length == storage.length else { return [] }
        guard let shown = tv.shownRange else { return [] }
        let first = lines.line(at: shown.location), last = lines.line(at: NSMaxRange(shown))
        var rows: [Row] = []
        let height = ContextTheme.naturalLine(CodeLook.font)
        for line in first...max(first, min(last, first + limit)) {
            let start = lines.starts[line]
            if start < storage.length, let top = letterTop(at: start) {
                rows.append(Row(line: line, top: top, height: height))
            } else if storage.length > 0, let before = letterTop(at: storage.length - 1) {
                // The empty line after the last line break.
                let isBelowSentence = !model.problemIsInFoot && problemLine(in: storage).map { NSMaxRange($0) == storage.length } == true
                let room = isBelowSentence ? CodeLook.problemRoom : 0
                rows.append(Row(line: line, top: before + CodeLook.lineHeight + room, height: height))
            } else if storage.length == 0 {
                rows.append(Row(line: line, top: tv.textContainerOrigin.y, height: height))
            }
        }
        return rows
    }

    /// The line the caret is on, from 0.
    var caretLine: Int { line(at: textView?.selectedRange().location ?? 0) }
    func line(at place: Int) -> Int { highlighter.lines.line(at: place) }

    // MARK: - Problems

    /// The check has a new answer.
    func reportChanged() {
        // The page is told of a key before the reader is: the edit follows
        // at once (`textChanged`) and paints, so the reader is not made again.
        if let storage = textView?.textStorage, highlighter.lines.utf16Length != storage.length { return }
        if model.isChecked {
            footWidth = nil
            shownProblem = model.report.error.flatMap { error in
                CodeLook.underline(error.range, textLength: highlighter.lines.utf16Length).map { (error, $0.location) }
            }
        }
        paint()
        refreshSides()
        if let error = model.report.error {
            let sentence = ProblemPopover.spoken(.init(problem: error, isError: true))
            guard announced != sentence, let textView else { return }
            announced = sentence
            NSAccessibility.post(
                element: textView, notification: .announcementRequested,
                userInfo: [.announcement: sentence, .priority: NSAccessibilityPriorityLevel.low.rawValue])
        } else {
            announced = nil
        }
    }

    /// Opens the list of problems, the first one chosen. False when there are none.
    @discardableResult
    func showProblems() -> Bool {
        model.checkAtOnce()
        guard let first = model.report.marks.first(where: \.isError) ?? model.report.marks.first else { return false }
        showProblems(at: first)
        return true
    }

    func showProblems(at mark: CodeReport.Mark) {
        guard let tv = textView, let storage = tv.textStorage else { return }
        go(to: mark)
        popover?.close()
        popover = nil
        guard tv.window != nil else { return }
        let anchor = CodeLook.underline(mark.problem.range, textLength: storage.length).flatMap(tv.rect(forCharacterRange:))
        let popover = NSPopover()
        popover.behavior = .transient
        let report = model.report
        popover.contentViewController = NSHostingController(rootView: ProblemPopover(
            report: report, onGo: { [weak self] in self?.go(to: $0) },
            onFix: model.isEditable && report.error?.fix != nil ? { [weak self] in
                self?.popover?.close()
                self?.fix()
            } : nil))
        popover.show(relativeTo: anchor ?? NSRect(x: tv.textContainerOrigin.x, y: tv.textContainerOrigin.y, width: 1, height: 16), of: tv, preferredEdge: .maxY)
        self.popover = popover
    }

    /// Puts the caret on a problem and brings it into view.
    func go(to mark: CodeReport.Mark) {
        guard let tv = textView, let storage = tv.textStorage,
              let under = CodeLook.underline(mark.problem.range, textLength: storage.length) else { return }
        tv.setSelectedRange(NSRange(location: under.location, length: 0))
        tv.scrollRangeToVisible(under)
        refreshSides()
    }

    // MARK: - Format

    /// Lays the JSON out again, as one edit that ⌘Z takes back. A file with an
    /// error is not touched; the problem is shown instead. False when this
    /// file has no Format.
    @discardableResult
    func format() -> Bool {
        guard let tv = textView else { return false }
        switch model.formatted(tv.page) {
        case .unavailable: return false
        case .refused:
            showProblems()
            return true
        case .text(let formatted):
            guard formatted != tv.page else { return true }
            tv.insertText(formatted, replacementRange: NSRange(location: 0, length: (tv.string as NSString).length))
            tv.nameLastStep("Format")
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            tv.scrollRangeToVisible(NSRange(location: 0, length: 0))
            return true
        }
    }

    func keyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // F8: the problems. ⇧⌥F: Format.
        if event.keyCode == 100, flags.isEmpty { return showProblems() }
        if event.keyCode == 3, flags == [.shift, .option] { return format() }
        return false
    }

    // MARK: - Context menu

    /// Put above the standard items when someone right-clicks the page.
    func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if !model.report.isEmpty {
            let item = NSMenuItem(title: "Show Problems", action: #selector(showProblemsFromMenu), keyEquivalent: String(UnicodeScalar(NSF8FunctionKey) ?? " "))
            item.keyEquivalentModifierMask = []
            item.target = self
            items.append(item)
        }
        if model.canFormat {
            let item = NSMenuItem(title: "Format JSON", action: #selector(formatFromMenu), keyEquivalent: "f")
            item.keyEquivalentModifierMask = [.shift, .option]
            item.target = self
            items.append(item)
        }
        if !items.isEmpty { items.append(.separator()) }
        return items
    }

    @objc private func showProblemsFromMenu() { showProblems() }
    @objc private func formatFromMenu() { format() }
}

extension CodeExtension {
    /// The first line stands 36 below the header, as on the design.
    static var inset: NSSize { NSSize(width: CodeLook.sideInset, height: CodeLook.scaled(36) + CodeLook.spareRoom / 2) }

    /// The page hands over what it still holds back.
    func takePage() {
        guard let tv = textView else { return }
        if tv.hasMarkedText() { tv.unmarkText() }
        tv.releaseMouse()
        tv.handOnWaitingEdit()
    }

    /// Text from elsewhere can't go in: an input method is composing, or the
    /// mouse is selecting or dragging text here.
    var isPageBusy: Bool { textView.map { $0.hasMarkedText() || $0.isMouseBusy } ?? false }

    /// Ties the page to its model. The model lets go only of its own page: a
    /// view that is made again is there before the old one goes.
    func connect() {
        guard let tv = textView else { return }
        tv.onChange = { [weak model] in
            model?.typed($0)
            model?.pageIsFree()
        }
        tv.onMouseUp = { [weak model] in model?.pageIsFree() }
        tv.onComposing = { [weak model] isComposing in if !isComposing { model?.pageIsFree() } }
        model.onAdopt = { [weak tv] in tv?.show($0, asStep: false) }
        model.onReport = { [weak self] in self?.reportChanged() }
        model.onShowProblems = { [weak self] in _ = self?.showProblems() }
        model.onFix = { [weak self] in self?.fix() }
        model.takePage = { [weak self] in self?.takePage() }
        model.isPageBusy = { [weak self] in self?.isPageBusy ?? false }
        model.page = self
    }

    func disconnect() {
        takePage()
        close()
        guard model.page === self else { return }
        model.onAdopt = { _ in }
        model.onReport = {}
        model.onShowProblems = {}
        model.onFix = {}
        model.takePage = {}
        model.isPageBusy = { false }
        model.page = nil
    }
}

/// The page itself: a scrolling text view in code mode, made once, with the
/// extension installed. It never touches the disk; the model saves.
struct CodeTextHost: NSViewRepresentable {
    let model: CodeFileModel

    func makeNSView(context: Context) -> NSScrollView {
        let tv = ContextTextView()
        tv.stylesAsMarkdown = false
        tv.titlesFirstLine = false
        tv.pagePlacement = false
        tv.isRichText = false
        tv.usesFontPanel = false
        tv.font = CodeLook.font
        tv.backgroundColor = .clear
        tv.insertionPointColor = ContextTheme.accent
        tv.selectedTextAttributes = [.backgroundColor: ContextTheme.accent.withAlphaComponent(0.3)]
        tv.isEditable = model.isEditable
        tv.isSelectable = true
        // Code is typed as it is: no smart anything.
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainerInset = CodeExtension.inset
        tv.setAccessibilityLabel("\(model.name), code")
        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let code = CodeExtension(model: model)
        tv.install([code] + CodePageParts.make(for: model), scroll: scroll)
        // Tab is a tab at the caret, not a list's indent; the prose page's list rules don't apply.
        tv.onIndent = { [weak tv] in
            guard let tv else { return }
            Self.indent($0, in: tv)
        }
        tv.contextMenuItems = { [weak code] in code?.menuItems() ?? [] }
        tv.load(model.text)
        // After the byte order mark, which has to stay the first of the file.
        tv.setSelectedRange(NSRange(location: model.text.utf16.first == 0xFEFF ? 1 : 0, length: 0))
        code.connect()
        // A page made again: the check has answered already.
        if model.isChecked { code.reportChanged() }
        context.coordinator.code = code
        context.coordinator.styleKey = ContextTheme.typographyKey
        return scroll
    }

    /// Tab puts a tab at the caret (or over the selection); Shift-Tab takes one
    /// tab, or up to four spaces, off the start of the line. Each is one undoable step.
    static func indent(_ direction: ChecklistItem.IndentDirection, in tv: ContextTextView) {
        guard tv.isEditable else { return }
        switch direction {
        case .in:
            tv.insertText("\t", replacementRange: tv.selectedRange())
        case .out:
            let text = tv.string as NSString
            let line = text.lineRange(for: NSRange(location: tv.selectedRange().location, length: 0))
            var length = 0
            if line.length > 0, text.character(at: line.location) == 0x09 {
                length = 1
            } else {
                while length < 4, length < line.length, text.character(at: line.location + length) == 0x20 { length += 1 }
            }
            guard length > 0 else { return }
            let caret = tv.selectedRange().location
            tv.insertText("", replacementRange: NSRange(location: line.location, length: length))
            tv.setSelectedRange(NSRange(location: max(line.location, caret - length), length: 0))
        }
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? ContextTextView else { return }
        if tv.isEditable != model.isEditable { tv.isEditable = model.isEditable }
        let key = ContextTheme.typographyKey
        guard context.coordinator.styleKey != key, !tv.hasMarkedText() else { return }
        context.coordinator.styleKey = key
        tv.insertionPointColor = ContextTheme.accent
        tv.selectedTextAttributes = [.backgroundColor: ContextTheme.accent.withAlphaComponent(0.3)]
        context.coordinator.code?.restyle()
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.code?.disconnect()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator {
        var code: CodeExtension?
        var styleKey: String?
    }
}
