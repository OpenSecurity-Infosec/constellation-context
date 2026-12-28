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

    /// Lines the AI saw only blacked out, and what gives them away: without
    /// their label the next AI would read them.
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
    /// For each piece of the copy, what the AI made it from.
    private let was: [NotePiece?]
    /// Pieces of the note as it was, and what AIs made of those. Any other was
    /// written by the person since.
    private let known: Set<String>
    /// By the piece of the note they are in.
    private let hidden: [Int: [Hidden]]
    /// The lines with a password, how much of each is blacked out in the note
    /// as it is, and the pieces they are in.
    private let secrets: [String: (covered: Int, pieces: Set<Int>)]

    /// `cut` as `CopyPieces` has it. `others` with the newest first.
    public init(note text: String, file: CopiedFile, others: [CopiedFile] = [], cut: Int? = nil) {
        let all = CopyPieces(file, beside: text, cut: cut)
        pieces = all
        let old = PieceMatch(note: all.original.pieces, copy: all.changed.pieces).mine.map { $0.map { all.original.pieces[$0] } }
        was = old
        match = PieceMatch(note: all.now.pieces, copy: all.changed.pieces) { old[$0] }
        known = Self.known(all, others)
        (hidden, secrets) = Self.hidden(in: all.now)
    }

    /// What the person wrote after this copy may be in a later one: as it was,
    /// or in what that AI made of it. Neither is known.
    private static func known(_ own: CopyPieces, _ others: [CopiedFile]) -> Set<String> {
        var known = Set((own.original.pieces + own.changed.pieces).map(\.words))
        for file in others.reversed() {
            let other = CopyPieces(file, beside: "", cut: own.cut), original = other.original.pieces, changed = other.changed.pieces
            if original.allSatisfy({ known.contains($0.words) }) {
                known.formUnion(changed.map(\.words))
            } else {
                let match = PieceMatch(note: original, copy: changed)
                known.formUnion(changed.indices.filter { match.mine[$0].map { known.contains(original[$0].words) } ?? false }.map { changed[$0].words })
            }
        }
        return known
    }

    /// Whether taking this piece would change what the note says there. Not so
    /// for one that was taken and that the person wrote on in since.
    public func changes(_ index: Int) -> Bool {
        guard let own = match.mine[index] else { return true }
        return joined(index, own).parts.map(\.words) != [note.pieces[own].words]
    }

    /// The whole note with this piece in it. Nil when it says all of it already.
    public func taking(_ index: Int, at place: CopyPlace) -> Result? {
        guard copy.pieces.indices.contains(index) else { return nil }
        let piece = copy.pieces[index], own = match.mine[index]
        if let own, note.pieces[own].says(piece) { return nil }
        let gap: Int? = switch place {
        case .own: nil
        // Two pieces can say the same, two rules between paragraphs for one.
        case .above(let words, let near): note.pieces.indices.filter { note.pieces[$0].words.isSame(as: words) }.min { abs($0 - near) < abs($1 - near) }
        case .end: note.pieces.count
        }
        let to = settled(gap ?? own ?? follows(index), piece)
        return safely([piece]) { whole in
            var parts = asItIs
            guard let own else {
                parts.insert(Part(words: piece.words), at: to)
                return Joined(parts: parts)
            }
            var fresh = joined(index, own, whole: whole)
            if to != own, to != own + 1 {
                parts.remove(at: own)
                parts.insert(contentsOf: fresh.parts.map { Part(words: $0.words) }, at: to > own ? to - 1 : to)
            } else {
                parts.replaceSubrange(own...own, with: fresh.parts)
            }
            fresh.parts = parts
            return fresh
        }
    }

    /// The whole note as the copy has it. What the person wrote since is in it.
    public func takingAll() -> Result? { safely(copy.pieces, all) }

    private func all(_ whole: Set<Int>) -> Joined {
        var kept = Joined(parts: [])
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
            } else if let words = whole.contains(index) ? piece.words : keeping(index, in: piece.heading == nil ? "" : String(piece.words.prefix { $0 != "\n" })) {
                // The copy left this one out, and never knew what is hidden in it.
                yours[last, default: []].append(Part(words: words))
                kept.keptHidden = true
            }
        }
        if copy.pieces.isEmpty { kept.parts = yours[-1] ?? [] }
        for (index, piece) in copy.pieces.enumerated() {
            var fresh = Joined(parts: [Part(words: piece.words)])
            if let own = match.mine[index] {
                fresh = joined(index, own, whole: whole)
                fresh.parts += yours[own] ?? []
            }
            // An opening without a heading stays above all that has one.
            if index == 0, isOpening(piece) { fresh.parts += yours[-1] ?? [] } else if index == 0 { fresh.parts = (yours[-1] ?? []) + fresh.parts }
            kept.parts += fresh.parts
            kept.keptYours = kept.keptYours || fresh.keptYours
            kept.keptHidden = kept.keptHidden || fresh.keptHidden
        }
        return kept
    }

    /// A piece in the place of the note's version of it. What the person
    /// changed there since is joined in; where both changed the same lines,
    /// theirs stays whole and the copy's comes below it.
    private func joined(_ index: Int, _ own: Int, whole: Set<Int> = []) -> Joined {
        let piece = copy.pieces[index], now = note.pieces[own]
        if whole.contains(own) { return Joined(parts: [Part(words: piece.words), Part(words: now.words, slot: own)], keptHidden: true) }
        func one(_ words: String, keptYours: Bool = false) -> Joined {
            let more = keeping(own, in: words)
            return Joined(parts: [Part(words: more ?? words, slot: own)], keptYours: keptYours, keptHidden: more != nil)
        }
        let plain = one(piece.words), taken = plain.parts[0].words
        if now.says(piece) || known.contains(now.words) || taken == now.words { return plain }
        // What it was before the person wrote in it: this piece as it was taken,
        // or what the AI made it from. Never any other, whose words would be
        // taken for ones the copy left out.
        let before = was[index]?.words ?? "", isTaken = NotePiece.apart(now.words, taken) < NotePiece.apart(now.words, before)
        if WordIndex.share(of: isTaken ? taken : before, in: now.words) >= 0.5 {
            if isTaken { return one(now.words, keptYours: true) }
            if let text = LineMerge.merge(base: before + "\n", mine: now.words + "\n", theirs: piece.words + "\n").map(NotePiece.trimmed), more(bare(in: text), than: bare(in: now.words)).isEmpty {
                return one(text, keptYours: true)
            }
        }
        return Joined(parts: [Part(words: now.words, slot: own), Part(words: piece.words)], keptYours: true)
    }

    // MARK: - What the AI never saw

    /// These words, which go where one of the note's pieces was, and below them
    /// the hidden lines of that piece. Nil when it has none they lack.
    private func keeping(_ index: Int, in words: String) -> String? {
        guard let hidden = hidden[index] else { return nil }
        let there = Set(NotePieces.lines(words).map(NotePiece.trimmed))
        let lost = hidden.filter { !$0.secrets.allSatisfy(there.contains) }.map(\.text)
        guard !lost.isEmpty else { return nil }
        // A heading alone may be in them already.
        return ([words].filter { words in !words.isEmpty && !lost.contains { $0.hasPrefix(words + "\n") } } + lost).joined(separator: "\n\n")
    }

    /// What `make` makes, if every password is still blacked out in it. If not,
    /// once more with the pieces it is in left whole. Is that not enough
    /// either, the note stays as it is and the new pieces go below it.
    private func safely(_ new: [NotePiece], _ make: (Set<Int>) -> Joined) -> Result? {
        var whole: Set<Int> = []
        let now = bare(in: note.text)
        while true {
            guard let made = result(make(whole)) else { return nil }
            let open = more(bare(in: made.text), than: now).reduce(into: Set<Int>()) { $0.formUnion(secrets[$1]?.pieces ?? []) }
            if open.isEmpty { return made }
            if open.isSubset(of: whole) { break }
            whole.formUnion(open)
        }
        return result(Joined(parts: asItIs + new.filter { piece in !note.pieces.contains { $0.says(piece) } }.map { Part(words: $0.words) }, keptHidden: true))
    }

    /// The note's lines with a password that can be read in this text, and how
    /// often each.
    private func bare(in text: String) -> [String: Int] {
        guard !secrets.isEmpty else { return [:] }
        var out: [String: Int] = [:]
        for line in Self.shaded(NotePieces.lines(text)) {
            if let secret = secrets[line.words], line.covered < secret.covered { out[line.words, default: 0] += 1 }
        }
        return out
    }

    private func more(_ lines: [String: Int], than before: [String: Int]) -> [String] {
        lines.filter { $0.value > before[$0.key] ?? 0 }.map(\.key)
    }

    /// Each line, and how many bytes of it are blacked out for an AI.
    private static func shaded(_ lines: [String]) -> [(words: String, covered: Int)] {
        var spots = BlackOut.cover(lines.joined()).spots.map(\.source)[...], at = 0
        return lines.map { line in
            let words = NotePiece.trimmed(line), end = at + words.utf8.count
            var covered = 0
            while let spot = spots.first {
                covered += max(0, min(spot.upperBound, end) - max(spot.lowerBound, at))
                if spot.upperBound > at + line.utf8.count { break }
                spots.removeFirst()
            }
            at += line.utf8.count
            return (words, covered)
        }
    }

    private static func hidden(in note: NotePieces) -> ([Int: [Hidden]], [String: (covered: Int, pieces: Set<Int>)]) {
        // With the whole note in sight, as when it was sent.
        var shaded = shaded(NotePieces.lines(note.text)).dropFirst(NotePieces.lines(note.head).count)
        guard shaded.contains(where: { $0.covered > 0 }) else { return ([:], [:]) }
        var out: [Int: [Hidden]] = [:], secrets: [String: (covered: Int, pieces: Set<Int>)] = [:]
        for (index, piece) in note.pieces.enumerated() {
            let lines = NotePieces.lines(piece.text), here = Array(shaded.prefix(lines.count))
            shaded = shaded.dropFirst(lines.count)
            for line in here where line.covered > 0 {
                let known = secrets[line.words] ?? (0, [])
                secrets[line.words] = (max(known.covered, line.covered), known.pieces.union([index]))
            }
            if here.contains(where: { $0.covered > 0 }) { out[index] = blocks(of: lines, here.map(\.covered)) }
        }
        return (out, secrets)
    }

    /// The lines with a password and those that give it away as one. `covered`
    /// says how much of each line is blacked out.
    private static func blocks(of lines: [String], _ covered: [Int]) -> [Hidden] {
        let fenced = NotePieces.fenced(lines), blank = lines.map(NotePieces.isBlank)
        /// Whether they are blacked out where nothing else is in sight.
        func isEnough(_ picked: [Int]) -> Bool { zip(picked, shaded(picked.map { lines[$0] })).allSatisfy { covered[$0] <= $1.covered } }
        func needed(_ first: Int, _ last: Int) -> [Int] {
            var (first, last) = (first, last), top = first
            while top > 0, !blank[top - 1] { top -= 1 }
            // A row of a table: with the names of the columns.
            if lines[first].contains("|"), let rule = (top..<first).last(where: { lines[$0].contains("-") && lines[$0].allSatisfy { "|-:+ \t\n".contains($0) } }), rule > top {
                let picked = [rule - 1, rule] + Array(first...last)
                if isEnough(picked) { return picked }
            }
            while first > 0, fenced.contains(first) { first -= 1 }
            while last + 1 < lines.count, fenced.contains(last + 1) { last += 1 }
            // Its label may be a few lines above it.
            for start in stride(from: first, through: max(0, first - 8), by: -1) where !blank[start] && isEnough(Array(start...last)) { return Array(start...last) }
            while last + 1 < lines.count, !blank[last + 1] { last += 1 }
            return isEnough(Array(top...last)) ? Array(top...last) : Array(lines.indices)
        }
        var picked: [Set<Int>] = [], at = 0
        while at < lines.count {
            guard covered[at] > 0 else { at += 1; continue }
            var end = at
            while end + 1 < lines.count, covered[end + 1] > 0 { end += 1 }
            var more = Set(needed(at, end))
            while let last = picked.last, let from = more.min(), last.contains(where: { $0 >= from - 1 }) { more.formUnion(picked.removeLast()) }
            picked.append(more)
            at = end + 1
        }
        return picked.map { set in
            let all = set.sorted()
            return Hidden(text: NotePiece.trimmed(all.map { lines[$0] }.joined()), secrets: all.filter { covered[$0] > 0 }.map { NotePiece.trimmed(lines[$0]) })
        }
    }

    // MARK: - Putting it together

    private var asItIs: [Part] { note.pieces.enumerated().map { Part(words: $1.words, slot: $0) } }

    /// Text above the first heading. Below one it would be read as part of it.
    private func isOpening(_ piece: NotePiece) -> Bool { piece.heading == nil && pieces.cut < NotePieces.paragraphs }

    /// The place closest to this one where the piece takes no words of another
    /// under its heading, and doesn't fall under one itself.
    private func settled(_ gap: Int, _ piece: NotePiece) -> Int {
        guard pieces.cut < NotePieces.paragraphs else { return gap }
        if isOpening(piece) { return min(gap, note.pieces.firstIndex { !isOpening($0) } ?? note.pieces.count) }
        return note.pieces[gap...].firstIndex { !isOpening($0) } ?? note.pieces.count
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
    private func result(_ made: Joined) -> Result? {
        let parts = made.parts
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
        return out.isSame(as: note.text) ? nil : Result(text: out, keptYours: made.keptYours, keptHidden: made.keptHidden)
    }
}
