/// Whether words speak of a secret, though they may not say it: "What's the
/// wifi password?", "Is that the PIN?", "the code for the gate".
extension BlackOut {
    /// True for a password, passphrase, passcode, PIN, recovery phrase, API key,
    /// one-time code, or the code of a door, a gate, a safe, an alarm or a
    /// device. A bare "key", "code" or "token" is none, and neither is "key
    /// account", "code review" or "post code".
    ///
    /// When in doubt it is true: what stands around it is then not sent.
    public static func speaksOfSecret(_ text: String) -> Bool { speaksOfSecret([text]).speak[0] }

    /// The same for what is said one after the other. Here a bare "code", "key"
    /// or "login" is a secret too when an answer that may be one comes soon:
    /// "The gate has one." "Which code?" "4417."
    ///
    /// A password that nobody asks for and nobody says is only talked about:
    /// "I forgot my password", "the password policy". That turn doesn't count
    /// here, for what stands around it says nothing of one. By itself it does.
    ///
    /// `values` are what was said there, in small letters, to be hidden wherever
    /// it is said again. Some of them are from turns that don't speak of one for
    /// sure: "What's the secret?" "Butter."
    public static func speaksOfSecret(_ turns: [String]) -> (speak: [Bool], values: [String]) { SecretTalk.listen(to: turns.map(SecretTalk.init)) }
}

/// What one person says at a time, read for what it says of a secret.
struct SecretTalk {
    /// Words in small letters. A "," stands for every sign between two of them.
    struct Sentence {
        var words: [String]
        var asks = false
        /// "The error code 5021": the numbers in there are no secret.
        var hasPlainCode = false
        /// "Password reset", and the next line says to what. `isColumn` when
        /// nothing else can be meant: "Token:", or the name of a column.
        var isLabel = false, isColumn = false
        /// The first word that names a secret, and whether that alone is enough.
        var name: (at: Int, isSure: Bool)?
    }

    /// How a secret is spoken of.
    enum Mention {
        /// "the key", "the secret", "the token": mostly something else.
        case loose
        /// "the login", "the weak passwords": a name and a password may follow.
        case login
        /// "the code", "what do I press?": a number may follow.
        case code
        /// "The password", "the code of the gate".
        case sure
    }

    let sentences: [Sentence]
    /// Every kind there is.
    let mentions: Set<Mention>
    /// A door, a safe, the wifi. Of these, a lock of some kind and the wifi.
    let hasPlace: Bool, hasLock: Bool, hasNetwork: Bool

    init(_ text: String) {
        var found: Set<Mention> = []
        let all = Self.read(text).map { read in
            var sentence = read
            sentence.words = Self.withoutPlain(read)
            sentence.hasPlainCode = zip(read.words, sentence.words).contains { $0 != $1 && Self.codes.contains($0) }
            // Without those that mean much else.
            let term = SecretWords.firstTerm(sentence.words, { !Self.unsure.contains($0) })
            sentence.name = term.map { ($0, true) } ?? sentence.words.firstIndex { Self.codes.contains($0) || Self.logins.contains($0) || Self.looseThings.contains($0) || $0 == Self.general }.map { ($0, false) }
            if term != nil { found.insert(.sure) }
            found.formUnion(Self.mentions(in: sentence))
            return sentence
        }
        (sentences, mentions) = (all, found)
        let places = all.filter { Self.place(in: $0.words) != nil }
        (hasPlace, hasLock) = (!places.isEmpty, places.contains { $0.words.contains { Self.locks.contains($0) || Self.closed.contains($0) } })
        hasNetwork = all.contains { $0.words.contains(where: Self.networks.contains) }
    }

    /// Words that mean much else too.
    static let unsure: [SecretShapes.Kind] = [.token, .loose, .account, .cookie, .authorization]

    var isSure: Bool { mentions.contains(.sure) }

    /// "There's a code", "And the code?": it may be said much later, and in
    /// digits. "Did you change the code?" asks for none.
    var namesACode: Bool {
        mentions.contains(.code) && sentences.contains { sentence in
            sentence.words.indices.contains { i in
                Self.codes.contains(sentence.words[i]) && (i > 0 && Self.one.contains(sentence.words[i - 1]) || sentence.asks && i + 1 == sentence.words.count)
            }
        }
    }

    // MARK: - Reading

    private static func read(_ text: String) -> [Sentence] {
        let letters = Array(text.lowercased())
        var out: [Sentence] = [], words: [String] = [], word = "", first = 0
        func end() {
            if !word.isEmpty { words.append(word) }
            word = ""
            // Some never come to a full stop. Then it is cut, and what stands
            // around the cut is in both.
            guard words.count >= longest else { return }
            out.append(Sentence(words: words))
            words.removeFirst(longest - 20)
        }
        for (i, letter) in letters.enumerated() {
            if letter.isLetter || letter.isNumber { word.append(letter); continue }
            // "3.2", "85,000" and "14:00" are one word each, and no code. So is
            // "halden.example".
            if let last = word.last, i + 1 < letters.count {
                let next = letters[i + 1]
                if ".,:".contains(letter) && last.isNumber && next.isNumber || letter == "." && last.isLetter && next.isLetter { word.append(letter); continue }
            }
            end()
            if " \t-_'’‑*`#".contains(letter) { continue }
            if "$€£¥%".contains(letter) { words.append(String(letter)) } else if ".!?？。！;".contains(letter) || letter.isNewline {
                // A short line, and there is one below it.
                if !words.isEmpty { out.append(Sentence(words: words, isLabel: letter.isNewline && words.count < 4 && letters[i...].contains { !$0.isWhitespace })) }
                for n in first..<out.count { out[n].asks = letter == "?" || letter == "？" }
                (words, first) = ([], out.count)
            } else if let last = words.last, last != "," { words.append(",") }
        }
        end()
        if !words.isEmpty { out.append(Sentence(words: words)) }
        for n in out.indices {
            for i in out[n].words.indices.dropLast() {
                let next = out[n].words[i + 1]
                if let whole = joined[out[n].words[i] + " " + next] {
                    (out[n].words[i], out[n].words[i + 1]) = ("", whole)
                } else if next == "de", i + 2 < out[n].words.count, phrases.contains(out[n].words[i] + "de" + out[n].words[i + 2]) {
                    // "Mot de passe"
                    (out[n].words[i], out[n].words[i + 1], out[n].words[i + 2]) = ("", "", out[n].words[i] + "de" + out[n].words[i + 2])
                }
            }
            out[n].words.removeAll(where: \.isEmpty)
        }
        // "The secret", and one word below it that may be one.
        for n in out.indices.dropLast() where out[n].isLabel && out[n + 1].words.count == 1 && (mayBeOne(out[n + 1].words[0]) || number(at: 0, out[n + 1].words) != nil) { out[n].isColumn = true }
        if letters.last(where: { !$0.isWhitespace }) == ":", let last = out.indices.last { (out[last].isLabel, out[last].isColumn) = (true, true) }
        return out
    }

    /// So many words are read together.
    private static let longest = 200

    private static let joined = ["wi fi": "wifi", "key pad": "keypad", "log in": "login", "sign in": "login", "log on": "login", "key code": "keycode", "lock box": "lockbox", "pad lock": "padlock"]

    // MARK: - What is spoken of

    private static func mentions(in sentence: Sentence) -> Set<Mention> {
        let words = sentence.words, place = place(in: words), isLogin = words.contains(where: users.contains) || words.contains(where: networks.contains)
        var out: Set<Mention> = []
        for (i, word) in words.enumerated() {
            let next = i + 1 < words.count ? words[i + 1] : ",", before = i > 0 ? words[i - 1] : ","
            if alone.contains(word) || pairs.contains(word + " " + next) || isLockCode(word) || isTyped(i, words) { out.insert(.sure) }
            if codes.contains(word) { out.insert(isSureCode(i, sentence, place) ? .sure : .code) }
            // "The last four digits", "the number on the card"
            if SecretWords.digitCounts.contains(before), digits.contains(word) || ["numbers", "zahlen", "numéros", "números"].contains(word) { out.insert(.code) }
            if numberWords.contains(word), words[(i + 1)...].prefix(4).contains(where: cards.contains) { out.insert(.sure) }
            if word == general { out.insert(.login) }
            if logins.contains(word) { out.insert(isWanted(i, sentence) ? .sure : .login) }
            if keys.contains(word), words[max(0, i - 3)..<min(words.count, i + 5)].contains(where: networks.contains) { out.insert(.sure) }
            if keys.contains(word) || loose.contains(word), !reasons.contains(next) { out.insert(sentence.isColumn && columns.contains(word) && (next == "," || links.contains(next)) ? .sure : .loose) }
            // "User is tom, pass is sunflower", and no "boarding pass"
            if word == "pass" || word == "contra" && before == "la", !hasPrice(words) {
                if isLogin || word == "contra" { out.insert(.sure) } else if [",", "is", "s", "for"].contains(next) { out.insert(.loose) }
            }
            if ["clave", "claves"].contains(word), let mention = clave(i, sentence, place) { out.insert(mention) }
        }
        out.formUnion(waysIn(sentence, place))
        return out
    }

    /// Nobody says "code" or "password", but how one gets in is what is spoken
    /// of: "What do I press?", "I can't get on the wifi", "Can you open the gate?"
    private static func waysIn(_ sentence: Sentence, _ place: Int?) -> Set<Mention> {
        let words = sentence.words, hasNetwork = words.contains(where: networks.contains), hasAccount = hasNetwork || words.contains(where: accounts.contains)
        var out: Set<Mention> = []
        if hasAccount, words.contains(where: troubles.contains) || sentence.asks && words.indices.contains(where: { isEntering($0, words) }) { out.insert(.login) }
        // "Can you open the gate?", "Do I press something to open it?"
        let isToOpen = zip(words, words.dropFirst()).contains { ["to", "zum", "zu", "pour", "para"].contains($0) && opening.contains($1) }
        if place != nil || words.contains(where: devices.contains), words.contains(where: opening.contains) { out.insert(.code) }
        // "I can't get into the garage"
        if place != nil, words.contains(where: comes.contains), words.contains(where: cannot.contains) { out.insert(.code) }
        if isToOpen, words.contains(where: typing.contains) { out.insert(.code) }
        // "The wifi, anyone?"
        if hasNetwork, sentence.asks, words.count < 6, !words.contains(where: { isAre.contains($0) || how.contains($0) }) { out.insert(.login) }
        guard let ask = words.indices.first(where: { how.contains(words[$0]) || isWhat($0, words) }), ask + 1 < words.count else { return out }
        let rest = words[(ask + 1)...]
        if how.contains(words[ask]) {
            // "How do we get in?", and not "How many got in?"
            if !SecretWords.countedOrPaid.contains(rest[ask + 1]), !sizes.contains(rest[ask + 1]), rest.indices.contains(where: { isEntering($0, words) }) { out.insert(hasAccount ? .login : .code) }
        }
        if what.contains(words[ask]) {
            if rest.dropFirst().contains(where: typing.contains), !words.contains("of") { out.insert(.code) }
            if hasNetwork && words.count < 8 && !words.contains("like") || hasAccount && rest.contains(where: { typing.contains($0) || using.contains($0) }) { out.insert(.login) }
        }
        return out
    }

    /// "Get in", "get into the shed", and not "get in the paper".
    static func isEntering(_ i: Int, _ words: [String]) -> Bool {
        guard entering.contains(words[i]) else { return false }
        guard ["in", "on", "auf", "into"].contains(words[i]) else { return true }
        guard words[i] == "auf" || i > 0 && ["get", "getting", "come", "go", "log"].contains(words[i - 1]) else { return false }
        guard let next = words[(i + 1)...].first(where: { !articles.contains($0) }) else { return true }
        return next == "," || ["there", "here", "when", "if", "at", "on"].contains(next) || places.contains(next) || devices.contains(next)
    }

    /// Where a door, a safe or the wifi is. "The safe", but not "is it safe?".
    private static func place(in words: [String]) -> Int? {
        words.indices.first { i in
            guard words[i] == "safe" else { return places.contains(words[i]) || words[i].hasSuffix("tür") }
            let next = i + 1 < words.count ? words[i + 1] : ","
            return codes.contains(next) || i > 0 && (articles.contains(words[i - 1]) || ["key", "wall", "room"].contains(words[i - 1])) && !safeThings.contains(next)
        }
    }

    /// "The gate has a code", "the code for the office", "a six digit code",
    /// "What's the code?", "I sent you a code"
    private static func isSureCode(_ i: Int, _ sentence: Sentence, _ place: Int?) -> Bool {
        let words = sentence.words, before = words[..<i].filter { $0 != "s" }, behind = words[(i + 1)...].prefix { $0 != "," }
        // "The building code is 4417", and not "the building code says that ..."
        if before.last == "building", !sentence.isLabel, !(sentence.asks && behind.isEmpty), number(behind: i, words) == nil {
            guard [",", "is", "s"].contains(words[(i + 1)...].first), value(behind: i, words) != nil else { return false }
        }
        // Two colours are a combination too. Only that of a lock is meant.
        if combinations.contains(words[i]), !(behind.isEmpty && sentence.asks) { return place.map { locks.contains(words[$0]) } == true }
        if place != nil { return true }
        // "For the office you need a code", "the code of my card"
        for at in words.indices where devices.contains(words[at]) {
            let next = at + 1 < words.count ? words[at + 1] : ","
            // "The code in the app" is a program.
            if words[at] == "app", words[max(0, at - 2)..<at].contains("in") { continue }
            if at + 1 == i || !made.contains(next) && words[max(0, at - 3)..<at].contains(where: links.contains) { return true }
        }
        if let last = before.last, last == "digit" || last == "digits" || last.contains("stellig") { return true }
        if behind.contains(where: digits.contains) { return true }
        // "The code to get in"
        if ["to", "um", "pour", "para"].contains(behind.first), behind.dropFirst().prefix(3).contains(where: entering.contains) { return true }
        guard let last = before.last else { return false }
        // "The storage unit code is 4417", "What's the storage unit code?"
        let hasThing = last.count > 2 && !articles.contains(last) && !isAre.contains(last) && before.dropLast().suffix(4).contains(where: articles.contains) || links.contains(behind.first ?? "")
        if hasThing, isWanted(i, sentence) && sentence.asks || behind.contains(where: isAre.contains) && value(behind: i, words) != nil { return true }
        guard articles.contains(last) else { return false }
        // "What's the code?"
        if behind.allSatisfy(again.contains), let ask = before.lastIndex(where: what.contains), before[(ask + 1)...].allSatisfy({ isAre.contains($0) || again.contains($0) || articles.contains($0) }) { return true }
        // A code, and not the code: that one is no program.
        return one.contains(last) && before.contains(where: sent.contains)
    }

    /// "Torcode", "keycode"
    private static func isLockCode(_ word: String) -> Bool {
        guard word.count > 5, let end = ["code", "kode"].first(where: word.hasSuffix) else { return false }
        let start = String(word.dropLast(end.count))
        return start == "key" || places.contains(start) || devices.contains(start) || ["haus", "zugang", "zugangs", "eingangs"].contains(start)
    }

    /// "You type 4417", "then enter 7 3 9 1", "dial in, then 482913", "4417 and
    /// the hash": the digits stand right there. "That type is 9400" is a price.
    private static func isTyped(_ i: Int, _ words: [String]) -> Bool {
        if typing.contains(words[i]), i == 0 || !nounMakers.contains(words[i - 1]) {
            var at = i + 1
            while at < words.count, at < i + 4, between.contains(words[at]) { at += 1 }
            if SecretWords.number(at, words, isLast: true) != nil { return !hasPrice(words) }
        }
        // "Unten tippst du 4417 ein", "4417 then hash"
        guard words[i].allSatisfy(\.isNumber), i == 0 || !words[i - 1].allSatisfy(\.isNumber), let end = SecretWords.digits(i, words), !hasPrice(words) else { return false }
        if end < words.count, ["eingeben", "eintippen", "drücken", "tippen"].contains(words[end]) || words[end] == "ein" && words[..<i].contains(where: typing.contains) { return true }
        return words[end...].prefix(4).contains(where: hash.contains)
    }

    /// Somebody asks for the secret at `i`, needs it or gives it out: "What's the
    /// login?", "Wifi password?", "Read me the token", "Here's the PIN", "That's
    /// the password". And not "the password policy" or "I forgot my password".
    static func isWanted(_ i: Int, _ sentence: Sentence) -> Bool {
        let words = sentence.words, before = words[..<i].filter { $0 != "," }
        if words.contains(where: { $0 == general || talk.contains($0) }) || ["de", "des", "of"].contains(before.last) { return false }
        if isCompound(words[i]) { return false }
        let bare = before.reversed().drop { articles.contains($0) || again.contains($0) }.reversed()
        // "That's the password", "C'est le mot de passe"
        if let last = bare.last, isAre.contains(last), bare.count < 4, bare.dropLast().allSatisfy({ leads.contains($0) }) { return true }
        if let ask = before.lastIndex(where: { what.contains($0) && $0 != "was" }) {
            let rest = before[(ask + 1)...]
            if rest.isEmpty || rest.contains(where: isAre.contains) { return true }
        }
        if sentence.asks, !words.contains(where: changing.contains), bare.count(where: { !leads.contains($0) && !articles.contains($0) }) < 3 { return true }
        return words.contains(where: needing.contains) || sentence.asks && words.contains(where: having.contains) && !words.contains(where: changing.contains) || words.contains(where: handing.contains) && words.contains(where: persons.contains)
    }

    /// "Passwortrichtlinie"
    static func isCompound(_ word: String) -> Bool { ["passwort", "kennwort"].contains { word.hasPrefix($0) && word.count > $0.count + 3 } }

    /// "La clave" is a password and a key point too: "La clave es el precio",
    /// "el punto clave", "la clave del éxito".
    private static func clave(_ i: Int, _ sentence: Sentence, _ place: Int?) -> Mention? {
        let words = sentence.words, before = words[..<i], behind = words[(i + 1)...].prefix { $0 != "," }
        if let last = before.last, last != ",", !articles.contains(last), !links.contains(last), !["y", "o", "es", "qué", "wifi"].contains(last) { return nil }
        if place != nil || behind.contains(where: devices.contains) || words.contains(where: users.contains) { return .sure }
        if before.contains(where: giving.contains) || sentence.asks && behind.isEmpty { return .sure }
        if sentence.isLabel { return .sure }
        // "Claves viejas: girasol y romero", "La clave es la de siempre, girasol."
        if words[(i + 1)...].prefix(2).contains(","), !words[(i + 1)...].contains(where: isAre.contains), value(behind: i, words) != nil { return .sure }
        if words.count > i + 2, words[words.count - 2] == ",", mayBeOne(words[words.count - 1]) { return .sure }
        guard let first = behind.first else { return before.contains(where: changing.contains) ? .login : .code }
        if isAre.contains(first), let second = behind.dropFirst().first, !articles.contains(second), !SecretShapes.functionWords.contains(second) { return .loose }
        if words.count == 2, mayBeOne(first) { return .sure }
        return first.allSatisfy(\.isNumber) ? .code : nil
    }

    // MARK: - What only sounds like one

    /// Stands for passwords that are spoken of, and none of them in particular.
    static let general = "\u{B7}"

    /// The words, with a "," for those that only sound like one. The value
    /// decides: where one stands with it, "old passwords" are passwords.
    private static func withoutPlain(_ sentence: Sentence) -> [String] {
        let words = sentence.words
        func isNamed(_ i: Int) -> Bool { sentence.isLabel || value(behind: i, words) != nil }
        // "The code at the door is a QR code", "The code for the door is in the repo"
        let isPlain = words.contains(where: plainTalk.contains)
        return words.indices.map { i in
            let word = words[i], next = i + 1 < words.count ? words[i + 1] : ",", before = i > 0 ? words[i - 1] : ","
            if codes.contains(word) { return (isPlain || isPlainCode(i, words)) ? "," : word }
            switch word {
            case "key", "keys", "clé", "clés", "schlüssel":
                // "The key point", "le point clé", "der Schlüssel zum Erfolg"
                return keyThings.contains(next) && !keyKinds.contains(before) || word != "key" && (["point", "mot"].contains(before) || next == "zum") ? "," : word
            case "login", "logins": return loginThings.contains(next) ? "," : word
            case "pin", "pins":
                // "Pin it to the top": to do something, and no number.
                let isDone = pinThings.contains(next) && !articles.contains(before) && !["and", "card", "sim", "s", "code"].contains(before)
                return isDone && number(behind: i, words) == nil || pinKinds.contains(before) || ["machine", "costs", "cost", "kostet"].contains(next) || words.contains("map") || words.contains("needles") ? "," : word
            // "Weak passwords", "a password policy": what everybody has.
            case "password", "passwords", "passwort", "passwörter": return (talk.contains(next) || things.contains(next) || weak.contains(before) && word.hasSuffix("s")) && !isNamed(i) ? general : word
            case "credentials", "creds": return ["are", "from"].contains(next) && !isNamed(i) ? general : word
            default: return word
            }
        }
    }

    private static func isPlainCode(_ i: Int, _ words: [String]) -> Bool {
        let before = i > 0 ? words[i - 1] : ",", behind = words[(i + 1)...]
        if codeThings.contains(behind.first { !["de", "du", "des", "la", "le", "of", "the"].contains($0) } ?? ",") || plainCodes.contains(before) && !(before == "time" && i > 1 && words[i - 2] == "one") { return true }
        // "I wrote the code", but "I wrote the code down"
        if words[max(0, i - 3)..<i].contains(where: programming.contains), !words.contains("down") { return true }
        if before == "safe", i > 1, ["thread", "type", "memory", "null"].contains(words[i - 2]) { return true }
        return combinations.contains(words[i]) && ["of", "aus", "von", "de", "from"].contains(behind.first) && !behind.contains(where: locks.contains)
    }

    // MARK: - Questions

    /// "Was" is a question in German only, and there it begins one.
    static func isWhat(_ i: Int, _ words: [String]) -> Bool { what.contains(words[i]) && (words[i] != "was" || i == 0 || ["und", "aber", ",", "also"].contains(words[i - 1])) }

    static func hasPrice(_ words: [String]) -> Bool { words.contains(where: SecretWords.money.contains) }
}
