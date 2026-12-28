import ContextDomain
import Foundation

/// Puts pieces of a copy in the note as it is now. A piece the note has a
/// version of is never there twice, and words the person wrote since the copy
/// was made are never lost. Nor is a password: it was blacked out for the AI,
/// so the copy can't have it.
public struct CopyTaking {
    public struct Result: Equatable, Sendable {
        public var text: String
        /// The person had changed the same words, and theirs are still there.
        public var keptYours = false
        /// Lines with a password stayed, below what was taken.
        public var keptHidden = false
    }

    /// Lines the AI saw only blacked out, and what is needed to read them.
    private struct Hidden {
        var text: String
        /// Those with the password itself.
        var secrets: [String]
    }

    private struct Joined {
        var parts: [Part]
        var keptYours = false, keptHidden = false
    }

    /// A piece on its way into the note.
    private struct Part {
        var words: String
        /// Which of the note's pieces it is, or stands in the place of.
        var slot: Int?
    }

    public let pieces: CopyPieces
    public let match: PieceMatch
    private var note: NotePieces { pieces.now }
    private var copy: NotePieces { pieces.changed }
    /// Pieces of the note as it was, and of copies of it. Any other was written
    /// by the person since.
    private let sources: [NotePiece]
    private let known: Set<String>
    /// The words of `sources`. Nil when there is no need to look for any.
    private let index: WordIndex?
    /// By the piece of the note they are in.
    private let hidden: [Int: [Hidden]]

    /// `cut` as `CopyPieces` has it.
    public init(note text: String, file: CopiedFile, others: [CopiedFile] = [], cut: Int? = nil) {
        let all = CopyPieces(file, beside: text, cut: cut)
        pieces = all
        sources = all.original.pieces + all.changed.pieces + others.flatMap { file -> [NotePiece] in
            let other = CopyPieces(file, beside: "", cut: all.cut)
            return other.original.pieces + other.changed.pieces
        }
        let known = Set(sources.map(\.words)), match = PieceMatch(note: all.now.pieces, copy: all.changed.pieces)
        (self.known, self.match) = (known, match)
        index = match.mine.allSatisfy { $0.map { known.contains(all.now.pieces[$0].words) } ?? true } ? nil : WordIndex(sources.map(\.text))
        hidden = Self.hidden(in: all.now)
    }

    /// Whether taking this piece would change what the note says there. Not so
    /// for one that was taken and that the person wrote on in since.
    public func changes(_ index: Int) -> Bool {
        guard let own = match.mine[index] else { return true }
        return joined(copy.pieces[index], own).parts.map(\.words) != [note.pieces[own].words]
    }

    /// The whole note with this piece in it. Nil when it says all of it already.
    public func taking(_ index: Int, at place: CopyPlace) -> Result? {
        guard copy.pieces.indices.contains(index) else { return nil }
        let piece = copy.pieces[index], own = match.mine[index]
        if let own, note.pieces[own].says(piece) { return nil }
        var parts = note.pieces.enumerated().map { Part(words: $1.words, slot: $0) }

        var gap: Int?
        switch place {
        case .own: break
        // Two pieces can say the same, two rules between paragraphs for one.
        case .above(let words, let near): gap = parts.indices.filter { parts[$0].words.isSame(as: words) }.min { abs($0 - near) < abs($1 - near) }
        case .end: gap = parts.count
        }
        var fresh = Joined(parts: [])
        if let own {
            fresh = joined(piece, own)
            if let gap, gap != own, gap != own + 1 {
                parts.remove(at: own)
                parts.insert(contentsOf: fresh.parts.map { Part(words: $0.words) }, at: gap > own ? gap - 1 : gap)
            } else {
                parts.replaceSubrange(own...own, with: fresh.parts)
            }
        } else {
            parts.insert(Part(words: piece.words), at: gap ?? follows(index))
        }
        return result(parts, fresh)
    }

    /// The whole note as the copy has it. What the person wrote since is in it.
    public func takingAll() -> Result? {
        var parts: [Part] = [], kept = Joined(parts: [])
        /// The person's own pieces that the copy knows nothing of, by the piece
        /// of the note they stand behind.
        var yours: [Int: [Part]] = [:]
        let matched = Set(match.mine.compactMap { $0 })
        var last = -1
        for (index, piece) in note.pieces.enumerated() {
            if matched.contains(index) {
                last = index
            } else if !known.contains(piece.words) {
                yours[last, default: []].append(Part(words: piece.words, slot: index))
                kept.keptYours = true
            } else if let words = keeping(index, in: piece.heading == nil ? "" : String(piece.words.prefix { $0 != "\n" })) {
                // The copy left this one out, and never knew what is hidden in it.
                yours[last, default: []].append(Part(words: words))
                kept.keptHidden = true
            }
        }
        parts += yours[-1] ?? []
        for (index, piece) in copy.pieces.enumerated() {
            guard let own = match.mine[index] else { parts.append(Part(words: piece.words)); continue }
            let fresh = joined(piece, own)
            parts += fresh.parts + (yours[own] ?? [])
            kept.keptYours = kept.keptYours || fresh.keptYours
            kept.keptHidden = kept.keptHidden || fresh.keptHidden
        }
        return result(parts, kept)
    }

    /// A piece in the place of the note's version of it. What the person
    /// changed there since is joined in; where both changed the same lines,
    /// theirs stays whole and the copy's comes below it.
    private func joined(_ piece: NotePiece, _ own: Int) -> Joined {
        let now = note.pieces[own]
        func one(_ words: String, keptYours: Bool = false) -> Joined {
            let whole = keeping(own, in: words)
            return Joined(parts: [Part(words: whole ?? words, slot: own)], keptYours: keptYours, keptHidden: whole != nil)
        }
        let plain = one(piece.words)
        if now.says(piece) || known.contains(now.words) || plain.parts[0].words == now.words { return plain }
        if let was = closest(to: now), let text = LineMerge.merge(base: was.words + "\n", mine: now.words + "\n", theirs: piece.words + "\n") {
            return one(NotePiece.trimmed(text), keptYours: true)
        }
        return Joined(parts: [Part(words: now.words, slot: own), Part(words: piece.words)], keptYours: true)
    }

    /// What a piece was before the person wrote in it: the one that has most of
    /// the same words, or else the one most like it with the same heading.
    private func closest(to piece: NotePiece) -> NotePiece? {
        if let best = index?.alike(piece.text, atLeast: 0.5).max(by: { $0.likeness < $1.likeness }) { return sources[best.text] }
        guard let key = piece.heading.map(PieceMatch.key) else { return nil }
        let headed = sources.filter { $0.heading.map(PieceMatch.key) == key }.map { ($0, WordIndex.likeness($0.text, piece.text)) }
        return headed.max { $0.1 < $1.1 }?.0
    }

    // MARK: - What the AI never saw

    /// These words, which go where one of the note's pieces was, and below them
    /// the hidden lines of that piece. Nil when it has none they lack.
    private func keeping(_ index: Int, in words: String) -> String? {
        guard let hidden = hidden[index] else { return nil }
        let there = Set(NotePieces.lines(words).map(NotePiece.trimmed))
        let lost = hidden.filter { !$0.secrets.allSatisfy { there.contains(NotePiece.trimmed($0)) } }.map(\.text)
        return lost.isEmpty ? nil : ([words].filter { !$0.isEmpty } + lost).joined(separator: "\n\n")
    }

    private static func hidden(in note: NotePieces) -> [Int: [Hidden]] {
        // With the whole note in sight, as when it was sent.
        var spots = BlackOut.cover(note.text).spots.map(\.source)[...], out: [Int: [Hidden]] = [:], at = note.head.utf8.count
        for (index, piece) in note.pieces.enumerated() where !spots.isEmpty {
            let lines = NotePieces.lines(piece.text)
            var secret: Set<Int> = []
            for (line, text) in lines.enumerated() {
                let end = at + text.utf8.count
                while let spot = spots.first, spot.upperBound <= at { spots.removeFirst() }
                if let spot = spots.first, spot.lowerBound < end { secret.insert(line) }
                at = end
            }
            if !secret.isEmpty { out[index] = blocks(of: lines, secret) }
        }
        return out
    }

    /// The secret lines with those they can't be read without: the rest of a
    /// block of code, and the line above one that has no words of its own.
    private static func blocks(of lines: [String], _ secret: Set<Int>) -> [Hidden] {
        let fenced = NotePieces.fenced(lines)
        var all = secret
        for line in secret {
            var (first, last) = (line, line)
            while first > 0, fenced.contains(first) { first -= 1 }
            while last + 1 < lines.count, fenced.contains(last + 1) { last += 1 }
            if first > 0, first == last, !secret.contains(first - 1), !lines[first].contains(where: { ":=|".contains($0) }), !NotePieces.isBlank(lines[first - 1]) { first -= 1 }
            all.formUnion(first...last)
        }
        var out: [Hidden] = [], before: Int?
        for line in all.sorted() {
            if let before, before + 1 == line, var block = out.popLast() {
                block.text += lines[line]
                out.append(block)
            } else {
                out.append(Hidden(text: lines[line], secrets: []))
            }
            if secret.contains(line) { out[out.count - 1].secrets.append(lines[line]) }
            before = line
        }
        return out.map { Hidden(text: NotePiece.trimmed($0.text), secrets: $0.secrets) }
    }

    // MARK: - Putting it together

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
    private func result(_ parts: [Part], _ kept: Joined) -> Result? {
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
        return out.isSame(as: note.text) ? nil : Result(text: out, keptYours: kept.keptYours, keptHidden: kept.keptHidden)
    }
}
