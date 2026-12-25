import Foundation

/// Excalidraw's `index`: text that sorts in drawing order, with room for a new
/// one between any two. A Swift port of `@excalidraw/fractional-indexing` 3.3.0
/// (CC0, see THIRD-PARTY-NOTICES.md). A first letter gives the length of the
/// whole-number part, and what follows it is a fraction.
enum FractionalIndex {
    /// Far longer than any real one. Without a limit, a file with one huge
    /// index and many missing ones would fill memory.
    static let maximumLength = 256

    private static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)
    private static let smallest = [UInt8(ascii: "A")] + [UInt8](repeating: digits[0], count: 26)

    static func isValid(_ index: String) -> Bool {
        let key = Array(index.utf8)
        guard key.count <= maximumLength, key != smallest, key.allSatisfy({ value(of: $0) != nil }),
              let whole = wholeLength(key), whole <= key.count
        else { return false }
        return key.count == whole || key.last != digits[0]
    }

    /// New indexes in order between two valid ones, `lower` before `upper`.
    static func between(_ lower: String?, _ upper: String?, count: Int) -> [String] {
        keys(lower.map { Array($0.utf8) }, upper.map { Array($0.utf8) }, count).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func keys(_ lower: [UInt8]?, _ upper: [UInt8]?, _ count: Int) -> [[UInt8]] {
        guard count > 0 else { return [] }
        guard let lower, let upper else {
            var result: [[UInt8]] = []
            var last = key(lower, upper)
            for _ in 0..<count {
                result.append(last)
                last = upper == nil ? key(last, nil) : key(nil, last)
            }
            return upper == nil ? result : result.reversed()
        }
        let middle = key(lower, upper)
        let half = count / 2
        return keys(lower, middle, half) + [middle] + keys(middle, upper, count - half - 1)
    }

    private static func key(_ lower: [UInt8]?, _ upper: [UInt8]?) -> [UInt8] {
        func split(_ key: [UInt8]) -> (whole: [UInt8], fraction: ArraySlice<UInt8>) {
            let length = min(wholeLength(key) ?? key.count, key.count)
            return (Array(key[..<length]), key[length...])
        }
        guard let lower else {
            guard let upper else { return [UInt8(ascii: "a"), digits[0]] }
            let (whole, fraction) = split(upper)
            if whole == smallest { return whole + middle([], fraction) }
            if whole.count < upper.count { return whole }
            // The original returns `smallest` here, which it then calls invalid.
            guard let next = stepped(whole, up: false), next != smallest else { return smallest + middle([], nil) }
            return next
        }
        let (whole, fraction) = split(lower)
        let next = stepped(whole, up: true)
        guard let upper else { return next ?? whole + middle(fraction, nil) }
        let (upperWhole, upperFraction) = split(upper)
        if whole == upperWhole { return whole + middle(fraction, upperFraction) }
        if let next, next.lexicographicallyPrecedes(upper) { return next }
        return whole + middle(fraction, nil)
    }

    /// A fraction between two others. `nil` is one, and `lower` may be empty.
    private static func middle(_ lower: ArraySlice<UInt8>, _ upper: ArraySlice<UInt8>?) -> [UInt8] {
        var lower = lower
        var upper = upper
        var out: [UInt8] = []
        while true {
            while let first = upper?.first, first == lower.first ?? digits[0] {
                out.append(first)
                lower = lower.dropFirst()
                upper = upper?.dropFirst()
            }
            let low = lower.first.flatMap(value) ?? 0
            let high = upper?.first.flatMap(value) ?? digits.count
            if high - low > 1 { return out + [digits[(low + high + 1) / 2]] }
            if let upper, upper.count > 1, let first = upper.first { return out + [first] }
            out.append(digits[low])
            lower = lower.dropFirst()
            upper = nil
        }
    }

    private static func value(of digit: UInt8) -> Int? {
        switch digit {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): Int(digit - UInt8(ascii: "0"))
        case UInt8(ascii: "A")...UInt8(ascii: "Z"): Int(digit - UInt8(ascii: "A")) + 10
        case UInt8(ascii: "a")...UInt8(ascii: "z"): Int(digit - UInt8(ascii: "a")) + 36
        default: nil
        }
    }

    /// a… has one digit, b… has two; Z… has one, Y… has two.
    private static func wholeLength(_ key: [UInt8]) -> Int? {
        switch key.first {
        case .some(let head) where (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(head): Int(head - UInt8(ascii: "a")) + 2
        case .some(let head) where (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(head): Int(UInt8(ascii: "Z") - head) + 2
        default: nil
        }
    }

    /// The next whole number up or down, or nil at the end of the range.
    private static func stepped(_ whole: [UInt8], up: Bool) -> [UInt8]? {
        guard var head = whole.first else { return nil }
        var rest = Array(whole.dropFirst())
        let wrapped = up ? digits[0] : digits[digits.count - 1]
        for position in rest.indices.reversed() {
            let next = (value(of: rest[position]) ?? 0) + (up ? 1 : -1)
            if digits.indices.contains(next) {
                rest[position] = digits[next]
                return [head] + rest
            }
            rest[position] = wrapped
        }
        switch (head, up) {
        case (UInt8(ascii: "z"), true), (UInt8(ascii: "A"), false): return nil
        case (UInt8(ascii: "Z"), true): head = UInt8(ascii: "a")
        case (UInt8(ascii: "a"), false): head = UInt8(ascii: "Z")
        default: head = up ? head + 1 : head - 1
        }
        return [head] + [UInt8](repeating: wrapped, count: (wholeLength([head]) ?? 2) - 1)
    }
}
