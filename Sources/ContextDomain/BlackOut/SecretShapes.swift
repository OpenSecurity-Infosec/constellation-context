/// What passwords, keys and tokens look like. Lists only; the reading is in
/// `SecretScanner`. A new kind of token is one line in `tokens`.
enum SecretShapes {
    // MARK: - Tokens that show what they are

    enum Body {
        /// Letters and digits, with these other bytes.
        case word(also: String)
        /// Capitals and digits.
        case capitals
    }

    struct Token {
        let prefix: [UInt8]
        let body: Body
        /// Shorter than this is a mention of the prefix and not a token.
        let least: Int
        /// The length every one of them has, if they all do. A token that
        /// stops short at the end of a line goes on in the next.
        let full: Int?
        /// The prefix is rare enough to count in the middle of a word.
        let anywhere: Bool
        /// The prefix also begins ordinary names, so the rest must be mixed.
        let mustMix: Bool
    }

    private static func token(_ prefix: String, _ least: Int, full: Int? = nil, also: String = "", anywhere: Bool = false, mustMix: Bool = false) -> Token {
        Token(prefix: Array(prefix.utf8), body: .word(also: also), least: least, full: full, anywhere: anywhere, mustMix: mustMix)
    }

    static let tokens: [Token] = [
        // AWS. The secret half has no prefix; see `SecretScanner.pair`.
        Token(prefix: Array("AKIA".utf8), body: .capitals, least: 12, full: 16, anywhere: false, mustMix: false),
        Token(prefix: Array("ASIA".utf8), body: .capitals, least: 12, full: 16, anywhere: false, mustMix: false),
        Token(prefix: Array("ABIA".utf8), body: .capitals, least: 12, full: 16, anywhere: false, mustMix: false),
        // GitHub and GitLab
        token("ghp_", 16, full: 36, anywhere: true), token("gho_", 16, full: 36, anywhere: true),
        token("ghu_", 16, full: 36, anywhere: true), token("ghr_", 16, full: 36, anywhere: true),
        token("ghs_", 16, full: 36, also: "._-", anywhere: true),
        token("github_pat_", 16, full: 82, also: "_", anywhere: true),
        token("glpat-", 12, full: 20, also: "_-.", anywhere: true), token("gldt-", 12, also: "_-."), token("glrt-", 12, also: "_-."),
        token("glcbt-", 12, also: "_-."), token("glptt-", 12, also: "_-."), token("glft-", 12, also: "_-."),
        token("glsoat-", 12, also: "_-."), token("glimt-", 12, also: "_-."), token("glagent-", 12, also: "_-."), token("gloas-", 12, also: "_-."),
        // Slack
        token("xoxb-", 10, also: "-", anywhere: true), token("xoxp-", 10, also: "-", anywhere: true),
        token("xoxa-", 10, also: "-", anywhere: true), token("xoxr-", 10, also: "-", anywhere: true),
        token("xoxs-", 10, also: "-", anywhere: true), token("xoxc-", 10, also: "-", anywhere: true),
        token("xoxd-", 10, also: "-%/+=", anywhere: true), token("xoxe-", 10, also: "-", anywhere: true),
        token("xoxe.xox", 10, also: "-", anywhere: true), token("xapp-", 10, also: "-", anywhere: true),
        token("hooks.slack.com/services/", 20, also: "/", anywhere: true),
        token("hooks.slack.com/workflows/", 20, also: "/", anywhere: true),
        token("discord.com/api/webhooks/", 30, also: "/_-", anywhere: true),
        token("discordapp.com/api/webhooks/", 30, also: "/_-", anywhere: true),
        // Stripe. `pk_` is meant to be public.
        token("sk_live_", 10, also: "_", anywhere: true), token("sk_test_", 10, also: "_", anywhere: true),
        token("rk_live_", 10, also: "_", anywhere: true), token("rk_test_", 10, also: "_", anywhere: true),
        token("whsec_", 16, also: "+/=", anywhere: true),
        // Google
        token("AIza", 24, full: 35, also: "_-"), token("GOCSPX-", 16, full: 28, also: "_-", anywhere: true),
        token("ya29.", 16, also: "._-"), token("1//0", 24, also: "_-"),
        // AI providers
        token("sk-ant-", 10, also: "_-", anywhere: true), token("sk-proj-", 10, also: "_-", anywhere: true),
        token("sk-svcacct-", 10, also: "_-", anywhere: true), token("sk-admin-", 10, also: "_-", anywhere: true),
        token("sk-or-v1-", 16, also: "_-", anywhere: true), token("sk-", 20, also: "_-", mustMix: true),
        token("hf_", 20, full: 34, mustMix: true), token("gsk_", 20, full: 52, mustMix: true), token("xai-", 20, full: 80, mustMix: true),
        token("pplx-", 20, mustMix: true), token("r8_", 20, full: 37, mustMix: true),
        // Packages and hosting
        token("npm_", 20, full: 36, mustMix: true), token("pypi-AgE", 16, also: "_-", anywhere: true),
        token("rubygems_", 24, full: 48, mustMix: true), token("dckr_pat_", 16, also: "_-", anywhere: true), token("dckr_oat_", 16, also: "_-", anywhere: true),
        token("dop_v1_", 20, full: 64, anywhere: true), token("doo_v1_", 20, full: 64, anywhere: true), token("dor_v1_", 20, full: 64, anywhere: true),
        token("HRKU-", 20, also: "_-", mustMix: true), token("nfp_", 24, mustMix: true), token("vcp_", 20, mustMix: true),
        token("FlyV1 fm2_", 20, also: "+/=,_", anywhere: true), token("fm2_", 24, also: "+/=", mustMix: true),
        token("tskey-", 12, also: "_-", anywhere: true), token("pscale_tkn_", 16, also: "_-.", anywhere: true), token("pscale_pw_", 16, also: "_-.", anywhere: true),
        token("dapi", 32, full: 32, mustMix: true), token("dp.pt.", 20, anywhere: true), token("dp.st.", 20, also: "._-", anywhere: true),
        token("hvs.", 20, also: "_-", mustMix: true), token("hvb.", 20, also: "_-", mustMix: true),
        token("sbp_", 24, mustMix: true), token("sb_secret_", 16, also: "_-", anywhere: true),
        // Other services
        token("SG.", 40, also: "._-", mustMix: true), token("shpat_", 16, full: 32, anywhere: true), token("shpca_", 16, full: 32, anywhere: true),
        token("shppa_", 16, full: 32, anywhere: true), token("shpss_", 16, full: 32, anywhere: true),
        token("sq0atp-", 16, also: "_-", anywhere: true), token("sq0csp-", 16, also: "_-", anywhere: true),
        token("PMAK-", 24, also: "-", anywhere: true), token("lin_api_", 16, anywhere: true), token("ntn_", 24, mustMix: true),
        token("secret_", 32, full: 43, mustMix: true), token("figd_", 20, also: "_-", mustMix: true),
        token("ATATT3x", 20, also: "_-=", anywhere: true), token("ATCTT3x", 20, also: "_-=", anywhere: true), token("ATBB", 24, mustMix: true),
        token("glsa_", 20, also: "_", anywhere: true), token("glc_", 24, also: "+/=", mustMix: true), token("eyJrIjoi", 16, also: "+/="),
        token("NRAK-", 20, anywhere: true), token("sntrys_", 20, also: "_+/=", anywhere: true), token("sntryu_", 20, anywhere: true),
        token("AGE-SECRET-KEY-1", 20, full: 58, anywhere: true), token("ops_eyJ", 20, also: "_-", anywhere: true),
        token("CFPAT-", 20, also: "_-", anywhere: true), token("EAACEdEose0cBA", 10, anywhere: true),
        token("SK", 32, full: 32, mustMix: true), token("key-", 32, full: 32, mustMix: true),
    ]

    /// By first byte, longest prefix first, so `sk-ant-` comes before `sk-`.
    static let tokensByFirst: [[Token]] = {
        var table = [[Token]](repeating: [], count: 256)
        for token in tokens.sorted(by: { $0.prefix.count > $1.prefix.count }) { table[Int(token.prefix[0])].append(token) }
        return table
    }()

    /// By the first two bytes. Two may share a place, which only costs a look.
    private static let tokenStarts: [Bool] = {
        var table = [Bool](repeating: false, count: 1 << 14)
        for token in tokens { table[Int(token.prefix[0]) << 7 | Int(token.prefix[1])] = true }
        return table
    }()

    static func beginsToken(_ first: UInt8, _ second: UInt8) -> Bool {
        first < 128 && second < 128 && tokenStarts[Int(first) << 7 | Int(second)]
    }

    // MARK: - Labels

    enum Kind {
        /// Takes nearly any value.
        case password
        case phrase
        case key
        /// `token` and `secret` are also ordinary words.
        case token
        /// `pass` and `auth` even more so.
        case loose
        case pin
        /// A name and a password, or the password alone.
        case login
        /// `login: ada` is a name, so only a pair will do.
        case account
        case cookie
        case authorization
    }

    struct Term {
        let word: [UInt8]
        let kind: Kind
        /// Must begin a word: `pin` but not `spin`.
        let isWhole: Bool
    }

    private static let labels: [(Kind, isWhole: Bool, String)] = [
        (.password, false, """
            password passwords passwd passcode passcodes passwort passwörter passwoerter kennwort kennwörter losungswort requirepass masterauth \
            motdepasse motsdepasse contraseña contraseñas contrasena wachtwoord hasło lösenord adgangskode salasana \
            пароль Пароль ПАРОЛЬ пароли 密码 密碼 口令 パスワード 비밀번호 비번 암호 palavrapasse paroladordine
            """),
        (.password, true, "pwd pw psw pword senha parola"),
        (.phrase, false, """
            passphrase seedphrase recoveryphrase secretphrase mnemonicphrase seedwords recoverywords mnemonic \
            密码短语 密碼短語 助记词 助記詞 パスフレーズ 암호문구 패스프레이즈 frasesecreta frasesegreta frasesenha phrasesecrète phrasedepasse
            """),
        (.key, false, """
            apikey apikeys apitoken secretkey secretkeys secretaccesskey accesskey accesstoken refreshtoken authtoken bearertoken \
            sessiontoken idtoken personalaccesstoken privatekey clientsecret appsecret consumersecret sharedsecret signingkey signingsecret \
            encryptionkey masterkey accountkey storagekey deploykey webhooksecret jwtsecret bottoken sharedaccesskey sastoken \
            presharedkey recoverykey backupkey networkkey wifikey wpakey hmackey licensekey licencekey productkey secretkeybase servicekey \
            apischlüssel apischluessel geheimschlüssel zugriffstoken zugriffsschlüssel zugangsschlüssel geheimerschlüssel privaterschlüssel \
            密钥 密鑰 金鑰 私钥 私鑰 apiキー アクセスキー シークレットキー プライベートキー 秘密鍵 秘密の鍵 api키 액세스키 접근키 비밀키 시크릿키 개인키 \
            chaveapi chavedeapi chavedeacesso chavesecreta chaveprivada claveapi clavedeapi clavedeacceso clavesecreta claveprivada \
            cléapi clédapi clédaccès clésecrète cléprivée chiaveapi chiavediaccesso chiavedaccesso chiavesegreta chiaveprivata
            """),
        (.key, true, "psk authkey"),
        (.token, true, "token secret secrets clave jeton jetondaccès gettone segredo secreto segreto geheimnis"),
        (.token, false, "令牌 权杖 權杖 秘密 机密 機密 トークン シークレット 토큰 비밀 시크릿"),
        (.loose, true, "pass auth sig credential tokens"),
        (.pin, false, """
            pincode onetimecode onetimepassword verificationcode securitycode recoverycode recoverycodes backupcode backupcodes \
            accesscode doorcode gatecode garagecode safecode entrycode lockcode lockercode alarmcode safecombination lockcombination tresorcode logincode authcode authenticationcode zugangscode sicherheitscode \
            bestätigungscode geheimzahl türcode tuercode pinnummer pinnumber \
            验证码 驗證碼 恢复码 恢复代码 恢復碼 備用碼 备用码 pin码 pin碼 暗証番号 認証コード pinコード リカバリーコード 復旧コード 回復コード \
            인증번호 핀번호 pin번호 복구코드 백업코드 wiederherstellungscode codederécupération códigoderecuperación códigoderecuperação codicedirecupero
            """),
        (.pin, true, "pin pins puk cvv cvc otp totp"),
        (.login, true, """
            credentials creds logindetails accountdetails zugangsdaten logindaten anmeldedaten credenciais credenciales credenziali identifiants \
            dadosdeacesso datosdeacceso datidiaccesso
            """),
        (.login, false, "登录信息 登入資訊 凭据 憑證 ログイン情報 認証情報 로그인정보"),
        (.account, true, "login logins connexion iniciodesesión accesso"),
        (.account, false, "登录 登入 ログイン 로그인"),
        (.cookie, true, "cookie setcookie"),
        (.authorization, false, "authorization"),
    ]

    /// By last byte, longest first.
    static let termsByLast: [[Term]] = {
        var table = [[Term]](repeating: [], count: 256)
        let terms = labels.flatMap { kind, isWhole, words in
            words.split(separator: " ").map { Term(word: Array($0.utf8), kind: kind, isWhole: isWhole) }
        }
        for term in terms.sorted(by: { $0.word.count > $1.word.count }) { table[Int(term.word[term.word.count - 1])].append(term) }
        return table
    }()

    /// `API_KEY_PROD`, `password (old)`, `DB_PASSWORD_TEST`.
    static let labelEndings = Words("""
        old new prod production dev development staging stage test testing live value default primary secondary main backup \
        base local current admin root user plain text string alt neu wifi wlan nueva nuevo nova novo nuova nouveau actual atual \
        temporary temporal temporanea temporária temporaria temporaire now jetzt agora ahora adesso ora maintenant
        """)
    /// "Password for the router", "PIN of the card".
    static let connectors = Words("for of to on at in from für fuer zum zur vom von auf im am de del du do da dos della dello dell di pour para is was were has ist war wurde")
    /// "The password is: x". Only these may end a label.
    static let links = Words("is was are were ist war lautet sind est était sont es son era será é são è sono")
    /// `max_token: 100000` counts something.
    static let counting = Words("max min num number count total per used limit next input output prompt completion budget maximum minimum")
    static let nameLabels = words("name key id var variable field setting label")
    static let valueLabels = words("value val wert")

    // MARK: - Values that aren't secret

    /// One of these on its own says something about a password.
    static let stops = words("""
        none no null nil undefined empty blank unknown unset missing required optional mandatory needed necessary yes true false on off \
        changed unchanged reset resetting rotated expired expires invalid incorrect wrong forgotten lost weak strong stored saved hidden \
        same different default standard custom provided supplied given sent shared pending disabled enabled deprecated revoked encrypted \
        hashed plaintext cleartext protected masked redacted removed omitted confidential internal external temporary permanent \
        see ask tbd todo fixme n/a na nothing something anything monthly weekly daily yearly quarterly never always finally \
        string str text bytes byte int integer bool boolean number any object array list char varchar nvarchar data input output value \
        param params parameter argument arg args option options field body header headers query form label placeholder type self this \
        void uuid date datetime email username user name login key keys token tokens secret secrets pass auth password passwords \
        bearer basic digest oauth oauth2 jwt saml sso ldap kerberos totp otp pin vault keychain keyring keepass keepassxc bitwarden 1password lastpass \
        environment env dotenv config settings file prompt interactive manual manually example sample here below above inside there \
        keine keiner nichts leer geändert unverändert unbekannt erforderlich optional abgelaufen vergessen siehe fehlt monatlich gleich \
        aucun requis ninguna requerido id_rsa changelog policy policies rules rotation manager reminder and or with without
        """)
    /// Names in a value that make it code: `config.password`.
    static let codeRoots = words("""
        process env os config configuration settings self this args argv params request req response res options opts input ctx context \
        app user data secrets secret vault var vars local module event body credentials creds account session state props form import
        """)
    /// Letters and digits together that are no password.
    static let namesWithDigits = words("""
        sha1 sha2 sha3 sha224 sha256 sha384 sha512 sha3256 sha3512 md4 md5 crc32 blake2 blake2b blake3 base16 base32 base58 base64 base64url \
        utf8 utf16 utf32 latin1 aes128 aes192 aes256 aes256gcm aes128gcm chacha20 poly1305 chacha20poly1305 argon2 argon2i argon2d argon2id \
        pbkdf2 bcrypt scrypt ripemd160 rsa1024 rsa2048 rsa3072 rsa4096 ed25519 ed448 x25519 curve25519 secp256k1 secp256r1 p256 p384 p521 \
        es256 es384 es512 rs256 rs384 rs512 ps256 hs256 hs384 hs512 hmacsha256 hmacsha1 oauth1 oauth2 oauth20 saml2 saml20 http1 http2 http3 \
        tls1 tls10 tls11 tls12 tls13 ssl2 ssl3 x509 x86 x8664 arm64 amd64 win32 win64 ipv4 ipv6 wpa2 wpa3 2fa mfa2 u2f fido2 pkcs1 pkcs7 pkcs8 pkcs11 pkcs12 \
        rfc2898 rfc6749 rfc7519 iso27001 iso27002 soc2 fips140 nist80063b k8s i18n l10n log4j utf8mb4 1password office365 microsoft365 m365
        """)
    /// "12-digit", "8 characters", "90-day".
    static let units = words("""
        char chars character characters digit digits letter letters word words symbol symbols day days hour hours h hr hrs min mins minute minutes \
        s sec secs second seconds ms week weeks month months year years bit bits byte bytes kb mb gb th nd rd st x times time \
        zeichen stellig stellige tage tagen stunden minuten wochen monate jahre ziffern fold factor step part way piece pieces pcs
        """)
    /// Words that make a value a sentence.
    static let functionWords = words("""
        the is a an to of for in on at by with be are was were must should shall can cannot may might will would not no and or but nor \
        your you my our their his her its it this that these those from per every each ask see use used using same as have has had need needs \
        least most more less than too then if when where while who what which how please enter enters type contact call after before only again \
        do does don't isn't can't won't into about over under between without within until because so also both either any all some \
        change changed changes reset store stored keep kept choose create update expires expire contains contain include includes \
        der die das den dem des ein eine einen einem ist sind war wird werden muss müssen soll sollte kann darf nicht kein keine und oder aber \
        im bei beim siehe für mit von vom zu zum zur auf aus nach vor über unter jeden jede jedes alle nur bitte wenn noch schon auch \
        le la les un une est sont pour avec dans ne pas et ou el los las es son para con en que por
        """)

    /// Words, with a quick no from the first letter and the length.
    struct Words {
        let all: Set<String>
        private var lengths = [UInt32](repeating: 0, count: 256)

        init(_ list: String) {
            all = words(list)
            for word in all { lengths[Int(word.utf8.first ?? 0)] |= 1 << UInt32(min(word.utf8.count, 31)) }
        }

        func mayHold(first: UInt8, count: Int) -> Bool { lengths[Int(first)] & 1 << UInt32(min(count, 31)) != 0 }
    }

    private static func words(_ list: String) -> Set<String> { Set(list.split(whereSeparator: \.isWhitespace).map(String.init)) }
}
