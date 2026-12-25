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

    /// `did` as it is stored: one line, direction/zero-width/tag marks and
    /// controls out, whitespace collapsed, at most 120 scalars. Nil when
    /// nothing usable remains.
    static func cleanedDid(_ text: String?) -> String? {
        guard let text else { return nil }
        var scalars: [UnicodeScalar] = []
        for scalar in text.unicodeScalars {
            let value = scalar.value
            let tag = value == 0xE0001 || (0xE0020...0xE007F).contains(value)
            let zeroWidth = value == 0x200B || value == 0x200C || value == 0x200D || value == 0x2060 || value == 0xFEFF
            let bidi = value == 0x061C || (0x200E...0x200F).contains(value)
                || (0x202A...0x202E).contains(value) || (0x2066...0x2069).contains(value)
            if tag || zeroWidth || bidi { continue }
            scalars.append(CharacterSet.controlCharacters.contains(scalar) ? " " : scalar)
        }
        let collapsed = String(String.UnicodeScalarView(scalars))
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        let all = Array(collapsed.unicodeScalars)
        guard all.count > 120 else { return collapsed }
        return String(String.UnicodeScalarView(all.prefix(119))) + "…"
    }

    /// Where each change goes in the note as it is now.
    ///
    /// With an old `base` only its hash is known, so "unchanged since" means
    /// that the exact words to replace are still there, once.
    func place(in bytes: [UInt8]) throws(AgentEditError) -> [Range<Int>] {
        let version = NoteVersion.of(bytes)
        var placed: [Range<Int>] = []
        for (i, change) in changes.enumerated() {
            let find = Array(change.find.utf8)
            let matches = TextSearch.matches(of: find, in: bytes)
            guard let start = matches.first else {
                let nearest = TextSearch.nearest(to: change.find, in: String(decoding: bytes, as: UTF8.self))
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
