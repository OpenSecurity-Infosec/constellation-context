import AppKit

/// How the overlay's page shows a note an AI made: the front matter takes no
/// room and the caret stays out of it, and the files it was made from are
/// linked below the last line. The text itself, and so the file, is whole.
///
/// The front matter stays in the text storage, so every place in the text is
/// the place in the file. Its lines are only set so small that they vanish.
/// Nothing the person does can change what they can't see: such an edit is
/// refused. The Library shows it as it is, and there it can be edited.
extension ContextTextView {
    /// How much of the text is to be left out right now.
    func headerToHide() -> Int {
        guard hidesMadeHeader, stylesAsMarkdown, let text = textStorage?.mutableString else { return 0 }
        let length = NoteOrigin.hiddenLength(in: text)
        guard length > 0 else { return 0 }
        // In Vim the caret may go there, and then it shows.
        if vim != nil, selectedRange().location < length { return 0 }
        // What an AI would change must be seen to be kept.
        if held?.marks.contains(where: { $0.old.location < length }) == true { return 0 }
        return length
    }

    /// Whether an edit would change front matter that isn't shown. A command
    /// or an AI's answer the person accepted may put in the whole text anew.
    func touchesHiddenHeader(_ range: NSRange, byHand: Bool) -> Bool {
        // Selection has already moved during gg; the reveal is deferred.
        if byHand, range.location < collapsedHeader { return true }
        // A Vim operator can reach a different line without ever placing
        // the caret there. Require the source to have been revealed first.
        if byHand, vim != nil, let storage = textStorage, range.location < storage.length {
            let touched = NSRange(location: range.location, length: min(max(1, range.length), storage.length - range.location))
            var collapsed = false
            storage.enumerateAttribute(.collapsedSource, in: touched) { value, _, stop in
                if value != nil { collapsed = true; stop.pointee = true }
            }
            if collapsed { return true }
        }
        let hidden = headerToHide()
        guard hidden > 0, range.location < hidden else { return false }
        return byHand || range.location > 0 || range.length < hidden
    }

    /// The same selection without the hidden part.
    func outsideHiddenHeader(_ ranges: [NSValue]) -> [NSValue] {
        guard hidesMadeHeader, vim == nil, ranges.contains(where: { $0.rangeValue.location != NSNotFound }) else { return ranges }
        let hidden = headerToHide()
        guard hidden > 0, ranges.contains(where: { $0.rangeValue.location < hidden }) else { return ranges }
        let moved = ranges.map(\.rangeValue).map { range in
            let start = max(range.location, hidden)
            return NSRange(location: start, length: max(0, NSMaxRange(range) - start))
        }
        let full = moved.filter { $0.length > 0 }
        return (full.isEmpty ? Array(moved.prefix(1)) : full).map { NSValue(range: $0) }
    }

    /// Display attributes only.
    func collapse(_ header: Int, in storage: NSTextStorage) {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 0.01
        style.maximumLineHeight = 0.01
        storage.beginEditing()
        storage.setAttributes([
            .font: NSFont.systemFont(ofSize: 0.01), .foregroundColor: NSColor.clear, .paragraphStyle: style,
        ], range: NSRange(location: 0, length: header))
        storage.endEditing()
        // However small the type, the lines take a few points together.
        guard let layout = textLayoutManager, let body = layout.location(layout.documentRange.location, offsetBy: header),
              let above = NSTextRange(location: layout.documentRange.location, end: layout.location(body, offsetBy: 1) ?? body) else { return }
        layout.ensureLayout(for: above)
        layout.enumerateTextSegments(in: NSTextRange(location: body), type: .standard, options: [.rangeNotRequired]) { [weak self] _, frame, _, _ in
            self?.headerRoom = frame.minY
            return false
        }
    }

    // MARK: - Made from

    /// Reads the front matter again. The files are looked up only when the
    /// list, or the look, has changed.
    func refreshSources(always: Bool = false) {
        guard let actions = sourceActions, let text = textStorage?.mutableString else { return }
        let sources = NoteOrigin(text)?.sources ?? []
        guard always || sources != shownSources else {
            if sourcesRow != nil { needsLayout = true }
            return
        }
        shownSources = sources
        guard !sources.isEmpty else {
            sourcesRow?.removeFromSuperview()
            sourcesRow = nil
            heightForSources = 0
            return
        }
        let row = sourcesRow ?? MadeFromRow()
        if sourcesRow == nil {
            sourcesRow = row
            addSubview(row)
        }
        row.show(actions.find(sources), open: actions.open)
        needsLayout = true
    }

    /// Below the last line and whatever lies on the page there: a change an AI
    /// would make, or a faded suggestion.
    func placeSources() {
        guard let row = sourcesRow, let container = textContainer, let bottom = lastLineBottom() else { return }
        var top = bottom
        for view in subviews where !view.isHidden && view !== row {
            if view is HeldChip { top = max(top, view.frame.maxY) }
            if view is PageLayer { top = view.subviews.filter { !$0.isHidden }.reduce(top) { max($0, $1.frame.maxY) } }
        }
        let width = container.size.width
        let frame = NSRect(x: textContainerOrigin.x, y: (top + MadeFromRow.gap).rounded(), width: width, height: row.arrange(width: width))
        if row.frame != frame { row.frame = frame }
        let height = frame.maxY + ZenMetrics.textBottomExtra
        if abs(heightForSources - height) > 0.5 { heightForSources = height }
    }

    private func lastLineBottom() -> CGFloat? {
        guard let layout = textLayoutManager, let storage = textStorage else { return nil }
        let end = layout.documentRange.endLocation
        // Places are guesses until everything above is laid out. In a very
        // long note that takes too long, and the guess is mended on the way down.
        let isLong = storage.length > 50_000
        layout.ensureLayout(for: isLong ? NSTextRange(location: end) : layout.documentRange)
        var bottom: CGFloat?
        layout.enumerateTextSegments(in: NSTextRange(location: end), type: .standard, options: [.rangeNotRequired]) { _, frame, _, _ in
            bottom = frame.maxY
            return false
        }
        if isLong { bottom = max(bottom ?? 0, layout.usageBoundsForTextContainer.maxY) }
        return bottom.map { $0 + textContainerOrigin.y }
    }
}
