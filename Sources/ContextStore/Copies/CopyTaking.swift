import Foundation

/// Puts pieces of a copy in the note as it is now. A piece the note has a
/// version of is never there twice, and words the person wrote since the copy
/// was made are never lost.
struct CopyTaking {
    /// A piece on its way into the note.
    private struct Part {
        var words: String
        /// Which of the note's pieces it is, or stands in the place of.
        var slot: Int?
    }

    let note: NotePieces
    let copy: NotePieces
    /// Pieces of the note as it was, and of copies of it. Any other was written
    /// by the person since.
    private let sources: [NotePiece]
    private let known: Set<String>
    private let match: PieceMatch

    init(note text: String, file: CopiedFile, others: [CopiedFile] = []) {
        let base = file.originalPieces, now = NotePieces(text)
        copy = file.changedPieces
        // Still the same kind of note, whatever was done to it since.
        note = now.hasTitle == base.hasTitle ? now : NotePieces(text, titled: base.hasTitle)
        sources = base.pieces + copy.pieces + others.flatMap { $0.originalPieces.pieces + $0.changedPieces.pieces }
        known = Set(sources.map(\.words))
        match = PieceMatch(note: note.pieces, copy: copy.pieces)
    }

    /// The whole note with this piece in it. Nil when it says all of it already.
    func taking(_ index: Int, at place: CopyPlace) -> (text: String, keptYours: Bool)? {
        guard copy.pieces.indices.contains(index) else { return nil }
        let piece = copy.pieces[index], own = match.mine[index]
        if let own, note.pieces[own].says(piece) { return nil }
        var parts = note.pieces.enumerated().map { Part(words: $1.words, slot: $0) }

        var gap: Int?
        switch place {
        case .own: break
        case .above(let words): gap = parts.firstIndex { $0.words.isSame(as: words) }
        case .end: gap = parts.count
        }
        var keptYours = false
        if let own {
            let fresh = joined(piece, own)
            keptYours = fresh.keptYours
            if let gap, gap != own, gap != own + 1 {
                parts.remove(at: own)
                parts.insert(contentsOf: fresh.parts.map { Part(words: $0.words) }, at: gap > own ? gap - 1 : gap)
            } else {
                parts.replaceSubrange(own...own, with: fresh.parts)
            }
        } else {
            parts.insert(Part(words: piece.words), at: gap ?? follows(index))
        }
        return result(parts, keptYours)
    }

    /// The whole note as the copy has it. What the person wrote since is in it.
    func takingAll() -> (text: String, keptYours: Bool)? {
        var parts: [Part] = [], keptYours = false
        /// The person's own pieces that the copy knows nothing of, by the piece
        /// of the note they stand behind.
        var yours: [Int: [Part]] = [:]
        let matched = Set(match.mine.compactMap { $0 })
        var last = -1
        for (index, piece) in note.pieces.enumerated() {
            if matched.contains(index) { last = index } else if !known.contains(piece.words) { yours[last, default: []].append(Part(words: piece.words, slot: index)) }
        }
        keptYours = !yours.isEmpty
        parts += yours[-1] ?? []
        for (index, piece) in copy.pieces.enumerated() {
            guard let own = match.mine[index] else { parts.append(Part(words: piece.words)); continue }
            let fresh = joined(piece, own)
            parts += fresh.parts + (yours[own] ?? [])
            keptYours = keptYours || fresh.keptYours
        }
        return result(parts, keptYours)
    }

    /// A piece in the place of the note's version of it. What the person
    /// changed there since is joined in; where both changed the same lines,
    /// theirs stays whole and the copy's comes below it.
    private func joined(_ piece: NotePiece, _ own: Int) -> (parts: [Part], keptYours: Bool) {
        let now = note.pieces[own]
        if now.says(piece) || known.contains(now.words) { return ([Part(words: piece.words, slot: own)], false) }
        if let was = PieceMatch.closest(to: now, in: sources), let text = LineMerge.merge(base: was.words + "\n", mine: now.words + "\n", theirs: piece.words + "\n") {
            return ([Part(words: NotePiece.trimmed(text), slot: own)], true)
        }
        return ([Part(words: now.words, slot: own), Part(words: piece.words)], true)
    }

    /// Behind the note's version of what it follows in the copy, or else above
    /// that of what comes next.
    private func follows(_ index: Int) -> Int {
        for before in stride(from: index - 1, through: 0, by: -1) {
            if let own = match.mine[before] { return own + 1 }
        }
        return copy.pieces.indices.dropFirst(index + 1).lazy.compactMap { match.mine[$0] }.first ?? note.pieces.count
    }

    /// The head and these pieces. Where nothing changed the lines between them
    /// are what they were, and round a new piece there is a blank one.
    private func result(_ parts: [Part], _ keptYours: Bool) -> (text: String, keptYours: Bool)? {
        func behind(_ slot: Int) -> String { String(decoding: note.pieces[slot].text.utf8.dropFirst(note.pieces[slot].words.utf8.count), as: UTF8.self) }
        var out = note.head
        if !out.isEmpty, !out.hasSuffix("\n") { out += "\n\n" }
        for (index, part) in parts.enumerated() {
            out += part.words
            if index == parts.count - 1 {
                out += note.pieces.isEmpty ? "\n" : behind(note.pieces.count - 1)
            } else {
                let kept = part.slot.map(behind) ?? ""
                let isAsBefore = part.slot.map { $0 + 1 == parts[index + 1].slot } ?? false
                out += isAsBefore || kept.count(where: { $0 == "\n" }) > 1 ? kept : "\n\n"
            }
        }
        return out.isSame(as: note.text) ? nil : (out, keptYours)
    }
}
