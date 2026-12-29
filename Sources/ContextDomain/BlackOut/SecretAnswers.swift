/// What is said one after the other: somebody asks for a code or a login, or
/// says that there is one, and somebody else says what it is.
extension SecretTalk {
    /// So many turns may lie between a question and its answer.
    private static let reach = 4

    static func listen(to turns: [SecretTalk]) -> (speak: [Bool], values: [String]) {
        var speak = turns.map { _ in false }, values: [String] = []
        for i in turns.indices {
            let turn = turns[i], end = min(turns.count - 1, i + reach), recent = turns[max(0, i - 3)...i]
            var mentions = turn.mentions
            // "The shed is locked." "The number is 4417."
            if turn.namesANumber, recent.contains(where: \.hasPlace) { mentions.insert(.code) }
            // "Our wifi is Mill Lane." "And to get on?"
            if turn.asksToEnter, recent.contains(where: \.hasNetwork) { mentions.insert(.login) }
            // "The safe beeps." "4417, as always?" Only a bare number is one
            // then, and none where prices are talked of.
            let isOnlyALock = turn.hasLock && mentions.isDisjoint(with: [.code, .sure]) && !recent.contains(where: \.isOfMoney)
            if isOnlyALock { mentions.insert(.code) }
            guard !mentions.isEmpty else { continue }
            // "There's an alarm." "And the code?"
            let isSure = turn.isSure || turn.mentions.contains(.code) && !turn.hasPlace && [i - 1, i + 1].contains { turns.indices.contains($0) && turns[$0].hasPlace }

            let isBare = isOnlyALock || mentions == [.login], isLoose = mentions == [.loose], mayBeWord = mentions != [.code] && !turn.asksWho
            // "The secret is the flour" is none, and neither is what comes next.
            let isWhat = turn.asks || i + 1 < turns.count && turns[i + 1].isShortWhat, isAsked = !isLoose || isWhat || turn.isWanted
            // Nothing follows a single text, and what somebody asks for may
            // come much later.
            var isSaid = turns.count == 1 && (isSure || turn.sentences.contains { $0.words.contains(Self.general) }) && turn.isGeneral && turn.givesSomething || isSure && (turns.count == 1 || turn.isWanted || i < end && turns[(i + 1)...min(end, i + 2)].contains(where: \.asksWhich))
            // "The token is new." "Sure, 482913."
            let isToken = isLoose && !isAsked && turn.sentences.contains { $0.words.contains(where: Self.columns.contains) }
            for at in i...(isAsked || isToken ? end : i) {
                // "How many guests?" "1400."
                let isCount = at > i && turns[at - 1].asksHowMuch && (at - 1 > i || !mentions.contains(.code))
                    || isOnlyALock && turns[i...at].contains(where: \.isOfMoney)
                if !isCount, let number = turns[at].number(isSame: at == i, least: turn.wantsThree ? 3 : 4, isBare: isBare || isToken, isToken: isToken) {
                    values.append(number)
                    isSaid = isSaid || isAsked || at > i
                    break
                }
                // "And who paints the hall?" "Priya." That answers something else.
                guard mayBeWord, !isLoose || isWhat || at == i, at < i + 2 || !turns[at - 1].asksSomethingElse else { continue }
                guard let word = turns[at].word(isSame: at == i, isLogin: !isLoose, isChanged: turn.isChange), !(isLoose && at == i && word.contains(" ")) else { continue }
                values.append(word)
                isSaid = isSaid || isSure || mentions.contains(.login)
                break
            }
            // "lantern orbit velvet gravel piano sunset". And where it isn't about
            // passwords in general, a hint is enough.
            speak[i] = isSaid || turns[i...end].contains(where: \.isPhrase) || isSure && !turn.isGeneral && i < end && turns[(i + 1)...end].contains(where: \.givesSomething)
        }
        return (speak, values)
    }

    // MARK: - What may be one

    /// Four to eight digits that count nothing: "4417.", "It's on the voucher,
    /// 4417", "four four one seven". In the turn that speaks of one (`isSame`),
    /// or where nobody said "code" (`isBare`), only those that are given out:
    /// "Yes, it's 4417", "take 4 4 1 7".
    private func number(isSame: Bool, least: Int, isBare: Bool, isToken: Bool) -> String? {
        for sentence in sentences {
            let words = sentence.words
            for i in words.indices {
                if let run = SecretWords.saidDigits(i, words) { return run }
                if isSame, let name = sentence.name, name.isSure, i > name.at, let number = Self.number(at: i, words) { return number }
                guard words[i].allSatisfy(\.isNumber), let end = SecretWords.number(i, words, isLast: !isBare, least: least), !Self.hasPrice(words) else { continue }
                let before = words[..<i].last { $0 != "," } ?? ","
                let isLed = words[..<i].allSatisfy { $0 == "," || Self.leads.contains($0) }
                // "We made it 482913", and not "we have 3400 on the list"
                if isToken, !isSame, !isLed, words[..<i].last(where: { $0 != "," && !Self.fillers.contains($0) }).map({ Self.isAre.contains($0) || Self.putting.contains($0) }) != true { continue }
                let isGiven = isLed || Self.isAre.contains(before) || Self.the.contains(before) || Self.leads.contains(before) || Self.with.contains(before)
                    || Self.giving.contains(before) && !(isBare && ["have", "has", "habe"].contains(before)) || before == "to" && !words.contains("from")
                    || isSame && Self.codes.contains(before) || Self.locks.contains(before)
                if isGiven || !isBare && !isSame && !sentence.hasPlainCode { return words[i..<end].filter { $0 != "," }.joined() }
            }
        }
        return nil
    }

    static func number(at i: Int, _ words: [String]) -> String? {
        guard let end = SecretWords.number(i, words, isLast: true), !hasPrice(words) else { return nil }
        return words[i..<end].filter { $0 != "," }.joined()
    }

    static func number(behind i: Int, _ words: [String]) -> String? { words.indices[(i + 1)...].lazy.compactMap { number(at: $0, words) }.first }

    /// What stands with the name of a secret at `i`, in the same sentence:
    /// "Default passwords are foxglove and marigold", "Password field: foxglove",
    /// "On the password screen you put foxglove".
    static func value(behind i: Int, _ words: [String]) -> String? {
        if let number = number(behind: i, words) { return number }
        // "Password reset foxglove", "user tom, password foxglove"
        let own = words[..<i].reversed().prefix { $0 != "," }.count, all = words[(i + 1)...].prefix { $0 != "," }, next = all.drop { talk.contains($0) || things.contains($0) }
        if !next.isEmpty, own + all.count < 4, let word = word(at: next.startIndex, words, isSaid: false) { return word }
        // "The credentials are tom and sunflower", and not "are excellent"
        if many.contains(words[i]), i + 2 < words.count, isAre.contains(words[i + 1]), !joining.contains(words[words.count - 2]) && words[words.count - 2] != "," && !words[(i + 2)...].contains(where: joining.contains) { return nil }
        for at in words.indices.dropFirst(i + 2) {
            let before = words[at - 1], isGiven = isAre.contains(before) || giving.contains(before)
            guard isGiven || before == "," || at + 1 < words.count && ["eingeben", "eintippen", "ein"].contains(words[at + 1]),
                  let start = words[at...].firstIndex(where: { !leads.contains($0) && !fillers.contains($0) }), words[at..<start].allSatisfy({ $0 != "," }), !articles.contains(words[start - 1]) else { continue }
            // "They leaked passwords, foxglove was one of them."
            let isOne = start + 2 < words.count && isAre.contains(words[start + 1]) && ["one", "eins", "un", "une", "uno", "una"].contains(words[start + 2]) || start + 1 < words.count && joining.contains(words[start + 1])
            if let word = word(at: start, words, isSaid: isGiven || isOne) { return word }
        }
        return nil
    }

    /// "sunflower, all lower case", "It's cobalt heron.", "tom and sunflower":
    /// one word, or a few, and nothing that makes a sentence. With `isSame`
    /// only what is said to be it: "The login is tom and sunflower".
    private func word(isSame: Bool, isLogin: Bool, isChanged: Bool) -> String? {
        for sentence in sentences {
            let words = sentence.words
            // Of a login only what stands right behind it.
            if isSame, let name = sentence.name, name.isSure || words.dropFirst(name.at + 1).first == ",", let word = Self.value(behind: name.at, words) { return word }
            // "You take the guest net and sunflower", "Guest, sunflower."
            if isLogin, !isSame, !sentence.asks, words.count > 2, let last = words.last, Self.joining.contains(words[words.count - 2]) || words.count == 3 && words[1] == "," && Self.mayBeOne(words[0]), Self.mayBeOne(last) { return last }
            var starts = isSame ? [] : [words.firstIndex { $0 != "," && !Self.leads.contains($0) } ?? words.count]
            // "So it's X", "take X", "user is tom, pass is X", "we set it back to X",
            // "The guest one, X"
            starts += words.indices.dropFirst().filter { i in
                let before = words[..<i].lastIndex { !Self.fillers.contains($0) } ?? 0, word = words[before]
                return Self.taking.contains(word) || !isSame && Self.putting.contains(word)
                    || Self.isAre.contains(word) && (before > 0 ? Self.isIt(words[before - 1], isSame) : ["es", "era", "était"].contains(word))
                    || Self.to.contains(word) && (words[..<before].contains(where: Self.changing.contains) || before == 0 && isChanged)
                    || word == "," && (words[..<before].contains(where: Self.changing.contains) || !isSame && (2...3).contains(before) && i + 1 == words.count)
            }
            for start in starts {
                let isSaid = start > 0 && words[start - 1] != ","
                if let word = Self.word(at: start, words, isSaid: isSaid || isSame), isSaid || !sentence.asks || words.count < 2 { return word }
            }
        }
        return nil
    }

    private static func isIt(_ word: String, _ isSame: Bool) -> Bool {
        leads.contains(word) || ones.contains(word) || isSame && looseThings.contains(word) || !many.contains(word) && SecretWords.hasTerm(Array(word.utf8)) { !unsure.contains($0) }
    }

    private static func word(at start: Int, _ words: [String], isSaid: Bool) -> String? {
        // "S, U, N, F"
        let letters = words[start...].prefix { $0 == "," || $0.count == 1 && $0.allSatisfy(\.isLetter) }.filter { $0 != "," }
        if letters.count > 3 { return letters.joined() }
        let run = words[start...].prefix(5).prefix { mayBeOne($0) || $0.count < 5 && $0.allSatisfy(\.isNumber) }
        // "Check spam", "ich hänge"
        guard let first = run.first, mayBeOne(first), run.count < 5, !orders.contains(first), start == 0 || !["i", "ich"].contains(words[start - 1]) else { return nil }
        let end = run.endIndex, next = end < words.count ? words[end] : ",", isSpelled = words[end...].prefix(5).contains(where: spelling.contains)
        // "IT is changing the rule"
        if next != ",", !isSpelled, run.count == 1, first.count > 5, first.hasSuffix("ing") { return nil }
        // "Tom and sunflower", "tom, then sunflower": the last is it.
        if run.count == 1, let link = words[end...].firstIndex(where: { $0 != "," }), link <= end + 1, joining.contains(words[link]) {
            let second = words[(link + 1)...].prefix(3).drop(while: joining.contains)
            if let last = second.first, mayBeOne(last), second.count == 1 || second.dropFirst().first == "," || isSpelled { return last }
        }
        // "It's sunflower for all of them", but "that's part of it" and "c'est
        // plutôt une bonne nouvelle"
        let goesOn = isSaid && !["of", "a", "an", "ein", "eine", "un", "une"].contains(next) && (SecretShapes.functionWords.contains(next) || ["now", "today", "there", "here", "right", "again", "still", "jetzt", "da", "hier", "wieder", "maintenant", "là", "y", "ahora", "ahí", "otra"].contains(next))
        guard next == "," || isSpelled || goesOn || next == "ein" && isSaid && end + 1 == words.count, run.count < 3 || isSpelled || isSaid, run.contains(where: { $0.count > 3 }) else { return nil }
        return run.joined(separator: " ")
    }

    /// A word that isn't one people say all day, or one with digits in it.
    static func mayBeOne(_ word: String) -> Bool {
        guard word.allSatisfy(\.isLetter) else { return word.contains(where: \.isLetter) && SecretWords.looksSecret(word) }
        return word.count > 2 && !adverbs.contains { word.count > $0.count + 1 && word.hasSuffix($0) } && ![what, who, ordinary, spelling, leads, SecretShapes.functionWords, SecretShapes.stops].contains { $0.contains(word) }
    }

    /// Six words or more that make no sentence: "Yes, lantern orbit velvet ..."
    private var isPhrase: Bool {
        sentences.contains { sentence in
            sentence.words.split(omittingEmptySubsequences: true) { $0.count < 3 || !$0.allSatisfy(\.isLetter) || SecretShapes.functionWords.contains($0) || Self.ordinary.contains($0) || Self.leads.contains($0) }.contains { $0.count > 5 }
        }
    }

    /// Something is given out here, though nobody can tell what: "It's the dog's
    /// name, Clover", "I put it back to clover, as it was."
    private var givesSomething: Bool {
        sentences.contains { sentence in
            let words = sentence.words
            return !sentence.asks && words.indices.contains { i in
                guard Self.mayBeOne(words[i]), !Self.talk.contains(words[i]), !Self.things.contains(words[i]), !Self.orders.contains(words[i]), !words[i].hasSuffix("ing") else { return false }
                guard let before = words[..<i].last(where: { !Self.articles.contains($0) && !Self.again.contains($0) }) else { return words.count < 5 }
                return before == "," || Self.isAre.contains(before) || Self.giving.contains(before) || words[..<i].contains(where: Self.changing.contains)
            }
        }
    }

    // MARK: - Questions

    private var asks: Bool { sentences.contains(where: \.asks) }

    /// "How many?", "What does it cost?", "How big?"
    var asksHowMuch: Bool {
        sentences.contains { sentence in
            sentence.asks && (sentence.words.contains(where: SecretWords.countedOrPaid.contains) || zip(sentence.words, sentence.words.dropFirst()).contains { Self.how.contains($0) && Self.sizes.contains($1) })
        }
    }

    /// "The last three digits": others have four or more.
    private var wantsThree: Bool {
        sentences.contains { sentence in zip(sentence.words, sentence.words.dropFirst()).contains { ["3", "three", "drei", "trois", "tres"].contains($0) && Self.digits.contains($1) } }
    }

    private var isWanted: Bool { sentences.contains { sentence in sentence.name.map { Self.isWanted($0.at, sentence) } == true } }

    /// "I forgot my password", "the password policy", "Nobody likes passwords"
    private var isGeneral: Bool {
        sentences.contains { sentence in
            if sentence.words.contains(where: { $0 == Self.general || Self.talk.contains($0) }) { return true }
            guard let name = sentence.name else { return false }
            let word = sentence.words[name.at], next = name.at + 1 < sentence.words.count ? sentence.words[name.at + 1] : ","
            return Self.isCompound(word) || Self.things.contains(next)
                || Self.many.contains(word) && !(name.at > 0 && ["the", "our", "these", "unsere", "nos", "nuestras"].contains(sentence.words[name.at - 1]))
        }
    }

    /// "We changed the password"
    private var isChange: Bool { sentences.contains { $0.words.contains(where: Self.changing.contains) } }

    /// "Which one?", "Which is?", "Und zwar?"
    private var asksWhich: Bool { sentences.contains { $0.asks && $0.words.count < 5 && $0.words.contains(where: Self.which.contains) } }

    /// "Which?", "What is it?"
    private var isShortWhat: Bool { sentences.contains { $0.asks && $0.words.count < 5 && Self.isWhat(0, $0.words) } }

    /// "And the hall?" or "Who sends it?", but not "And?", "Can you share it?",
    /// "With my account?" or a word for one.
    private var asksSomethingElse: Bool {
        let isOfIt = Self.accounts.union(["it", "es", "ihn", "la", "lo", "le"])
        return mentions.isEmpty && (asks && asksWho || sentences.contains { $0.asks && $0.words.count > 2 && $0.words.contains(where: Self.mayBeOne) && !$0.words.contains(where: isOfIt.contains) })
    }

    private var asksWho: Bool { sentences.contains { $0.words.prefix($0.asks ? 9 : 1).contains(where: Self.who.contains) } }

    /// "And to get on?"
    private var asksToEnter: Bool { sentences.contains { sentence in sentence.asks && sentence.words.indices.contains { Self.isEntering($0, sentence.words) } } }

    /// "The number is 4417", "Did you try the 4417?"
    private var namesANumber: Bool {
        sentences.contains { sentence in
            sentence.words.contains(where: Self.numberWords.contains)
                || sentence.words.indices.dropFirst().contains { Self.the.contains(sentence.words[$0 - 1]) && SecretWords.number($0, sentence.words, isLast: true) != nil }
        }
    }

    private var isOfMoney: Bool { sentences.contains { $0.words.contains(where: SecretWords.paid.contains) } }
}
