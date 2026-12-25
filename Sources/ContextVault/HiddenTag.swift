import Foundation

/// One tag that keeps a note from AIs, and how it is found in a text. It covers
/// what is nested in it: `#client` is also `#client/acme`, never `#clients`.
///
/// Capitals don't count, and neither does how the letters are stored: "é" can
/// be one character or two.
struct HiddenTag: Equatable, Sendable {
    static let `private` = HiddenTag("private")

    /// Without `#`, as `fold` leaves it.
    let name: String
    /// Its characters that aren't letters, digits, `_`, `-` or `/`.
    let marks: Set<Character>
    /// The name in lowercase if it is plain ASCII. Otherwise empty.
    private let word: [UInt8]
    /// For each byte: where in the first 64 bytes of `word` it is, a bit each.
    private let places: [UInt64]
    /// What a name that isn't ASCII begins with when it is stored in parts.
    private let first: UInt8

    init(_ name: String) {
        let name = name.precomposedStringWithCanonicalMapping
        self.name = Self.fold(name[...])
        marks = Set(self.name.filter { !($0.isLetter || $0.isNumber || "_-/".contains($0)) })
        word = name.utf8.allSatisfy { $0 < 0x80 } ? Array(self.name.utf8) : []
        var places = [UInt64](repeating: 0, count: 256)
        for (at, byte) in word.prefix(64).enumerated() {
            places[Int(byte)] |= 1 << at
            if (0x61...0x7A).contains(byte) { places[Int(byte) - 0x20] |= 1 << at }
        }
        self.places = places
        first = self.name.decomposedStringWithCanonicalMapping.utf8.first ?? 0
    }

    static func == (a: HiddenTag, b: HiddenTag) -> Bool { a.name == b.name }

    /// The same for "Straße", "STRASSE" and "strasse", for "ς" and "σ", and for
    /// a sign with and without the mark that asks for its picture.
    static func fold(_ text: Substring) -> String {
        String(String.UnicodeScalarView(text.uppercased().lowercased().unicodeScalars.filter { $0 != "\u{FE0F}" && $0 != "\u{FE0E}" }))
    }

    /// Whether `tag`, without `#`, is this one or nested in it.
    func names(_ tag: Substring) -> Bool {
        if tag == name { return true }
        // Header lines are in lowercase already.
        let tag = word.isEmpty ? Self.fold(tag) : String(tag)
        return tag == name || tag.hasPrefix(name + "/")
    }

    /// Finds the word and the tag in one pass. `word` may be true without need,
    /// never false when it is there.
    func scan(_ bytes: UnsafeBufferPointer<UInt8>) -> (word: Bool, tag: Bool) {
        word.isEmpty ? scanEveryForm(bytes) : scanWord(bytes)
    }

    /// Looking at every seventh byte meets each "private" once, and the letter
    /// found there tells where it can start. Most notes end here.
    private func scanWord(_ bytes: UnsafeBufferPointer<UInt8>) -> (word: Bool, tag: Bool) {
        let step = min(word.count, 64), count = word.count
        var foundWord = false
        return word.withUnsafeBufferPointer { word in places.withUnsafeBufferPointer { places in
            var at = 0
            while at < bytes.count {
                defer { at += step }
                var left = places[Int(bytes[at])]
                while left != 0 {
                    let start = at - left.trailingZeroBitCount, end = start + count
                    left &= left - 1
                    guard start >= 0, end <= bytes.count,
                          (0..<count).allSatisfy({ Self.lowercase(bytes[start + $0]) == word[$0] }) else { continue }
                    foundWord = true
                    if start > 0, bytes[start - 1] == UInt8(ascii: "#"), isTag(bytes, hash: start - 1, end: end) { return (true, true) }
                }
            }
            return (foundWord, false)
        } }
    }

    /// For a name that isn't ASCII, and so has more than one spelling.
    private func scanEveryForm(_ bytes: UnsafeBufferPointer<UInt8>) -> (word: Bool, tag: Bool) {
        // "STRASSE" is `#straße` too, and has only ASCII.
        guard bytes.contains(where: { $0 >= 0x80 }) || name.utf8.allSatisfy({ $0 < 0x80 }) else { return (false, false) }
        for hash in bytes.indices.dropLast() where bytes[hash] == UInt8(ascii: "#") {
            if let end = end(bytes, from: hash + 1), isTag(bytes, hash: hash, end: end) { return (true, true) }
        }
        return (true, false)
    }

    /// Where the name ends if it begins at `start`, in any spelling.
    private func end(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int) -> Int? {
        guard bytes[start] >= 0x80 || Self.lowercase(bytes[start]) == first else { return nil }
        // No letter takes more than four times the room in another spelling.
        let room = bytes[start..<min(bytes.count, start + name.utf8.count * 4 + 16)]
        var end = start, read = ""
        for character in String(decoding: room, as: UTF8.self) {
            end += String(character).utf8.count
            read += Self.fold(String(character)[...])
            if read == name { return end }
            if read.unicodeScalars.count > name.unicodeScalars.count * 4 { return nil }
        }
        return nil
    }

    private func isTag(_ bytes: UnsafeBufferPointer<UInt8>, hash: Int, end: Int) -> Bool {
        !NotePrivacy.continues(bytes, from: end) && !isAccented(bytes, at: end) && !NotePrivacy.isFragment(bytes, hash: hash)
    }

    /// "#cafe" and then an accent is "#café", another tag. `#private` keeps
    /// the stricter rule it always had.
    private func isAccented(_ bytes: UnsafeBufferPointer<UInt8>, at end: Int) -> Bool {
        guard end < bytes.count, bytes[end] >= 0x80, self != .private,
              let next = String(decoding: bytes[end..<min(end + 4, bytes.count)], as: UTF8.self).unicodeScalars.first else { return false }
        return [.nonspacingMark, .spacingMark, .enclosingMark].contains(next.properties.generalCategory)
            && next != "\u{FE0F}" && next != "\u{FE0E}"
    }

    private static func lowercase(_ byte: UInt8) -> UInt8 { (0x41...0x5A).contains(byte) ? byte + 0x20 : byte }
}
