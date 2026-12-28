import AppKit
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault

/// What the list over a tag shows, worked out apart from any view.
@MainActor
enum TagSkills {
    /// A tag that brings something, and the skills it brings.
    struct Choice: Equatable {
        /// Without its #.
        var tag: String
        var skills: [Skill]
    }

    struct Skill: Equatable {
        var name: String
        var short: String
    }

    /// The tag being typed: from its # to the caret, which is at its end.
    struct Token: Equatable {
        var range: NSRange
        /// Without the #, as typed.
        var fragment: String
    }

    static let mostTags = 5

    static func token(in text: NSString, caret: Int) -> Token? {
        guard caret > 0, caret <= text.length else { return nil }
        if caret < text.length, isTagUnit(text.character(at: caret)) { return nil }
        var start = caret
        while start > 0, caret - start <= 100, isTagUnit(text.character(at: start - 1)) { start -= 1 }
        guard start > 0, start < caret, text.character(at: start - 1) == 0x23 else { return nil }
        start -= 1
        if start > 0 {
            guard let before = UnicodeScalar(text.character(at: start - 1)), CharacterSet.whitespacesAndNewlines.contains(before) else { return nil }
        }
        let fragment = text.substring(with: NSRange(location: start + 1, length: caret - start - 1))
        guard fragment.first?.isLetter == true, !isCode(text, at: start), !isFrontMatter(text, at: start) else { return nil }
        return Token(range: NSRange(location: start, length: caret - start), fragment: fragment)
    }

    static func isTagUnit(_ unit: unichar) -> Bool {
        // Half of a letter that takes two.
        guard let scalar = UnicodeScalar(unit) else { return true }
        return CharacterSet.alphanumerics.contains(scalar) || "_-/".unicodeScalars.contains(scalar)
    }

    /// In a fence, or after an open ` on its line.
    private static func isCode(_ text: NSString, at index: Int) -> Bool {
        let line = text.lineRange(for: NSRange(location: index, length: 0))
        let before = text.substring(with: NSRange(location: line.location, length: index - line.location))
        return before.count(where: { $0 == "`" }) % 2 == 1 || WriterExtension.isInFence(text, caret: index)
    }

    private static func isFrontMatter(_ text: NSString, at index: Int) -> Bool {
        guard text.hasPrefix("---") else { return false }
        return MarkdownDocument(parsing: text as String).header.map { index < ($0 as NSString).length } ?? false
    }

    /// The tags that begin with what is typed and bring a skill; the tag as it
    /// is typed first. A tag that brings nothing is not in the list, and then
    /// there is no list.
    static func choices(_ fragment: String, among skills: [SkillEntry]) -> [Choice] {
        let typed = SkillFile.cleanTag(fragment)
        guard !typed.isEmpty else { return [] }
        let rules = skills.compactMap(\.rule)
        let known = Set(rules.flatMap(\.tags)).filter { $0.hasPrefix(typed) && $0 != typed }.sorted { ($0.count, $0) < ($1.count, $1) }
        return ([typed] + known).compactMap { tag -> Choice? in
            let names = Set(SkillMatcher.bringing(tag: tag, among: rules).map(\.name))
            let brought = skills.filter { names.contains($0.name) }
            return brought.isEmpty ? nil : Choice(tag: tag, skills: brought.map { Skill(name: $0.name, short: $0.short) })
        }.prefix(mostTags).map(\.self)
    }

    /// The note's text up to `end` with these skills switched off in it, or on
    /// again. Every other line of the front matter stays as it is.
    static func switched(_ text: String, off: Set<String>, on: Set<String>) -> String {
        var document = MarkdownDocument(parsing: text)
        let key = document.existingKey(matching: ["skills-off"]) ?? "skills-off"
        func name(_ item: String) -> String { item.trimmingCharacters(in: CharacterSet(charactersIn: "[]# \"'")) }
        let had = document.list(for: key)
        var list = had.filter { !on.contains(name($0)) }
        list += off.subtracting(list.map(name)).sorted()
        guard list != had else { return text }
        document.setList(list.isEmpty ? nil : list, for: key)
        // Two bare lines are left when this was all there was.
        if list.isEmpty, document.yaml?.allSatisfy(\.isWhitespace) == true { return document.body }
        return document.text
    }

    /// The front matter alone: a long note is not read through for each key.
    static func skillsOff(in text: NSString) -> Set<String> {
        guard text.hasPrefix("---") else { return [] }
        let end = text.range(of: "\n---", options: .literal, range: NSRange(location: 3, length: text.length - 3))
        guard end.location != NSNotFound else { return [] }
        let header = text.substring(to: NSMaxRange(text.lineRange(for: NSRange(location: NSMaxRange(end), length: 0))))
        return Set(IndexReader.facts(path: "", text: header).skillsOff)
    }

    static func count(_ notes: Int, isMore: Bool) -> String {
        notes == 0 ? "new" : "in \(notes.formatted())\(isMore ? "+" : "") note\(notes == 1 && !isMore ? "" : "s")"
    }
}

/// Board 43: while a tag is typed, what it brings along, before it is picked.
/// Drawn on the page layer; the text changes only when the person picks, in
/// one step for ⌘Z. A tag that stands there whole brings its skills already,
/// so a tick then is written at once: nothing that ends the list (another
/// line, another note, Esc, quitting) can lose it.
@MainActor
final class TagSkillsExtension: EditorExtension {
    private weak var textView: ContextTextView?
    private var layer: PageLayer?
    let list = TagSkillsList()
    let footer = TagSkillsFooter()
    /// Tests give their own; the app asks by the page's vault.
    private let shelfFor: @MainActor (URL) -> SkillShelf?

    private var token: TagSkills.Token?
    /// Put away for this tag, until the caret has left it.
    private var isQuiet = false
    private var isTyped = false
    private var skills: (at: Date, root: URL, entries: [SkillEntry])?
    private var counts: [String: String] = [:]
    private var reading: Task<Void, Never>?
    private var countReading: Task<Void, Never>?
    private var monitor = KeyMonitor()
    private var scrolling = NoticeBox()
    /// Skills the note's text has switched off. `list.off` differs only while
    /// the tag is not whole.
    private var wasOff: Set<String> = []
    private var willSave = false
    private var isWriting = false

    init(_ shelfFor: @escaping @MainActor (URL) -> SkillShelf? = { SkillShelves.shelf(for: $0) }) { self.shelfFor = shelfFor }

    var isOpen: Bool { !list.isHidden }
    var isOffering: Bool { isOpen }

    func install(textView: ContextTextView, scroll: NSScrollView) {
        self.textView = textView
        let layer = PageLayer(over: textView)
        self.layer = layer
        for view in [footer, list] as [NSView] {
            view.isHidden = true
            layer.addSubview(view)
        }
        list.onPick = { [weak self] in self?.pick(tag: $0) }
        list.onToggle = { [weak self] in self?.toggle($0) }
        list.onMark = { [weak self] in
            self?.sayWhatGoes()
            self?.save()
        }
        list.onSize = { [weak self] in self?.place() }
        // Vim takes Return and the arrows before an extension is asked.
        monitor.token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.beforeVim(event) ?? false } ? nil : event
        }
        scrolling.token = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
    }

    // MARK: - What the page tells it

    func textChanged(edit: TextEdit) {
        // One key's worth: not a paste, an undo of a lot, or another program.
        isTyped = edit.changes.count == 1 && edit.changes.allSatisfy { $0.new.count <= 2 && $0.old.count <= 40 }
        look()
    }

    func selectionChanged(_ range: NSRange) { look() }
    func laidOut() { place() }

    private func look() {
        // In the middle of its own edit the caret is nowhere yet.
        guard !isWriting else { return }
        guard let view = textView, let storage = view.textStorage, view.stylesAsMarkdown, !view.hasMarkedText(),
              view.selectedRange().length == 0, view.vim.map({ $0.engine.mode == .insert }) ?? true,
              isTyped || isOpen, let root = root(), let shelf = shelfFor(root),
              let now = TagSkills.token(in: storage.mutableString, caret: view.selectedRange().location) else { return close() }
        if now != token {
            isQuiet = isQuiet && token?.range.location == now.range.location
            token = now
        }
        guard !isQuiet else { return hide() }
        read(shelf, root)
        show(shelf)
    }

    /// The vault of the note on the page, when an AI could be given that note.
    private func root() -> URL? {
        guard let editor = textView?.heldPage?.openEditor, let note = editor.note, let file = editor.notes.url(of: note) else { return nil }
        if case .note(.clipboard, _) = note { return nil }
        let vault = editor.notes.workspace().vault
        guard let path = vault.relativePath(of: file), !path.hasPrefix("Skills/") else { return nil }
        return vault.root
    }

    /// Looked at again after a few seconds, away from the main thread.
    private func read(_ shelf: SkillShelf, _ root: URL) {
        if let skills, skills.root == root, Date().timeIntervalSince(skills.at) < 5 { return }
        if let skills, skills.root != root { self.skills = nil }
        guard reading == nil else { return }
        reading = Task { [weak self] in
            let found = await shelf.tagSkills()
            guard let self else { return }
            reading = nil
            skills = (Date(), root, found ?? [])
            if !isOpen { counts = [:] }
            look()
        }
    }

    private func show(_ shelf: SkillShelf) {
        guard let token, let skills, let view = textView else { return hide() }
        let choices = TagSkills.choices(token.fragment, among: skills.entries)
        guard !choices.isEmpty, let text = view.textStorage?.mutableString else { return hide() }
        // What the text says, also after ⌘Z, and what is ticked but not in it.
        let off = TagSkills.skillsOff(in: text)
        if !isOpen {
            footer.isKept = !mayBeRead()
            list.off = off
        } else if off != wasOff {
            list.off = off.union(list.off.subtracting(wasOff)).subtracting(wasOff.subtracting(list.off))
        }
        wasOff = off
        list.show(choices, counts: counts)
        (list.isHidden, footer.isHidden) = (false, false)
        sayWhatGoes()
        place()
        count(shelf)
        // "#ret" was ticked and is "#retest" now.
        if isWhole, changes != nil { saveSoon() }
    }

    /// The chosen tag stands in the text, letter for letter.
    private var isWhole: Bool { token.map { SkillFile.cleanTag($0.fragment) } == list.chosenTag }

    /// Not at once: the page is in the middle of telling about an edit.
    private func saveSoon() {
        guard !willSave else { return }
        willSave = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.willSave = false
                self.save()
            }
        }
    }

    private func mayBeRead() -> Bool {
        guard let editor = textView?.heldPage?.openEditor, let note = editor.note, let text = textView?.string else { return false }
        return ContextWindowController.mayRead(text, of: editor.notes.url(of: note), in: editor.notes.workspace().vault)
    }

    private func count(_ shelf: SkillShelf) {
        guard countReading == nil, let next = list.choices.map(\.tag).first(where: { counts[$0] == nil }) else { return }
        countReading = Task { [weak self] in
            let found = await shelf.notes(tagged: next)
            guard let self else { return }
            countReading = nil
            counts[next] = found.map { TagSkills.count($0.count, isMore: $0.isMore) } ?? ""
            list.counts = counts
            if isOpen { count(shelf) }
        }
    }

    private func place() {
        guard isOpen, let view = textView, let token, let box = view.rect(forCharacterRange: token.range),
              let visible = view.enclosingScrollView?.contentView.bounds else { return }
        let size = NSSize(width: min(TagSkillsList.width, visible.width - 16), height: list.wantedHeight)
        let x = min(max(visible.minX + 8, box.minX), visible.maxX - size.width - 8)
        // Above the line only when there is more room there.
        let below = visible.maxY - box.maxY - 12, above = box.minY - 12 - visible.minY
        let y = below < size.height && above > below ? box.minY - 12 - size.height : box.maxY + 12
        let frame = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        if list.frame != frame { list.frame = frame }
        let column = view.textContainerOrigin.x + (view.textContainer?.lineFragmentPadding ?? 0)
        let foot = NSRect(x: column, y: visible.maxY - TagSkillsFooter.height, width: max(80, view.bounds.width - 2 * column), height: TagSkillsFooter.height)
        if footer.frame != foot { footer.frame = foot }
        // Nothing under the list or over it.
        footer.isHidden = foot.minY < frame.maxY + 8 && foot.maxY > frame.minY
    }

    private func hide() { (list.isHidden, footer.isHidden) = (true, true) }

    private func close() {
        hide()
        (token, isQuiet, isTyped) = (nil, false, false)
    }

    // MARK: - Keys

    func keyDown(_ event: NSEvent) -> Bool { handle(event) }

    func escape() -> Bool {
        guard isOpen else { return false }
        save()
        isQuiet = true
        hide()
        // In Vim the same press goes on to Normal.
        return textView?.vim == nil
    }

    func beforeVim(_ event: NSEvent) -> Bool {
        guard isOpen, let view = textView, view.vim != nil, event.window === view.window, view.window?.firstResponder === view, !view.hasMarkedText() else { return false }
        return handle(event)
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard isOpen, let token, event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        switch event.keyCode {
        case 125: list.move(1); return true
        case 126: list.move(-1); return true
        case 36, 76, 48:
            if let skill = list.markedSkill, event.keyCode != 48 { toggle(skill.name); return true }
            // Tab takes the tag from a skill's row too.
            guard let tag = list.chosenTag else { return false }
            if isWhole {
                // The tag is there already: Return is a new line again.
                save()
                isQuiet = true
                hide()
                return event.keyCode == 48
            }
            pick(tag: tag)
            return true
        case 49 where list.markedSkill != nil:
            if let skill = list.markedSkill { toggle(skill.name) }
            return true
        default:
            // Any key that ends the tag or leaves it.
            if let unit = event.characters?.utf16.first, unit != 0x7F, !TagSkills.isTagUnit(unit) { save() }
            return false
        }
    }

    private var changes: (off: Set<String>, on: Set<String>)? {
        let shown = list.shownSkills
        let off = list.off.subtracting(wasOff).intersection(shown), on = wasOff.subtracting(list.off).intersection(shown)
        return off.isEmpty && on.isEmpty ? nil : (off, on)
    }

    private func toggle(_ skill: String) {
        if list.off.contains(skill) { list.off.remove(skill) } else { list.off.insert(skill) }
        sayWhatGoes()
        save()
    }

    private func sayWhatGoes() { footer.isEmpty = list.shownSkills.isSubset(of: list.off) }

    /// The ticks under a tag that is there already. The list stays.
    private func save() {
        guard isOpen, isWhole, let view = textView, let token, let changes, NSMaxRange(token.range) <= (view.string as NSString).length, !view.hasMarkedText() else { return }
        let end = NSMaxRange(token.range), before = (view.string as NSString).substring(to: end)
        replace(NSRange(location: 0, length: end), with: TagSkills.switched(before, off: changes.off, on: changes.on), "Skills for This Note")
        look()
    }

    /// The tag goes in whole, and with it what was unticked for this note.
    private func pick(tag: String) {
        guard let view = textView, let token, NSMaxRange(token.range) <= (view.string as NSString).length else { return }
        // Before anything moves: closing forgets both.
        let changes = changes, text = view.string as NSString
        var range = token.range, new = "#" + tag
        // What was typed stays as it was typed.
        if token.fragment.lowercased() == tag { new = "#" + token.fragment }
        if let changes {
            // Text after the tag has no part in it: only the front matter does.
            let before = text.substring(to: token.range.location)
            new = TagSkills.switched(before, off: changes.off, on: changes.on) + new
            range = NSRange(location: 0, length: NSMaxRange(token.range))
        }
        isQuiet = true
        hide()
        guard text.substring(with: range) != new else { return }
        replace(range, with: new, "Tag")
        // The picked tag is under the caret now: it is not offered again.
        self.token = view.textStorage.flatMap { TagSkills.token(in: $0.mutableString, caret: view.selectedRange().location) }
        isQuiet = true
        hide()
    }

    /// One step for ⌘Z, of its own.
    private func replace(_ range: NSRange, with new: String, _ name: String) {
        guard let view = textView else { return }
        isWriting = true
        defer { isWriting = false }
        let clip = view.enclosingScrollView?.contentView, place = clip?.bounds.origin
        view.closeUndoStep()
        view.breakUndoCoalescing()
        view.writeForThem { view.insertText(new, replacementRange: range) }
        // The text that was written again took the look of its first letter,
        // and the page restyles only the lines that say something else.
        // Meanwhile it was taller too, and may have scrolled to the caret.
        if range.location == 0 {
            view.refreshStyling()
            if let clip, let place {
                clip.scroll(to: place)
                view.enclosingScrollView?.reflectScrolledClipView(clip)
                view.scrollRangeToVisible(view.selectedRange())
            }
        }
        view.nameLastStep(name)
        view.closeUndoStep()
        view.breakUndoCoalescing()
    }
}

/// Stops listening when the page goes.
private final class KeyMonitor: @unchecked Sendable {
    var token: Any?
    deinit { if let token { NSEvent.removeMonitor(token) } }
}

private final class NoticeBox: @unchecked Sendable {
    var token: NSObjectProtocol?
    deinit { if let token { NotificationCenter.default.removeObserver(token) } }
}
