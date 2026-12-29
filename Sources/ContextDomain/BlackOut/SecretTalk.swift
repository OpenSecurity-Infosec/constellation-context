/// Whether words speak of a secret, though they may not say it: "What's the
/// wifi password?", "Is that the PIN?", "the code for the gate".
extension BlackOut {
    /// True for a password, passphrase, passcode, PIN, recovery phrase, API key,
    /// one-time code, or the code of a door, a gate, a safe or an alarm, in the
    /// words of `SecretShapes`. A bare "key", "code" or "token" is none, and
    /// neither is "key account", "code review" or "post code".
    ///
    /// When in doubt it is true: what stands around it is then not sent.
    public static func speaksOfSecret(_ text: String) -> Bool { SecretTalk(text).isOfSecret }
}

struct SecretTalk {
    /// One word, in small letters. Between two sentences, and where anything but
    /// a space or a hyphen stands, is an empty one.
    private var words: [String] = []
    /// It ends with a question mark, or holds a sentence that does.
    private var asks: Set<Int> = []

    init(_ text: String) {
        var word = ""
        func close(_ words: inout [String]) {
            if !word.isEmpty { words.append(word) }
            word = ""
        }
        for letter in text.lowercased() {
            if letter.isLetter || letter.isNumber { word.append(letter); continue }
            close(&words)
            if " \t-_'’‑*`".contains(letter) { continue }
            if letter == "?" || letter == "？" { asks.insert(words.count) }
            if words.last != "" { words.append("") }
        }
        close(&words)
        words.append("")
        for i in words.indices.dropLast() where words[i] == "wi" && words[i + 1] == "fi" { (words[i], words[i + 1]) = ("", "wifi") }
        words = Self.withoutPlain(words)
    }

    /// Whether a word of the shared cover is in there, of the kinds asked for.
    func hasTerm(_ isWanted: (SecretShapes.Kind) -> Bool = { _ in true }) -> Bool {
        SecretWords.hasTerm(Array(words.joined(separator: " ").replacing("  ", with: " . ").utf8), isWanted)
    }

    var isOfSecret: Bool {
        // Without those that mean much else.
        if hasTerm({ ![.token, .loose, .account, .cookie, .authorization].contains($0) }) { return true }
        return words.indices.contains { !words[$0].isEmpty && (isCode($0) || isTyped($0) || isPhrase($0) || isLogin($0)) }
    }

    /// Somebody asks for "the code?", or says it. In a note with this in it a
    /// bare number may be one, though much else is called a code too.
    var isOfCode: Bool {
        words.indices.contains { i in
            Self.codes.contains(words[i]) && (asks.contains(i + 1) && words[i + 1].isEmpty || Self.isAre.contains(at(i + 1)) && isNumber(i + 2))
        }
    }

    private func at(_ i: Int) -> String { words.indices.contains(i) ? words[i] : "" }

    /// The words from `i` on, up to `count` and no further than the sentence.
    private func next(_ i: Int, _ count: Int) -> ArraySlice<String> {
        guard words.indices.contains(i) else { return [] }
        return words[i..<min(words.count, i + count)].prefix { !$0.isEmpty }
    }

    /// The words in front of `i`, no further back than the sentence.
    private func last(_ i: Int, _ count: Int) -> ArraySlice<String> {
        let before = words[max(0, i - count)..<i]
        return before[((before.lastIndex(of: "") ?? before.startIndex - 1) + 1)...]
    }

    // MARK: - A code

    /// "The code for the gate", "a six digit code", "What's the code?", "I
    /// sent you a code", "The code is 4417."
    private func isCode(_ i: Int) -> Bool {
        guard Self.codes.contains(words[i]) else { return false }
        let behind = next(i + 1, 6).filter { !Self.again.contains($0) }, before = last(i, 3).filter { $0 != "s" }, article = before.last.map(Self.articles.contains) == true
        if let first = behind.first, Self.links.contains(first), behind.dropFirst().prefix(4).contains(where: Self.places.contains), !(first == "of" && words[i].hasPrefix("combination")) { return true }
        if let last = before.last, Self.places.contains(last) || last == "digit" || last == "digits" || last.contains("stellig") { return true }
        if behind.contains(where: { ["digits", "chiffres", "dígitos", "ziffern", "stellen"].contains($0) }) { return true }
        if isNumber(i + 1) || Self.isAre.contains(at(i + 1)) && isNumber(i + 2) { return true }
        guard article else { return false }
        if words[i].hasPrefix("combination"), behind.isEmpty { return true }
        // "The code to get in"
        if behind.first == "to", let doing = behind.dropFirst().first, ["get", "log", "sign", "enter", "unlock", "disarm", "arm"].contains(doing) { return true }
        // "What's the code?"
        if behind.isEmpty, let ask = last(i, 5).lastIndex(where: { ["what", "whats", "wie", "was", "quel", "quoi", "cuál", "cual"].contains($0) }), words[(ask + 1)..<(i - 1)].allSatisfy({ Self.isAre.contains($0) || Self.again.contains($0) }) { return true }
        // A code, and not the code: that one is no program.
        return ["a", "einen", "un"].contains(before.last) && last(i, 9).contains(where: Self.sent.contains)
    }

    /// "You type 4417", "then enter 7 3 9 1", "dial in, then 482913"
    private func isTyped(_ i: Int) -> Bool {
        Self.typing.contains(words[i]) && (i + 1..<min(words.count, i + 5)).contains(where: isNumber)
    }

    /// Four to eight digits, together or apart, that count nothing and are no year.
    private func isNumber(_ i: Int) -> Bool {
        var digits = "", at = i
        while words.indices.contains(at), !words[at].isEmpty, words[at].allSatisfy(\.isNumber) { digits += words[at]; at += 1 }
        guard (4...8).contains(digits.count), !(digits.count == 4 && at == i + 1 && (digits.hasPrefix("19") || digits.hasPrefix("20"))) else { return false }
        return words[at].isEmpty || SecretWords.goesOnBehindCode(words[at])
    }

    // MARK: - The rest

    private func isPhrase(_ i: Int) -> Bool {
        if Self.alone.contains(words[i]) || Self.pairs.contains(words[i] + " " + at(i + 1)) { return true }
        if ["numéro", "número", "numero"].contains(words[i]), at(i + 1) == "de", ["carte", "tarjeta"].contains(at(i + 2)) || at(i + 3) == "tarjeta" { return true }
        // "La clave del wifi", but not "el punto clave".
        if words[i] == "clave" || words[i] == "claves" { return ["la", "las", "una", "tu", "su", "mi", "nueva"].contains(at(i - 1)) || at(i - 1) != "palabra" && at(i - 1) != "punto" && ["del", "de", "es", "para", "wifi"].contains(at(i + 1)) }
        // "Der Schlüssel fürs WLAN", "la clé du wifi"
        guard ["key", "schlüssel", "schluessel", "clé", "clef", "llave"].contains(words[i]) else { return false }
        return (last(i, 2) + next(i + 1, 3)).contains { ["wifi", "wlan"].contains($0) }
    }

    /// "Give me the login, please", "The login is tom and sunflower"
    private func isLogin(_ i: Int) -> Bool {
        guard ["login", "logins"].contains(words[i]) else { return false }
        let behind = next(i + 1, 5)
        if Self.isAre.contains(behind.first ?? ""), behind.dropFirst(2).first.map({ ["and", "slash", "with", "und", "et", "y"].contains($0) }) == true { return true }
        let ends = behind.first.map { ["please", "for", "again", "bitte", "für", "s"].contains($0) } ?? true, before = last(i, 6)
        return ends && (before.contains { ["give", "tell", "read", "text", "send", "share"].contains($0) } && before.contains { ["me", "us"].contains($0) } || before.contains("what") && before.last.map(Self.articles.contains) == true)
    }

    // MARK: - What only sounds like one

    private static func withoutPlain(_ words: [String]) -> [String] {
        var out = words
        for i in words.indices.dropLast() {
            let next = words[i + 1], before = i > 0 ? words[i - 1] : ""
            if ["key", "keys"].contains(words[i]), keyThings.contains(next), !keyKinds.contains(before) { (out[i], out[i + 1]) = ("", "") }
            if codes.contains(words[i]), codeThings.contains(next) { (out[i], out[i + 1]) = ("", "") }
            if codes.contains(next), plainCodes.contains(words[i]) || words[i] == "safe" && ["thread", "type", "memory", "null"].contains(before) { (out[i], out[i + 1]) = ("", "") }
            // "Pin it to the top": to do something, and no number.
            if ["pin", "pins"].contains(words[i]), ["it", "this", "that", "them", "the", "a", "our", "your", "my", "down", "these", "those"].contains(next), !articles.contains(before), !["and", "card", "sim", "s"].contains(before) { out[i] = "" }
        }
        return out
    }

    private static func set(_ list: String) -> Set<String> { Set(list.split(whereSeparator: \.isWhitespace).map(String.init)) }

    private static let codes = set("code codes combination combinations combo kode zahlencode kombination zahlenkombination combinaison código códigos codigo combinación")
    private static let places = set("""
        door doors gate gates safe vault alarm alarms garage lock locks locker lockers padlock lockbox entry entrance lift elevator keypad bike building office cellar basement shed wifi \
        tür türe tor tresor tresors alarmanlage schloss eingang haustür spind keller aufzug fahrrad gebäude büro wlan \
        porte portail coffre alarme cadenas entrée immeuble cave ascenseur puerta portón garaje alarma caja candado entrada edificio ascensor
        """)
    private static let links = set("for to on at of für fürs zum zur am an vom von der des du de d del pour para")
    private static let articles = set("the a an your my our his her their this that new old same which der die das den dem ein eine einen dein mein euer unser le la l les un une votre ton mon el los una tu su mi")
    private static let isAre = set("is s was are be ist war lautet est es era")
    private static let again = set("again nochmal noch re")
    private static let sent = set("sent send sending text texted emailed get got receive received need geschickt schicke sende bekommen bekommst kriegst envoyé envoie reçu recevoir enviado mandado recibido recibes")
    private static let typing = set("""
        type types typed enter entered press pressed punch dial tap input tippe tippst tippen eingeben eingibst gib gibst drücke drückst drück wähle wählst \
        tape tapes tapez compose composez appuie appuyez marca marque pulsa pulse teclea introduce
        """)
    /// Each shows it by itself, or beside the next word.
    private static let alone = set("keypad digicode codeword codewort geheimwort geheimnummer geheimcode zahlenkombination tastenfeld sicherheitsfrage kartennummer")
    private static let pairs = Set([
        "key pad", "memorable word", "memorable information", "security word", "security question", "security questions", "code word", "safe word", "magic word", "secret word", "secret code", "secret number", "secret phrase", "secret answer",
        "card number", "recovery words", "backup words", "seed words", "backup key", "code secret", "mot secret", "palabra secreta", "código secreto",
    ])
    private static let plainCodes = set("order product item part article post postal zip area country error status dress source legacy qr bar html css discount promo voucher coupon color colour language exit response object machine byte existing dead clean shared open sample example test")
    private static let codeThings = set("review reviews base freeze quality complete completion coverage of conduct style owner owners path paths smell snippet snippets example examples editor generation")
    private static let keyKinds = set("api access secret private encryption recovery license licence wifi master signing ssh wpa backup")
    private static let keyThings = set("""
        account accounts point points metric metrics question questions feature features contact contacts person people player players takeaway takeaways result results date dates finding findings \
        issue issues risk risks part parts role roles decision decisions stakeholder stakeholders message messages driver drivers difference customer customers client clients area areas figure figures \
        milestone milestones deliverable deliverables topic topics performance requirement requirements insight insights learning learnings factor factors goal goals piece visual art note notes thing things \
        value moment market markets partner partners user users component components member members idea ideas focus team
        """)
}
