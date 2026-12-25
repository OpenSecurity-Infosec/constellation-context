import ContextDomain
import Foundation

extension AgentEditRequest {
    /// Everything that can be refused without looking at the note, so that a
    /// private note and a missing one get the same answer to a bad request.
    func checkShape() throws(AgentEditError) {
        guard TurnFiles.isValid(id: turn) else { throw .badTurnID }
        guard (1...64).contains(agent.unicodeScalars.count),
              !agent.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.isPatternWhitespace && $0 != " " })
        else { throw .badAgentName }
        guard NoteVersion.isWellFormed(base) else { throw .badVersion }
        guard !changes.isEmpty else { throw .noChanges }
        guard changes.count <= Self.maxChanges else { throw .tooManyChanges(changes.count) }
        // Scalars, because one Character can hold any number of accents.
        let length = changes.reduce((asked?.unicodeScalars.count ?? 0) + (did?.unicodeScalars.count ?? 0)) {
            $0 + $1.find.unicodeScalars.count + $1.replace.unicodeScalars.count + $1.why.unicodeScalars.count
        }
        guard length <= Self.maxCharacters else { throw .tooLong(length) }
        for (i, change) in changes.enumerated() {
            guard !change.find.isEmpty else { throw .emptyFind(change: i) }
            guard !change.find.utf8.elementsEqual(change.replace.utf8) else { throw .nothingToChange(change: i) }
        }
    }

    /// Where each change goes in the note as it is now.
    ///
    /// With an old `base` only its hash is known, so "unchanged since" means
    /// that the exact words to replace are still there, once.
    ///
    /// Words that reach into a password or key are not there: `read_note`
    /// hides those, and counting them would let an AI guess one by letters.
    func place(in bytes: [UInt8]) throws(AgentEditError) -> [Range<Int>] {
        let version = NoteVersion.of(bytes)
        let covered = BlackOut.cover(String(decoding: bytes, as: UTF8.self))
        var placed: [Range<Int>] = []
        for (i, change) in changes.enumerated() {
            let find = Array(change.find.utf8)
            let matches = TextSearch.matches(of: find, in: bytes).filter { start in
                !covered.spots.contains { $0.source.overlaps(start..<(start + find.count)) }
            }
            guard let start = matches.first else {
                let nearest = TextSearch.nearest(to: change.find, in: covered.text)
                if base == version { throw .notFound(change: i, nearest: nearest) }
                throw .stale(change: i, passage: nearest, version: version)
            }
            guard matches.count == 1 else { throw .foundSeveral(change: i, count: matches.count) }
            let range = start..<(start + find.count)
            if let other = placed.firstIndex(where: { $0.overlaps(range) }) {
                throw .changesOverlap(change: i, with: other)
            }
            placed.append(range)
        }
        return placed
    }
}

extension BlackOut {
    /// Whether every secret `before` hides is still hidden after `edits`, or
    /// gone altogether. Changing the word "Password" beside one would show it
    /// to the next AI that reads the note.
    static func staysHidden(from before: [UInt8], by edits: [ByteEdit], to after: [UInt8]) -> Bool {
        let spots = cover(String(decoding: before, as: UTF8.self)).spots.map(\.source)
        guard !spots.isEmpty else { return true }
        let hidden = cover(String(decoding: after, as: UTF8.self)).spots.map(\.source)
        return spots.allSatisfy { spot in
            var shift = 0
            for edit in edits {
                if edit.range.lowerBound <= spot.lowerBound, edit.range.upperBound >= spot.upperBound { return true }
                if edit.range.upperBound <= spot.lowerBound {
                    shift += edit.replacement.count - edit.range.count
                } else if edit.range.lowerBound < spot.upperBound {
                    return false
                }
            }
            let moved = (spot.lowerBound + shift)..<(spot.upperBound + shift)
            return hidden.contains { $0.lowerBound <= moved.lowerBound && $0.upperBound >= moved.upperBound }
        }
    }
}
