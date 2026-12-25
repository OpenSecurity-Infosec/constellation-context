import ContextDomain
import Foundation

/// One "before | keys after" case. `|` marks the cursor (UTF-16 offset
/// being the length of the text before it).
struct VimTableCase {
    var name: String
    var before: String
    var keys: String
    var after: String
    var mode: VimMode? = nil
    /// 0-based inclusive line range shown in the viewport (H/M/L, Ctrl-d/u).
    var visibleLines: (Int, Int)? = nil
    var startingMode: VimMode = .normal
}

/// Minimal stand-in for the text view: applies effects in order, feeds
/// the updated text and selection back on the next key, mirrors
/// pass-through typing in insert mode, and keeps an undo stack grouped
/// the way `VimEffect.undoGroup` describes.
enum VimHarness {
    struct Outcome {
        var text: String
        var cursor: Int
        var mode: VimMode
        var engine: VimEngine
        var lastEffect: VimEffect?
        var effects: [VimEffect]
    }

    static func splitMarker(_ value: String) -> (text: String, offset: Int) {
        let ns = value as NSString
        let marker = ns.range(of: "|")
        guard marker.location != NSNotFound else { return (value, 0) }
        let text = ns.replacingCharacters(in: marker, with: "") as String
        return (text, marker.location)
    }

    static func run(
        before rawBefore: String,
        keys rawKeys: String,
        startingMode: VimMode = .normal,
        visibleLines: (Int, Int)? = nil
    ) -> Outcome {
        let (initialText, initialCursor) = splitMarker(rawBefore)
        var engine = VimEngine(startingMode: startingMode)
        var text = initialText
        var selection = NSRange(location: initialCursor, length: 0)
        var undoStack: [(String, NSRange)] = []
        var redoStack: [(String, NSRange)] = []
        var sessionActive = false
        var visualAnchor: Int?
        var effects: [VimEffect] = []

        var viewportRange: NSRange?
        if let visibleLines {
            viewportRange = visibleRange(in: initialText, lines: visibleLines)
        }

        for key in parseKeys(rawKeys) {
            let preText = text
            let preSelection = selection
            let preMode = engine.mode
            let effect = engine.handle(
                key, text: text, selection: selection, visibleRange: viewportRange)
            effects.append(effect)

            if effect.disposition == .undo {
                if let snapshot = undoStack.popLast() {
                    redoStack.append((text, selection))
                    text = snapshot.0
                    selection = snapshot.1
                }
                sessionActive = false
                continue
            }
            if effect.disposition == .redo {
                if let snapshot = redoStack.popLast() {
                    undoStack.append((text, selection))
                    text = snapshot.0
                    selection = snapshot.1
                }
                sessionActive = false
                continue
            }

            let willChangeByPassThrough =
                effect.disposition == .passThrough && preMode == .insert
            if !effect.edits.isEmpty || willChangeByPassThrough {
                if effect.undoGroup == .singleCommand {
                    undoStack.append((preText, preSelection))
                    redoStack.removeAll()
                    sessionActive = false
                } else if effect.undoGroup == .insertSession, !sessionActive {
                    undoStack.append((preText, preSelection))
                    redoStack.removeAll()
                    sessionActive = true
                }
            }

            for edit in effect.edits {
                let ns = text as NSString
                let loc = min(max(edit.range.location, 0), ns.length)
                let range = NSRange(
                    location: loc,
                    length: min(max(edit.range.length, 0), ns.length - loc))
                text = ns.replacingCharacters(in: range, with: edit.replacement) as String
            }
            if let sel = effect.selection {
                selection = sel
            } else if !effect.edits.isEmpty {
                selection.location = min(selection.location, (text as NSString).length)
                selection.length = 0
            }

            if effect.disposition == .passThrough {
                let doc = text as NSString
                switch key.key {
                case .character(let c) where preMode == .insert && !key.control:
                    let s = String(c)
                    let at = snapBoundary(doc, selection.location)
                    text = doc.replacingCharacters(
                        in: NSRange(location: at, length: 0), with: s) as String
                    selection = NSRange(location: at + (s as NSString).length, length: 0)
                    engine.noteInsertedText(s, at: at)
                case .enter where preMode == .insert:
                    let at = snapBoundary(doc, selection.location)
                    text = doc.replacingCharacters(
                        in: NSRange(location: at, length: 0), with: "\n") as String
                    selection = NSRange(location: at + 1, length: 0)
                    engine.noteInsertedText("\n", at: at)
                case .tab where preMode == .insert:
                    let at = snapBoundary(doc, selection.location)
                    text = doc.replacingCharacters(
                        in: NSRange(location: at, length: 0), with: "\t") as String
                    selection = NSRange(location: at + 1, length: 0)
                    engine.noteInsertedText("\t", at: at)
                case .backspace where preMode == .insert || preMode == .replace:
                    let end = snapBoundary(doc, selection.location)
                    if end > 0 {
                        let start = doc.rangeOfComposedCharacterSequence(
                            at: end - 1).location
                        text = doc.replacingCharacters(
                            in: NSRange(location: start, length: end - start),
                            with: "") as String
                        selection = NSRange(location: start, length: 0)
                    }
                case .deleteForward where preMode == .insert:
                    let at = snapBoundary(doc, selection.location)
                    if at < doc.length {
                        let r = doc.rangeOfComposedCharacterSequence(at: at)
                        text = doc.replacingCharacters(in: r, with: "") as String
                        selection = NSRange(location: at, length: 0)
                    }
                case .leftArrow, .rightArrow, .upArrow, .downArrow:
                    selection = move(doc, from: selection.location, key: key.key)
                case .home:
                    selection = NSRange(
                        location: lineStart(doc, selection.location), length: 0)
                case .end:
                    selection = NSRange(location: lineEnd(doc, selection.location), length: 0)
                default:
                    break
                }
            }

            if key.character == "o", preMode == .visual || preMode == .visualLine {
                visualAnchor = effectiveCursor(
                    text: preText, selection: preSelection, mode: preMode, anchor: visualAnchor)
            }
            if (engine.mode == .visual || engine.mode == .visualLine), preMode == .normal {
                visualAnchor = selection.location
            }
            if preMode == .visual || preMode == .visualLine,
               engine.mode == .visual || engine.mode == .visualLine {
                // anchor unchanged
            } else if engine.mode == .normal || engine.mode == .insert {
                if preMode == .visual || preMode == .visualLine { visualAnchor = nil }
            }
            if (preMode == .insert || preMode == .replace), engine.mode == .normal {
                sessionActive = false
            }
            _ = docLength(text)
        }

        let cursor = effectiveCursor(
            text: text, selection: selection, mode: engine.mode, anchor: visualAnchor)
        return Outcome(
            text: text, cursor: cursor, mode: engine.mode,
            engine: engine, lastEffect: effects.last, effects: effects)
    }

    static func docLength(_ s: String) -> Int { (s as NSString).length }

    static func effectiveCursor(text: String, selection: NSRange, mode: VimMode, anchor: Int?) -> Int {
        let doc = text as NSString
        if (mode == .visual || mode == .visualLine), selection.length > 0 {
            if let anchor, anchor == selection.location {
                let end = NSMaxRange(selection)
                return doc.rangeOfComposedCharacterSequence(at: end - 1).location
            }
            return doc.rangeOfComposedCharacterSequence(
                at: min(selection.location, max(doc.length - 1, 0))).location
        }
        let loc = min(max(selection.location, 0), doc.length)
        guard loc < doc.length else { return loc }
        return doc.rangeOfComposedCharacterSequence(at: loc).location
    }

    static func snapBoundary(_ doc: NSString, _ offset: Int) -> Int {
        let clamped = min(max(offset, 0), doc.length)
        guard clamped < doc.length else { return clamped }
        let start = doc.rangeOfComposedCharacterSequence(at: clamped).location
        return start <= clamped ? start : clamped
    }

    static func lineStart(_ doc: NSString, _ offset: Int) -> Int {
        var p = min(max(offset, 0), doc.length)
        while p > 0 {
            let prev = doc.rangeOfComposedCharacterSequence(at: p - 1).location
            if doc.character(at: prev) == 10 { break }
            p = prev
        }
        return p
    }

    static func lineEnd(_ doc: NSString, _ offset: Int) -> Int {
        var p = lineStart(doc, offset)
        while p < doc.length {
            if doc.character(at: p) == 10 { break }
            p = doc.rangeOfComposedCharacterSequence(at: p).location
                + doc.rangeOfComposedCharacterSequence(at: p).length
        }
        return p
    }

    static func move(_ doc: NSString, from offset: Int, key: VimKeyEvent.Key) -> NSRange {
        let at = snapBoundary(doc, offset)
        switch key {
        case .leftArrow:
            guard at > 0 else { return NSRange(location: at, length: 0) }
            return NSRange(
                location: doc.rangeOfComposedCharacterSequence(at: at - 1).location,
                length: 0)
        case .rightArrow:
            guard at < doc.length else { return NSRange(location: at, length: 0) }
            let r = doc.rangeOfComposedCharacterSequence(at: at)
            return NSRange(location: min(NSMaxRange(r), doc.length), length: 0)
        case .upArrow, .downArrow:
            let start = lineStart(doc, at)
            var column = 0
            var p = start
            while p < at {
                p += doc.rangeOfComposedCharacterSequence(at: p).length
                column += 1
            }
            let targetStart: Int?
            if key == .upArrow {
                targetStart = start > 0 ? lineStart(doc, start - 1) : nil
            } else {
                let end = lineEnd(doc, at)
                targetStart = end < doc.length ? end + 1 : nil
            }
            guard let ts = targetStart else { return NSRange(location: at, length: 0) }
            var dest = ts
            var remaining = column
            let destEnd = lineEnd(doc, ts)
            while remaining > 0, dest < destEnd {
                dest += doc.rangeOfComposedCharacterSequence(at: dest).length
                remaining -= 1
            }
            return NSRange(location: dest, length: 0)
        default:
            return NSRange(location: at, length: 0)
        }
    }

    static func visibleRange(in text: String, lines: (Int, Int)) -> NSRange {
        let doc = text as NSString
        var starts = [0]
        var i = 0
        while i < doc.length {
            if doc.character(at: i) == 10 { starts.append(i + 1) }
            i += 1
        }
        let first = starts.indices.contains(lines.0) ? starts[lines.0] : 0
        let lastIndex = min(lines.1, starts.count - 1)
        let lastStart = starts.indices.contains(lastIndex) ? starts[lastIndex] : doc.length
        let end = lineEnd(doc, lastStart)
        return NSRange(location: first, length: max(end - first, 0))
    }

    /// `<Esc>`, `<CR>`, `<C-d>`, `<Cmd-c>`, `<BS>`, `<Left>` ...; anything
    /// else is a literal character.
    static func parseKeys(_ raw: String) -> [VimKeyEvent] {
        var keys: [VimKeyEvent] = []
        var index = raw.startIndex
        while index < raw.endIndex {
            let ch = raw[index]
            if ch == "<", let close = raw[index...].firstIndex(of: ">") {
                let token = String(raw[raw.index(after: index)..<close])
                keys.append(key(token: token))
                index = raw.index(after: close)
            } else {
                keys.append(VimKeyEvent(character: ch))
                index = raw.index(after: index)
            }
        }
        return keys
    }

    static func key(token: String) -> VimKeyEvent {
        if token.hasPrefix("C-"), token.count == 3 {
            return VimKeyEvent(character: token.last!, control: true)
        }
        if token.hasPrefix("Cmd-"), token.count == 5 {
            return VimKeyEvent(character: token.last!, command: true)
        }
        switch token {
        case "Esc": return .escape
        case "CR", "Enter": return .enter
        case "BS", "Backspace": return .backspace
        case "Del", "Delete": return VimKeyEvent(key: .deleteForward)
        case "Tab": return .tab
        case "Left": return VimKeyEvent(key: .leftArrow)
        case "Right": return VimKeyEvent(key: .rightArrow)
        case "Up": return VimKeyEvent(key: .upArrow)
        case "Down": return VimKeyEvent(key: .downArrow)
        case "Home": return VimKeyEvent(key: .home)
        case "End": return VimKeyEvent(key: .end)
        case "PageUp": return VimKeyEvent(key: .pageUp)
        case "PageDown": return VimKeyEvent(key: .pageDown)
        default: return VimKeyEvent(character: token.first ?? " ")
        }
    }
}
