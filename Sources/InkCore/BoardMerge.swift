import Foundation

/// Joins two copies of a board.
///
/// For each id the higher `version` wins, then the lower `versionNonce`, which
/// is Excalidraw's own rule. Excalidraw keeps the local copy when both are
/// equal, so two copies could differ for ever. Here the shape's own content
/// decides, and the result does not depend on who receives what, or when.
/// Deleted shapes stay in the list, so a late message cannot bring one back.
///
/// `BoardFile.merge` makes sure every shape has an id of its own and an index
/// before it gets here. Without that, shapes with one id are taken for versions
/// of the same shape.
public enum BoardMerge {
    public static func merge(_ local: [LosslessJSON], _ incoming: [LosslessJSON]) -> [LosslessJSON] {
        var winners: [ExactText: Candidate] = [:]
        for element in local + incoming {
            let candidate = Candidate(element)
            if let current = winners[candidate.key], !candidate.beats(current) { continue }
            winners[candidate.key] = candidate
        }
        return winners.values.sorted { $0.isBelow($1) }.map(\.element)
    }

    private struct Candidate {
        let element: LosslessJSON
        let key: ExactText
        let index: String?
        let version: Double
        let nonce: Double

        init(_ element: LosslessJSON) {
            self.element = element
            // A shape with no id can only be the same as an identical one.
            let id = element["id"]?.stringValue ?? ""
            key = ExactText(id.isEmpty ? "?" + Self.text(element) : "#" + id)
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
            return ExactText.precedes(Self.text(element), Self.text(other.element))
        }

        /// Shapes with no index go on top. Comparing a missing index as "equal"
        /// is not an order at all: the result would depend on where it started.
        func isBelow(_ other: Candidate) -> Bool {
            switch (index, other.index) {
            case (let mine?, let theirs?) where ExactText(mine) != ExactText(theirs): return ExactText.precedes(mine, theirs)
            case (.some, nil): return true
            case (nil, .some): return false
            default: return ExactText.precedes(key.text, other.key.text)
            }
        }

        static func text(_ element: LosslessJSON) -> String {
            String(decoding: element.encoded(), as: UTF8.self)
        }
    }
}
