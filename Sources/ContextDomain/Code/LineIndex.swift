import Foundation

/// Where each line starts, in UTF-16 units, as `NSTextView` and `NSRange` count.
///
/// A line ends with LF, CRLF or CR alone. A break at the very end is followed
/// by one more, empty, line. Lines are numbered from 0 here; people see +1.
public struct LineIndex: Sendable, Equatable {
    public private(set) var starts: [Int]
    public private(set) var utf16Length: Int

    public init(text: String) {
        self.init(units: Array(text.utf16))
    }

    init(units: [UInt16]) {
        starts = [0]
        utf16Length = units.count
        starts += Self.startsAfterBreaks(in: units, 0..<units.count)
    }

    public var count: Int { starts.count }

    /// The line holding an offset. The end of the text is on the last line.
    public func line(at offset: Int) -> Int {
        var low = 0
        var high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// From a line's first unit to the next line's, so its break is included.
    func range(of line: Int) -> Range<Int> {
        starts[line]..<(line + 1 < starts.count ? starts[line + 1] : utf16Length)
    }

    /// A line without its break.
    func content(of line: Int, in units: [UInt16]) -> Range<Int> {
        let whole = range(of: line)
        var end = whole.upperBound
        if end > whole.lowerBound, units[end - 1] == 10 { end -= 1 }
        if end > whole.lowerBound, units[end - 1] == 13 { end -= 1 }
        return whole.lowerBound..<end
    }

    /// Follows one edit. `units` is the text after it. Returns the old lines
    /// that were replaced and how many lines stand there now.
    mutating func edit(_ range: Range<Int>, newLength: Int, units: [UInt16]) -> (old: ClosedRange<Int>, new: Int) {
        var first = line(at: range.lowerBound)
        // A CR just before the edit may join an LF that now follows it.
        if first > 0, starts[first] == range.lowerBound { first -= 1 }
        let last = line(at: range.upperBound)
        let wasLast = last == starts.count - 1
        let change = newLength - range.count
        let end = self.range(of: last).upperBound + change
        var fresh = Self.startsAfterBreaks(in: units, starts[first]..<end)
        // The line after this part still has its own start.
        if !wasLast, fresh.last == end { fresh.removeLast() }
        starts.replaceSubrange((first + 1)..<(last + 1), with: fresh)
        if change != 0 {
            let next = first + 1 + fresh.count
            // Directly in memory: a 20 MB file can have a million lines.
            starts.withUnsafeMutableBufferPointer { starts in
                for line in next..<starts.count { starts[line] += change }
            }
        }
        utf16Length = units.count
        return (first...last, fresh.count + 1)
    }

    private static func startsAfterBreaks(in units: [UInt16], _ range: Range<Int>) -> [Int] {
        var result: [Int] = []
        for offset in range {
            let unit = units[offset]
            if unit == 10 || (unit == 13 && !(offset + 1 < units.count && units[offset + 1] == 10)) {
                result.append(offset + 1)
            }
        }
        return result
    }
}
