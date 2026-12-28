import AppKit
import ContextDomain

/// What the editor does by itself while someone writes: typewriter scroll,
/// spelling, list indent with Tab. Display and caret only; the text changes
/// only by the person's own edit.
extension ContextTextView {
    // MARK: - Switches

    func followEditorSwitches() {
        applyEditorSwitches()
        switchesWatch = NotificationCenter.default.addObserver(forName: EditorSwitches.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyEditorSwitches() }
        }
    }

    /// Makes the page do what `general.typewriterScroll` and `general.spelling`
    /// say. Cheap when nothing changed, so it can run on every render.
    func applyEditorSwitches() {
        let spelling = EditorSwitches.spelling
        if isContinuousSpellCheckingEnabled != spelling { isContinuousSpellCheckingEnabled = spelling }
        // Grammar and the corrections that rewrite text are not asked for.
        if isGrammarCheckingEnabled { isGrammarCheckingEnabled = false }
        if isAutomaticSpellingCorrectionEnabled { isAutomaticSpellingCorrectionEnabled = false }
        // macOS has these two on. They change text nobody typed: a "---" that
        // opens a note's front matter became one long dash, and with that
        // `private: true` was no longer read. Curly quotes break it, and code.
        if isAutomaticDashSubstitutionEnabled { isAutomaticDashSubstitutionEnabled = false }
        if isAutomaticQuoteSubstitutionEnabled { isAutomaticQuoteSubstitutionEnabled = false }
        let room = EditorSwitches.typewriterScroll ? typewriterRoomHeight : 0
        guard abs(room - typewriterRoom) > 0.5 else { return }
        typewriterRoom = room
        placePage()
        if room > 0 { typewrite() }
    }

    /// Half the window: room for the last line to reach the typing height.
    private var typewriterRoomHeight: CGFloat {
        (enclosingScrollView?.contentSize.height ?? 0) * 0.5
    }

    // MARK: - Typewriter scroll

    /// Where the caret's line stays, down from the top of what is visible.
    private var typewriterHeight: CGFloat {
        (enclosingScrollView?.contentSize.height ?? 0) * 0.4
    }

    /// Scrolls so that the caret's line is at the typing height. Near the top
    /// of the page there is nothing above to scroll to, and the line stays
    /// where it is until it passes that height.
    func typewrite() {
        guard window != nil, let scroll = enclosingScrollView, !hasMarkedText() else { return }
        typewriteCount += 1
        // Places far down are guesses until everything above is laid out.
        if let layout = textLayoutManager, let end = layout.location(layout.documentRange.location, offsetBy: selectedRange().location),
           let above = NSTextRange(location: layout.documentRange.location, end: end) {
            layout.ensureLayout(for: above)
        }
        guard let top = self.top(of: selectedRange().location) else { return }
        let clip = scroll.contentView
        let off = top - clip.bounds.minY - typewriterHeight
        guard abs(off) > 0.5 else { return }
        var bounds = clip.bounds
        bounds.origin.y = (bounds.origin.y + off).rounded()
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }

    // MARK: - Tab in a table

    /// Tab goes to the next cell of the table the caret is in, and Shift-Tab to
    /// the last one. False outside a table, where Tab is as before.
    func moveToCell(forward: Bool) -> Bool {
        guard stylesAsMarkdown, selectedRange().length == 0, let place = quiet.tables.cell(from: selectedRange().location, forward: forward) else { return false }
        setSelectedRange(NSRange(location: place, length: 0))
        scrollRangeToVisible(selectedRange())
        return true
    }

    // MARK: - Tab on a list line

    /// Tab nests the list line the caret is on by two spaces; Shift-Tab takes
    /// two (or what there is) away. One undoable edit each. False on a line
    /// that is not a list item, which then gets a tab as before.
    func indentListLine(_ direction: ChecklistItem.IndentDirection) -> Bool {
        guard selectedRange().length == 0, let text = textStorage?.mutableString else { return false }
        let line = text.lineRange(for: NSRange(location: selectedRange().location, length: 0))
        let content = text.substring(with: line)
        guard Self.isListLine(content) else { return false }
        let caret = selectedRange().location
        switch direction {
        case .in:
            insertText("  ", replacementRange: NSRange(location: line.location, length: 0))
            setSelectedRange(NSRange(location: caret + 2, length: 0))
        case .out:
            let spaces = content.prefix { $0 == " " }.count
            guard spaces > 0 else { return true }
            let taken = min(2, spaces)
            insertText("", replacementRange: NSRange(location: line.location, length: taken))
            setSelectedRange(NSRange(location: max(line.location, caret - taken), length: 0))
        }
        return true
    }

    static func isListLine(_ line: String) -> Bool {
        let rest = line.drop { $0 == " " }
        if let first = rest.first, "-*+".contains(first) { return rest.dropFirst().first == " " }
        let digits = rest.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count < 10 else { return false }
        let after = rest.dropFirst(digits.count)
        return (after.first == "." || after.first == ")") && after.dropFirst().first == " "
    }
}
