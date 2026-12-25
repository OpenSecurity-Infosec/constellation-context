import Foundation

/// Which lines of a text have words that would get lost: not a line of the
/// result, and not a line of the base with words taken out.
///
/// The base's words are indexed once, so the time grows with the texts and not
/// with one times the other.
enum LostLines {
    private typealias Bytes = ArraySlice<UInt8>

    /// How many lines of the base are tried for one line. Past that it counts
    /// as lost: a copy too many is better than one too few.
    private static let tries = 32

    static func of(_ text: String, notIn result: String, base: String) -> [String] {
        let old = Array(base.utf8), oldLines = lines(old)
        var known = Set(oldLines)
        known.formUnion(lines(Array(result.utf8)))
        let new = lines(Array(text.utf8)).filter { !known.contains($0) }
        guard !new.isEmpty else { return [] }

        // Every word of the base in order: where it stands, by word, and
        // which line each place is in.
        var numbers: [Bytes: Int] = [:], places: [[Int32]] = [], lineOf: [Int32] = [], ends: [Int32] = []
        for (n, line) in oldLines.enumerated() {
            for word in words(line) {
                let number = numbers[word] ?? places.count
                if number == places.count {
                    numbers[word] = number
                    places.append([])
                }
                places[number].append(Int32(lineOf.count))
                lineOf.append(Int32(n))
            }
            ends.append(Int32(lineOf.count))
        }
        /// The first place at or after `from`.
        func next(_ places: [Int32], from: Int32) -> Int32? {
            var low = 0, high = places.count
            while low < high {
                let middle = (low + high) / 2
                if places[middle] < from { low = middle + 1 } else { high = middle }
            }
            return low < places.count ? places[low] : nil
        }
        /// Whether some line of the base has these words, in this order.
        func isPartOfALine(_ line: [Int]) -> Bool {
            guard let rarest = line.min(by: { places[$0].count < places[$1].count }) else { return true }
            var from: Int32 = 0
            for _ in 0..<tries {
                guard let place = next(places[rarest], from: from) else { return false }
                let n = Int(lineOf[Int(place)]), end = ends[n]
                var at = n == 0 ? 0 : ends[n - 1]
                if Int(end - at) >= line.count, line.allSatisfy({ word in
                    guard let found = next(places[word], from: at), found < end else { return false }
                    at = found + 1
                    return true
                }) { return true }
                from = end
            }
            return false
        }
        return new.filter { line in
            var numbered: [Int] = []
            for word in words(line) {
                guard let number = numbers[word] else { return true }
                numbered.append(number)
            }
            return !isPartOfALine(numbered)
        }.map { String(decoding: $0, as: UTF8.self) }
    }

    private static func lines(_ text: [UInt8]) -> [Bytes] { text.split(separator: 0x0A) }

    private static func words(_ line: Bytes) -> [Bytes] { line.split { $0 == 0x20 || (9...13).contains($0) } }
}
