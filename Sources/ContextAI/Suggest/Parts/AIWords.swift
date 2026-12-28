import Foundation

/// How much of a page an AI wrote. What an AI wrote is remembered as marks of
/// four words in a row, and a page's words count as an AI's when they stand in
/// such a row. A mark is a number, so whoever keeps them keeps no text.
public enum AIWords {
    static let row = 4

    /// The words of a text, without their marks and in one letter case.
    static func words(_ text: String) -> [String] {
        text.split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "\u{2019}") }
            .map { $0.lowercased().replacingOccurrences(of: "\u{2019}", with: "'") }
    }

    /// The marks of a text an AI wrote. Fewer than four words leave none:
    /// anybody could have written them.
    public static func marks(of text: String) -> Set<UInt64> { Set(rows(words(text))) }

    /// From 0 to 1: the part of the words that stand in a row an AI wrote.
    public static func share(of text: String, writtenByAI marks: Set<UInt64>) -> Double {
        let words = words(text)
        guard !words.isEmpty, !marks.isEmpty else { return 0 }
        var isAI = [Bool](repeating: false, count: words.count)
        for (index, mark) in rows(words).enumerated() where marks.contains(mark) {
            for at in index..<(index + row) { isAI[at] = true }
        }
        return Double(isAI.count { $0 }) / Double(words.count)
    }

    private static func rows(_ words: [String]) -> [UInt64] {
        guard words.count >= row else { return [] }
        return (0...(words.count - row)).map { mark(words[$0..<($0 + row)]) }
    }

    /// FNV-1a, because Swift's own hash is another one after each start.
    private static func mark(_ words: ArraySlice<String>) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for word in words {
            for byte in word.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
            hash = (hash ^ 0x20) &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}
