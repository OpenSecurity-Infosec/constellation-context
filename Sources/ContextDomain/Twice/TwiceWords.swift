import Foundation

/// Words that are of one kind by their looks alone.
public enum WordKind: String, CaseIterable, Sendable {
    /// `report.pdf`
    case file
    /// `max_retry_count`
    case codeName
    /// `10.0.0.12`
    case address
    /// `CVE-2026-1234`
    case cve

    private static let patterns: [(WordKind, NSRegularExpression?)] = [
        (.address, regex(#"^(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)$"#)),
        (.cve, regex(#"^CVE-\d{4}-\d{4,7}$"#)),
        (.codeName, regex(#"^[A-Za-z][A-Za-z0-9]*(?:_[A-Za-z0-9]+)+$"#)),
        (.file, regex(#"^[A-Za-z0-9][A-Za-z0-9_\-]*(?:\.[A-Za-z0-9_\-]+)*\.(?:swift|py|js|ts|tsx|jsx|rb|go|rs|c|h|cpp|java|kt|sh|sql|html|css|json|yaml|yml|toml|xml|csv|tsv|txt|md|pdf|docx?|xlsx?|pptx?|png|jpe?g|gif|svg|zip|tar|gz|log|conf|cfg|ini|env|plist|pem|exe|dll)$"#)),
    ]

    private static func regex(_ pattern: String) -> NSRegularExpression? { try? NSRegularExpression(pattern: pattern) }

    static func of(_ units: [UInt16]) -> WordKind? {
        guard units.count > 2, units.count < 100 else { return nil }
        let text = TwiceText.string(units), whole = NSRange(location: 0, length: units.count)
        guard let kind = patterns.first(where: { $0.1?.firstMatch(in: text, range: whole) != nil })?.0 else { return nil }
        // "Node.js" is a product, and "2.c" a part of a text.
        if kind == .file, units.first.map({ (65...90).contains($0) }) == true && text.hasSuffix(".js") || text.prefix(while: { $0 != "." }).allSatisfy(\.isNumber) && text.split(separator: ".").last?.count == 1 { return nil }
        return kind
    }

    private static let numbered = regex(#"^[A-Z][A-Z0-9]{1,9}-(?=\d{1,7}$)"#)

    /// `OPS-` of `OPS-12`. UTF-8 and SHA-256 look the same, so the letters
    /// have to be the person's own.
    static func series(_ units: [UInt16]) -> [UInt16]? {
        guard units.count > 3, units.count < 20 else { return nil }
        return numbered?.firstMatch(in: TwiceText.string(units), range: NSRange(location: 0, length: units.count)).map { Array(units.prefix($0.range.length)) }
    }
}

/// What the person did in one line, told by its words.
struct WordChanges {
    /// One change in it. Ranges count from the start of the line.
    struct Edit {
        enum Kind { case words, mark(open: [UInt16], close: [UInt16]), date([DateRule]) }
        var kind: Kind
        var old: [UInt16], new: [UInt16]
        var place: Range<Int>
        /// Which of the line's pieces it is made of.
        var pieces: Range<Int>
        /// All there is in a cell, in brackets or behind a colon: news, and no new name.
        var isValue = false
    }

    let line: LineChange
    let pieces: [WordHunk]
    private(set) var edits: [Edit] = []
    /// A line that was written anew has no small changes in it.
    private static let most = 12

    init(_ line: LineChange) {
        self.line = line
        pieces = TwiceText.difference(TwiceTokens(line.before), TwiceTokens(line.after))
        guard !pieces.isEmpty, pieces.count <= Self.most else { return }
        edits = dates() + marks() + words()
    }

    // MARK: - Reading the line

    private func words() -> [Edit] {
        let (before, after) = (line.before, line.after)
        var runs: [Range<Int>] = [], start = 0
        for next in 1...pieces.count {
            if next < pieces.count, isOnlySpace(between: next - 1) { continue }
            if next - start > 1 { runs.append(start..<next) }
            start = next
        }
        return (runs + pieces.indices.map { $0..<$0 + 1 }).compactMap { run in
            var old = pieces[run.lowerBound].old.lowerBound..<pieces[run.upperBound - 1].old.upperBound
            var new = pieces[run.lowerBound].new.lowerBound..<pieces[run.upperBound - 1].new.upperBound
            // Words that only came or went say nothing of the words beside
            // them, unless they are a part of one name.
            func hasEdge(_ part: Range<Int>, _ units: [UInt16]) -> Bool { !part.isEmpty && (TwiceText.isSpace(units[part.lowerBound]) || TwiceText.isSpace(units[part.upperBound - 1])) }
            guard !hasEdge(old, before), !hasEdge(new, after) else { return nil }
            if old.isEmpty || new.isEmpty {
                guard (old.isEmpty ? after[new] : before[old]).contains(where: TwiceText.isWord) else { return nil }
            }
            let wide = TwiceText.name(around: old, in: before), wider = TwiceText.name(around: new, in: after)
            // The same letters around both, or the name was changed in more places.
            let head = old.lowerBound - wide.lowerBound, tail = wide.upperBound - old.upperBound
            guard head == new.lowerBound - wider.lowerBound, tail == wider.upperBound - new.upperBound, !pieces.enumerated().contains(where: { index, piece in
                !run.contains(index) && (piece.old.overlaps(wide) || piece.new.overlaps(wider))
            }) else { return nil }
            (old, new) = (wide, wider)
            guard !old.isEmpty, !new.isEmpty else { return nil }
            return Edit(kind: .words, old: Array(before[old]), new: Array(after[new]), place: new, pieces: run, isValue: isValue(old))
        }
    }

    private func isOnlySpace(between piece: Int) -> Bool {
        let old = line.before[pieces[piece].old.upperBound..<pieces[piece + 1].old.lowerBound]
        // Marks put round a word are told by themselves.
        return !old.isEmpty && old.allSatisfy(TwiceText.isSpace)
    }

    private func isValue(_ range: Range<Int>) -> Bool {
        let before = line.before, head = TwiceText.head(before)
        let left = before[min(head, range.lowerBound)..<range.lowerBound].last { !TwiceText.isSpace($0) }
        let right = before[range.upperBound...].first { !TwiceText.isSpace($0) }
        return (left == nil || "|:=".utf16.contains(left ?? 0)) && (right == nil || right == 0x7C) || left == 0x28 && right == 0x29
    }

    private static let pairs: [(open: String, close: String)] = [("**", "**"), ("__", "__"), ("*", "*"), ("_", "_"), ("`", "`"), ("==", "=="), ("[[", "]]"), ("\"", "\""), ("\u{201C}", "\u{201D}")]

    private func marks() -> [Edit] {
        guard pieces.count > 1 else { return [] }
        return (0..<pieces.count - 1).compactMap { index in
            let one = pieces[index], two = pieces[index + 1]
            guard one.old.isEmpty, two.old.isEmpty else { return nil }
            let open = Array(line.after[one.new]), close = Array(line.after[two.new]), words = one.old.upperBound..<two.old.lowerBound
            guard Self.pairs.contains(where: { $0.open.utf16.elementsEqual(open) && $0.close.utf16.elementsEqual(close) }),
                  !words.isEmpty, !TwiceText.isSpace(line.before[words.lowerBound]), !TwiceText.isSpace(line.before[words.upperBound - 1]),
                  TwiceText.name(around: words, in: line.before) == words else { return nil }
            return Edit(
                kind: .mark(open: open, close: close), old: Array(line.before[words]), new: open + line.before[words] + close,
                place: one.new.lowerBound..<two.new.upperBound, pieces: index..<index + 2)
        }
    }

    private func dates() -> [Edit] {
        DateRule.dates(in: line.before).compactMap { old in
            // From the date's first letter to its last, with all that was done there.
            func isIn(_ piece: WordHunk) -> Bool { piece.old.lowerBound <= old.upperBound && piece.old.upperBound >= old.lowerBound && (piece.old.isEmpty || piece.old.overlaps(old)) }
            guard let first = pieces.firstIndex(where: isIn), let last = pieces.lastIndex(where: isIn),
                  pieces[first].old.lowerBound >= old.lowerBound, pieces[last].old.upperBound <= old.upperBound else { return nil }
            let new = pieces[first].new.lowerBound - (pieces[first].old.lowerBound - old.lowerBound)..<pieces[last].new.upperBound + (old.upperBound - pieces[last].old.upperBound)
            let was = Array(line.before[old]), now = Array(line.after[new])
            guard TwiceText.name(around: new, in: line.after) == new else { return nil }
            let rules = DateRule.all(from: TwiceText.string(was), to: TwiceText.string(now))
            return rules.isEmpty ? nil : Edit(kind: .date(rules), old: was, new: now, place: new, pieces: first..<last + 1)
        }
    }

    // MARK: - What two changes have in common

    /// - Parameter all: the rule says everything that was done in both lines.
    func rule(with other: WordChanges, all: Bool) -> TwiceRule? {
        guard all || pieces.count <= 3 && other.pieces.count <= 3 else { return nil }
        for mine in edits {
            for theirs in other.edits {
                guard let rule = Self.common(mine, theirs) else { continue }
                if all ? covers(rule) && other.covers(rule) : isApart(rule, from: other) { return rule }
            }
        }
        return nil
    }

    /// The rest of what was done in the two lines is of another kind each
    /// time. Something done in both that the rule doesn't do means that the
    /// rule is only a part of what the person wants.
    private func isApart(_ rule: TwiceRule, from other: WordChanges) -> Bool {
        if case .words(let old, let new) = rule, (old + new).contains(where: { TwiceText.isSpace($0) || Set("*_`=~[]\"".utf16).contains($0) }) { return false }
        let mine = rest(of: rule), theirs = other.rest(of: rule)
        return !mine.contains { one in theirs.contains { $0 == one || $0.old.isEmpty && one.old.isEmpty || $0.new.isEmpty && one.new.isEmpty } }
    }

    private func rest(of rule: TwiceRule) -> [(old: [UInt16], new: [UInt16])] {
        let told = done(by: rule).reduce(into: Set<Int>()) { $0.formUnion($1.pieces) }
        return pieces.enumerated().filter { !told.contains($0.offset) }.map { (Array(line.before[$0.element.old]), Array(line.after[$0.element.new])) }
    }

    /// Two of the same in one line.
    func ruleWithin() -> TwiceRule? {
        for (index, one) in edits.enumerated() {
            for two in edits.dropFirst(index + 1) where !one.pieces.overlaps(two.pieces) {
                if let rule = Self.common(one, two), covers(rule) { return rule }
            }
        }
        return nil
    }

    private func covers(_ rule: TwiceRule) -> Bool {
        let told = done(by: rule).reduce(into: Set<Int>()) { $0.formUnion($1.pieces) }
        return told.count == pieces.count
    }

    /// The changes in this line that the rule makes, letter by letter.
    func done(by rule: TwiceRule) -> [Edit] {
        var out: [Edit] = []
        for edit in edits where Self.replays(rule, edit) && !out.contains(where: { $0.pieces.overlaps(edit.pieces) }) { out.append(edit) }
        return out
    }

    static func replays(_ rule: TwiceRule, _ edit: Edit) -> Bool {
        switch (rule, edit.kind) {
        case (.words(let old, let new), .words): edit.old == old && edit.new == new && !edit.isValue
        case (.mark(let open, let close, .word(let word)), .mark): edit.old == word && edit.new == open + word + close
        case (.mark(let open, let close, .kind(let kind)), .mark): WordKind.of(edit.old) == kind && edit.new == open + edit.old + close
        case (.mark(let open, let close, .series(let letters)), .mark): WordKind.series(edit.old) == letters && edit.new == open + edit.old + close
        case (.dates(let rules), .date): rules.allSatisfy { $0.answer(TwiceText.string(edit.old)) == .text(TwiceText.string(edit.new)) }
        default: false
        }
    }

    private static func common(_ one: Edit, _ two: Edit) -> TwiceRule? {
        switch (one.kind, two.kind) {
        case (.words, .words):
            guard one.old == two.old, one.new == two.new, !one.isValue, !two.isValue, TwiceText.isTelling(one.old), !TwiceText.isState(one.new),
                  !TwiceText.isOtherValue(one.old, one.new), !TwiceText.isOtherEnding(one.old, one.new) else { return nil }
            return .words(old: one.old, new: one.new)
        case (.mark(let open, let close), .mark(let open2, let close2)):
            guard open == open2, close == close2 else { return nil }
            if one.old == two.old { return TwiceText.isTelling(one.old) ? .mark(open: open, close: close, round: .word(one.old)) : nil }
            if let letters = WordKind.series(one.old) { return WordKind.series(two.old) == letters ? .mark(open: open, close: close, round: .series(letters)) : nil }
            guard let kind = WordKind.of(one.old), kind == WordKind.of(two.old) else { return nil }
            return .mark(open: open, close: close, round: .kind(kind))
        case (.date(let mine), .date(let theirs)):
            let rules = DateRule.common(mine, theirs)
            return rules.isEmpty ? nil : .dates(rules)
        default: return nil
        }
    }
}

/// Looks for the places of a rule about words.
struct WordFinder {
    let rule: TwiceRule
    let page: TwicePage

    func offer(_ changes: [LineChange]) -> TwiceOffer? {
        guard let newest = changes.first else { return nil }
        let lines = changes.map(WordChanges.init)
        var rule = rule
        if case .dates(let all) = rule {
            // A third date the person wrote out can say which way it is.
            let known = lines.flatMap { line in line.edits.filter { edit in all.contains { WordChanges.replays(.dates([$0]), edit) } } }
            let left = all.filter { one in known.allSatisfy { WordChanges.replays(.dates([one]), $0) } }
            guard !left.isEmpty else { return nil }
            rule = .dates(left)
        }
        var done: [TwiceOffer.Done] = []
        for line in lines {
            for edit in line.done(by: rule) {
                let place = line.line.start + edit.place.lowerBound..<line.line.start + edit.place.upperBound
                // What was changed in code is about that code. Marks that were
                // just put there make code or a link of the words themselves.
                let isPlain = if case .mark = rule { page.lines[page.line(at: place.lowerBound)].isPlain } else { page.zone(of: place) == nil }
                if isPlain { done.append(.init(range: NSRange(place), old: TwiceText.string(edit.old))) }
            }
        }
        guard done.contains(where: { NSLocationInRange($0.range.location, newest.range) || $0.range.location == newest.start }) else { return nil }
        done.sort { $0.range.location < $1.range.location }
        let taken = done.map { Range($0.range) ?? 0..<0 }
        let (places, unsure): ([TwiceOffer.Place], [TwiceOffer.Unsure]) = switch rule {
        case .words(let old, let new): words(old, new, besides: taken)
        case .mark(let open, let close, .word(let word)): marks(open, close, round: word, besides: taken)
        case .mark(let open, let close, .kind(let kind)): marks(open, close, besides: taken) { WordKind.of(Array(page.units[$0])) == kind && !(kind == .address && isVersion($0)) }
        case .mark(let open, let close, .series(let letters)): marks(open, close, besides: taken) { WordKind.series(Array(page.units[$0])) == letters }
        case .dates(let rules): dates(rules, after: lines)
        case .lines: ([], [])
        }
        return TwiceOffer(rule: rule, done: done, places: places, unsure: unsure)
    }

    private func isTaken(_ range: Range<Int>, _ taken: [Range<Int>]) -> Bool { taken.contains { $0.overlaps(range) } }

    /// Every place with these letters, in any case.
    private func find(_ words: [UInt16]) -> [Range<Int>] {
        let needle = TwiceText.string(words), text = page.text
        var out: [Range<Int>] = [], from = 0
        while from < text.length {
            let found = text.range(of: needle, options: [.literal, .caseInsensitive], range: NSRange(location: from, length: text.length - from))
            guard found.location != NSNotFound, found.length > 0 else { break }
            out.append(found.location..<NSMaxRange(found))
            from = NSMaxRange(found)
            // Far more than anybody would look through.
            if out.count > Twice.most * 4 { break }
        }
        return out
    }

    /// Whether a word goes on past the edge of a place: "clients" for "client".
    private func isInsideWord(_ range: Range<Int>) -> Bool {
        let units = page.units
        return range.lowerBound > 0 && TwiceText.isWord(units[range.lowerBound]) && TwiceText.isWord(units[range.lowerBound - 1])
            || range.upperBound < units.count && TwiceText.isWord(units[range.upperBound - 1]) && TwiceText.isWord(units[range.upperBound])
    }

    private func words(_ old: [UInt16], _ new: [UInt16], besides taken: [Range<Int>]) -> ([TwiceOffer.Place], [TwiceOffer.Unsure]) {
        var places: [TwiceOffer.Place] = [], unsure: [TwiceOffer.Unsure] = []
        let was = TwiceText.string(old), now = TwiceText.string(new)
        // Where the old words stand in the new ones: "Priya" in "Priya Nair".
        let within = new.count < old.count ? [] : (0...new.count - old.count).filter { new[$0..<$0 + old.count].elementsEqual(old) }
        let hasBar = (old + new).contains(0x7C), hasLink = new.contains(0x5B)
        for range in find(old) where !isInsideWord(range) && !isTaken(range, taken) {
            guard !page.effort.isOver else { break }
            page.effort.spend()
            let isSame = page.units[range].elementsEqual(old)
            if page.units[range].elementsEqual(new) { continue }
            if within.contains(where: { page.says(new, at: NSRange(location: range.lowerBound - $0, length: new.count)) }) { continue }
            let why: TwiceOffer.Why? = switch page.zone(of: range) {
            case .code: .inCode
            case .link: .inLink
            case .properties: .inProperties
            // A bar there is the edge of a cell.
            case nil where hasLink && page.isInLink(range): .inLink
            case nil where hasBar && page.lines[page.line(at: range.lowerBound)].table != nil: .inTable
            case nil: TwiceText.name(around: range, in: page.units) != range ? .partOfName : !isSame ? .otherCase : isBeside(new, range, taken) ? .twoWays : nil
            }
            if let why { unsure.append(.init(range: NSRange(range), why: why)) } else { places.append(.init(range: NSRange(range), old: was, new: now)) }
        }
        return (places, unsure)
    }

    /// "We go from the old to the new": both are meant there.
    private func isBeside(_ new: [UInt16], _ range: Range<Int>, _ taken: [Range<Int>]) -> Bool {
        let line = page.lines[page.line(at: range.lowerBound)].range, needle = TwiceText.string(new)
        guard needle.lowercased() != page.string(range).lowercased() else { return false }
        var from = line.lowerBound
        while from < line.upperBound {
            let found = page.text.range(of: needle, options: .literal, range: NSRange(from..<line.upperBound))
            guard found.location != NSNotFound, found.length > 0 else { return false }
            let other = found.location..<NSMaxRange(found)
            from = other.upperBound
            guard !isTaken(other, taken), !isInsideWord(other), !other.overlaps(range) else { continue }
            let between = other.lowerBound < range.lowerBound ? other.upperBound..<range.lowerBound : range.upperBound..<other.lowerBound
            if TwiceText.words(Array(page.units[between])).count < 4 { return true }
        }
        return false
    }

    private func marks(_ open: [UInt16], _ close: [UInt16], round word: [UInt16], besides taken: [Range<Int>]) -> ([TwiceOffer.Place], [TwiceOffer.Unsure]) {
        var places: [TwiceOffer.Place] = [], unsure: [TwiceOffer.Unsure] = []
        for range in find(word) where !page.effort.isOver && !isInsideWord(range) && !isTaken(range, taken) && isFree(range, open, close) {
            page.effort.spend()
            let old = page.string(range)
            if TwiceText.name(around: range, in: page.units) != range {
                unsure.append(.init(range: NSRange(range), why: .partOfName))
            } else if page.units[range].elementsEqual(word) {
                places.append(.init(range: NSRange(range), old: old, new: TwiceText.string(open) + old + TwiceText.string(close)))
            } else {
                unsure.append(.init(range: NSRange(range), why: .otherCase))
            }
        }
        return (places, unsure)
    }

    private func marks(_ open: [UInt16], _ close: [UInt16], besides taken: [Range<Int>], round isOne: (Range<Int>) -> Bool) -> ([TwiceOffer.Place], [TwiceOffer.Unsure]) {
        var places: [TwiceOffer.Place] = []
        for line in page.lines where line.isPlain && !page.effort.isOver {
            var at = line.range.lowerBound
            while at < line.range.upperBound {
                guard TwiceText.isWord(page.units[at]) else { at += 1; continue }
                let name = TwiceText.name(around: at..<at + 1, in: page.units)
                at = max(at + 1, name.upperBound)
                guard isOne(name), !isTaken(name, taken), isFree(name, open, close) else { continue }
                let old = page.string(name)
                places.append(.init(range: NSRange(name), old: old, new: TwiceText.string(open) + old + TwiceText.string(close)))
            }
        }
        return (places, [])
    }

    /// "version 2.4.1.0"
    private func isVersion(_ range: Range<Int>) -> Bool {
        let line = page.lines[page.line(at: range.lowerBound)].range
        return TwiceText.words(Array(page.units[line.lowerBound..<range.lowerBound])).last.map(["version", "release", "build", "firmware"].contains) ?? false
    }

    /// Plain words, that such marks are not around yet.
    private func isFree(_ range: Range<Int>, _ open: [UInt16], _ close: [UInt16]) -> Bool {
        guard page.zone(of: range) == nil, !page.isInLink(range, onlyPictures: open.first != 0x5B) else { return false }
        let line = page.lines[page.line(at: range.lowerBound)].range, units = page.units
        // Beside a mark of any kind it would make another one: `*` and `**`.
        let marks = Set("*_`=[]\"\u{201C}\u{201D}~".utf16)
        if range.lowerBound > line.lowerBound, marks.contains(units[range.lowerBound - 1]) { return false }
        if range.upperBound < line.upperBound, marks.contains(units[range.upperBound]) { return false }
        // Inside a longer bold part, one that began and hasn't ended.
        var count = 0, at = line.lowerBound
        while at + open.count <= range.lowerBound {
            if units[at..<at + open.count].elementsEqual(open) { count += 1; at += open.count } else { at += 1 }
        }
        return open != close || count % 2 == 0
    }

    private func dates(_ rules: [DateRule], after changed: [WordChanges]) -> ([TwiceOffer.Place], [TwiceOffer.Unsure]) {
        var places: [TwiceOffer.Place] = [], unsure: [TwiceOffer.Unsure] = []
        // Where the person's own stand, and whether they write "may" small.
        var taken: [Range<Int>] = [], stands: Set<DateStand> = [], hasSmall = false
        for line in changed {
            let number = page.line(at: line.line.start)
            for edit in line.done(by: .dates(rules)) {
                taken.append(line.line.start + edit.place.lowerBound..<line.line.start + edit.place.upperBound)
                DateStand.of(edit.place, in: line.line.after, table: page.lines[number].table).map { _ = stands.insert($0) }
                if DateRule.hasSmallMonth(edit.old) { hasSmall = true }
            }
        }
        for line in page.lines where line.isPlain && !page.effort.isOver {
            let units = Array(page.units[line.range])
            page.effort.spend()
            /// Where the last date ends that surely is one.
            var last: Int?
            let dates = DateRule.dates(in: units)
            for found in dates {
                let range = line.range.lowerBound + found.lowerBound..<line.range.lowerBound + found.upperBound
                if isTaken(range, taken) { last = found.upperBound; continue }
                guard page.zone(of: range) == nil else { continue }
                let old = TwiceText.string(units[found]), answers = rules.map { $0.answer(old) }
                // Written another way than the person's two.
                guard !answers.allSatisfy({ $0 == .isNoDate }) else { continue }
                let isSmall = DateRule.isSmallWord(units[found])
                if isSmall, !hasSmall { continue }
                let isSure = !isSmall && !DateRule.isTwoNumbers(units[found]) || DateStand.isDate(found, in: units, table: line.table, like: stands, after: last)
                let why: TwiceOffer.Why?
                if answers.allSatisfy({ $0 == .noSuchDate }) {
                    why = .noSuchDate
                } else if answers.contains(.otherYear) {
                    why = .otherYear
                } else if !isSure {
                    why = .maybeNoDate
                } else if DateStand.isPart(found, in: units, besides: dates) {
                    why = .otherShape
                } else {
                    why = answers.allSatisfy { $0 == answers[0] } ? nil : .twoWays
                }
                if isSure { last = found.upperBound }
                if let why {
                    unsure.append(.init(range: NSRange(range), why: why))
                } else if case .text(let new) = answers[0], !new.utf8.elementsEqual(old.utf8) {
                    places.append(.init(range: NSRange(range), old: old, new: new))
                }
            }
        }
        return (places, unsure)
    }
}
