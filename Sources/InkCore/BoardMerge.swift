import Foundation

/// Joins two copies of a board.
///
/// For each id the higher `version` wins, then the lower `versionNonce`, which
/// is Excalidraw's own rule. Excalidraw keeps the local copy when both are
/// equal, so two copies could differ for ever. Here the shape's own content
/// decides, and the result does not depend on who receives what, or when.
/// Deleted shapes stay in the list, so a late message cannot bring one back.
public enum BoardMerge {
    public static func merge(_ local: [LosslessJSON], _ incoming: [LosslessJSON]) -> [LosslessJSON] {
        var winners: [String: Candidate] = [:]
        for element in local + incoming {
            let candidate = Candidate(element)
            if let current = winners[candidate.key], !candidate.beats(current) { continue }
            winners[candidate.key] = candidate
        }
        return winners.values.sorted { $0.isBelow($1) }.map(\.element)
    }

    /// Gives a board from before Excalidraw had `index` its first ones, in the
    /// order it is drawn. Everyone who opens the same file gets the same ones.
    /// Without them a merge could only order shapes by id, which would shuffle
    /// what is on top of what. A board with any index is returned as it is.
    static func indexed(_ elements: [LosslessJSON]) -> [LosslessJSON] {
        guard elements.allSatisfy({ $0["index"]?.stringValue == nil }) else { return elements }
        return elements.enumerated().map { position, element in
            var copy = element
            copy.set("index", .string(index(at: position)))
            return copy
        }
    }

    /// Excalidraw's whole-number keys: a0 … az, b00 … bzz, c000 and so on. The
    /// letter gives the length, so the keys sort as text.
    static func index(at position: Int) -> String {
        let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        var rest = position
        var length = 1
        var capacity = digits.count
        while rest >= capacity {
            rest -= capacity
            length += 1
            capacity *= digits.count
        }
        var key = ""
        for _ in 0..<length {
            key = String(digits[rest % digits.count]) + key
            rest /= digits.count
        }
        return String(UnicodeScalar(UInt8(ascii: "a") + UInt8(length - 1))) + key
    }

    private struct Candidate {
        let element: LosslessJSON
        let key: String
        let id: String
        let index: String?
        let version: Double
        let nonce: Double

        init(_ element: LosslessJSON) {
            self.element = element
            // A shape with no id can only be the same as an identical one.
            id = element["id"]?.stringValue ?? ""
            key = id.isEmpty ? "?" + Self.text(element) : "#" + id
            index = element["index"]?.stringValue
            // What Excalidraw fills in when they are missing.
            version = element["version"]?.numberValue ?? 1
            nonce = element["versionNonce"]?.numberValue ?? 0
        }

        /// A strict order, so the best of a set is the same however it is found.
        func beats(_ other: Candidate) -> Bool {
            if version != other.version { return version > other.version }
            if nonce != other.nonce { return nonce < other.nonce }
            if (index == nil) != (other.index == nil) { return index != nil }
            return Self.precedes(Self.text(element), Self.text(other.element))
        }

        /// Shapes with no index go on top. Comparing a missing index as "equal"
        /// is not an order at all: the result would depend on where it started.
        func isBelow(_ other: Candidate) -> Bool {
            switch (index, other.index) {
            case (let mine?, let theirs?) where mine != theirs: return Self.precedes(mine, theirs)
            case (.some, nil): return true
            case (nil, .some): return false
            default: return Self.precedes(key, other.key)
            }
        }

        /// The order JavaScript uses, so a browser on the same board agrees.
        static func precedes(_ first: String, _ second: String) -> Bool {
            first.utf16.lexicographicallyPrecedes(second.utf16)
        }

        static func text(_ element: LosslessJSON) -> String {
            String(decoding: element.encoded(), as: UTF8.self)
        }
    }
}
