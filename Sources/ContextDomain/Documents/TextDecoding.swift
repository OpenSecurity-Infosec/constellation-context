import Foundation

/// UTF-8, and UTF-16 with a byte-order mark. Anything else is not text here:
/// guessing an older encoding shows wrong letters without saying so.
enum TextDecoding {
    static let utf8Mark: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// The whole file as text, without its byte-order mark. Nil if any part
    /// is not valid.
    static func whole(_ bytes: [UInt8]) -> String? {
        let text: String?
        if let bigEndian = utf16Order(bytes) {
            guard bytes.count.isMultiple(of: 2) else { return nil }
            text = String(validating: units(bytes, bigEndian: bigEndian), as: UTF16.self)
        } else {
            text = String(validating: bytes.dropFirst(bytes.starts(with: utf8Mark) ? 3 : 0), as: UTF8.self)
        }
        // Real text has no NUL. Many binary formats do.
        guard let text, !text.utf8.contains(0) else { return nil }
        return text
    }

    /// The same for the start of a file. Unless `isWhole`, a character cut in
    /// half by the end of `bytes` is dropped instead of failing the test.
    static func head(_ bytes: [UInt8], isWhole: Bool) -> String? {
        guard !isWhole else { return whole(bytes) }
        if let bigEndian = utf16Order(bytes) {
            var even = bytes.prefix(bytes.count & ~1)
            if let last = units(Array(even.suffix(2)), bigEndian: bigEndian, skip: 0).last, UTF16.isLeadSurrogate(last) {
                even = even.dropLast(2)
            }
            return whole(Array(even))
        }
        // Step back over at most three continuation bytes to the lead byte.
        for back in 1...4 where back <= bytes.count {
            let byte = bytes[bytes.count - back]
            if byte & 0b1100_0000 == 0b1000_0000 { continue }
            let length = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : 1
            return whole(length > back ? Array(bytes.dropLast(back)) : bytes)
        }
        return whole(bytes)
    }

    /// True for big-endian, false for little-endian, nil for no UTF-16 mark.
    private static func utf16Order(_ bytes: [UInt8]) -> Bool? {
        if bytes.starts(with: [0xFE, 0xFF]) { return true }
        if bytes.starts(with: [0xFF, 0xFE]) { return false }
        return nil
    }

    private static func units(_ bytes: [UInt8], bigEndian: Bool, skip: Int = 2) -> [UInt16] {
        stride(from: skip, to: bytes.count - 1, by: 2).map {
            let first = UInt16(bytes[$0]), second = UInt16(bytes[$0 + 1])
            return bigEndian ? first << 8 | second : second << 8 | first
        }
    }
}
