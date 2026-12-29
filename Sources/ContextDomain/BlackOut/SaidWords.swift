/// The words that `SaidReader` goes by, in English, German, French and Spanish.
enum SaidWords {
    private static func set(_ list: String) -> Set<String> { SecretWords.set(list) }

    /// Between a name and its value.
    static let links = set("is s was are were ist war lautet sind est était sont es era son")
    static let areMany = set("are were sind sont son")
    static let to = set("to auf à a en")
    static let changing = SecretTalk.changing.subtracting(["went"]).union(["changée", "remise", "cambiada"])
    static let here = set("there here now again today still currently da hier jetzt là ici maintenant aquí ahora ahí")
    static let pronouns = set("i you we he she it they that which who whose what ich du wir sie er es das was je tu il elle nous vous qui que yo tú él ella")
    static let anyOne = set("no any every each a an another some many most all kein keine jedes ein eine einem aucun chaque un une ningún ninguna cada una")
    static let when = set("if whether when unless until wenn ob falls si quand cuando")
    static let fillers = set("still just again now always currently probably actually simply called jetzt noch immer einfach wieder weiterhin aktuell toujours encore maintenant siempre todavía ahora")
    static let goingOn = set("""
        for on in at from since and now again there here today until or but so because if as right everywhere \
        für im am seit und jetzt wieder aber weil wenn wie denn damit pour depuis et mais car parce si comme donc para desde y ahora pero porque como así
        """)
    /// "Has been changed to", "has just been changed to"
    static let has = set("has had have been got gets a été ha sido fue"), justNow = set("just now recently already finally again since vient")
    static let numberIsBehind = set("pin pins puk tan with then so or oder ou o mit avec con type press enter use try dann puis passcode digicode keypad")
    static let behindANumber = SecretTalk.joining.union(SecretTalk.hash).union(set("but aber mais pero if wenn si not nicht pas no with mit avec con of please bitte works eingeben eintippen drücken tippen ein as the das der die le la el"))
    /// "Return code", "the dialling code"
    static let plainCodes = set("return returns dialling dialing calling reference build release version response result project client customer course job department account billing cost")
    static let spelling = SecretTalk.spelling.subtracting(set("small letters words together word klein zusammen junto underscore dash hyphen")).union(set("lowercased caps dashes hyphens"))
    static let written = set("small big capital klein kleinem kleines groß großem großes")
    static let counts = set("one two three four five no without all ein zwei drei un deux trois dos tres")
    /// "Log in with Google": the names of these are no password.
    static let signIns = set("google apple facebook microsoft github gitlab okta duo entra azure linkedin passkey sso saml ldap email mail phone")
    static let units = set("word words caps capitals spaces wort wörter mot mots palabra palabras")
    static let it = set("it that c das es")
    /// "Case-sensitive", "auto-generated"
    static let halves = set("case auto self user read write non pre re multi single one two end plain clear well hard high low server client side machine system built time role host rate email phone app")
    /// Many a password, and in many texts something else.
    static let everywhere = set("admin administrator root guest user test testing demo example sample default public private service server client postgres mysql mariadb redis mongo oracle ubuntu docker welcome hello master manager office home wifi wlan internet login letmein system database super gast benutzer invité invitado")

    /// What is said of a password and is none.
    private static let said = set("""
        mandatory compulsory blank null plaintext plain text invalid valid correct incorrect unique random static dynamic visible stale fresh common obsolete outdated irrelevant \
        sent kept shown known unknown given written broken stolen lost found held built spoken chosen hidden forgotten taken bound reset okay important current different transparent persistent consistent present absent permanent urgent \
        dead alive legit mine yours theirs simple complex rubbish garbage nonsense secrecy security safety trash crap total equal similar identical special \
        strict weak strong short long single double spaces commas everywhere elsewhere nowhere company personal corporate customary useless pointless meaningless harmless nonetheless regardless \
        hers his ours tricky nasty weird awful terrible horrible awesome perfect lovely silly stupid funny clever smart brilliant cool evil sacred ugly wonky loose sticky lousy decent solid medium average \
        love king queen history coffee medium gospel poison genius torture myth joke dunno idk nope nobody nothing lunch pizza coming keine rien nada \
        later sooner tomorrow tonight yesterday daily weekly monthly yearly quarterly annually monday tuesday wednesday thursday friday saturday sunday morning evening afternoon midnight noon weekend \
        numeric numerical alphanumeric alphabetic hexadecimal decimal generic trivial obvious robust adequate inadequate sufficient insufficient appropriate inappropriate legitimate accurate inaccurate intact obscure opaque verbatim moot \
        match work comply reflect meet follow expire begin start stop happen appear look rotate \
        pflicht chefsache quatsch mist unsinn schlecht leicht schwer kompliziert geheim gleich anders morgen heute später gestern montag dienstag mittwoch donnerstag freitag samstag sonntag kaputt futsch \
        facile difficile simple secret nul demain hier lundi mardi mercredi jeudi vendredi samedi dimanche fácil difícil importante secreta mañana ayer lunes martes miércoles jueves viernes sábado domingo \
        public private universal global local remote automatic manual legacy overdue unsafe final initial original official actual usual dumb fishy noisy flimsy crappy lame iffy live naive scary wary guess property german french dutch italian latin json yaml bcrypt scrypt argon ntlm \
        pathetic problematic cryptic chaotic archaic authentic historic erratic unrealistic specific electronic systematic beyond besides nowadays halfway \
        bekannt verloren schwach stark zwingend verschlüsselt gehasht unklar klar temporär privat öffentlich intern extern fest bereit dran nötig fällig überflüssig sinnlos \
        facultatif perdu vide court faible fort temporaire nécessaire confidentiel personnel public ancien ancienne actuel invalide valide connu inconnu inutile unique identique interne externe périmé ridicule \
        única único idéntica idéntico vacía vacío larga largo corta corto débil fuerte temporal necesaria necesario confidencial pública público privada antigua antiguo actual inútil interna externa ridícula vieja \
        früher damals avant antes earlier previously formerly \
        faux fausse vrai vraie juste correcte sûre secrète falsch richtig sicher seguro segura falso falsa correcto correcta incorrecto incorrecta \
        black white red green blue yellow orange purple pink gray grey brown
        """)
    /// "Tom", "tom.h": the first half of a login.
    static func mayBeUser(_ word: String) -> Bool {
        word.count > 1 && !SecretShapes.functionWords.contains(word) && !SecretShapes.stops.subtracting(["user", "username"]).contains(word) && !said.contains(word) && !SecretTalk.ordinary.contains(word) && !endings.contains { word.count > $0.count + 2 && word.hasSuffix($0) }
    }
    /// "Pelican!33", "BlueHeron-42": letters with digits or signs among them, and
    /// none of the many things that are written like that.
    static func isStrong(_ word: String) -> Bool {
        let bytes = Array(word.utf8), letters = bytes.count { $0 >= 128 || (97...122).contains($0) }
        // Chinese, Japanese and Korean have no gaps between words: `SecretScanner`
        // knows where one begins. "%DB_PASSWORD%" stands for one.
        guard bytes.count > 3, letters > 1, letters < bytes.count, !hasNoGaps(bytes), bytes[0] != 37 || bytes.last != 37, !word.hasPrefix("gpio"), !word.contains("/"), !word.contains("\\"), !SecretWords.isAddress(word) else { return false }
        // "typedoc@0.26.x"
        if let at = word.lastIndex(of: "@"), word[at...].dropFirst().allSatisfy({ $0.isNumber || $0 == "." || $0 == "x" }), word[at...].contains(".") { return false }
        // "halden#4417", and no "issue#1234" or "C#12"
        let pieces = word.split { "#!@$*%&^~".contains($0) }
        if pieces.count == 2, pieces[0].count > 3, pieces[1].allSatisfy(\.isNumber) { return !SecretWords.isNumbered(String(pieces[0])) }
        guard bytes.count > 5 else { return letters < 5 && bytes[0] > 57 && word.allSatisfy { $0.isLetter || $0.isNumber } && !SecretWords.isPlain(word) }
        return SecretWords.looksSecret(word)
    }

    static func hasNoGaps(_ bytes: [UInt8]) -> Bool { bytes.contains { (0xE3...0xED).contains($0) } }

    /// "3cd7c0b", the name of a change to a program.
    static func isHash(_ word: String) -> Bool { word.count > 6 && word.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }

    /// What stands beside a label, if it is to be hidden in every other place
    /// too: "sunflower", and no "admin" or `TokenResult`.
    static func isOne(_ value: String) -> Bool {
        let word = value.lowercased()
        if word.allSatisfy(\.isNumber) { return (4...8).contains(word.count) && !["19", "20"].contains(word.prefix(2)) }
        // "Zebra-41x-Lamp"
        let isMixed = value.count > 7 && value.contains(where: \.isUppercase) && value.contains(where: \.isLowercase) && value.contains(where: \.isNumber) && value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        guard word.allSatisfy(\.isLetter) else { return (isMixed || isStrong(word)) && !word.contains { " \"',;()<>[]{}|`=".contains($0) } }
        return value.count > 3 && !value.dropFirst().contains(where: \.isUppercase) && mayBeOne(word) && !everywhere.contains(word)
    }

    /// Asks `isOne` once for each value. Where a table has hundreds of them, the
    /// rest isn't looked at so closely: that takes long.
    struct Judge {
        private var known: [String: Bool] = [:]
        mutating func isOne(_ value: String) -> Bool {
            if let answer = known[value] { return answer }
            let answer = known.count > 400 && value.contains(where: \.isNumber) && value.contains(where: \.isLetter) || SaidWords.isOne(value)
            known[value] = answer
            return answer
        }
    }

    /// Two letters are others at the most.
    static func areNear(_ a: String, _ b: String) -> Bool {
        let a = Array(a), b = Array(b)
        guard a.count > 5, a.count == b.count else { return false }
        return zip(a, b).count { $0 != $1 } < 3
    }
    static func mayBeOne(_ word: String) -> Bool {
        nouns.contains(word) || word.count > 2 && word.allSatisfy(\.isLetter) && isUnsaid(word) && !endings.contains { word.count > $0.count + 2 && word.hasSuffix($0) } && !hasNoGaps(Array(word.utf8))
    }
    /// It is on no list of words that are said of passwords, or all day.
    static func isUnsaid(_ word: String) -> Bool {
        SecretTalk.mayBeOne(word) && !said.contains(word) && !SecretTalk.talk.contains(word) && !SecretTalk.things.contains(word) && !SecretTalk.orders.contains(word)
            && !SecretShapes.stops.contains(word) && !SecretTalk.networks.contains(word) && !SecretWords.speak(of: Array(word.utf8))
    }
    /// Of words that say how something is: "encrypted", "optional", "gesperrt".
    private static let endings = [
        "ed", "able", "ible", "ory", "ary", "ive", "ous", "ful", "less", "ional", "tial", "ical", "ing", "ient", "ant", "ish", "proof", "ment", "tion", "sion", "ity", "ness",
        "ig", "lich", "isch", "bar", "los", "haft", "sam", "iert", "tzt", "ung", "keit", "heit",
        "é", "ée", "és", "ées", "oire", "ique", "elle", "eux", "euse", "ado", "ada", "ados", "adas", "ido", "ida", "idos", "idas", "orio", "oria", "ivo", "iva",
    ]
}
