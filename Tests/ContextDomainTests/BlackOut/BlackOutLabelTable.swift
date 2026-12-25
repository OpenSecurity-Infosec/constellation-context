/// Every kind of secret, by the words nine languages have for it. Each word is
/// tried with every kind of colon and with the language's "is".
enum BlackOutLabelTable {
    struct Language: Sendable {
        let name: String
        /// Stands between the word and the secret, and after it.
        let links: [(String, String)]
        /// By kind, in the order of `kinds`.
        let words: [[String]]
    }

    static let password = "Zebra-41x", token = "Qm38vNx02LrTb7", pin = "7392", code = "A7K2-9QX4"

    /// What each kind is tried with. `⟦ ⟧` stands around what must be covered.
    static let kinds: [(name: String, value: String)] = [
        ("password", "⟦\(password)⟧"), ("passphrase", "⟦\(password)⟧"), ("PIN", "⟦\(pin)⟧"), ("token", "⟦\(token)⟧"), ("API key", "⟦\(token)⟧"), ("access key", "⟦\(token)⟧"),
        ("secret", "⟦\(token)⟧"), ("secret key", "⟦\(token)⟧"), ("private key", "⟦\(token)⟧"), ("recovery code", "⟦\(code)⟧"), ("login", "ada / ⟦\(password)⟧"),
    ]

    static let colons = [": ", ":", " : ", "：", " ： ", "　：　", " = ", "=", "＝"]

    static let languages: [Language] = [
        Language(name: "English", links: [(" is ", ".")], words: [
            ["password", "Passcode"], ["passphrase", "Pass phrase"], ["PIN", "PIN code"], ["token", "Access token"], ["API key", "api-key"], ["access key"],
            ["secret", "Client secret"], ["secret key"], ["private key"], ["recovery code", "Backup code"], ["login", "Login credentials", "Credentials"],
        ]),
        Language(name: "Chinese", links: [("是", "。"), ("是 ", ""), ("为", "")], words: [
            ["密码", "密碼", "口令"], ["密码短语", "密碼短語"], ["PIN码", "PIN碼"], ["令牌", "访问令牌", "權杖"], ["API密钥", "API 密鑰", "API key"], ["访问密钥", "存取金鑰"],
            ["秘密", "机密"], ["密钥", "秘密密钥"], ["私钥", "私鑰"], ["恢复码", "恢复代码", "備用碼"], ["登录", "登录信息", "凭据"],
        ]),
        Language(name: "Japanese", links: [("は", "です。"), ("は ", " です")], words: [
            ["パスワード"], ["パスフレーズ"], ["暗証番号", "PINコード", "PIN"], ["トークン", "アクセストークン"], ["APIキー", "API キー"], ["アクセスキー"],
            ["シークレット", "秘密"], ["シークレットキー", "秘密の鍵"], ["秘密鍵", "プライベートキー"], ["リカバリーコード", "復旧コード", "回復コード"], ["ログイン", "ログイン情報", "認証情報"],
        ]),
        Language(name: "Korean", links: [("는 ", "입니다"), ("은 ", "")], words: [
            ["비밀번호", "암호"], ["암호문구", "패스프레이즈"], ["핀번호", "PIN 번호"], ["토큰", "액세스 토큰"], ["API 키", "API키"], ["액세스 키", "접근키"],
            ["비밀", "시크릿"], ["비밀키", "시크릿 키"], ["개인키", "개인 키"], ["복구 코드", "백업 코드"], ["로그인", "로그인 정보"],
        ]),
        Language(name: "Portuguese", links: [(" é ", ".")], words: [
            ["senha", "Palavra-passe"], ["frase secreta", "Frase-senha"], ["PIN", "código PIN"], ["token"], ["chave de API", "Chave API"], ["chave de acesso"],
            ["segredo"], ["chave secreta"], ["chave privada"], ["código de recuperação"], ["login", "credenciais", "Dados de acesso"],
        ]),
        Language(name: "Spanish", links: [(" es ", ".")], words: [
            ["contraseña", "CONTRASEÑA", "clave"], ["frase de contraseña", "Frase secreta"], ["PIN", "código PIN"], ["token"], ["clave de API", "Clave API"], ["clave de acceso"],
            ["secreto"], ["clave secreta"], ["clave privada"], ["código de recuperación"], ["inicio de sesión", "credenciales", "Datos de acceso"],
        ]),
        Language(name: "French", links: [(" est ", ".")], words: [
            ["mot de passe"], ["phrase secrète", "Phrase de passe"], ["code PIN", "PIN"], ["jeton", "Jeton d'accès"], ["clé API", "Clé d’API"], ["clé d'accès"],
            ["secret"], ["clé secrète"], ["clé privée"], ["code de récupération"], ["connexion", "identifiants"],
        ]),
        Language(name: "German", links: [(" ist ", "."), (" lautet ", "")], words: [
            ["Passwort", "Kennwort"], ["Passphrase"], ["PIN", "PIN-Code"], ["Token", "Zugriffstoken"], ["API-Schlüssel"], ["Zugriffsschlüssel", "Zugangsschlüssel"],
            ["Geheimnis"], ["geheimer Schlüssel", "Geheimschlüssel"], ["privater Schlüssel"], ["Wiederherstellungscode"], ["Login", "Zugangsdaten", "Anmeldedaten"],
        ]),
        Language(name: "Italian", links: [(" è ", ".")], words: [
            ["password", "Parola d'ordine"], ["frase segreta", "passphrase"], ["PIN", "codice PIN"], ["token", "gettone"], ["chiave API"], ["chiave di accesso", "chiave d'accesso"],
            ["segreto"], ["chiave segreta"], ["chiave privata"], ["codice di recupero"], ["accesso", "credenziali", "Dati di accesso"],
        ]),
    ]

    static func examples(_ language: Language) -> [String] {
        zip(kinds, language.words).flatMap { kind, words in
            words.flatMap { word in
                colons.map { word + $0 + kind.value } + language.links.map { word + $0.0 + kind.value + $0.1 }
            }
        }
    }

    static let others: [String] = [
        "令牌: ⟦\(token)⟧", "トークン: ⟦\(token)⟧", "秘密の鍵は ⟦\(token)⟧", "토큰: ⟦\(token)⟧", "비밀키는 ⟦\(token)⟧", "secreto es ⟦\(token)⟧", "segreto è ⟦\(token)⟧", "jeton : ⟦\(token)⟧",
        "login credentials: ⟦\(password)⟧", "PIN ⟦739-2⟧", "PIN: ⟦A7K-291⟧", "PIN ⟦A7K-291⟧", "The PIN is ⟦A7K-291⟧.", "PIN: ⟦739-2⟧", "http -a admin: ⟦\(password)⟧ example.com",
    ]

    /// "PIN" and "code" in their ordinary senses, and the new words in theirs.
    static let ordinary: [String] = [
        "She keeps her sewing pins in a tin.", "Use 12 pins to hold the hem.", "Pin 3 cm from the edge.", "Pin: 45 mm, steel, glass head", "Pins 10-12 go along the seam.", "Pack of pins: 250 pieces", "Drop a pin at 52.5200, 13.4050.", "The map pin is near house 1204.", "Map pin: Alexanderplatz 7", "Pin 7 marks the ferry pier.",
        "The pin is red-tipped.", "The pin is GPIO17 on this board.", "PIN 10-12 are ground.", "PIN 5 carries 3.3V.", "Pin 1204 is missing from the board", "PIN GPIO17 drives the LED", "Rolling pin: 45cm beech", "Bowling: 10 pins, 2 balls", "Pin code to the top of the channel.", "Pinned 2024-11-03 by Ada",
        "My postcode is SW1A 1AA.", "Postcode: EC1A 1BB", "Post code: 10115 Berlin", "ZIP code 94103-1234", "Zip code is 94103.", "The dialling code is 0049.", "Area code: 0301", "Country code: DE", "Error code 0x80070057", "Error code: E1204-7", "The error code is 50012.", "Exit code is 137.", "Status code: 404", "HTTP code 503", "Return code = 1204",
        "Code review on Monday at 10:30", "Code review: 14 files, 1204 lines", "The code is 1204 lines long.", "Code is MIT-licensed since 2019", "Code freeze: 2026-12-18", "Source code: github.com/ada/x2", "Bar code: 4006381333931", "QR code is 300x300", "Color code: #A7K291", "Colour code #ff8800", "Dress code: black tie", "Morse code: ... --- ...", "Code 39 is a bar code.", "Building code 2024-B applies.", "Product code: A7K-291", "Promo code: SAVE20NOW", "Discount code is SAVE20NOW", "Code name: Zebra-41x", "Unicode code point U+1F600", "Zip the code2024 folder", "Le code est relu par Ada.", "Der Code ist 1204 Zeilen lang.", "El código es de 1204 líneas.", "Il codice è MIT2.", "コードは1204行です",
        "秘密: 3つあります", "ログイン: 24時間可能", "登录: 请先注册", "登录后是2024年的数据", "秘密は誰にも言わない", "비밀은 지켜 주세요", "El secreto es la masa de 24 horas", "Il segreto è cuocere 45 minuti", "Le jeton est rouge", "Jeton : un pour 2 tours", "Connexion : 250 Mbit/s", "Connexion : fibre, 2 prises", "Accesso: ingresso dal cortile", "Accesso: gradino 12-14", "Login: ada2024", "トークンは1語ではありません", "令牌环网络 802.5", "토큰은 3개입니다", "Geheimnis: 3 Eier und Butter", "Secreto: 3 huevos", "Clave de sol", "La chiave privata è nel cassetto", "Credentials: see page 12", "Zugangsdaten: siehe Seite 12",
    ]
}
