/// Reads one line for a password that is said there, and the lines below it when
/// somebody asks for one or names it only.
struct SaidReader {
    typealias Word = SecretSaid.Word
    typealias Turn = SecretSaid.Turn

    /// What stands for a secret, and so what may stand behind it.
    enum Kind { case password, login, code }
    struct Name { var at: Int, kind: Kind }

    /// Where a value is: in the line itself (0) or in one of those below.
    typealias Found = (line: Int, words: Range<Int>)

    private let words: [Word]
    /// Nobody's name is a password.
    private let people: Set<String>

    static func read(_ turns: [Turn]) -> (words: [Found], numbers: [String]) {
        let people = Set(turns.compactMap(\.speaker).flatMap { $0.split(separator: " ").map(String.init) })
        let lines = turns.map { SaidReader(words: $0.words, people: people) }
        let talk = SecretTalk(spoken(turns[0].words, isSpoken: turns[0].isSpoken))
        let names = lines[0].names(talk), numbers = !names.isEmpty && names.allSatisfy { $0.kind == .login } ? [] : numbers(turns, talk)
        var out: [Found] = []
        for (i, name) in names.enumerated() {
            let end = i + 1 < names.count ? names[i + 1].at : turns[0].words.count
            for value in lines[0].values(of: name, before: end, lines) where name.kind != .code || lines[0].mayBeCode(value) { out += [(0, value)] + lines[0].misheard(value, in: lines) }
        }
        for word in turns[0].words { if let hidden = word.hidden, SaidWords.isStrong(hidden) { out += misheard(hidden, in: lines) } }
        if out.isEmpty, numbers.isEmpty { out = onlyNamed(turns, lines) }
        guard out.isEmpty, numbers.isEmpty, let name = names.last, name.kind != .login else { return (out, numbers) }
        if lines[0].isLabel(name, turns[0]) {
            let isSure = turns[0].words.last?.next == .colon
            for i in turns.indices.dropFirst() {
                guard !turns[i].isHeading, i == 1 || turns[i].isItem, let value = lines[i].item(isSure: isSure || turns[i].isItem) ?? lines[i].spelled(from: 0) ?? (isSure ? lines[i].linked() : nil) ?? lines[i].answer(from: 0, isAsked: true, mayBeBare: isSure, lines) else { break }
                out.append((i, value))
            }
            return (out, [])
        }
        guard !turns[0].isHeading, !lines[0].isOnlyTalk(name.at) else { return ([], []) }
        // What is asked for is said in plain words too, and soon.
        let isQuestion = !lines[0].isGeneral(name.at) && lines[0].isAsked(name)
        var isAsked = isQuestion || !lines[0].isGeneral(name.at) && lines[0].isOnlyNamed(name)
        // "Password" in a list of a note, and "Requirements" below it.
        let mayBeBare = isQuestion || turns[0].isSpoken || turns[0].words.last?.next == .end
        let rest = lines[0].sentence(name.at).upperBound
        let isNear = turns[0].isSpoken || isAsked
        for i in turns.indices.prefix(5) {
            // Blacked out already, that was the answer.
            guard !turns[i].isHeading, !turns[i].words[(i == 0 ? name.at : 0)...].contains(where: \.isMark) else { break }
            // "In the hall it is hollyhock with a small h": what else could that be?
            if let value = lines[i].spelled(from: i == 0 ? rest : 0) { return ([(i, value)], []) }
            guard isNear || i == 0 else { continue }
            if let value = lines[i].answer(from: i == 0 ? rest : 0, isAsked: isAsked, mayBeBare: mayBeBare && (turns[0].isSpoken || i < 2), lines) { return ([(i, value)] + lines[i].misheard(value, in: lines), []) }
            // "Hm?", "One second."
            if i > 0, turns[i].words.count > 5, !lines[i].isAsking { isAsked = false }
        }
        return ([], [])
    }

    /// "oastanie#48, right?" for "Kastanie#48": nearly the same letters, in one of
    /// the lines.
    private func misheard(_ value: Range<Int>, in lines: [SaidReader]) -> [Found] {
        guard value.count == 1 else {
            // "Hornef pelican marzipan"
            let some = words[value].map(\.text)
            return lines.indices.flatMap { line -> [Found] in
                let other = lines[line].words
                guard other.count >= some.count else { return [] }
                return (0...(other.count - some.count)).filter { start in
                    let said = other[start..<(start + some.count)].map(\.text)
                    return said != some && zip(said, some).allSatisfy { $0.count == $1.count } && SaidWords.areNear(said.joined(), some.joined())
                }.map { (line, $0..<($0 + some.count)) }
            }
        }
        return isStrong(value.lowerBound) ? Self.misheard(words[value.lowerBound].text, in: lines) : []
    }

    private static func misheard(_ word: String, in lines: [SaidReader]) -> [Found] {
        lines.indices.flatMap { line in
            lines[line].words.indices.filter { lines[line].isStrong($0) && lines[line].words[$0].text != word && SaidWords.areNear(lines[line].words[$0].text, word) }.map { (line, $0..<($0 + 1)) }
        }
    }

    /// "The token is 482913", "What's the entrance code for the building?" and
    /// "It's 9284": these name many other things too, so nothing but digits, or
    /// what a machine made, is one.
    private static func onlyNamed(_ turns: [Turn], _ lines: [SaidReader]) -> [Found] {
        let words = turns[0].words
        guard let n = words.indices.first(where: { i in
            guard !words[i].isCode, i == 0 || words[i - 1].next != .none || !SecretTalk.plainCodes.contains(words[i - 1].text), i + 1 == words.count || !SecretTalk.plainCodes.contains(words[i + 1].text) && !SecretTalk.codeThings.contains(words[i + 1].text) else { return false }
            return !lines[0].isPlainCode(i) && (["token", "jeton"].contains(words[i].text) || SecretTalk.codes.contains(words[i].text))
        }) else { return [] }
        let isToken = !SecretTalk.codes.contains(words[n].text)
        if isToken, let link = lines[0].link(behind: n, before: words.count, isLogin: false), lines[0].isMade(link + 1, isToken) { return [(0, (link + 1)..<(link + 2))] }
        let range = lines[0].sentence(n)
        guard words[range.upperBound - 1].asks, words[range].count < 16, lines[0].isAsked(Name(at: n, kind: .code)) else { return [] }
        for i in turns.indices.dropFirst().prefix(3) {
            guard !turns[i].isHeading, !turns[i].words.contains(where: \.isMark) else { return [] }
            let some = turns[i].words
            guard let at = some.indices.first(where: { !SecretTalk.leads.contains(some[$0].text) && !SaidWords.links.contains(some[$0].text) }) else { continue }
            if lines[i].isMade(at, isToken) { return [(i, at..<(at + 1))] }
            if some.count > 5 { return [] }
        }
        return []
    }

    private func isMade(_ i: Int, _ isToken: Bool) -> Bool {
        guard i < words.count, isEnd(i), !words[i].isMark, !words[i].isNumberOfOne else { return false }
        let word = words[i].text
        if word.allSatisfy(\.isNumber) { return (isToken ? 6...8 : 4...8).contains(word.count) && !["19", "20"].contains(word.prefix(2)) }
        return isToken && word.count > 11 && word.count(where: \.isNumber) > 1 && word.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" } && isStrong(i)
    }

    // MARK: - What names one

    private static let logins: Set<String> = ["credentials", "creds", "login", "zugangsdaten"]

    private func names(_ talk: SecretTalk) -> [Name] {
        var out: [Name] = [], start = 0
        let all = Set(words.map(\.text)), hasNetwork = !all.isDisjoint(with: SecretTalk.networks) || all.contains("fi")
        let hasUser = hasNetwork || !all.isDisjoint(with: SecretTalk.users)
        // "Pass: sunflower", and no "Pass: 3, fail: 2"
        let isShortLabel = words.count == 2 && words[0].next == .colon && isClear(1)
        while start < words.count {
            // What a comma parts is no one name.
            let end = (words[start...].firstIndex { $0.next != .none } ?? words.count - 1) + 1
            var at = start
            while at < end {
                let term = SecretWords.firstTerm(words[at..<end].map(\.text)) { [.password, .phrase, .pin].contains($0) }.map { $0 + at }
                let other = (at..<end).first { i in
                    let word = words[i].text
                    return SecretTalk.alone.contains(word) || ["phrase", "frase"].contains(word) && talk.isSure || Self.logins.contains(word) || ["pass", "clave"].contains(word) && (hasUser || i == 0 && isShortLabel)
                        || SecretTalk.keys.contains(word) && i > start && (SecretTalk.networks.contains(words[i - 1].text) || words[i - 1].text == "fi") || word.hasPrefix("wlan-schl")
                        || SecretTalk.codes.contains(word) && talk.isSure
                }
                guard let found = [term, other].compactMap({ $0 }).min() else { break }
                let word = words[found].text
                defer { at = found + 1 }
                guard !words[found].isCode else { continue }
                let isCode = SecretTalk.codes.contains(word) || ["digicode", "keypad", "lockbox", "tastenfeld"].contains(word) || SecretWords.firstTerm([word]) { [.password, .phrase].contains($0) } == nil && SecretWords.firstTerm(words[at...found].map(\.text)) { $0 == .pin } != nil
                out.append(Name(at: found, kind: Self.logins.contains(word) ? .login : isCode ? .code : .password))
            }
            start = end
        }
        return out
    }

    // MARK: - In one sentence

    private func values(of name: Name, before end: Int, _ lines: [SaidReader]) -> [Range<Int>] {
        let n = name.at
        if !isGeneral(n) {
            if words[n].next == .colon { return n + 1 < end ? both(n + 1, name.kind, isMany: false, lines) : [] }
            if let value = behindDash(name) ?? reversed(n) ?? beforeVerb(name) { return [value] }
            if let link = link(behind: n, before: end, isLogin: name.kind == .login) {
                let isMany = SaidWords.areMany.contains(words[link].text), found = both(link + 1, name.kind, isMany: isMany, lines)
                if !found.isEmpty { return found }
                if name.kind == .password, !isMany, SaidWords.links.contains(words[link].text), let value = clearest(link + 1) { return [value] }
            }
        }
        // "It wants a password, put Quarry!Lamp9 for now."
        guard name.kind != .login, !isOnlyTalk(n) else { return [] }
        return (n + 1..<min(end, sentence(n).upperBound)).first { isStrong($0) && !words[$0].text.contains("_") && isEnd($0) && isGiven($0) }.map { [$0..<($0 + 1)] } ?? []
    }

    /// "The password policy", "I forgot the password": nothing is said there.
    private func isOnlyTalk(_ n: Int) -> Bool {
        let range = sentence(n)
        return SecretTalk.isCompound(words[n].text) || n + 1 < range.upperBound && words[n].next == .none && SecretTalk.things.contains(words[n + 1].text) || words[range].contains { SecretTalk.talk.contains($0.text) }
    }

    /// "Any password", "no password", "if the password is".
    private func isGeneral(_ n: Int) -> Bool {
        let clause = words[..<n].reversed().prefix { $0.next == .none }.map(\.text)
        return clause.prefix(4).contains(where: SaidWords.anyOne.contains) || clause.contains(where: SaidWords.when.contains) || SecretTalk.isCompound(words[n].text)
    }

    /// "The password is elephant.": one word more and the sentence is over. Then
    /// any noun is one. So are the four plain words of a passphrase.
    private func clearest(_ start: Int) -> Range<Int>? {
        var i = start
        while i < words.count, SaidWords.fillers.contains(words[i].text), words[i].next == .none { i += 1 }
        guard i < words.count else { return nil }
        let end = (words[i...].firstIndex { $0.next != .none } ?? words.count - 1) + 1, some = words[i..<end]
        guard end == words.count || words[end - 1].next == .end, some.allSatisfy({ !$0.isMark && !$0.isCall && !$0.isCode && $0.text.allSatisfy(\.isLetter) }) else { return nil }
        // "PII" and "TLS" are no nouns.
        if some.count == 1 { return SaidWords.mayBeNoun(words[i].text) && !words[i].isShortName && !people.contains(words[i].text) ? i..<end : nil }
        let isPhrase = (4...12).contains(some.count) && some.allSatisfy { $0.text.count > 2 && !SecretShapes.functionWords.contains($0.text) } && some.count { SaidWords.mayBeOne($0.text) } > 2
        return isPhrase ? i..<end : nil
    }

    /// "Wifi password - sunflower", "Password for the shop – sunflower": a label
    /// with a dash, and one word that ends the line.
    private func behindDash(_ name: Name) -> Range<Int>? {
        let n = name.at
        guard name.kind == .password, let dash = words[n...].firstIndex(where: \.isBeforeDash), dash + 2 == words.count, dash < 7, isClear(dash + 1) else { return nil }
        // "Wifi password (guest) - sunflower"
        guard dash == n || words[n].next == .comma && dash - n < 3 || words[n].next == .none && SecretTalk.links.contains(words[n + 1].text) && words[(n + 1)..<dash].allSatisfy({ $0.next == .none }) else { return nil }
        // "Weak password - Larkspur", "Kari has the password - great"
        let isSaid = words[...dash].contains { word in
            [SaidWords.links, SaidWords.changing, SaidWords.pronouns, SaidWords.has, SecretTalk.talk, SecretTalk.things, SecretTalk.orders, SecretTalk.giving, SecretTalk.having, SecretTalk.needing, SecretTalk.cannot, SecretTalk.weak].contains { $0.contains(word.text) } || word.text.count > 4 && word.text.hasSuffix("ed")
        }
        return isSaid || words[..<n].contains { $0.next != .none } ? nil : (dash + 1)..<(dash + 2)
    }

    /// "Kari sagt, dass das Passwort Sonnenblume ist."
    private func beforeVerb(_ name: Name) -> Range<Int>? {
        let n = name.at
        guard name.kind == .password, n + 2 < words.count, words[n].next == .none, words[n + 1].next == .none, ["ist", "war", "lautet"].contains(words[n + 2].text), isEnd(n + 2), isClear(n + 1),
              words[..<n].reversed().prefix(while: { $0.next == .none }).contains(where: { ["dass", "weil"].contains($0.text) }) else { return nil }
        return (n + 1)..<(n + 2)
    }

    /// Where "is" stands for the name at `n`, or "to" in "we changed the password
    /// to".
    private func link(behind n: Int, before end: Int, isLogin: Bool) -> Int? {
        guard n + 1 < end else { return nil }
        // "Le mot de passe, c'est", "for the password, it's"
        if words[n].next == .comma { return n + 2 < end && SaidWords.it.contains(words[n + 1].text) && SaidWords.links.contains(words[n + 2].text) ? n + 2 : nil }
        guard words[n].next == .none else { return nil }
        let isChanged = words[..<n].contains { SaidWords.changing.contains($0.text) }
        for i in (n + 1)..<min(end, n + 9) {
            let word = words[i].text, isJoined = words[i].next == .none
            // "The password for Kari's laptop is": that is no "is".
            if word == "s", i > n + 1, isJoined { continue }
            // "Has been changed to", "got changed to"
            if SaidWords.has.contains(word), i == n + 1 || SaidWords.has.contains(words[i - 1].text), isJoined, i + 1 < end,
               [SaidWords.has, SaidWords.justNow, SaidWords.changing].contains(where: { $0.contains(words[i + 1].text) }) { continue }
            if SaidWords.justNow.contains(word), SaidWords.has.contains(words[i - 1].text), isJoined { continue }
            if SaidWords.links.contains(word) {
                // "The password is set to X", "was changed to X"
                return i + 2 < end && SaidWords.changing.contains(words[i + 1].text) && SaidWords.to.contains(words[i + 2].text) ? i + 2 : i
            }
            if SaidWords.to.contains(word), i == n + 1 ? isChanged : SaidWords.changing.contains(words[i - 1].text) { return i }
            // "Credentials from Kari: tom / sunflower"
            if isLogin, words[i].next == .colon { return SaidWords.links.contains(words[i].text) || words[(n + 1)..<i].allSatisfy { $0.next == .none } ? i : nil }
            // "The code for the locker, it's X"
            if words[i].next == .comma, i + 2 < end, SaidWords.it.contains(words[i + 1].text), SaidWords.links.contains(words[i + 2].text), SecretTalk.links.contains(words[n + 1].text) { return i + 2 }
            guard words[i].next == .none, i > n + 1 || isLogin && ["from", "von", "de"].contains(word) || SecretTalk.links.contains(word) || SaidWords.here.contains(word) || SaidWords.changing.contains(word), !SaidWords.pronouns.contains(word) else { return nil }
        }
        return nil
    }

    /// "Sunflower is the wifi password", "use sunflower as the password".
    private func reversed(_ n: Int) -> Range<Int>? {
        guard words[n].next != .none || n + 1 == words.count || SecretTalk.links.contains(words[n + 1].text) else { return nil }
        var i = n - 1
        while i > 0, n - i < 5, words[i].next == .none, !SaidWords.links.contains(words[i].text), words[i].text != "as" { i -= 1 }
        guard i > 0, words[i].next == .none, words[(i + 1)..<n].contains(where: { SecretTalk.articles.contains($0.text) }) else { return nil }
        let isUsed = words[i].text == "as"
        guard isUsed || SaidWords.links.contains(words[i].text), isClear(i - 1), words[i - 1].next == .none else { return nil }
        guard isUsed ? i > 1 && (SecretTalk.putting.contains(words[i - 2].text) || words[i - 2].text == "with") : i == 1 || words[i - 2].next != .none || SecretTalk.joining.contains(words[i - 2].text) else { return nil }
        return (i - 1)..<i
    }

    /// The value at `start`, or both of "foxglove and marigold". Of a login only
    /// the second one is it.
    private func both(_ start: Int, _ kind: Kind, isMany: Bool, _ lines: [SaidReader]) -> [Range<Int>] {
        // "Passwords are evil": of many, one plain word is none of them.
        let one = { value(at: start, lines: lines).flatMap { isMany && !isStrong($0.lowerBound) && !isSpelled($0.upperBound - 1) ? nil : [$0] } ?? [] }
        guard kind == .login || isMany else { return one() }
        // "Tom, sunflower", "tom / sunflower", "tom and sunflower"
        let isPair = start + 2 < words.count && words[start].next != .end && (SecretTalk.joining.contains(words[start + 1].text) || words[start + 1].text == "/")
        let last = isPair ? start + 2 : start + 1
        // "Credentials: PhD, Stanford" is no login, "Tom, sunflower" is one.
        guard isPair || kind == .login && last + 1 == words.count && words[start].next == .comma && !(words[start].isCapital && words[last].isCapital), isClear(last), isEnd(last) else { return kind == .login ? [] : one() }
        guard kind == .login else { return isClear(start) ? [start..<(start + 1), last..<(last + 1)] : [] }
        // "Login: Google / Apple"
        return SaidWords.mayBeUser(words[start].text) && !(SaidWords.signIns.contains(words[start].text) && SaidWords.signIns.contains(words[last].text)) ? [last..<(last + 1)] : []
    }

    /// One word that is no word of any language or none that is said of
    /// passwords, and nothing that makes a sentence of it. A few of them when
    /// somebody says how they are written, or says them again.
    private func value(at start: Int, mayGoOn: Bool = true, mayBeMore: Bool = false, lines: [SaidReader] = []) -> Range<Int>? {
        var i = start
        while i < words.count, i < start + 3, SaidWords.fillers.contains(words[i].text), words[i].next == .none { i += 1 }
        guard i < words.count, words[i].next != .colon else { return nil }
        if isStrong(i) { return isEnd(i) ? i..<(i + 1) : nil }
        var end = i
        while end < words.count, end < i + 5, isClear(end), end == i || !SaidWords.goingOn.contains(words[end].text) { end += 1; if words[end - 1].next != .none { break } }
        guard end > i, end < i + 5 else { return nil }
        // "sunflower all lower case"
        if isSpelled(end - 1) { return i..<end }
        guard isEnd(end - 1, mayGoOn: mayGoOn) else { return nil }
        return end == i + 1 || mayBeMore || lines.dropFirst().contains { $0.says(words[i..<end].map(\.text)) } ? i..<end : nil
    }

    /// "The alarm code is C2247", and no "the output code is compact".
    private func mayBeCode(_ value: Range<Int>) -> Bool { isStrong(value.lowerBound) || isSpelled(value.upperBound - 1) }

    private func says(_ some: [String]) -> Bool {
        words.count >= some.count && (0...(words.count - some.count)).contains { start in some.indices.allSatisfy { words[start + $0].text == some[$0] } }
    }

    // MARK: - A question and a label

    private var isAsking: Bool { words.last?.asks == true }

    /// The words of the sentence that `i` is in.
    private func sentence(_ i: Int) -> Range<Int> {
        let start = (words[..<i].lastIndex { $0.next == .end } ?? -1) + 1
        return start..<((words[i...].firstIndex { $0.next == .end } ?? words.count - 1) + 1)
    }

    /// "What's the wifi password?", "Wifi password?"
    private func isAsked(_ name: Name) -> Bool {
        let range = sentence(name.at)
        guard words[range.upperBound - 1].asks, name.kind != .login else { return false }
        var sentence = SecretTalk.Sentence(words: words[range].map(\.text))
        sentence.asks = true
        return SecretTalk.isWanted(name.at - range.lowerBound, sentence) && !words[range].contains { SecretTalk.who.contains($0.text) }
    }

    /// "Oh right, the wifi password.", "I need one more thing, the PIN."
    private func isOnlyNamed(_ name: Name) -> Bool {
        let start = (words[..<name.at].lastIndex { $0.next != .none } ?? -1) + 1, range = start..<((words[name.at...].firstIndex { $0.next != .none } ?? words.count - 1) + 1)
        guard range.count < 8, range.upperBound == words.count || words[range.upperBound - 1].next.rawValue > Word.Break.comma.rawValue, name.at + 1 == range.upperBound || SecretTalk.links.contains(words[name.at + 1].text) else { return false }
        return !words[range].contains { SaidWords.links.contains($0.text) || SaidWords.changing.contains($0.text) || SaidWords.pronouns.contains($0.text) || SecretTalk.talk.contains($0.text) || SecretTalk.cannot.contains($0.text) }
    }

    /// "Sunflower.", "It's sunflower, all lower case", "Sure. It's X." Where
    /// nobody asked, only what looks like one or is spelled.
    private func answer(from start: Int, isAsked: Bool, mayBeBare: Bool = true, _ lines: [SaidReader]) -> Range<Int>? {
        var at = start, isFirst = true
        while at < words.count {
            let end = sentence(at).upperBound
            defer { (at, isFirst) = (end, false) }
            if let strong = (at..<end).first(where: { isStrong($0) && !words[$0].text.contains("_") && isEnd($0) && ($0 == at && !SaidWords.isHash(words[$0].text) || isGiven($0)) }) { return strong..<(strong + 1) }
            if let phrase = phrase(at..<end), isAsked || phrase.lowerBound == at { return phrase }
            // "Ada says that it is hollyhock now"
            if isAsked, let link = (at..<end).dropFirst().first(where: { SaidWords.links.contains(words[$0].text) && SaidWords.it.contains(words[$0 - 1].text) }), let value = value(at: link + 1, mayBeMore: true) { return value }
            var i = at
            while i < end, SecretTalk.leads.contains(words[i].text) || SaidWords.fillers.contains(words[i].text) || SaidWords.links.contains(words[i].text), words[i].next != .end { i += 1 }
            guard i < end, !words[end - 1].asks || isSpelled(i) else { continue }
            let isLinked = i > at && SaidWords.links.contains(words[i - 1].text)
            guard isAsked && (isLinked || mayBeBare && (isFirst || i == at && end == at + 1)) || isSpelled(i), let value = value(at: i, mayGoOn: isLinked, mayBeMore: isLinked, lines: lines) else { continue }
            return value
        }
        return nil
    }

    /// "Use sunflower with a small s", "it is sunflower, all lower case"
    private func spelled(from start: Int) -> Range<Int>? {
        guard let i = (start..<words.count).dropFirst().first(where: { (SaidWords.links.contains(words[$0 - 1].text) || SecretTalk.taking.contains(words[$0 - 1].text)) && words[$0 - 1].next == .none && isClear($0) && isSpelled($0) }) else { return nil }
        // "Cobalt heron, two words"
        return i..<((words[i...].prefix(4).firstIndex { $0.next != .none || SaidWords.goingOn.contains($0.text) } ?? i) + 1)
    }

    /// "The attic one is foxglove", in a list of passwords.
    private func linked() -> Range<Int>? {
        guard let link = words.indices.first(where: { SaidWords.links.contains(words[$0].text) && words[$0].text != "s" }), link > 0, link + 1 < words.count, words[link].next == .none else { return nil }
        return value(at: link + 1)
    }

    /// Six words or more that make no sentence, with nothing else beside them.
    private func phrase(_ range: Range<Int>) -> Range<Int>? {
        let isOne = { (word: Word) in word.text.count > 2 && word.text.allSatisfy(\.isLetter) && !SecretShapes.functionWords.contains(word.text) && !SecretTalk.ordinary.contains(word.text) && !SecretTalk.leads.contains(word.text) }
        let start = range.first { !SecretTalk.leads.contains(words[$0].text) && !SaidWords.links.contains(words[$0].text) } ?? range.upperBound, some = start..<range.upperBound
        return some.count > 5 && some.allSatisfy { isOne(words[$0]) } && some.dropLast().allSatisfy { words[$0].next == .none } ? some : nil
    }

    /// "Wifi password:", "## Default passwords"
    private func isLabel(_ name: Name, _ turn: Turn) -> Bool {
        guard name.kind == .password, words.count < 7, !isAsking, !words.contains(where: { SaidWords.changing.contains($0.text) }) else { return false }
        if name.at + 1 == words.count { return words[name.at].next == .colon || words[name.at].next == .none && turn.isHeading }
        return words.last?.next == .colon && SecretTalk.links.contains(words[name.at + 1].text)
    }

    /// The one word of a line, or the first of "foxglove for the attic router".
    /// "Requirements" may stand below "Password" too.
    private func item(isSure: Bool) -> Range<Int>? {
        guard let first = words.first, isSure || isStrong(0) || isSpelled(0) || words.count == 1 && !first.isCapital else { return nil }
        return value(at: 0)
    }

    // MARK: - Words

    /// Nothing goes on behind it that would make a sentence of it.
    private func isEnd(_ i: Int, mayGoOn: Bool = true) -> Bool {
        guard i + 1 < words.count, words[i].next == .none else { return true }
        return mayGoOn && SaidWords.goingOn.contains(words[i + 1].text)
    }

    /// "All lower case", "with a capital K", "two words", "small h"
    private func isSpelled(_ i: Int) -> Bool {
        guard i + 1 < words.count else { return false }
        let next = words[(i + 1)...].prefix(5)
        return next.contains { SaidWords.spelling.contains($0.text) }
            || zip(next, next.dropFirst()).contains { SaidWords.written.contains($0.text) && $1.text.count == 1 || SaidWords.counts.contains($0.text) && SaidWords.units.contains($1.text) }
    }

    /// "Put X", "it's X", "so X": it is given out here.
    private func isGiven(_ i: Int) -> Bool {
        let before = words[..<i].reversed().prefix(6)
        for (n, word) in before.enumerated() {
            if n > 0, word.next != .none { return false }
            if n < 2 && SaidWords.links.contains(word.text) || SecretTalk.putting.contains(word.text) || n == 0 && ["so", "also", "donc"].contains(word.text) { return true }
        }
        return false
    }

    /// "Pelican!33", "BlueHeron-42": no word of any language.
    private func isStrong(_ i: Int) -> Bool { !words[i].isMark && !words[i].isCall && SaidWords.isStrong(words[i].text) }

    /// A word that isn't said of passwords.
    private func isClear(_ i: Int) -> Bool {
        guard words.indices.contains(i), !words[i].isMark, !words[i].isCall else { return false }
        if isStrong(i) { return true }
        let pieces = words[i].text.split(omittingEmptySubsequences: false) { "-._".contains($0) }.map(String.init)
        guard pieces.count > 1 else { return pieces[0].count > 3 && SaidWords.mayBeOne(pieces[0]) && !people.contains(pieces[0]) }
        // "Wacholder-517"
        if pieces.count == 2, words[i].text.contains("-"), (2...6).contains(pieces[1].count), pieces[1].allSatisfy(\.isNumber) { return pieces[0].count > 4 && SaidWords.mayBeOne(pieces[0]) && !SecretWords.isNumbered(pieces[0]) }
        // "A-b" and "example.com"
        let isOne = { (word: String) in word.count > 2 && word.allSatisfy(\.isLetter) && !SecretShapes.functionWords.contains(word) }
        return pieces.count < 7 && pieces.allSatisfy(isOne) && (pieces.count > 2 || pieces.allSatisfy(SaidWords.mayBeOne)) && !pieces.contains { SecretWords.speak(of: Array($0.utf8)) } && !SaidWords.halves.contains(pieces[0]) && !SecretWords.isAddress(words[i].text)
    }

    /// "The dialling code", "return code"
    private func isPlainCode(_ i: Int) -> Bool { i > 0 && SaidWords.plainCodes.contains(words[i - 1].text) && SecretTalk.codes.contains(words[i].text) }

    // MARK: - Numbers

    /// `SecretTalk` knows those well: "4417." Said again in words it is the same.
    private static func numbers(_ turns: [Turn], _ talk: SecretTalk) -> [String] {
        guard !talk.mentions.isDisjoint(with: [.sure, .code]), turns.contains(where: { $0.words.contains { !$0.isMark && $0.text.contains(where: \.isNumber) || SecretWords.digits[$0.text] != nil } }) else { return [] }
        let alone = SecretTalk.listen(to: [talk])
        // In a note each line is something of its own.
        let near = turns[0].isSpoken || turns[0].words.last?.asks == true ? turns.count : turns[0].words.count < 5 ? 2 : 1
        let below = turns.prefix(near).dropFirst().firstIndex(where: \.isHeading) ?? near
        let heard = alone.values.contains(where: isNumber) ? alone.values : SecretTalk.listen(to: [talk] + turns.prefix(below).dropFirst().map { SecretTalk(spoken($0.words, isSpoken: $0.isSpoken)) }).values.prefix(1).map { $0 }
        guard let value = heard.first(where: isNumber), value != stand else { return [] }
        let number = digits(value.split(separator: " ").map(String.init))
        var out = [value]
        for turn in turns {
            var run: [Word] = []
            for word in turn.words + [Word(text: "", range: 0..<0)] {
                if SecretWords.digits[word.text] != nil || !word.text.isEmpty && word.text.allSatisfy(\.isNumber) { run.append(word); continue }
                if run.count > 1 || run.first.map({ $0.text.allSatisfy(\.isNumber) }) == true, digits(run.map(\.text)) == number { out.append(run.map(\.text).joined(separator: " ")) }
                run = []
            }
        }
        return Set(out).sorted()
    }

    private static func digits(_ words: [String]) -> String { words.map { SecretWords.digits[$0] ?? $0 }.joined() }
    private static func isNumber(_ value: String) -> Bool { value.split(separator: " ").allSatisfy { $0.allSatisfy(\.isNumber) || SecretWords.digits[String($0)] != nil } }

    /// Digits that may be a code, for what is blacked out already.
    private static let stand = "44171"
    private static func spoken(_ words: [Word], isSpoken: Bool) -> String {
        /// "Only 2100 of 10000 passwords": in a note a code stands behind "is",
        /// its own name or nothing at all.
        func isOnlyThere(_ i: Int) -> Bool {
            // "Pins 10-12"
            if words[i].text.contains("-") { return words[i].text.split(separator: "-").allSatisfy { $0.count < 3 && $0.allSatisfy(\.isNumber) } }
            guard words[i].text.count > 2, words[i].text.allSatisfy(\.isNumber) else { return false }
            if words[i].next == .colon, words[i].text.count > 6 { return true }
            // "Pin 1204 is missing", "1204 lines long"
            if words[i].next == .none, i + 1 < words.count, !words[i + 1].isMark, words[i + 1].text.allSatisfy(\.isLetter), !SaidWords.goingOn.contains(words[i + 1].text), !SaidWords.behindANumber.contains(words[i + 1].text) { return true }
            guard i > 0, words[i - 1].next == .none else { return false }
            let before = words[i - 1].text
            // "Tokens: input 1200"
            return before == "input" || before.contains(where: \.isLetter) && ![SaidWords.links, SaidWords.to, SaidWords.fillers, SaidWords.numberIsBehind, SecretTalk.putting, SecretTalk.joining, SecretTalk.codes, SecretTalk.alone].contains { $0.contains(before) }
        }
        return words.indices.map { i in
            let word = words[i], isOther = word.isCode && word.text.contains("_") || SaidReader(words: words, people: []).isPlainCode(i) || word.isNumberOfOne && (i == 0 || !SaidWords.links.contains(words[i - 1].text)) || !isSpoken && isOnlyThere(i)
            return (word.isMark ? word.number ?? stand : isOther ? "x" : word.text) + (word.asks ? "?" : word.next == .end ? "." : word.next == .none ? "" : ",")
        }.joined(separator: " ")
    }
}
