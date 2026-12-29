@testable import ContextDomain
import Testing

/// Texts that go to an AI together: what is hidden in one is hidden in all.
@Suite struct BlackOutTogetherTests {
    private func looks(_ word: String) -> Bool { SecretWords.find(in: "say \(word) now").isEmpty == false }

    @Test(arguments: [
        "Tr0ub4dor&3x", "hunter22", "Larkspur-77", "sw0rdfish", "Hunter!Two", "P@ssword", "x7-Kq2-vv9", "correct9horse", "4417-Halden", "Sommer2027", "aB3/xY9q", "Tr0ub4.dor", "larkspur#4417", "9f86d081884c", "Zürich2027",
        "#Tr0ub4dor", "Tr0ub4dor$", "77halden", "Halden_4417", "7up!Halden",
    ])
    func wordsThatLookLikeOne(word: String) {
        #expect(looks(word))
        for text in ["\(word)", "It's \(word).", "“\(word)”, with a zero", "**\(word)**", "`\(word)`", "(\(word))", "是\(word)。", "\(word)!"] {
            let hidden = BlackOut.coverTogether("the password?\n" + text).page
            #expect(!hidden.contains(word) && hidden.hasPrefix("the password?\n") && hidden.contains(BlackOut.mark), "\(hidden)")
        }
    }

    /// Everything here is written with digits or signs in it all day long.
    @Test(arguments: [
        "2027-01-11", "11.01.2027", "Jan-2027", "11-Jan-2027", "2027-01-11T10:00Z", "10:30am", "14:05:11", "8:30ish", "22nd", "$20,000", "US$400", "400€", "20%-30%", "$400/day", "1.5m/year", "10.0.0.5", "10.0.0.0/24", "100MB/s", "1920x1080",
        "https://halden.example/a1b2c3", "www.halden.example", "ada.lee2@halden.example", "halden.com", "srv1.halden.example:8443", "v2.3.1", "1.2.3-beta4", "macOS15", "iOS18.2", "Swift6", "SHA-256", "Python3.12", "plan2027.pdf", "Q3-plan.md", "Docs/ADR/0004-boards.md", "~/Notes/a1b2",
        "LARK-1234", "CVE-2027-1234", "ADR-0001", "24-hour", "3-year-old", "covid-19", "phase-2", "follow-up", "and/or", "don't", "Tom’s", "state-of-the-art", "e.g.", "Q3/2027", "Q3-2027", "issue#1234", "AT&T", "Tom+Ada", "#private", "#q3-launch", "$HOME", "@tomlee", "50/50", "C++", "Tom/Ada", "[[Larkspur plan|the plan]]", "[plan](plan-a.md)", "**bold**and", "wait…what", "Tom→Ada", "+49-30-1234567", "Büro-Umzug", "15-Zoll",
    ])
    func wordsThatAreNone(word: String) { #expect(!looks(word), "\(word)") }

    @Test(arguments: [
        "What's the wifi password?", "And the pass word?", "the passcode", "PIN?", "Do you have the key?", "an API-key", "which token", "Wie ist das Passwort?", "das Kennwort", "der Schlüssel", "la contraseña", "mot de passe", "la clave", "密码是什么？", "パスワードは？", "비밀번호", "the door code", "login?", "credentials",
    ])
    func whoSpeaksOfOne(line: String) {
        #expect(SecretWords.speak(of: Array(line.utf8)))
        #expect(BlackOut.coverTogether("\(line)\nlater\nlater\nlater\nlater\nLarkspur-77 it was").page.hasSuffix("\(BlackOut.mark) it was"))
    }

    @Test(arguments: ["Who owns the jump box?", "a spin on the map in Halden", "the compass word", "keyboard and monkeys", "We tokenised it, he shopped in", "Nothing before eight."])
    func whoDoesNot(line: String) {
        #expect(!SecretWords.speak(of: Array(line.utf8)))
        #expect(BlackOut.coverTogether("\(line)\nLarkspur-77 it was").page == "\(line)\nLarkspur-77 it was")
    }

    /// The same again, in another place and in other ways to write it.
    @Test(arguments: ["Tr0ub4dor&3x", "TR0UB4DOR&3X", "tr0ub4dor & 3x", "Tr0ub4dor-3x", "xTr0ub4dor&3xy"])
    func oneIsHiddenEverywhere(again: String) {
        let (page, others) = BlackOut.coverTogether("password: Tr0ub4dor&3x\nThen \(again) it was.", [["we took \(again)", "and nothing else"], ["Halden"]])
        #expect(page == "password: [blacked out]\nThen [blacked out] it was.")
        #expect(others == [["we took [blacked out]", "and nothing else"], ["Halden"]])
    }

    /// A number or a plain word is only hidden where it stands by itself.
    @Test func plainOnesStayInsideOfOthers() {
        let page = BlackOut.coverTogether("[00:44:17] Tom: 44 17, or 4-4-1-7. Not 14417 of them, 44.17 or 2027-44-17.\npassword: swordfish\nA Swordfish, two swordfishes.", hiding: ["4417"]).page
        #expect(page == "[00:44:17] Tom: [blacked out], or [blacked out]. Not 14417 of them, 44.17 or 2027-44-17.\npassword: [blacked out]\nA [blacked out], two swordfishes.")
    }

    /// Four to eight digits that end what somebody says.
    @Test func aCodeInDigits() {
        func hides(_ line: String) -> Bool { BlackOut.coverTogether("What is the PIN?\none second\nsure\nlet me look\n\(line)").page.contains(BlackOut.mark) }
        for line in ["It's 4417.", "4417", "441 or 440198!", "“4417”"] { #expect(hides(line), "\(line)") }
        for line in ["4417 people came", "in 2027.", "Room 4418.", "port 8443, please", "12345\n00:00:05.000 --> 00:00:08.000", "it costs $4000.", "ticket #4418", "44.170"] { #expect(!hides(line), "\(line)") }
    }

    /// In a sentence too, when it counts nothing.
    @Test func aCodeInTheMiddleOfASentence() {
        func hides(_ line: String) -> Bool { BlackOut.coverTogether("What is the PIN?\none second\nsure\nlet me look\n\(line)").page.contains(BlackOut.mark) }
        for line in ["Use 4417 for the card.", "then 482913 and the hash key", "enter 4417 before you open", "Le 4417 puis la cloche."] { #expect(hides(line), "\(line)") }
        for line in ["4500 seats today", "4000 per month", "from 3400 to 5000 people", "4000 a day", "in 2027 for the first time"] { #expect(!hides(line), "\(line)") }
    }

    @Test func aShortOneOfLettersAndDigits() {
        for word in ["ab12x", "k9m2"] {
            #expect(BlackOut.coverTogether("the password?\nlater\n\(word) for guests").page.hasSuffix("\(BlackOut.mark) for guests"))
            #expect(BlackOut.coverTogether("the key?\nlater\n\(word) for guests").page.hasSuffix("\(word) for guests"))
        }
        for word in ["Q3", "10pm", "250ms", "v2.1", "week3", "iOS18"] { #expect(!BlackOut.coverTogether("the password?\n\(word) for guests").page.contains(BlackOut.mark), "\(word)") }
    }

    /// Much is called a key or a code. Then a budget or a rent stays.
    @Test(arguments: ["You are a key account for us.", "You get the keys on March 1st.", "I finished the code review.", "The post code is wrong.", "Did you change the code, Tom?", "Ask on the wifi", "Can you pin it to the top?"])
    func aBareKeyOrCodeHidesNoPlainNumber(line: String) {
        let page = line + "\nlater\nThe budget is 85000.\nThe rent is 1450 and the deposit is 4350.\nin Q3, Larkspur!77 or 4417 for all"
        #expect(BlackOut.coverTogether(page).page == page.replacingOccurrences(of: "Larkspur!77", with: BlackOut.mark))
    }

    @Test(arguments: ["What's the code?", "What is the door code?", "The code is 4417."]) func aCodeSomebodyAsksForIsANumber(line: String) {
        #expect(BlackOut.coverTogether("\(line)\nlater\nit's 7391.").page.hasSuffix("it's \(BlackOut.mark)."))
    }

    /// Whatever is spoken of.
    @Test func lettersDigitsAndASignAreAlwaysOne() {
        #expect(BlackOut.coverTogether("Portal\ntom, then Zebra!94kk.").page == "Portal\ntom, then \(BlackOut.mark).")
        for word in ["halden@larkspur27.example", "issue#1234", "Larkspur-77", "Wait!What", "$20,000", "C#12", "Sommer2027"] { #expect(BlackOut.coverTogether("Portal\n\(word)").page == "Portal\n\(word)") }
    }

    // MARK: - Who speaks of one

    @Test(arguments: [
        "What's the wifi password?", "Is that the PIN?", "And the pin?", "my SIM PIN", "the code for the gate", "the gate code", "What's the code for the safe?", "What's the combination for the lock in the cellar?", "the lock's combination", "a six digit code",
        "a 6-digit code", "I've just sent you a code", "The code is 4417.", "alarm: code 4417 is it", "What's the code?", "What was the code again?", "you type 4417 on the pad", "then enter 7 3 9 1", "press 7-3-9-1", "Dial in, then 482913 and the hash key", "there's a keypad at the side",
        "your memorable word", "the security code on the back", "the backup codes", "What's the API key?", "an access token", "the seed phrase", "recovery phrase", "Türcode", "Wie war nochmal der Code?", "der Code für die Haustür", "das WLAN-Passwort", "der WLAN-Schlüssel",
        "c’est quoi le code ?", "le digicode", "le mot de passe", "le code de la porte", "la contraseña", "la clave del wifi", "el código de la puerta", "パスワードは？", "暗証番号は？", "MY_API_KEY", "Give me the login, please.", "The login is tom and sunflower", "send me the credentials", "the key account password",
    ])
    func thisSpeaksOfASecret(line: String) { #expect(BlackOut.speaksOfSecret(line)) }

    @Test(arguments: [
        "a key account for us", "I finished the code review for PR 4412", "The post code is 8004.", "the key point", "You get the keys on March 1st", "our key metric went from 1200 to 3400", "the token", "I need the key", "the source code for the door app", "pin it to the board",
        "who pins the versions", "Can you pin the message to the top?", "Did you push the code?", "What's wrong with the code?", "the error code is 5021", "the login page is slow", "What happens on the login screen?", "press 1 for sales", "enter 5000 rows", "we enter 2027 with a plan",
        "thread-safe code", "Die Postleitzahl ist 8004", "el punto clave es otro", "palabra clave", "a combination of safe defaults", "The code is in git", "one time we went there", "the budget is 85000", "keyboard and monkeys", "the booking code comes by mail", "",
    ])
    func thisDoesNot(line: String) { #expect(!BlackOut.speaksOfSecret(line)) }

    /// A code and what it opens, in any order, and other words for a password.
    @Test(arguments: [
        "The gate has a code.", "What code do I need for the gate?", "What code opens the door?", "Which code opens the garage?", "The door has a keycode.", "The door has got a code on it.",
        "There's a code, 4417, and you have thirty seconds.", "The alarm has a code.", "The safe has a new code.", "Every locker has its own code.", "To open the door you need the code.",
        "The door needs a code.", "Do I need a code for the door?", "What's the gate's code?", "The garage door opener code is 4417", "You need the code to open the front door.",
        "You need the code to open it.", "the front door code", "Welchen Code brauche ich für die Tür?", "Die Tür hat einen Code.", "Die Haustür geht mit einem Code auf.", "Der Code zum Reinkommen",
        "Der Tresor hat einen Code.", "Pour la porte il faut un code.", "La porte a un code.", "Le portail s'ouvre avec un code.", "Le code c'est 4417 pour la porte.", "Le code, c'est 4417.",
        "Le mdp du wifi ?", "mdp", "el código del portal", "¿Qué código tiene la puerta?", "La puerta tiene un código.", "La alarma tiene un código.", "User is tom, pass is sunflower.",
        "What's the pass for the wifi?", "what's the wifi pass", "Pw?", "PW ist Sonnenblume", "Passwörter", "Pass-Wort", "Geheimzahl", "Wie ist die Pin?", "Die TAN ist 482913", "login info",
        "sign-in details", "user name and password", "las credenciales", "el pin de la tarjeta", "le code secret de la carte", "le code de la carte bleue", "le code de ma carte",
        "the code for my card", "the code on my card", "What's the code for the card?", "the code for the bank app", "the code for my phone", "What's your phone code?", "unlock code",
        "voicemail code", "the code for the laptop", "the code to the elevator",
    ])
    func soDoesThis(line: String) { #expect(BlackOut.speaksOfSecret(line)) }

    @Test(arguments: [
        "We typed up the numbers, May was 4500.", "The input was 6000 and we shipped nearly all.", "The press asked for 3500 copies too.", "The press run is 4500.", "We press on, May was 4500.",
        "The tape says 4500.", "What type of roof? 4500 for tiles.", "Type A costs 4500.", "The other type is 5200 and it's better.", "Any input? 8500 is the budget.",
        "Enter the market with 5000 to start.", "La marca vendió 4500 en mayo.", "La marca pide 4500 folletos.", "Con la marca son 3200 en total.", "La marca llegó a 5200.",
        "La marque a fait 4500 en mai.", "La marque demande 4500 pour ça.", "On compose avec 4500.", "Quelle marque ? 4500 pour Bosch.", "Wähle den für 4500.", "Gib mir 4500 bis Freitag.",
        "Gib uns 4500 und wir fangen an.", "Give me 4500 by Friday.", "Wir geben 4500 aus.", "Die Presse wollte 3500.", "Our login numbers went from 4500 to 5200", "The lock costs 4500.",
        "We need a new password policy.", "Passwords expire every ninety days.", "The combination for the safe option is cheaper", "The Pin costs two euros", "the enamel pins cost 450",
        "PIN machine is broken", "He was on pins and needles", "Any credentials from the new hire?", "Her credentials are excellent, ten years at Holm.", "What's the code of conduct?",
        "The building code for the office changed.", "The building code asks for two doors.", "We follow the building code.", "fire code", "The code for the entry form is in PR 4412.",
        "the area code for the office is 030", "We got a discount code sent.", "You get a code for ten percent off sent by mail.", "Le code du travail dit 35 heures.",
        "Le code de la porte est à revoir dans le script.", "the QR code at the door", "The code at the entrance is a QR code.", "una clave de lectura", "La clave es el precio.",
        "La clave está en el papel.", "Esa es la clave del éxito.", "Es una clave importante.", "Mi clave para vender es escuchar.", "The recovery code path is slow",
        "The project's codename is Heron.", "Tresor kostet 4500", "Die Kombination für das Büro ist Eiche und Weiß.",
    ])
    func andNeitherDoesThis(line: String) { #expect(!BlackOut.speaksOfSecret(line)) }

    /// An answer that may be one says what was asked for.
    @Test func aBareWordAndItsAnswer() {
        func speak(_ turns: String...) -> [Bool] { BlackOut.speaksOfSecret(turns).speak }
        #expect(speak("Did they send the code?", "Yes, 4417.") == [true, false] && speak("Did they send the code?", "Yes, on Monday.") == [false, false])
        #expect(speak("The gate is closed.", "What code?") == [false, true] && speak("The parser is slow.", "What code?") == [false, false])
        #expect(speak("I forgot my login.", "It's tom and sunflower.") == [true, false] && speak("I forgot my login.", "Who can help?", "Priya.") == [false, false, false])
        #expect(BlackOut.speaksOfSecret(["What's the secret?", "Butter."]).values == ["butter"])
        // Money, years, counts and phones aren't one, and neither is what comes much later.
        for answer in ["1450 euros.", "In 2027.", "4500 people came.", "555 0134.", "Room 4418."] { #expect(speak("Did they send the code?", answer) == [false, false], "\(answer)") }
        #expect(speak("Did they send the code?", "No.", "Fine.", "Next point.", "The hall.", "4417.") == Array(repeating: false, count: 6))
    }

    /// Where nobody asks for a password and nobody says one, it is only talk, and
    /// nothing of that is hidden.
    @Test(arguments: ["I forgot my password.", "The password policy changes in May.", "J'ai oublié mon mot de passe.", "He olvidado la contraseña.", "Die Passwortrichtlinie ist neu.", "Someone pasted a password into the chat."])
    func withoutAValueItIsOnlyTalk(line: String) {
        let talk = BlackOut.speaksOfSecret([line, "Again?", "Check spam.", "It is changing in May.", "Encore, otra vez, schon wieder."])
        #expect(!talk.speak.contains(true) && talk.values.isEmpty, "\(talk.values)")
        let said = BlackOut.speaksOfSecret([line, "Again?", "It's foxglove now."])
        #expect(said.speak[0] && said.values == ["foxglove"], "\(said.values)")
    }

    @Test func aTokenSomebodyWantsOrHasIsNamedByItsNumber() {
        func values(_ turns: String...) -> [String] { BlackOut.speaksOfSecret(turns).values }
        for line in ["Read me the token.", "Here's the token.", "I need the secret.", "The token refreshed."] { #expect(values(line, "Sure, 482913.") == ["482913"], "\(line)") }
        #expect(values("The token refresh is slow.", "We have 3400 on the list.").isEmpty)
    }

    /// Somebody who never comes to a full stop: what stands beside each other is
    /// read all the same, wherever it is cut.
    @Test(arguments: [0, 150, 176, 188, 199, 200, 377]) func aSentenceWithoutAnEnd(before: Int) {
        let talk = Array(repeating: "and", count: before).joined(separator: " "), more = Array(repeating: "so", count: 300).joined(separator: " ")
        #expect(BlackOut.speaksOfSecret(["\(talk) the password is foxglove \(more)", "Right."]).values.contains("foxglove"))
        #expect(BlackOut.speaksOfSecret(["\(talk) the gate code is 4417 \(more)", "Right."]).values.contains("4417"))
    }

    /// Nobody can tell what code it is: then only the number beside it is hidden.
    @Test func aBareCodeHidesTheNumberBesideIt() {
        let page = "Did you change the code, Tom?\nTo 4417, yes.\nThe rent is 1450.\n\nFine.\nlater\nlater\nTake 5528 then."
        #expect(BlackOut.coverTogether(page).page == page.replacingOccurrences(of: "4417", with: BlackOut.mark))
        // It is hidden wherever else it is said, and what somebody counts isn't.
        #expect(BlackOut.coverTogether(page, [["We tried 4417 before"]]).others == [["We tried \(BlackOut.mark) before"]])
        let counted = "The code is done.\nHow many lines?\n4400.\nThe token and the secret are late.\nLa clave es el precio.\n5200 in all."
        #expect(BlackOut.coverTogether(counted).page == counted)
    }

    /// Another note that speaks of one is only about itself.
    @Test func eachNoteSpeaksForItself() {
        let others = [["The password?", "later", "it was Larkspur-77"], ["Halden-88 is a street"]]
        #expect(BlackOut.coverTogether("ask Tom, Halden-99", others) == ("ask Tom, Halden-99", [["The password?", "later", "it was [blacked out]"], others[1]]))
        #expect(BlackOut.coverTogether("the password?", others).others[1] == ["[blacked out] is a street"])
    }

    /// Whatever stands around it and in whatever script, no letter is cut in two
    /// and it is gone from all of it.
    @Test(arguments: [3, 41, 5_005, 60_606]) func amongWordsOfEveryKind(seed: UInt64) {
        var state = seed
        func dice(_ sides: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(sides))
        }
        let some = ["ask Tom", "日本", "é", "Zürich", "🙂", "👨‍👩‍👧", "…", "“", "”", "**", "`", "(", ")", "\n", "\r\n", " ", " ", " ", ".", ",", "–", "→", "\u{A0}", "e\u{301}", "8pm", "[[a|b]]", "٨", "密码", "-", "a", "1"]
        let secrets = ["Tr0ub4dor&3x", "Zürich4417x", "sw0rdfish!9", "Larkspur-77"]
        for _ in 0..<400 {
            let secret = secrets[dice(4)]
            func words(_ count: Int) -> String { (0..<count).map { _ in dice(9) == 0 ? " \(secret) " : some[dice(some.count)] }.joined() }
            let page = "the password?\n" + words(20), others = [[words(6), words(6)], [words(8)]]
            let out = BlackOut.coverTogether(page, others)
            for (was, now) in zip([page] + others.joined(), [out.page] + out.others.joined()) {
                #expect(!now.contains(secret) && !now.contains("\u{FFFD}"), "seed \(seed): \(was) → \(now)")
            }
        }
    }

    /// A key that goes over two pieces has a mark in each of them.
    @Test func aSecretOverTwoPieces() {
        let key = ["-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0BAQEFAASC", "BKcwggSjAgEAAoIBAQC7VJTUt9Us8cKj\n-----END PRIVATE KEY-----", "the end"]
        #expect(BlackOut.coverTogether("", [key]).others == [["[blacked out]", "[blacked out]", "the end"]])
        #expect(BlackOut.coverTogether("", []).page.isEmpty)
    }
}
