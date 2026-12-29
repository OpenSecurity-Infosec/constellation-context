import Foundation

/// Lines of one shape become lines of another: `- name: x` becomes
/// `- **name** x`, and `call priya dec 3 kickoff` becomes
/// `Dec 3, Priya, kickoff`.
///
/// The shape is what the two lines have in common, word for word, with a slot
/// where they differ. The new line is made of the slots and of letters both
/// new lines have. A slot is never left out: its words are the person's.
///
/// All of this is about the words of a line. What stands before them, a
/// bullet, a number, a checkbox, stays each line's own.
public struct LineRule: Hashable, Sendable {
    enum Part: Hashable, Sendable {
        case text([UInt16])
        case slot(Slot)
    }

    /// What may stand in a slot.
    enum Slot: Hashable, Sendable {
        case number
        case word
        /// Both of the person's own were one: "monday" and "friday", or "dec"
        /// and "jan".
        case day, month
        /// Anything without a space.
        case run
        /// Words, at most so many. Nil at the edge of the line, where all the
        /// rest belongs to it.
        case words(most: Int?)
    }

    enum Look: Hashable, Sendable { case same, capital, upper, lower }

    enum Piece: Hashable, Sendable {
        case text([UInt16])
        case slot(Int, Look)
    }

    enum Head: Hashable, Sendable {
        /// Both lines kept theirs. Other lines keep theirs too, if they are of
        /// one of these kinds.
        case kept(Set<TwiceText.HeadKind>)
        /// Both had the one and got the other. Without the spaces in front.
        case changed(from: [UInt16], to: [UInt16])
    }

    let head: Head
    /// The words of both lines began with a letter or a number.
    let beginsWithWord: Bool
    /// The old shape.
    let shape: [Part]
    /// The new line. More than one when the two changes don't say which it
    /// is: then all of them have to agree.
    let made: [[Piece]]
    /// Slots that change places with another, or get another look. What goes
    /// in there has to be a word of that kind and not any part of a sentence.
    let moved: Set<Int>

    var key: String {
        let start = if case .changed(let from, let to) = head { TwiceText.string(from) + "\u{3}" + TwiceText.string(to) + "\u{3}" } else { "" }
        return start + shape.map { part in
            switch part {
            case .text(let units): "t" + TwiceText.string(units)
            case .slot: "s"
            }
        }.joined(separator: "\u{1}") + "\u{2}" + (made.first ?? []).map { piece in
            switch piece {
            case .text(let units): "t" + TwiceText.string(units)
            case .slot(let index, let look): "s\(index)\(look)"
            }
        }.joined(separator: "\u{1}")
    }

    /// A longer line is a paragraph, and has no shape.
    private static let most = 60
    /// Words in a slot that may be more than one.
    private static let mostWords = 4

    // MARK: - Learning

    static func learn(from one: LineChange, _ two: LineChange) -> LineRule? {
        guard one.start != two.start, one.before != one.after, two.before != two.after, one.before != two.before,
              ![one.before, two.before, one.after, two.after].contains(where: { $0.contains(0x7C) }) else { return nil }
        // Ticking off, or moving a line in or out, is about that line.
        guard TwiceText.box(one.before) == TwiceText.box(one.after), TwiceText.box(two.before) == TwiceText.box(two.after),
              indent(one.before) == indent(one.after), indent(two.before) == indent(two.after) else { return nil }
        let (old, old2, new, new2) = (parts(one.before), parts(two.before), parts(one.after), parts(two.after))
        let head: Head
        if old.head == new.head, old2.head == new2.head {
            head = .kept([TwiceText.headKind(one.before), TwiceText.headKind(two.before)])
        } else if old.head == old2.head, new.head == new2.head {
            head = .changed(from: old.head, to: new.head)
        } else {
            return nil
        }
        let was = TwiceTokens(old.words), was2 = TwiceTokens(old2.words), now = TwiceTokens(new.words), now2 = TwiceTokens(new2.words)
        guard [was, was2, now, now2].allSatisfy({ (1...most).contains($0.count) }), !new.words.allSatisfy(TwiceText.isSpace), !new2.words.allSatisfy(TwiceText.isSpace) else { return nil }
        guard let (shape, values) = shape(was, was2) else { return nil }
        guard var made = Maker(values.map(\.0), values.map(\.1), now.all, now2.all).all, !made.isEmpty else { return nil }
        var parts = kinds(shape, moved: moved(made)), sizes = values.map { max(size($0.0), size($0.1)) }
        (parts, made, sizes) = joined(parts, made, sizes)
        let moved = moved(made)
        parts = widened(parts, made, moved: moved, sizes)
        let rule = LineRule(head: head, beginsWithWord: TwiceText.isWord(old.words[0]) && TwiceText.isWord(old2.words[0]), shape: parts, made: made, moved: moved)
        guard rule.isTelling, rule.isNewShape, !rule.isOnlyMarks,
              rule.answer(one.before) == .text(one.after), rule.answer(two.before) == .text(two.after),
              // Made again of its own lines it would never end.
              !rule.fits(one.after), !rule.fits(two.after) else { return nil }
        return rule
    }

    private static func indent(_ line: [UInt16]) -> [UInt16] { Array(line.prefix(while: TwiceText.isSpace)) }

    /// What stands before the words, without the spaces it begins with, and
    /// the words.
    private static func parts(_ line: [UInt16]) -> (head: [UInt16], words: [UInt16]) {
        let head = TwiceText.head(line)
        return (Array(line[min(head, indent(line).count)..<head]), Array(line[head...]))
    }

    /// The longest row of words both lines have, and what is between them.
    /// Nil when one of the lines has nothing where the other has something.
    private static func shape(_ one: TwiceTokens, _ two: TwiceTokens) -> ([Part], [([[UInt16]], [[UInt16]])])? {
        let a = one.all, b = two.all
        var length = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in a.indices.reversed() { for j in b.indices.reversed() { length[i][j] = a[i] == b[j] ? length[i + 1][j + 1] + 1 : max(length[i + 1][j], length[i][j + 1]) } }
        var parts: [Part] = [], values: [([[UInt16]], [[UInt16]])] = [], i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i] == b[j] {
                if case .text(let last)? = parts.last { parts[parts.count - 1] = .text(last + a[i]) } else { parts.append(.text(a[i])) }
                i += 1
                j += 1
                continue
            }
            let from = (i, j)
            while i < a.count || j < b.count, !(i < a.count && j < b.count && a[i] == b[j]) {
                if j >= b.count || i < a.count && length[i + 1][j] >= length[i][j + 1] { i += 1 } else { j += 1 }
            }
            let left = Array(a[from.0..<i]), right = Array(b[from.1..<j])
            guard let slot = slot(left, right) else { return nil }
            parts.append(.slot(slot))
            values.append((left, right))
        }
        return values.isEmpty ? nil : (parts, values)
    }

    private static func slot(_ one: [[UInt16]], _ two: [[UInt16]]) -> Slot? {
        func hasEdge(_ words: [[UInt16]]) -> Bool { words.first.map { $0.allSatisfy(TwiceText.isSpace) } ?? true || words.last.map { $0.allSatisfy(TwiceText.isSpace) } ?? true }
        guard !hasEdge(one), !hasEdge(two) else { return nil }
        if one.count == 1, two.count == 1, TwiceText.isWord(one[0][0]), TwiceText.isWord(two[0][0]) {
            if one[0].allSatisfy(TwiceText.isDigit), two[0].allSatisfy(TwiceText.isDigit) { return .number }
            return [Slot.day, .month].first { $0.isOne(one[0]) && $0.isOne(two[0]) } ?? .word
        }
        if !(one + two).contains(where: { TwiceText.isSpace($0[0]) }) { return .run }
        return .words(most: mostWords)
    }

    private static func size(_ words: [[UInt16]]) -> Int { words.count { TwiceText.isSpace($0[0]) } + 1 }

    private static func moved(_ made: [[Piece]]) -> Set<Int> {
        var out = Set<Int>()
        for pieces in made {
            var seen: [Int] = []
            for case .slot(let slot, let look) in pieces {
                if look != .same { out.insert(slot) }
                let later = seen.filter { $0 > slot }
                if !later.isEmpty { out.formUnion(later + [slot]) }
                seen.append(slot)
            }
        }
        return out
    }

    /// A day that stays where it is may be any word elsewhere: "due: Friday"
    /// and "where: Oslo" are lines of one kind.
    private static func kinds(_ shape: [Part], moved: Set<Int>) -> [Part] {
        var number = -1
        return shape.map { part in
            guard case .slot(let slot) = part else { return part }
            number += 1
            return slot == .day || slot == .month ? .slot(moved.contains(number) ? slot : .word) : part
        }
    }

    /// Two slots that stand side by side in both shapes, and go over as they
    /// are, are one: "Priya Nair" after a colon is a name and not two words.
    private static func joined(_ shape: [Part], _ made: [[Piece]], _ sizes: [Int]) -> ([Part], [[Piece]], [Int]) {
        var shape = shape, made = made, sizes = sizes
        func number(_ index: Int) -> Int { shape[..<index].count { if case .slot = $0 { true } else { false } } }
        var at = 0
        while at + 2 < shape.count {
            guard case .slot(let one) = shape[at], case .text([TwiceText.space]) = shape[at + 1], case .slot(let two) = shape[at + 2],
                  ![one, two].contains(where: { $0 == .day || $0 == .month }) else { at += 1; continue }
            let first = number(at)
            let all = made.map { pieces -> [Piece]? in
                guard let place = pieces.firstIndex(of: .slot(first, .same)), place + 2 < pieces.count, pieces[place + 1] == .text([TwiceText.space]), pieces[place + 2] == .slot(first + 1, .same),
                      pieces.count(where: { if case .slot(let index, _) = $0 { index == first || index == first + 1 } else { false } }) == 2 else { return nil }
                return (pieces[...place] + pieces[(place + 3)...]).map { if case .slot(let index, let look) = $0, index > first { .slot(index - 1, look) } else { $0 } }
            }
            guard !all.contains(nil) else { at += 1; continue }
            made = all.compactMap { $0 }
            shape.replaceSubrange(at...at + 2, with: [.slot(.words(most: mostWords))])
            sizes.replaceSubrange(first...first + 1, with: [sizes[first] + sizes[first + 1]])
        }
        return (shape, made, sizes)
    }

    /// A slot that goes over as it is may be longer elsewhere, when it is
    /// clear where it ends: at a sign, beside a number or at the edge of the
    /// line. One that changes places with another gets only a little longer
    /// than the person's own: a comma stands in any sentence.
    private static func widened(_ shape: [Part], _ made: [[Piece]], moved: Set<Int>, _ sizes: [Int]) -> [Part] {
        var shape = shape, number = -1
        let hasColon = hasColon(shape)
        for (at, part) in shape.enumerated() {
            guard case .slot(let slot) = part else { continue }
            number += 1
            let mine = number
            guard slot != .day, slot != .month, made.allSatisfy({ pieces in pieces.contains(.slot(mine, .same)) && !pieces.contains { if case .slot(mine, let look) = $0 { look != .same } else { false } } }) else { continue }
            func isSign(_ index: Int, last: Bool) -> Bool {
                guard shape.indices.contains(index) else { return true }
                guard case .text(let units) = shape[index] else { return false }
                let words = units.filter { !TwiceText.isSpace($0) }
                let beyond = last ? index - 1 : index + 1
                if words.isEmpty, shape.indices.contains(beyond), shape[beyond] == .slot(.number) { return true }
                return (last ? words.last : words.first).map { !TwiceText.isWord($0) } ?? false
            }
            guard isSign(at - 1, last: true), isSign(at + 1, last: false) else { continue }
            if moved.contains(mine) {
                shape[at] = .slot(.words(most: max(sizes[mine], min(mostWords, sizes[mine] + (hasColon ? 2 : 1)))))
                continue
            }
            shape[at] = .slot(.words(most: at == shape.count - 1 && made.allSatisfy { $0.last == .slot(mine, .same) } ? nil : mostWords))
        }
        return shape
    }

    /// Before a colon is a label, whatever word it is.
    private static func hasColon(_ shape: [Part]) -> Bool { shape.contains { if case .text(let units) = $0 { units.contains(0x3A) } else { false } } }

    /// "but later" is no name, and in "call back" nobody is called Back.
    private static func isPartOfSentence(_ value: [UInt16], hasColon: Bool) -> Bool {
        let words = TwiceText.words(value)
        guard let first = words.first, first.count > 1 || first == "i" && words.count > 1 else { return false }
        if words.count > 1 { return TwiceText.openers.contains(first) }
        return !hasColon && [TwiceText.openers, TwiceText.common, TwiceText.nobody].contains { $0.contains(first) }
    }

    /// The letters both lines have must say more than "a line of a list".
    private var isTelling: Bool { anchors.contains { !TwiceText.isWord($0[0]) || TwiceText.isTelling($0) } }

    /// The words and signs of the old shape.
    private var anchors: [[UInt16]] {
        shape.flatMap { part -> [[UInt16]] in
            guard case .text(let units) = part else { return [] }
            return TwiceTokens(units).all.filter { !TwiceText.isSpace($0[0]) }
        }
    }

    /// Marks round a word that may be any word: "ask **Tom**" and "ask
    /// **Ada**" don't say who else should stand out. A sign in the old shape
    /// does, as in "name: x".
    private var isOnlyMarks: Bool {
        guard case .kept = head, let pieces = made.first, !anchors.contains(where: { !TwiceText.isWord($0[0]) }) else { return false }
        let signs = Set("*_`~=".utf16)
        var old: [UInt16] = [], new: [UInt16] = [], slots: [Int] = []
        for case .text(let units) in shape { old += units }
        for piece in pieces {
            switch piece {
            case .text(let units): new += units
            case .slot(let index, let look):
                guard look == .same else { return false }
                slots.append(index)
            }
        }
        return slots == Array(slots.indices) && new.filter { !signs.contains($0) } == old.filter { !signs.contains($0) }
    }

    /// Slots changed places, or got another look, or signs came or went. The
    /// same line with another word in it is news, and no shape.
    private var isNewShape: Bool {
        guard let pieces = made.first, !isNote(pieces) else { return false }
        var slots: [Int] = [], old: [[UInt16]] = [], new: [[UInt16]] = [], hasLook = false
        for case .text(let units) in shape { old += TwiceTokens(units).all }
        for piece in pieces {
            switch piece {
            case .text(let units): new += TwiceTokens(units).all
            case .slot(let index, let look):
                slots.append(index)
                if look != .same { hasLook = true }
            }
        }
        let steps = new.difference(from: old)
        var changed: [[UInt16]] = []
        for step in steps {
            switch step {
            case .insert(_, let units, _), .remove(_, let units, _): changed.append(units)
            }
        }
        // Struck out, or marked as done: about that line alone. The same
        // word in another place, or with a capital, says nothing new. A dot
        // that goes when a bullet comes was a bullet.
        let hasNewHead = if case .changed = head { true } else { false }
        func news(_ all: [[UInt16]]) -> [String] {
            all.filter { $0 == [0x7E] || TwiceText.isState($0) || TwiceText.isStateSign($0) }.map { TwiceText.string($0).lowercased() }.sorted()
        }
        let was = news(old).filter { !hasNewHead || !$0.unicodeScalars.allSatisfy(TwiceText.isShape) }
        guard was == news(new) else { return false }
        // The same for a tag, or somebody's name with an @.
        func tags(_ units: [[UInt16]]) -> Int { zip(units, units.dropFirst()).count { ($0 == [0x23] || $0 == [0x40]) && TwiceText.isWord($1[0]) } }
        guard tags(old) == tags(new) else { return false }
        if case .changed(let from, let to) = head, from.filter({ !TwiceText.isSpace($0) }) != to.filter({ !TwiceText.isSpace($0) }) { return true }
        return hasLook || slots != Array(slots.indices) || changed.contains { !TwiceText.isWord($0[0]) && !TwiceText.isSpace($0[0]) }
    }

    /// Something was only added in one place, "(no answer)" or "!!": a note on
    /// that line. A full stop or a comma at the end is none.
    private func isNote(_ pieces: [Piece]) -> Bool {
        guard case .kept = head else { return false }
        func tokens(_ units: [UInt16]) -> [Piece] { TwiceTokens(units).all.map(Piece.text) }
        var number = -1
        let old = shape.flatMap { part -> [Piece] in
            if case .text(let units) = part { return tokens(units) }
            number += 1
            return [.slot(number, .same)]
        }
        let new = pieces.flatMap { piece in if case .text(let units) = piece { tokens(units) } else { [piece] } }
        guard new.count > old.count else { return false }
        let start = zip(old, new).prefix { $0 == $1 }.count, end = zip(old[start...].reversed(), new[start...].reversed()).prefix { $0 == $1 }.count
        guard start + end == old.count else { return false }
        let added = new[start..<new.count - end].flatMap { piece in if case .text(let units) = piece { units } else { [] as [UInt16] } }
        return added.contains { TwiceText.isWord($0) && !TwiceText.isDigit($0) } || end == 0 && !added.allSatisfy { TwiceText.isSpace($0) || ".,;:".utf16.contains($0) }
    }

    // MARK: - Using it

    enum Answer: Equatable { case text([UInt16]), unsure(TwiceOffer.Why), isOther }

    private func fits(_ line: [UInt16]) -> Bool { answer(line) != .isOther }

    /// What the line would become.
    func answer(_ line: [UInt16], effort: TwiceEffort? = nil) -> Answer {
        let head = TwiceText.head(line), start = line[..<head], words = Array(line[head...])
        let newHead: [UInt16]
        var why: TwiceOffer.Why?
        switch self.head {
        case .kept(let kinds):
            newHead = Array(start)
            if !kinds.contains(TwiceText.headKind(line)) { why = .otherKindOfLine }
        case .changed(let from, let to):
            let indent = start.prefix(while: TwiceText.isSpace)
            guard start.dropFirst(indent.count).elementsEqual(from) else { return .isOther }
            newHead = indent + to
        }
        guard !words.isEmpty else { return .isOther }
        let spans = TwicePage.spans(words), (results, cut, isKnown) = read(words, spans, effort)
        guard isKnown else { return .unsure(why ?? .twoWays) }
        guard let first = results.first else { return cut.map { .unsure(why ?? $0) } ?? .isOther }
        // `[ ] call`, `"call"` or `• call`, where the two just had words.
        if beginsWithWord, !TwiceText.isWord(words[0]), !spans.contains(where: { words.starts(with: $0.words) }) { why = why ?? .otherShape }
        why = why ?? (results.count == 1 ? nil : .twoWays)
        return why.map(Answer.unsure) ?? .text(newHead + first)
    }

    /// The ways to read these words in the old shape, at most two that differ,
    /// each as the new line. A way that would cut something in two is none;
    /// `cut` says what it was. Not known when there are too many to try.
    private func read(_ line: [UInt16], _ spans: [(words: [UInt16], zone: TwicePage.Zone)], _ effort: TwiceEffort?) -> (results: [[UInt16]], cut: TwiceOffer.Why?, isKnown: Bool) {
        let tokens = TwiceTokens(line)
        guard tokens.count <= Self.most * 2 else { return ([], nil, true) }
        var results: [[UInt16]] = [], cut: TwiceOffer.Why?, budget = 4_000, steps = 0
        defer { effort?.spend(steps) }
        // Signs the new shape brings along: a line with them has it already.
        let marks = marks, hasColon = Self.hasColon(shape)
        func walk(_ part: Int, _ at: Int, _ values: [Range<Int>]) {
            budget -= 1
            steps += 1
            guard budget > 0, results.count < 2 else { return }
            guard part < shape.count else {
                guard at == line.count else { return }
                let values = values.map { Array(line[$0]) }, all = made.map { Self.make($0, values) }
                if !spans.isEmpty { steps += 20 * made.count }
                if let why = all.lazy.compactMap({ Self.cut(spans, $0) }).first ?? (values.allSatisfy(Self.isWhole) && !moved.contains { Self.isPartOfSentence(values[$0], hasColon: hasColon) } ? nil : .otherShape) {
                    if cut == nil || cut == .otherShape { cut = why }
                    return
                }
                for new in all where !results.contains(new) { results.append(new) }
                return
            }
            switch shape[part] {
            case .text(let units):
                if at + units.count <= line.count, line[at..<at + units.count].elementsEqual(units) { walk(part + 1, at + units.count, values) }
            case .slot(let slot):
                guard let first = tokens.ranges.firstIndex(where: { $0.lowerBound == at }), !TwiceText.isSpace(line[at]) else { return }
                var words = 1
                for token in tokens.ranges[first...] {
                    steps += 1
                    let isSpace = TwiceText.isSpace(line[token.lowerBound])
                    if isSpace { words += 1 }
                    if !isSpace, !TwiceText.isWord(line[token.lowerBound]), marks.contains(line[token.lowerBound]) { return }
                    switch slot {
                    case .number: guard token.lowerBound == at, line[token].allSatisfy(TwiceText.isDigit) else { return }
                    case .day, .month: guard token.lowerBound == at, slot.isOne(Array(line[token])) else { return }
                    case .word: guard token.lowerBound == at, TwiceText.isWord(line[token.lowerBound]) else { return }
                    case .run: guard !isSpace else { return }
                    case .words(let most): if let most, words > most { return }
                    }
                    if !isSpace { walk(part + 1, token.upperBound, values + [at..<token.upperBound]) }
                }
            }
        }
        walk(0, 0, [])
        return (results, cut, budget > 0)
    }

    /// Code, a link or an address that would not come out whole.
    private static func cut(_ old: [(words: [UInt16], zone: TwicePage.Zone)], _ new: [UInt16]) -> TwiceOffer.Why? {
        guard !old.isEmpty else { return nil }
        var there = TwicePage.spans(new).map(\.words)
        for span in old {
            guard let index = there.firstIndex(of: span.words) else {
                return switch span.zone {
                case .code: .inCode
                case .link: .inLink
                case .properties: .inProperties
                }
            }
            there.remove(at: index)
        }
        return nil
    }

    private static let brackets: [UInt16: UInt16] = [0x29: 0x28, 0x5D: 0x5B, 0x7D: 0x7B, 0x201D: 0x201C]
    private static let twins = Set("*`~\"".utf16)

    /// Every bracket and mark that opens in these words closes in them.
    private static func isWhole(_ words: [UInt16]) -> Bool {
        var open: [UInt16] = [], twins: [UInt16: Int] = [:]
        for unit in words {
            if brackets.values.contains(unit) { open.append(unit) } else if let one = brackets[unit] {
                guard open.popLast() == one else { return false }
            } else if Self.twins.contains(unit) { twins[unit, default: 0] += 1 }
        }
        return open.isEmpty && twins.values.allSatisfy { $0 % 2 == 0 }
    }

    private var marks: Set<UInt16> {
        var old = Set<UInt16>(), new = Set<UInt16>()
        for case .text(let units) in shape { old.formUnion(units) }
        for case .text(let units) in made.joined() { new.formUnion(units) }
        return new.subtracting(old).intersection(Set("*_`=[]~|\"".utf16))
    }

    private static func make(_ pieces: [Piece], _ values: [[UInt16]]) -> [UInt16] {
        pieces.flatMap { piece -> [UInt16] in
            switch piece {
            case .text(let units): units
            case .slot(let index, let look): look.of(values[index])
            }
        }
    }

    /// It has the words and signs of the old shape, in this order, so it may
    /// have been meant to be of the same kind.
    private func isNear(_ line: [UInt16]) -> Bool {
        let parts = Self.parts(line), words = anchors
        switch head {
        case .kept(let kinds): guard kinds.contains(TwiceText.headKind(line)) else { return false }
        // It has the new one already.
        case .changed(_, let to): guard parts.head != to else { return false }
        }
        // `---` is no line of words.
        guard !words.isEmpty, parts.words.contains(where: TwiceText.isWord) else { return false }
        var at = 0
        for token in TwiceTokens(parts.words).all where at < words.count && token == words[at] { at += 1 }
        return at == words.count
    }

    /// The lines from one heading to the next around those the person changed.
    /// The same shape under another heading can mean something else.
    func offer(_ changes: [LineChange], in page: TwicePage) -> TwiceOffer? {
        let mine = changes.filter { answer($0.before) == .text($0.after) && page.lines[page.line(at: $0.start)].isPlain }
        guard mine.first == changes.first else { return nil }
        let numbers = Set(mine.map { page.line(at: $0.start) })
        var places: [TwiceOffer.Place] = [], unsure: [TwiceOffer.Unsure] = []
        func isEdge(_ number: Int) -> Bool { page.lines[number].isHeading || !page.lines[number].isPlain && !page.lines[number].isInItem }
        var section = 0
        var sections: [Range<Int>] = []
        for number in page.lines.indices where isEdge(number) {
            sections.append(section..<number)
            section = number + 1
        }
        sections.append(section..<page.lines.count)
        for lines in sections where numbers.contains(where: lines.contains) {
            for number in lines where !numbers.contains(number) && page.lines[number].isPlain && !page.lines[number].isBlank {
                guard !page.effort.isOver else { return nil }
                let range = page.lines[number].range, line = Array(page.units[range])
                guard !line.contains(0x7C) else { continue }
                switch answer(line, effort: page.effort) {
                case .text(let new):
                    if new != line { places.append(.init(range: NSRange(range), old: TwiceText.string(line), new: TwiceText.string(new))) }
                case .unsure(let why): unsure.append(.init(range: NSRange(range), why: why))
                case .isOther:
                    if isNear(line), !marks.contains(where: Self.parts(line).words.contains) { unsure.append(.init(range: NSRange(range), why: .otherShape)) }
                }
            }
        }
        return TwiceOffer(
            rule: .lines(self), done: mine.sorted { $0.start < $1.start }.map { .init(range: $0.range, old: TwiceText.string($0.before)) }, places: places, unsure: unsure)
    }
}

extension LineRule.Slot {
    func isOne(_ word: [UInt16]) -> Bool {
        let word = TwiceText.string(word).lowercased()
        return switch self {
        case .day: TwiceText.days.contains(word) || ["today", "tomorrow", "tonight", "yesterday"].contains(word)
        case .month: TwiceText.months.contains(word)
        default: false
        }
    }
}

extension LineRule.Look {
    func of(_ units: [UInt16]) -> [UInt16] {
        let text = TwiceText.string(units)
        return switch self {
        case .same: units
        case .capital: Array((text.prefix(1).uppercased() + text.dropFirst()).utf16)
        case .upper: Array(text.uppercased().utf16)
        case .lower: Array(text.lowercased().utf16)
        }
    }
}

/// Finds how both new lines are made of the slots and of letters they share.
private struct Maker {
    typealias Piece = LineRule.Piece

    private let one: [[UInt16]], two: [[UInt16]]
    /// For each slot, the ways it can go over and what each gives.
    private var ways: [[(look: LineRule.Look, one: [[UInt16]], two: [[UInt16]])]] = []

    init(_ values: [[[UInt16]]], _ others: [[[UInt16]]], _ one: [[UInt16]], _ two: [[UInt16]]) {
        (self.one, self.two) = (one, two)
        ways = zip(values, others).map { value, other in
            let value = Array(value.joined()), other = Array(other.joined())
            var known: [([UInt16], [UInt16])] = []
            return [LineRule.Look.same, .capital, .upper, .lower].compactMap { look in
                // One letter alone doesn't say which look was meant.
                guard look == .same || value.count > 1 || other.count > 1 else { return nil }
                let made = (look.of(value), look.of(other))
                guard !known.contains(where: { $0 == made }) else { return nil }
                known.append(made)
                return (look, TwiceTokens(made.0).all, TwiceTokens(made.1).all)
            }
        }
    }

    /// Nil when there are too many ways to tell.
    var all: [[Piece]]? {
        var found: [[Piece]] = [], budget = 4_000
        func isAt(_ words: [[UInt16]], _ line: [[UInt16]], _ at: Int) -> Bool { at + words.count <= line.count && line[at..<at + words.count].elementsEqual(words) }
        func walk(_ i: Int, _ j: Int, _ made: [Piece], _ used: [Int]) {
            budget -= 1
            guard budget > 0, found.count < 8 else { return }
            if i == one.count, j == two.count {
                if used.allSatisfy({ $0 > 0 }) { found.append(made) }
                return
            }
            for (slot, looks) in ways.enumerated() where used[slot] < 2 {
                // Left as it is, if that will do: nobody meant a capital that was there.
                guard let way = looks.first(where: { isAt($0.one, one, i) && isAt($0.two, two, j) }) else { continue }
                var used = used
                used[slot] += 1
                walk(i + way.one.count, j + way.two.count, made + [.slot(slot, way.look)], used)
            }
            guard i < one.count, j < two.count, one[i] == two[j] else { return }
            var made = made
            if case .text(let last)? = made.last { made[made.count - 1] = .text(last + one[i]) } else { made.append(.text(one[i])) }
            walk(i + 1, j + 1, made, used)
        }
        walk(0, 0, [], ways.map { _ in 0 })
        return budget > 0 && found.count < 8 ? found : nil
    }
}
