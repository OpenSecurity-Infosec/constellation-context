import AppKit
import ContextDomain

/// While someone writes on a page of finished writing (`PageLook`), the
/// paragraphs around theirs step back, as on boards 37 to 39. It begins with a
/// key and ends with the pointer, a scroll or a selection, always softly.
///
/// The words are not touched: see-through sheets in the page's colour lie over
/// them, below everything else that is drawn on the page (chips, suggestions,
/// tables of notes), and let every click through. VoiceOver doesn't know them.
@MainActor
final class WritingFocus: NSObject, EditorExtension {
    /// What the person has set in System Settings → Accessibility.
    struct Needs: Equatable {
        /// VoiceOver is on, or more contrast is asked for: nothing steps back.
        var everythingClear: Bool
        var noMotion: Bool

        @MainActor static var now: Needs {
            let space = NSWorkspace.shared
            return Needs(everythingClear: space.isVoiceOverEnabled || space.accessibilityDisplayShouldIncreaseContrast, noMotion: space.accessibilityDisplayShouldReduceMotion)
        }
    }

    static let duration: TimeInterval = 0.25

    private weak var view: ContextTextView?
    private let needs: () -> Needs
    private(set) var isOn = false
    /// Over what is around the paragraph, over the one the caret left a moment
    /// ago, and going from the one it came to.
    private var around: [WritingVeil] = []
    private let left = WritingVeil(), came = WritingVeil()
    /// Where the caret's paragraph begins, and the one it was in before.
    private var here: Int?, last: Int?
    private var moves = 0
    private var lastKey: TimeInterval = 0
    private let pointer = HeldPointer()
    private var pointerWas: NSPoint?
    private nonisolated(unsafe) var watches: [NSObjectProtocol] = []
    private var focusWatch: NSKeyValueObservation?, voiceWatch: NSKeyValueObservation?
    private weak var window: NSWindow?

    init(needs: @escaping () -> Needs = { Needs.now }) {
        self.needs = needs
        super.init()
    }

    deinit { watches.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) } }

    func install(textView: ContextTextView, scroll: NSScrollView) {
        view = textView
        around = [WritingVeil(), WritingVeil()]
        for veil in around + [left, came] {
            veil.alphaValue = 0
            veil.isHidden = true
            textView.addSubview(veil)
        }
        pointer.view = textView
        pointer.moved = { [weak self] point in self?.pointed(at: point) }
        textView.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: pointer))
        let center = NotificationCenter.default
        watches = [
            center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.end() } },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated { if let self, window === self.view?.window { self.end() } }
            },
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self, self.needs().everythingClear { self.end() } }
            },
        ]
        // The notification above doesn't come for VoiceOver.
        voiceWatch = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self, self.needs().everythingClear { self.end() } } }
        }
    }

    // MARK: - When

    func keyDown(_ event: NSEvent) -> Bool {
        lastKey = event.timestamp
        return false
    }

    func textChanged(edit: TextEdit) {
        here = here.map { edit.place(of: $0, lineStart: false) }
        last = last.map { edit.place(of: $0, lineStart: false) }
        if ProcessInfo.processInfo.systemUptime - lastKey < 1 { begin() }
        follow()
    }

    func selectionChanged(_ range: NSRange) {
        guard isOn else { return }
        if range.length > 0 { end() } else { follow() }
    }

    func styling(storage: NSTextStorage, lines: NSRange?) {
        guard let view else { return }
        // Another note, in which nobody has written yet, or no page of writing
        // any more.
        if view.isUntouched { lastKey = 0 }
        if view.isUntouched || !view.look.isWriting { end(animated: false) }
    }

    func laidOut() { place() }

    private func pointed(at point: NSPoint?) {
        // The page moves under a pointer that lies still, too.
        let now = NSEvent.mouseLocation
        defer { pointerWas = now }
        guard isOn, let was = pointerWas, hypot(now.x - was.x, now.y - was.y) > 1 else { return }
        // With ⌥ held it is a paragraph being stretched, or a circle drawn.
        if NSEvent.modifierFlags.contains(.option) { return }
        end()
    }

    private func begin() {
        guard !isOn, let view, view.look.isWriting, view.selectedRange().length == 0, let window = view.window, window.firstResponder === view, !needs().everythingClear else { return }
        isOn = true
        pointerWas = NSEvent.mouseLocation
        if self.window !== window {
            self.window = window
            focusWatch = window.observe(\.firstResponder) { [weak self] _, _ in
                MainActor.assumeIsolated { if let self, self.isOn, self.view?.window?.firstResponder !== self.view { self.end() } }
            }
        }
        (here, last) = (current, nil)
        // What is left of the last time goes on from there.
        place()
        fade(around, to: 1)
    }

    func end(animated: Bool = true) {
        guard isOn || !animated && around.contains(where: { !$0.isHidden }) else { return }
        isOn = false
        fade(around + [left, came], to: 0, animated: animated)
    }

    /// The caret is in another paragraph: that one comes to the front while
    /// the one before it steps back.
    private func follow() {
        guard isOn, let next = current, next != here else { return }
        last = needs().noMotion ? nil : here
        here = next
        guard last != nil else { return place() }
        moves += 1
        let move = moves
        left.alphaValue = 0
        came.alphaValue = 1
        place()
        fade([left], to: 1)
        fade([came], to: 0)
        // From then on the sheets around it are over all of the others.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.moves == move, self.isOn else { return }
                self.last = nil
                self.place()
            }
        }
    }

    private var current: Int? { view.flatMap { paragraph(at: $0.selectedRange().location)?.location } }

    private func paragraph(at place: Int) -> NSRange? {
        guard let text = view?.textStorage?.mutableString else { return nil }
        return text.paragraphRange(for: NSRange(location: min(place, text.length), length: 0))
    }

    private func fade(_ veils: [WritingVeil], to alpha: CGFloat, animated: Bool = true) {
        if alpha > 0 { veils.forEach { $0.isHidden = $0.frame.isEmpty } }
        guard animated, !needs().noMotion else {
            for veil in veils {
                veil.alphaValue = alpha
                if alpha == 0 { veil.isHidden = true }
            }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.duration
            for veil in veils { veil.animator().alphaValue = alpha }
        }
        guard !isOn else { return }
        moves += 1
        let move = moves
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.moves == move, !self.isOn else { return }
                (self.around + [self.left, self.came]).forEach { $0.isHidden = true }
            }
        }
    }

    // MARK: - Where

    /// Where a paragraph is, the room around its lines included.
    private func box(of range: NSRange) -> (top: CGFloat, bottom: CGFloat)? {
        guard let view, let layout = view.textLayoutManager, let start = layout.location(layout.documentRange.location, offsetBy: range.location) else { return nil }
        let origin = view.textContainerOrigin.y
        if range.length == 0 {
            // The empty line at the end of the page.
            guard let top = view.top(of: range.location) else { return nil }
            return (top, top + view.look.line)
        }
        guard let frame = layout.textLayoutFragment(for: start)?.layoutFragmentFrame else { return nil }
        return (frame.minY + origin, frame.maxY + origin)
    }

    private func place() {
        guard isOn, let view, let here = here.flatMap(paragraph).flatMap(box) else { return }
        // The title always stays.
        let text = view.textStorage?.mutableString ?? NSMutableString()
        let title = CanvasTypography.titleRange(in: text).flatMap(box)
        let top = min(title?.bottom ?? 0, here.top), width = view.bounds.width, foot = view.bounds.height
        func sheet(_ from: CGFloat, _ to: CGFloat) -> NSRect { NSRect(x: 0, y: from.rounded(), width: width, height: max(0, to.rounded() - from.rounded())) }
        var parts = [sheet(top, here.top), sheet(here.bottom, foot)]
        came.put(last == nil || here.top < top ? .zero : sheet(here.top, here.bottom))
        if let old = last.flatMap(paragraph).flatMap(box), old.bottom > top {
            let there = sheet(max(old.top, top), old.bottom)
            left.put(there)
            // The sheets go around both.
            parts = old.top < here.top
                ? [sheet(top, there.minY), sheet(there.maxY, here.top), sheet(here.bottom, foot)] : [sheet(top, here.top), sheet(here.bottom, there.minY), sheet(there.maxY, foot)]
        } else {
            left.put(.zero)
        }
        while around.count < parts.count {
            let veil = WritingVeil()
            veil.alphaValue = around.first?.alphaValue ?? 1
            view.addSubview(veil, positioned: .above, relativeTo: around.last)
            around.append(veil)
        }
        for (index, veil) in around.enumerated() { veil.put(index < parts.count ? parts[index] : .zero) }
    }

    /// The sheets that lie over the page now, for tests.
    var sheets: [NSRect] { isOn ? (around + [left]).filter { !$0.isHidden && !$0.frame.isEmpty }.map(\.frame).sorted { $0.minY < $1.minY } : [] }
}

/// One see-through sheet in the page's colour.
final class WritingVeil: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }

    func put(_ frame: NSRect) {
        if self.frame != frame { self.frame = frame }
        let isHidden = frame.isEmpty
        if self.isHidden != isHidden { self.isHidden = isHidden }
    }

    override func draw(_ dirtyRect: NSRect) {
        Self.color(in: ContextTheme.current, dark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua).setFill()
        // What is to be drawn can be more than the sheet.
        bounds.intersection(dirtyRect).fill()
    }

    /// The boards' words have about half of their strength. In a theme where
    /// that is too faint to read, they keep more.
    static func color(in theme: ColorTheme, dark: Bool) -> NSColor {
        let page = ContextTheme.resolved(.window, in: theme, dark: dark), words = ContextTheme.resolved(.text, in: theme, dark: dark)
        var part: CGFloat = 0.47
        while part > 0.1, contrast(mix(page, over: words, part), page) < 4.5 { part -= 0.02 }
        return page.withAlphaComponent(part)
    }

    static func mix(_ top: NSColor, over color: NSColor, _ part: CGFloat) -> NSColor {
        func one(_ get: (NSColor) -> CGFloat) -> CGFloat { get(top) * part + get(color) * (1 - part) }
        return NSColor(srgbRed: one(\.redComponent), green: one(\.greenComponent), blue: one(\.blueComponent), alpha: 1)
    }

    /// As the web's guidelines count it.
    static func contrast(_ one: NSColor, _ other: NSColor) -> CGFloat {
        func light(_ color: NSColor) -> CGFloat {
            func part(_ value: CGFloat) -> CGFloat { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            return 0.2126 * part(color.redComponent) + 0.7152 * part(color.greenComponent) + 0.0722 * part(color.blueComponent)
        }
        let pair = [light(one), light(other)]
        return ((pair.max() ?? 0) + 0.05) / ((pair.min() ?? 0) + 0.05)
    }
}
