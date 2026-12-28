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
        /// The note has it in one piece with words of the person's.
        var isHeld = false
    }

    public let pieces: CopyPieces
    public let match: PieceMatch
    private var note: NotePieces { pieces.now }
    private var copy: NotePieces { pieces.changed }
    /// For each piece of the copy, what the AI made it from.
    private let was: [NotePiece?]
    /// Pieces of the note as it was, and what AIs made of those, each with the
    /// one it was first made from. Any other was written by the person since.
    private let known: [String: String]
    /// How often the note as it was, or any copy, has a piece that is in one
    /// more than once.
    private let often: [String: Int]
    /// Every word of the note as it was. Empty when no piece was written in.
    private let oldWords: Set<String>
    /// By the piece of the note they are in.
    private let hidden: [Int: [Hidden]]
    /// The lines with a password, how much of each is blacked out in the note
    /// as it is, and the pieces they are in.
    private let secrets: [String: (covered: Int, pieces: Set<Int>)]

    /// `cut` as `CopyPieces` has it. `others` with the newest first.
    public init(note text: String, file: CopiedFile, others: [CopiedFile] = [], cut: Int? = nil) {
        let all = CopyPieces(file, beside: text, cut: cut)
        pieces = all
        let made = PieceMatch(note: all.original.pieces, copy: all.changed.pieces), old = made.mine.map { $0.map { all.original.pieces[$0] } }
        was = old
        match = all.now.pieces == all.original.pieces ? made : PieceMatch(note: all.now.pieces, copy: all.changed.pieces) { old[$0] }
        let known = Self.known(all, others)
        (self.known, often) = known
        oldWords = all.now.pieces.allSatisfy { known.0[$0.words] != nil } ? [] : WordIndex.words(of: all.original.text)
        let unseen = text.isSame(as: file.original) ? [] : Set(Self.shaded(NotePieces.lines(all.original.text)).filter { $0.covered > 0 }.map(\.words))
        (hidden, secrets) = Self.hidden(in: all.now, unseen)
    }

    /// What the person wrote after this copy may be in a later one: as it was,
    /// or in what that AI made of it. Neither is known.
    private static func known(_ own: CopyPieces, _ others: [CopiedFile]) -> ([String: String], [String: Int]) {
        var known: [String: String] = [:], often: [String: Int] = [:]
        func add(_ words: String, from old: String) { if known[words] == nil { known[words] = known[old] ?? old } }
        func count(_ pieces: [NotePiece]) {
            for (words, count) in Dictionary(pieces.map { ($0.words, 1) }, uniquingKeysWith: +) where count > 1 { often[words] = max(count, often[words] ?? 0) }
        }
        for piece in own.original.pieces + own.changed.pieces { add(piece.words, from: piece.words) }
        count(own.original.pieces)
        count(own.changed.pieces)
        for file in others.reversed() {
            let other = CopyPieces(file, beside: "", cut: own.cut), original = other.original.pieces, changed = other.changed.pieces
            let isAll = original.allSatisfy { known[$0.words] != nil }, match = PieceMatch(note: original, copy: changed)
            // That AI may have put words of the person's in with others.
            func words(_ isKnown: Bool) -> Set<String> { original.filter { (known[$0.words] != nil) == isKnown }.reduce(into: []) { $0.formUnion(WordIndex.words(of: $1.words)) } }
            let typed = isAll ? [] : words(false).subtracting(words(true))
            for (index, piece) in changed.enumerated() {
                let old = match.mine[index].map { original[$0].words }
                if isAll || old.map({ known[$0] != nil }) == true && typed.isDisjoint(with: WordIndex.words(of: piece.words)) { add(piece.words, from: old ?? piece.words) }
            }
            count(changed)
        }
        return (known, often)
    }

    /// Whether taking this piece would change what the note says there. Not so
    /// for one that was taken and that the person wrote on in since.
    public func changes(_ index: Int) -> Bool {
        guard let own = match.mine[index] else { return !isHeld(copy.pieces[index]) }
        return joined(index, own).parts.map(\.words) != [note.pieces[own].words]
    }

    /// The whole note with this piece in it. Nil when it says all of it already.
    public func taking(_ index: Int, at place: CopyPlace) -> Result? {
        guard copy.pieces.indices.contains(index) else { return nil }
        let piece = copy.pieces[index], own = match.mine[index]
        if own.map({ note.pieces[$0].says(piece) }) ?? isHeld(piece) { return nil }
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

    private func all(_ whole: Set<Int>) -> Joined { all(whole, staying: []) }

    /// `staying` are pieces the copy left out that stay all the same.
    private func all(_ whole: Set<Int>, staying: Set<Int>) -> Joined {
        var kept = Joined(parts: []), gone: [Int] = []
        /// The person's own pieces that the copy knows nothing of, by the piece
        /// of the note they stand behind.
        var yours: [Int: [Part]] = [:]
        let matched = Set(match.mine.compactMap { $0 })
        var last = -1, seen = Dictionary(matched.map { (note.pieces[$0].words, 1) }, uniquingKeysWith: +)
        for (index, piece) in note.pieces.enumerated() {
            if matched.contains(index) {
                last = index
                continue
            }
            seen[piece.words, default: 0] += 1
            // One more of the same than there ever was is the person's too.
            if staying.contains(index) || known[piece.words] == nil || seen[piece.words] ?? 0 > often[piece.words] ?? 1 {
                yours[last, default: []].append(Part(words: piece.words, slot: index))
                kept.keptYours = true
            } else if let words = whole.contains(index) ? piece.words : keeping(index, in: piece.heading == nil ? "" : String(piece.words.prefix { $0 != "\n" })) {
                // The copy left this one out, and never knew what is hidden in it.
                yours[last, default: []].append(Part(words: words))
                kept.keptHidden = true
            } else {
                gone.append(index)
            }
        }
        if copy.pieces.isEmpty { kept.parts = yours[-1] ?? [] }
        for (index, piece) in copy.pieces.enumerated() {
            var fresh = Joined(parts: [Part(words: piece.words, isHeld: match.mine[index] == nil && isHeld(piece))])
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
        let rest = kept.parts.filter { !$0.isHeld }
        kept.parts.removeAll { part in part.isHeld && (isTitle(part.words) || rest.contains { Self.holds($0.words, part.words) }) }
        // Left out, but the copy has a line of it in a piece that didn't go in
        // whole, as the person had changed the note there.
        let lost = Self.lines(of: copy.pieces).subtracting(Self.lines(of: kept.parts.map(\.words)))
        let more = lost.isEmpty ? [] : gone.filter { !lost.isDisjoint(with: Self.lines(of: [note.pieces[$0].words])) }
        return more.isEmpty ? kept : all(whole, staying: staying.union(more))
    }

    /// A piece in the place of the note's version of it. What the person
    /// changed there since is joined in; where both changed the same lines,
    /// theirs stays whole and the copy's comes below it.
    private func joined(_ index: Int, _ own: Int, whole: Set<Int> = []) -> Joined {
        let piece = copy.pieces[index], now = note.pieces[own]
        if whole.contains(own) { return Joined(parts: (Self.holds(now.words, piece.words) ? [] : [Part(words: piece.words)]) + [Part(words: now.words, slot: own)], keptHidden: true) }
        func one(_ words: String, keptYours: Bool = false) -> Joined {
            let more = keeping(own, in: words)
            return Joined(parts: [Part(words: more ?? words, slot: own)], keptYours: keptYours, keptHidden: more != nil)
        }
        let plain = one(piece.words), taken = plain.parts[0].words
        if now.says(piece) || taken == now.words { return plain }
        // The note as it was, or what an AI made of the same piece. Another
        // piece that only has the same heading is not this one's to replace.
        let from = [was[index], piece].compactMap { $0 }
        if let first = known[now.words], from.contains(where: { first == known[$0.words] }), was[index]?.says(now) == true || !holdsMore(now, than: from) { return plain }
        // What it was before the person wrote in it: this piece as it was taken,
        // or what the AI made it from. Never any other, whose words would be
        // taken for ones the copy left out.
        let before = was[index]?.words ?? "", new = WordIndex.words(of: piece.words).subtracting(oldWords)
        let isTaken = NotePiece.apart(now.words, taken) < NotePiece.apart(now.words, before) && (new.isEmpty || WordIndex.share(of: new.joined(separator: " "), in: now.words) >= 0.5)
        if known[now.words] == nil, WordIndex.share(of: isTaken ? taken : before, in: now.words) >= 0.5 {
            if isTaken { return one(now.words, keptYours: true) }
            if let text = LineMerge.merge(base: before + "\n", mine: now.words + "\n", theirs: piece.words + "\n").map(NotePiece.trimmed), more(bare(in: text), than: bare(in: now.words)).isEmpty,
               keeping(own, in: text) == nil, Self.isCodeWhole(text, [now.words, piece.words]) {
                return one(text, keptYours: true)
            }
        }
        return Joined(parts: [Part(words: now.words, slot: own)] + (Self.holds(now.words, piece.words) ? [] : [Part(words: piece.words)]), keptYours: true)
    }

    /// Whether another AI put lines of another part of the note in this piece.
    private func holdsMore(_ piece: NotePiece, than others: [NotePiece]) -> Bool {
        !Self.lines(of: [piece]).subtracting(Self.lines(of: others)).isDisjoint(with: Self.lines(of: pieces.original.pieces))
    }

    /// The lines with words in them.
    private static func lines(of pieces: [NotePiece]) -> Set<String> { lines(of: pieces.map(\.words)) }

    private static func lines(of texts: [String]) -> Set<String> {
        Set(texts.flatMap(NotePieces.lines).map(NotePiece.trimmed).filter { !$0.isEmpty })
    }

    /// Whether it went in beside words of the person's and is one piece with
    /// them now, as text above the first heading is.
    private func isHeld(_ piece: NotePiece) -> Bool { isTitle(piece.words) || note.pieces.contains { known[$0.words] == nil && Self.holds($0.words, piece.words) } }

    /// A paragraph the person moved to the first line is the title now.
    private func isTitle(_ words: String) -> Bool { note.hasTitle && note.head != pieces.original.head && NotePiece.trimmed(note.head).split(separator: "\n").last.map { $0 == words } ?? false }

    private static func holds(_ text: String, _ lines: String) -> Bool { ("\n" + text + "\n").range(of: "\n" + lines + "\n", options: .literal) != nil }

    /// Whether no line went in or out of a code block, and none is left open.
    private static func isCodeWhole(_ text: String, _ sources: [String]) -> Bool {
        func code(_ text: String) -> (inside: Set<String>, outside: Set<String>, isOpen: Bool) {
            let lines = NotePieces.lines(text + "\n\n"), fenced = NotePieces.fenced(lines)
            return (Set(fenced.map { lines[$0] }), Set(lines.indices.filter { !fenced.contains($0) }.map { lines[$0] }), fenced.contains(lines.count - 1))
        }
        let made = code(text), from = sources.map(code)
        return made.inside.isSubset(of: from.reduce(["\n"]) { $0.union($1.inside) }) && made.outside.isSubset(of: from.reduce(["\n"]) { $0.union($1.outside) })
            && (!made.isOpen || from.contains { $0.isOpen })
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

    /// `unseen` are lines the AI never saw, though nothing covers them now: the
    /// person took their label away.
    private static func hidden(in note: NotePieces, _ unseen: Set<String>) -> ([Int: [Hidden]], [String: (covered: Int, pieces: Set<Int>)]) {
        // With the whole note in sight, as when it was sent.
        var shaded = shaded(NotePieces.lines(note.text)).dropFirst(NotePieces.lines(note.head).count)
        func isSecret(_ line: (words: String, covered: Int)) -> Bool { line.covered > 0 || unseen.contains(line.words) }
        guard shaded.contains(where: isSecret) else { return ([:], [:]) }
        var out: [Int: [Hidden]] = [:], secrets: [String: (covered: Int, pieces: Set<Int>)] = [:]
        for (index, piece) in note.pieces.enumerated() {
            let lines = NotePieces.lines(piece.text), here = Array(shaded.prefix(lines.count))
            shaded = shaded.dropFirst(lines.count)
            for line in here where isSecret(line) {
                let known = secrets[line.words] ?? (0, [])
                secrets[line.words] = (max(known.covered, line.covered), known.pieces.union([index]))
            }
            if here.contains(where: isSecret) { out[index] = blocks(of: lines, here.map(\.covered), here.map(isSecret)) }
        }
        return (out, secrets)
    }

    /// The lines with a password and those that give it away as one. `covered`
    /// says how much of each line is blacked out.
    private static func blocks(of lines: [String], _ covered: [Int], _ isSecret: [Bool]) -> [Hidden] {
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
            guard isSecret[at] else { at += 1; continue }
            var end = at
            while end + 1 < lines.count, isSecret[end + 1] { end += 1 }
            var more = Set(needed(at, end))
            while let last = picked.last, let from = more.min(), last.contains(where: { $0 >= from - 1 }) { more.formUnion(picked.removeLast()) }
            picked.append(more)
            at = end + 1
        }
        return picked.map { set in
            let all = set.sorted()
            return Hidden(text: NotePiece.trimmed(all.map { lines[$0] }.joined()), secrets: all.filter { isSecret[$0] }.map { NotePiece.trimmed(lines[$0]) })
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
        // A rule on the first line would open front matter.
        if note.head.isEmpty, out.hasPrefix("---"), !note.text.hasPrefix("---") { out = "\n" + out }
        return out.isSame(as: note.text) ? nil : Result(text: out, keptYours: made.keptYours, keptHidden: made.keptHidden)
    }
}
