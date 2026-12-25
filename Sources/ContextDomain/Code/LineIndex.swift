import Foundation

/// Line starts as UTF-16 offsets, for line numbers and JSON error places.
///
/// A break is LF, CRLF (one break) or CR alone. `starts[0]` is always 0;
/// a break at the very end adds a final empty line, so `line(of:)` of the
/// total length is the last line. Offsets are UTF-16 units, as `NSTextView`
/// and `NSRange` use.
public struct LineIndex: Sendable, Equatable {
    /// UTF-16 offset of the first unit of each line, in order.
    public let starts: [Int]
    /// UTF-16 length of the text this index was built from.
    public let utf16Length: Int

    public init(text: String) {
        self.init(units: Array(text.utf16))
    }

    public init(units: [UInt16]) {
        utf16Length = units.count
        starts = Self.starts(in: units)
    }

    init(starts: [Int], utf16Length: Int) {
        self.starts = starts
        self.utf16Length = utf16Length
    }

    public var lineCount: Int { starts.count }

    static func starts(in units: [UInt16]) -> [Int] {
        var result = [0]
        var i = 0
        while i < units.count {
            if units[i] == 10 {
                result.append(i + 1)
                i += 1
            } else if units[i] == 13 {
                if i + 1 < units.count, units[i + 1] == 10 { i += 1 }
                result.append(i + 1)
                i += 1
            } else {
                i += 1
            }
        }
        return result
    }

    /// A new index after one edit, exact for LF, CRLF and CR, including
    /// breaks formed or merged at the edit's edges. `newUnits` is the
    /// whole text after the edit (the editor has it); only the window
    /// from the line before the edit to the line after it is rescanned.
    public func updated(editRange: NSRange, replacementUnits: [UInt16], newUnits: [UInt16]) -> LineIndex {
        let lo = max(0, min(editRange.location, utf16Length))
        let hi = max(lo, min(editRange.location + max(0, editRange.length), utf16Length))
        let delta = newUnits.count - utf16Length
        // Start rescanning at the line containing the unit before the
        // edit, so a CR there can merge with what follows the edit.
        let regionStart: Int
        if lo == 0 {
            regionStart = 0
        } else {
            regionStart = starts[line(ofUTF16Offset: lo - 1)]
        }
        // End at the first old line start past the edit (or the end).
        var boundaryOld = utf16Length
        for start in starts where start > hi { boundaryOld = start; break }
        let regionEnd = boundaryOld + delta

        var result: [Int] = []
        result.reserveCapacity(starts.count + 2)
        for start in starts where start <= regionStart { result.append(start) }
        var i = regionStart
        let scanEnd = min(max(regionEnd, regionStart), newUnits.count)
        while i < scanEnd {
            let unit = newUnits[i]
            if unit == 10 {
                if result.last != i + 1 { result.append(i + 1) }
                i += 1
            } else if unit == 13 {
                var next = i + 1
                if next < newUnits.count, newUnits[next] == 10 { next += 1 }
                if next <= regionEnd, result.last != next { result.append(next) }
                i = next
            } else {
                i += 1
            }
        }
        for start in starts where start > boundaryOld {
            let shifted = start + delta
            if result.last != shifted { result.append(shifted) }
        }
        if result.isEmpty { result = [0] }
        if result[0] != 0 { result.insert(0, at: 0) }
        return LineIndex(starts: result, utf16Length: newUnits.count)
    }

    /// Convenience for callers holding the new text as a `String`.
    public func updated(editRange: NSRange, newText: String) -> LineIndex {
        let units = Array(newText.utf16)
        // Replacement length follows from the length change.
        let replCount = units.count - (utf16Length - max(0, editRange.length))
        let clamped = max(0, replCount)
        let lo = max(0, min(editRange.location, utf16Length))
        let slice = Array(units[lo..<min(units.count, lo + clamped)])
        return updated(editRange: editRange, replacementUnits: slice, newUnits: units)
    }

    /// 0-based line containing a UTF-16 offset. An offset on a break
    /// belongs to the line it ends; the total length belongs to the last line.
    public func line(ofUTF16Offset offset: Int) -> Int {
        let clamped = max(0, min(offset, utf16Length))
        var lo = 0
        var hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= clamped { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// 1-based line and 1-based column (UTF-16 units from the line start)
    /// for an offset. A tab counts as one column unit.
    public func lineColumn(ofUTF16Offset offset: Int) -> (line: Int, column: Int) {
        let line = line(ofUTF16Offset: offset)
        let clamped = max(0, min(offset, utf16Length))
        return (line + 1, clamped - starts[line] + 1)
    }

    /// Full range of a 0-based line including its break. Nil out of bounds.
    public func range(ofLine line: Int) -> NSRange? {
        guard line >= 0, line < starts.count else { return nil }
        let start = starts[line]
        let end = line + 1 < starts.count ? starts[line + 1] : utf16Length
        return NSRange(location: start, length: end - start)
    }

    /// Content range of a 0-based line, without its break. Nil out of bounds.
    public func contentRange(ofLine line: Int, in units: [UInt16]) -> NSRange? {
        guard let full = range(ofLine: line) else { return nil }
        var length = full.length
        if length >= 2, units[full.location + length - 2] == 13, units[full.location + length - 1] == 10 {
            length -= 2
        } else if length >= 1 {
            let last = units[full.location + length - 1]
            if last == 10 || last == 13 { length -= 1 }
        }
        return NSRange(location: full.location, length: length)
    }

    /// All line content ranges (breaks excluded), in order.
    public func allContentRanges(in units: [UInt16]) -> [NSRange] {
        (0..<starts.count).compactMap { contentRange(ofLine: $0, in: units) }
    }
}
