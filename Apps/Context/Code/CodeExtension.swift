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
    /// How many times the reader was made again from the whole text: on a new
    /// text, or when it fell behind. Typing must not add to it.
    private(set) var rebuilds = 0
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
        paint()
        ruler?.refresh()
        scheduleMore()
    }

    func selectionChanged(_ range: NSRange) { ruler?.needsDisplay = true }

    /// After an edit the page tells the extension through `textChanged`; a
    /// call for the whole page is a new text, or a new look.
    func styling(storage: NSTextStorage, lines: NSRange?) {
        guard lines == nil else { return }
        highlighter = CodeHighlighter(language: model.language, text: storage.string)
        rebuilds += 1
        storage.beginEditing()
        storage.setAttributes(CodeLook.base(), range: NSRange(location: 0, length: storage.length))
        storage.endEditing()
        textView?.typingAttributes = CodeLook.base()
        paint()
        ruler?.refresh()
        scheduleMore()
    }

    /// The text or the look changed (a theme, a text size): colors again.
    func restyle() {
        guard let textView else { return }
        textView.font = ContextTheme.monoFont
        textView.refreshStyling()
    }

    // MARK: - Painting

    /// Scrolling inside what is painted needs only the ruler.
    private func moved() {
        if let shown = textView?.shownRange, painted.location != NSNotFound,
           NSIntersectionRange(shown, painted) == shown, screenIsFinal {
            ruler?.refresh()
            return
        }
        paint()
        ruler?.refresh()
    }

    /// The characters to color: the screen, a margin, whole lines.
    private func paintedRange(in storage: NSTextStorage) -> NSRange {
        let whole = NSRange(location: 0, length: storage.length)
        let shown = textView?.shownRange ?? NSRange(location: 0, length: min(storage.length, 4000))
        let wide = NSIntersectionRange(
            NSRange(location: max(0, shown.location - Self.margin), length: shown.length + 2 * Self.margin), whole)
        let lines = storage.mutableString.lineRange(for: wide)
        // A line of a million letters is painted by the piece around the screen.
        return lines.length <= Self.longestPainted ? lines : wide
    }

    /// Sets the colors of what is on screen. Display attributes only.
    func paint() {
        guard !isClosed, let storage = textView?.textStorage else { return }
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
        for token in tokens {
            let part = NSIntersectionRange(token.range, NSRange(location: 0, length: storage.length))
            guard part.length > 0, token.kind != .plain else { continue }
            storage.addAttribute(.foregroundColor, value: CodeLook.color(token.kind), range: part)
        }
        for mark in model.report.marks {
            guard let under = CodeLook.underline(mark.problem.range, textLength: storage.length),
                  NSIntersectionRange(under, range).length > 0 else { continue }
            let style = NSUnderlineStyle.single.rawValue | (mark.isError ? NSUnderlineStyle.thick.rawValue : NSUnderlineStyle.patternDash.rawValue)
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

    // MARK: - Lines on screen

    struct Row { let line: Int; let top: CGFloat; let height: CGFloat }

    /// Where each line on screen starts, in the page's coordinates. A line
    /// that wraps has the place of its first row.
    func visibleLines(limit: Int = 400) -> [Row] {
        guard let tv = textView, let storage = tv.textStorage else { return [] }
        let lines = highlighter.lines
        guard lines.utf16Length == storage.length else { return [] }
        let visible = tv.visibleRect
        let x = tv.textContainerOrigin.x
        let first = lines.line(at: tv.characterIndexForInsertion(at: NSPoint(x: x, y: visible.minY)))
        let last = lines.line(at: tv.characterIndexForInsertion(at: NSPoint(x: x, y: visible.maxY)))
        var rows: [Row] = []
        for line in first...max(first, min(last, first + limit)) {
            let start = lines.starts[line]
            if start < storage.length, let rect = tv.rect(forCharacterRange: NSRange(location: start, length: 1)) {
                rows.append(Row(line: line, top: rect.minY, height: rect.height))
            } else if storage.length > 0, let before = tv.rect(forCharacterRange: NSRange(location: storage.length - 1, length: 1)) {
                // The empty line after the last line break.
                rows.append(Row(line: line, top: before.maxY, height: before.height))
            } else if storage.length == 0 {
                rows.append(Row(line: line, top: tv.textContainerOrigin.y, height: ContextTheme.monoFont.boundingRectForFont.height))
            }
        }
        return rows
    }

    /// The line the caret is on, from 0.
    var caretLine: Int { highlighter.lines.line(at: textView?.selectedRange().location ?? 0) }

    // MARK: - Problems

    /// The check has a new answer.
    func reportChanged() {
        // The page is told of a key before the reader is: the edit follows
        // at once (`textChanged`) and paints, so the reader is not made again.
        if let storage = textView?.textStorage, highlighter.lines.utf16Length != storage.length { return }
        paint()
        ruler?.refresh()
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
        guard let first = model.report.marks.first(where: \.isError) ?? model.report.marks.first else { return false }
        showProblems(at: first)
        return true
    }

    func showProblems(at mark: CodeReport.Mark) {
        guard let tv = textView, let storage = tv.textStorage else { return }
        go(to: mark)
        popover?.close()
        let anchor = CodeLook.underline(mark.problem.range, textLength: storage.length).flatMap(tv.rect(forCharacterRange:))
        let popover = NSPopover()
        popover.behavior = .transient
        let report = model.report
        popover.contentViewController = NSHostingController(rootView: ProblemPopover(report: report) { [weak self] in self?.go(to: $0) })
        popover.show(relativeTo: anchor ?? NSRect(x: tv.textContainerOrigin.x, y: tv.textContainerOrigin.y, width: 1, height: 16), of: tv, preferredEdge: .maxY)
        self.popover = popover
    }

    /// Puts the caret on a problem and brings it into view.
    func go(to mark: CodeReport.Mark) {
        guard let tv = textView, let storage = tv.textStorage,
              let under = CodeLook.underline(mark.problem.range, textLength: storage.length) else { return }
        tv.setSelectedRange(NSRange(location: under.location, length: 0))
        tv.scrollRangeToVisible(under)
        ruler?.refresh()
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
        tv.font = ContextTheme.monoFont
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
        tv.textContainerInset = NSSize(width: 14, height: 18)
        tv.setAccessibilityLabel("\(model.name), code")
        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let code = CodeExtension(model: model)
        tv.install([code], scroll: scroll)
        tv.onChange = { [weak model] in model?.typed($0) }
        // Tab is a tab at the caret, not a list's indent; the prose page's list rules don't apply.
        tv.onIndent = { [weak tv] in
            guard let tv else { return }
            Self.indent($0, in: tv)
        }
        tv.contextMenuItems = { [weak code] in code?.menuItems() ?? [] }
        tv.load(model.text)
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        model.onAdopt = { [weak tv] in tv?.show($0, asStep: false) }
        model.onReport = { [weak code] in code?.reportChanged() }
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
        coordinator.code?.close()
        coordinator.code?.model.onAdopt = { _ in }
        coordinator.code?.model.onReport = {}
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator {
        var code: CodeExtension?
        var styleKey: String?
    }
}
