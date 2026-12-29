/// What is said one after the other: somebody asks for a code or a login, or
/// says that there is one, and somebody else says what it is.
extension SecretTalk {
    /// So many turns may lie between a question and its answer.
    private static let reach = 4

    static func listen(to turns: [SecretTalk]) -> (speak: [Bool], values: [String]) {
        var speak = turns.map(\.isSure), values: [String] = []
        for i in turns.indices {
            let turn = turns[i], end = min(turns.count - 1, i + reach), recent = turns[max(0, i - 3)...i]
            var mentions = turn.mentions
            // "The shed is locked." "The number is 4417."
            if turn.namesANumber, recent.contains(where: \.hasPlace) { mentions.insert(.code) }
            // "Our wifi is Mill Lane." "And to get on?"
            if turn.asksToEnter, recent.contains(where: \.hasNetwork) { mentions.insert(.login) }
            // "The safe beeps." "4417, as always?" Only a bare number is one
            // then, and none where prices are talked of.
            let isOnlyALock = turn.hasLock && !mentions.contains(.code) && !recent.contains(where: \.isOfMoney)
            if isOnlyALock { mentions.insert(.code) }
            guard !mentions.isEmpty else { continue }
            // "There's an alarm." "And the code?"
            if turn.mentions.contains(.code), !turn.hasPlace, [i - 1, i + 1].contains(where: { turns.indices.contains($0) && turns[$0].hasPlace }) { speak[i] = true }

            let isBare = isOnlyALock || mentions == [.login], isLoose = mentions == [.loose], mayBeWord = mentions != [.code] && !turn.asksWho
            // "The secret is the flour" is none, and neither is what comes next.
            let isAsked = !isLoose || turn.asks || turn.asksWhat || i + 1 < turns.count && turns[i + 1].isShortWhat
            for at in i...(isAsked ? end : i) {
                // "How many guests?" "1400."
                let isCount = at > i && turns[at - 1].asksHowMuch && (at - 1 > i || !mentions.contains(.code))
                    || isOnlyALock && turns[i...at].contains(where: \.isOfMoney)
                if !isCount, let number = turns[at].number(isSame: at == i, least: turn.wantsThree ? 3 : 4, isBare: isBare) {
                    values.append(number)
                    if isAsked { speak[i] = true }
                    break
                }
                // "And who paints the hall?" "Priya." That answers something else.
                guard mayBeWord, at < i + 2 || !turns[at - 1].asksSomethingElse else { continue }
                guard let word = turns[at].word(isSame: at == i, isLogin: !isLoose), !(isLoose && at == i && word.contains(" ")) else { continue }
                values.append(word)
                if mentions.contains(.login) { speak[i] = true }
                break
            }
            // "lantern orbit velvet gravel piano sunset"
            if turns[i...end].contains(where: \.isPhrase) { speak[i] = true }
        }
        return (speak, values)
    }

    // MARK: - What may be one

    /// Four to eight digits that count nothing: "4417.", "It's on the voucher,
    /// 4417", "four four one seven". In the turn that speaks of one (`isSame`),
    /// or where nobody said "code" (`isBare`), only those that are given out:
    /// "Yes, it's 4417", "take 4 4 1 7".
    private func number(isSame: Bool, least: Int, isBare: Bool) -> String? {
        for sentence in sentences {
            let words = sentence.words
            for i in words.indices {
                if let run = SecretWords.saidDigits(i, words) { return run }
                guard words[i].allSatisfy(\.isNumber), let end = SecretWords.number(i, words, isLast: !isBare, least: least), !Self.hasPrice(words) else { continue }
                let before = words[..<i].last { $0 != "," } ?? ","
                let isLed = words[..<i].allSatisfy { $0 == "," || Self.leads.contains($0) }
                let isGiven = isLed || Self.isAre.contains(before) || Self.the.contains(before) || Self.leads.contains(before) || Self.with.contains(before)
                    || Self.giving.contains(before) && !(isBare && ["have", "has", "habe"].contains(before)) || before == "to" && !words.contains("from")
                    || isSame && Self.codes.contains(before) || Self.locks.contains(before)
                if isGiven || !isBare && !isSame && !sentence.hasPlainCode { return words[i..<end].filter { $0 != "," }.joined() }
            }
        }
        return nil
    }

    /// "sunflower, all lower case", "It's cobalt heron.", "tom and sunflower":
    /// one word, or a few, and nothing that makes a sentence. With `isSame`
    /// only what is said to be it: "The login is tom and sunflower".
    private func word(isSame: Bool, isLogin: Bool) -> String? {
        for sentence in sentences {
            let words = sentence.words
            // "You take the guest net and sunflower"
            if isLogin, !isSame, !sentence.asks, words.count > 2, let last = words.last, Self.joining.contains(words[words.count - 2]), Self.mayBeOne(last) { return last }
            var starts = isSame ? [] : [words.firstIndex { $0 != "," && !Self.leads.contains($0) } ?? words.count]
            // "So it's X", "take X", "user is tom, pass is X", "we set it back to X"
            starts += words.indices.dropFirst().filter { i in
                let before = words[i - 1]
                return Self.taking.contains(before) || i > 1 && Self.isAre.contains(before) && Self.isIt(words[i - 2], isSame)
                    || ["to", ","].contains(before) && words[..<(i - 1)].contains(where: Self.changing.contains)
            }
            for start in starts {
                let isSaid = start > 0 && words[start - 1] != ","
                if let word = Self.word(at: start, words, isSaid: isSaid || isSame), isSaid || !sentence.asks || words.count < 3 { return word }
            }
        }
        return nil
    }

    private static func isIt(_ word: String, _ isSame: Bool) -> Bool {
        leads.contains(word) || ["one", "eins"].contains(word) || isSame && looseThings.contains(word) || SecretWords.hasTerm(Array(word.utf8)) { !unsure.contains($0) }
    }

    private static func word(at start: Int, _ words: [String], isSaid: Bool) -> String? {
        let run = words[start...].prefix(5).prefix { mayBeOne($0) || $0.count < 5 && $0.allSatisfy(\.isNumber) }
        guard let first = run.first, mayBeOne(first), run.count < 5 else { return nil }
        let end = run.endIndex, next = end < words.count ? words[end] : ",", isSpelled = words[end...].prefix(5).contains(where: spelling.contains)
        // "Tom and sunflower", "tom, then sunflower": the last is it.
        if run.count == 1, let link = words[end...].firstIndex(where: { $0 != "," }), link <= end + 1, joining.contains(words[link]) {
            let second = words[(link + 1)...].prefix(3).drop(while: joining.contains)
            if let last = second.first, mayBeOne(last), second.count == 1 || second.dropFirst().first == "," || isSpelled { return last }
        }
        // "It's sunflower for all of them", but "that's part of it"
        let goesOn = isSaid && next != "of" && (SecretShapes.functionWords.contains(next) || ["now", "today", "jetzt", "maintenant", "y"].contains(next))
        guard next == "," || isSpelled || goesOn, run.count < 3 || isSpelled || isSaid, run.contains(where: { $0.count > 3 }) else { return nil }
        return run.joined(separator: " ")
    }

    /// A word that isn't one people say all day.
    private static func mayBeOne(_ word: String) -> Bool {
        word.count > 2 && word.allSatisfy(\.isLetter) && ![what, ordinary, spelling, leads, SecretShapes.functionWords, SecretShapes.stops].contains { $0.contains(word) }
    }

    /// Six words or more that make no sentence.
    private var isPhrase: Bool {
        sentences.contains { $0.words.count > 5 && $0.words.allSatisfy { $0.count > 2 && $0.allSatisfy(\.isLetter) && !SecretShapes.functionWords.contains($0) && !Self.ordinary.contains($0) } }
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

    /// "What's the key?", and not "What happens with the key?"
    private var asksWhat: Bool {
        sentences.contains { sentence in
            guard let ask = sentence.words.indices.first(where: { Self.isWhat($0, sentence.words) }) else { return false }
            return sentence.words[(ask + 1)...].drop { Self.isAre.contains($0) || Self.again.contains($0) || Self.articles.contains($0) }.prefix(3).contains(where: Self.looseThings.contains)
        }
    }

    /// "Which?", "What is it?"
    private var isShortWhat: Bool { sentences.contains { $0.asks && $0.words.count < 5 && Self.isWhat(0, $0.words) } }

    /// "And the hall?" or "Who sends it?", but not "And?", "Can you share it?",
    /// "With my account?" or a word for one.
    private var asksSomethingElse: Bool {
        let isOfIt = Self.accounts.union(["it", "es", "ihn", "la", "lo", "le"])
        return mentions.isEmpty && (asks && asksWho || sentences.contains { $0.asks && $0.words.contains(where: Self.mayBeOne) && !$0.words.contains(where: isOfIt.contains) })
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
