import Foundation

/// The note as the engine reads and edits it.
///
/// Reading goes through a small window that is refilled as the engine moves,
/// so a key press in a large note never copies the note. Edits stay in
/// memory next to the untouched original, and come out at the end as one
/// replacement, however many steps a macro took.
///
/// Offsets are UTF-16. The text is lines separated by breaks (`\n`, or
/// `\r\n` as one break), exactly as a text view shows it: after a final
/// newline there is one more, empty, line. The offset of a line's break (or
/// the end of the text) is the line's *end*, the place insert mode can be
/// and normal mode can't.
final class VimText {
    private let base: NSString
    /// `base[..<head]` and `base[tail...]` are unchanged; `middle` is
    /// everything between them.
    private var head = 0
    private var tail = 0
    private var middle: [UInt16] = []
    private(set) var isEdited = false
    private(set) var length: Int

    private static let windowSize = 4096
    private let window: UnsafeMutablePointer<UInt16>
    private var windowStart = 0
    private var windowEnd = 0
    private var lastRead = -1

    /// How much text has been read or moved, so a macro can be stopped
    /// before it keeps the app busy.
    private(set) var work = 0

    init(_ base: NSString) {
        self.base = base
        length = base.length
        window = .allocate(capacity: Self.windowSize)
    }

    deinit { window.deallocate() }

    // MARK: Reading

    /// The code unit at `offset`, or 0 outside the text.
    @inline(__always)
    func unit(_ offset: Int) -> UInt16 {
        if offset >= windowStart, offset < windowEnd { return window[offset - windowStart] }
        return load(offset)
    }

    @inline(never)
    private func load(_ offset: Int) -> UInt16 {
        guard offset >= 0, offset < length else { return 0 }
        windowStart = offset / Self.windowSize * Self.windowSize
        windowEnd = min(windowStart + Self.windowSize, length)
        copy(windowStart..<windowEnd, to: window)
        // Again the same part after an edit there: only copied, hardly read.
        work += (windowEnd - windowStart) / (windowStart == lastRead ? 8 : 1)
        lastRead = windowStart
        return window[offset - windowStart]
    }

    private func copy(_ range: Range<Int>, to target: UnsafeMutablePointer<UInt16>) {
        guard isEdited else {
            base.getCharacters(target, range: NSRange(range))
            return
        }
        let middleEnd = head + middle.count
        var at = range.lowerBound
        if at < head {
            let end = min(range.upperBound, head)
            base.getCharacters(target, range: NSRange(at..<end))
            at = end
        }
        if at < range.upperBound, at < middleEnd {
            let end = min(range.upperBound, middleEnd)
            middle.withUnsafeBufferPointer { source in
                guard let from = source.baseAddress else { return }
                (target + (at - range.lowerBound)).update(from: from + (at - head), count: end - at)
            }
            at = end
        }
        if at < range.upperBound {
            let shift = tail - middleEnd
            base.getCharacters(target + (at - range.lowerBound), range: NSRange((at + shift)..<(range.upperBound + shift)))
        }
    }

    func units(_ range: Range<Int>) -> [UInt16] {
        let range = range.clamped(to: 0..<length)
        guard !range.isEmpty else { return [] }
        work += range.count
        return [UInt16](unsafeUninitializedCapacity: range.count) { buffer, count in
            if let start = buffer.baseAddress { copy(range, to: start) }
            count = range.count
        }
    }

    func string(_ range: Range<Int>) -> String {
        String(decoding: units(range), as: UTF16.self)
    }

    /// The first code point of the character at `offset`.
    @inline(__always)
    func scalar(_ offset: Int) -> UInt32 {
        let first = unit(offset)
        if first & 0xFC00 == 0xD800 {
            let second = unit(offset + 1)
            if second & 0xFC00 == 0xDC00 {
                return 0x10000 + (UInt32(first) - 0xD800) << 10 + (UInt32(second) - 0xDC00)
            }
        }
        return UInt32(first)
    }

    // MARK: Lines

    /// Whether `offset` is the end of a line: its break, or the text's end.
    @inline(__always)
    func isLineEnd(_ offset: Int) -> Bool {
        if offset >= length { return true }
        let unit = unit(offset)
        return unit == 10 || (unit == 13 && self.unit(offset + 1) == 10)
    }

    /// Length of the break at a line end: 1, 2, or 0 at the end of the text.
    func breakLength(_ lineEnd: Int) -> Int {
        lineEnd >= length ? 0 : (unit(lineEnd) == 13 ? 2 : 1)
    }

    func lineStart(_ offset: Int) -> Int {
        var at = min(offset, length)
        // Between the two halves of `\r\n` still belongs to the line before.
        if at > 0, at < length, unit(at) == 10, unit(at - 1) == 13 { at -= 1 }
        while at > 0, unit(at - 1) != 10 { at -= 1 }
        return at
    }

    /// Tells without walking to the start, which may be far.
    @inline(__always)
    func isLineStart(_ offset: Int) -> Bool { offset <= 0 || unit(offset - 1) == 10 }

    func lineEnd(_ offset: Int) -> Int {
        var at = max(offset, 0)
        while at < length, unit(at) != 10 { at += 1 }
        if at > 0, at < length, unit(at - 1) == 13 { at -= 1 }
        return at
    }

    /// Start of the next line, or nil on the last one.
    func nextLine(_ offset: Int) -> Int? {
        let end = lineEnd(offset)
        return end < length ? end + breakLength(end) : nil
    }

    /// Start of the line before, or nil on the first one.
    func previousLine(_ offset: Int) -> Int? {
        let start = lineStart(offset)
        return start > 0 ? lineStart(start - 1) : nil
    }

    func isLastLine(_ offset: Int) -> Bool { lineEnd(offset) >= length }
    func isEmptyLine(_ offset: Int) -> Bool { isLineEnd(offset) && isLineStart(offset) }

    /// Start of the line `count` lines further on, stopping at the last.
    /// Also returns how many lines it could go.
    func line(_ count: Int, after offset: Int) -> (start: Int, moved: Int) {
        var start = lineStart(offset), moved = 0
        while moved < count, let next = nextLine(start) {
            start = next
            moved += 1
        }
        return (start, moved)
    }

    func line(_ count: Int, before offset: Int) -> (start: Int, moved: Int) {
        var start = lineStart(offset), moved = 0
        while moved < count, let previous = previousLine(start) {
            start = previous
            moved += 1
        }
        return (start, moved)
    }

    /// How many line breaks `range` holds.
    func breaks(in range: Range<Int>) -> Int {
        var count = 0
        for at in range where unit(at) == 10 { count += 1 }
        return count
    }

    /// Whether the line has only blanks, or nothing.
    func isBlankLine(_ offset: Int) -> Bool { isLineEnd(firstNonBlank(offset)) }

    /// First character of the line that is not a space or tab, or its end.
    func firstNonBlank(_ offset: Int) -> Int { skipBlanks(lineStart(offset)) }

    func skipBlanks(_ offset: Int) -> Int {
        var at = offset
        while isBlank(at) { at += 1 }
        return at
    }

    @inline(__always)
    func isBlank(_ offset: Int) -> Bool {
        let unit = unit(offset)
        return unit == 32 || unit == 9
    }

    // MARK: Characters

    /// Code units that never join the character before them. Two in a row
    /// are always two characters, which settles nearly all text without
    /// asking Foundation.
    @inline(__always)
    private static func standsAlone(_ unit: UInt16) -> Bool {
        if unit < 0x300 { return true }
        switch unit {
        case 0x370...0x482, 0x48A...0x58F, 0x2010...0x2027, 0x2030...0x205E, 0x3001...0x3029,
             0x3041...0x3096, 0x309B...0x30FF, 0x4E00...0x9FFF, 0xFF01...0xFF9D:
            return true
        default:
            return false
        }
    }

    /// Whether a character surely starts at `offset`. False means unsure.
    @inline(__always)
    private func surelyStarts(_ offset: Int) -> Bool {
        let before = unit(offset - 1), after = unit(offset)
        let plainBefore = Self.standsAlone(before)
        if plainBefore, Self.standsAlone(after) { return true }
        // An emoji before: only marks, joiners and modifiers attach to it.
        let emojiBefore = before & 0xFC00 == 0xDC00 && (0xD83C...0xD83E).contains(unit(offset - 2))
        guard plainBefore || emojiBefore else { return false }
        if Self.standsAlone(after) { return true }
        switch after {
        case 0xD83D, 0xD83E: return true
        case 0xD83C:
            let low = unit(offset + 1)
            if (0xDFFB...0xDFFF).contains(low) { return false }
            return plainBefore || !(0xDDE6...0xDDFF).contains(low)
        default: return false
        }
    }

    /// The whole character that covers `offset`, asked of Foundation, which
    /// is also what the text view goes by.
    private func character(covering offset: Int) -> Range<Int> {
        var range: Range<Int>
        if !isEdited {
            range = Range(base.rangeOfComposedCharacterSequence(at: offset)) ?? offset..<(offset + 1)
        } else {
            var low = offset, high = offset + 1
            while low > 0, offset - low < 1024, !surelyStarts(low) { low -= 1 }
            if unit(low) & 0xFC00 == 0xDC00 { low = max(low - 1, 0) }
            while high < length, high - offset < 1024, !surelyStarts(high) { high += 1 }
            let part = string(low..<high) as NSString
            let found = part.rangeOfComposedCharacterSequence(at: min(offset - low, max(part.length - 1, 0)))
            range = (low + found.location)..<(low + found.location + found.length)
        }
        // A line break is never part of a character.
        if range.lowerBound < offset, isLineEnd(range.lowerBound) { range = (range.lowerBound + breakLength(range.lowerBound))..<range.upperBound }
        return range
    }

    /// Offset after the character at `offset`, which is not a line end.
    @inline(__always)
    func next(_ offset: Int) -> Int {
        let step = offset + (unit(offset) & 0xFC00 == 0xD800 && unit(offset + 1) & 0xFC00 == 0xDC00 ? 2 : 1)
        if step >= length { return length }
        if surelyStarts(step) { return step }
        return max(character(covering: offset).upperBound, offset + 1)
    }

    /// Offset of the character before `offset`, which is not a line start.
    @inline(__always)
    func previous(_ offset: Int) -> Int {
        let step = offset - (unit(offset - 1) & 0xFC00 == 0xDC00 && unit(offset - 2) & 0xFC00 == 0xD800 ? 2 : 1)
        if step <= 0 { return 0 }
        if surelyStarts(step) { return step }
        return min(character(covering: offset - 1).lowerBound, offset - 1)
    }

    /// `offset` itself, or the start of the character it is inside.
    func snap(_ offset: Int) -> Int {
        if offset <= 0 { return 0 }
        if offset >= length { return length }
        if unit(offset) == 10, unit(offset - 1) == 13 { return offset - 1 }
        if isLineEnd(offset) || unit(offset - 1) == 10 || surelyStarts(offset) { return offset }
        return character(covering: offset).lowerBound
    }

    /// The last character of the line, or its start when it is empty.
    func lastCharacter(_ offset: Int) -> Int {
        let end = lineEnd(offset)
        return isLineStart(end) ? end : previous(end)
    }

    /// Kind of character at `offset`; a line end counts as blank.
    @inline(__always)
    func kind(_ offset: Int, big: Bool = false) -> Int {
        if isLineEnd(offset) { return 0 }
        let kind = VimCharacters.kind(scalar(offset))
        return big && kind != 0 ? 1 : kind
    }

    // MARK: Columns

    static let tabWidth = 4

    @inline(__always)
    private func width(_ offset: Int, column: Int) -> Int {
        let unit = unit(offset)
        if unit == 9 { return Self.tabWidth - column % Self.tabWidth }
        return unit >= 32 && unit < 127 ? 1 : VimCharacters.width(scalar(offset))
    }

    /// Column where the character at `offset` begins, and its width.
    func column(_ offset: Int) -> (start: Int, width: Int) {
        var at = lineStart(offset), column = 0
        while at < offset {
            column += width(at, column: column)
            at = next(at)
        }
        return (column, isLineEnd(offset) ? 1 : width(offset, column: column))
    }

    /// The character covering `column` in the line, or the line's end when
    /// it is shorter.
    func offset(column target: Int, inLine offset: Int) -> Int {
        var at = lineStart(offset), column = 0
        if target == .max { return lineEnd(offset) }
        while !isLineEnd(at) {
            column += width(at, column: column)
            if column > target { return at }
            at = next(at)
        }
        return at
    }

    // MARK: Stepping across lines

    enum Step { case sameLine, lineEnd, newLine, blocked }

    /// One character on; a line's end counts as a place, then the next line.
    @inline(__always)
    func forward(_ at: inout Int) -> Step {
        if isLineEnd(at) {
            guard at < length else { return .blocked }
            at += breakLength(at)
            return .newLine
        }
        at = next(at)
        return isLineEnd(at) ? .lineEnd : .sameLine
    }

    @inline(__always)
    func backward(_ at: inout Int) -> Step {
        guard at > 0 else { return .blocked }
        if unit(at - 1) == 10 {
            at -= at > 1 && unit(at - 2) == 13 ? 2 : 1
            return .newLine
        }
        at = previous(at)
        return .sameLine
    }

    /// Like `forward`, but doesn't stop at the end of a line with text.
    func forwardSkippingEnd(_ at: inout Int) -> Step {
        let step = forward(&at)
        if step == .lineEnd { return forward(&at) }
        return step
    }

    func backwardSkippingEnd(_ at: inout Int) -> Step {
        let step = backward(&at)
        if step == .newLine, !isLineStart(at) { return backward(&at) }
        return step
    }

    // MARK: Editing

    func replace(_ range: Range<Int>, with units: [UInt16]) {
        if !isEdited {
            isEdited = true
            head = range.lowerBound
            tail = range.upperBound
            middle = units
        } else {
            include(range)
            // What is behind the change has to move over.
            if units.count != range.count { work += (head + middle.count - range.upperBound) / 8 }
            middle.replaceSubrange((range.lowerBound - head)..<(range.upperBound - head), with: units)
        }
        length += units.count - range.count
        windowStart = 0
        windowEnd = 0
        work += units.count + 64
    }

    /// Grows `middle` until it covers `range`.
    private func include(_ range: Range<Int>) {
        if range.lowerBound < head {
            var front = [UInt16](repeating: 0, count: head - range.lowerBound)
            base.getCharacters(&front, range: NSRange(range.lowerBound..<head))
            middle.insert(contentsOf: front, at: 0)
            head = range.lowerBound
            work += middle.count
        }
        let end = head + middle.count
        if range.upperBound > end {
            var back = [UInt16](repeating: 0, count: range.upperBound - end)
            base.getCharacters(&back, range: NSRange(tail..<(tail + back.count)))
            middle.append(contentsOf: back)
            tail += back.count
            work += back.count
        }
    }

    /// Every change since the start as one replacement, or nil. Its edges
    /// never fall inside a character, before or after.
    func takeEdit() -> VimEdit? {
        guard isEdited else { return nil }
        func splits(_ at: Int) -> Bool {
            at > 0 && at < base.length && base.rangeOfComposedCharacterSequence(at: at).location != at
        }
        while splits(head) || snap(head) != head { include((head - 1)..<head) }
        while splits(tail) || snap(head + middle.count) != head + middle.count {
            let end = head + middle.count
            include(end..<(end + 1))
        }
        // The same text again is no change.
        if middle.count == tail - head, isUnchanged { return nil }
        return VimEdit(range: NSRange(head..<tail), replacement: String(decoding: middle, as: UTF16.self))
    }

    private var isUnchanged: Bool {
        var part = [UInt16](repeating: 0, count: Self.windowSize)
        for start in stride(from: 0, to: middle.count, by: part.count) {
            let count = min(part.count, middle.count - start)
            base.getCharacters(&part, range: NSRange(location: head + start, length: count))
            if part[..<count] != middle[start..<(start + count)] { return false }
        }
        return true
    }

    /// Line breaks in the text as it was.
    func originalBreaks(in range: Range<Int>) -> Int {
        range.reduce(0) { $0 + (base.character(at: $1) == 10 ? 1 : 0) }
    }

    /// Back to the original.
    func revert() {
        isEdited = false
        middle = []
        length = base.length
        windowStart = 0
        windowEnd = 0
    }
}
