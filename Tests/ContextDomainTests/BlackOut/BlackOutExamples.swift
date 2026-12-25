/// Made-up text for `BlackOutTests`. Nothing here opens anything.
///
/// `¤` is taken out before use. It splits every token, so that a scanner of
/// public repositories doesn't take one for real. `⟦ ⟧` stands around what
/// must be covered.
enum BlackOutExamples {
    static let covered: [String] = known + labels + layouts + sentences

    static func plain(_ text: String) -> String { text.filter { !"¤⟦⟧".contains($0) } }
    static func expected(_ text: String, mark: String) -> String {
        var out = "", isInside = false
        for character in text {
            switch character {
            case "¤": break
            case "⟦": out += mark; isInside = true
            case "⟧": isInside = false
            default: if !isInside { out.append(character) }
            }
        }
        return out
    }
    static func secrets(_ text: String) -> [String] {
        text.split(separator: "⟦", omittingEmptySubsequences: false).dropFirst().compactMap { $0.split(separator: "⟧").first }.map { plain(String($0)) }
    }

    // MARK: - Tokens that show what they are

    static let known: [String] = [
        "key ⟦AK¤IAQ7ZXW3MADEUP42K⟧ is old", "id=⟦AS¤IAQ7ZXW3MADEUP42K⟧",
        "⟦AK¤IAQ7ZXW3MADEUP42K⟧\n⟦kT9vX2mQ¤4rLp7Zw8Nc1Bd5Hj/6Gs3Fy+0Ua2Ee9R⟧",
        "⟦gh¤p_a8Kd03Lx92Mq5Vt71Zb64Nc08Rj35Hw29Pf⟧", "Use ⟦gh¤o_a8Kd03Lx92Mq5Vt71Zb64Nc08Rj35Hw29Pf⟧.",
        "https://x-access-token:⟦gh¤s_a8Kd03Lx92Mq5Vt71Zb64Nc08Rj35Hw29Pf⟧@github.com/a/b.git",
        "(⟦github¤_pat_11AMADEUP0x7Kd93LmQ25_vT71Zb64Nc08Rj35Hw29PfSxYz4417BnEe08Gt⟧)",
        "`⟦gl¤pat-x7Kd93LmQ25vT71Zb64N⟧`", "⟦gl¤dt-x7Kd93LmQ25vT71Zb64N⟧", "⟦gl¤rt-x7Kd93LmQ25vT71Zb64N⟧",
        "⟦xo¤xb-240119283746-5564738291023-Xk29dLmQp47vTzRw81Ns⟧", "⟦xo¤xp-240119283746-5564738291023-Xk29dLmQp47vTzRw81Ns⟧",
        "⟦xa¤pp-1-A04MADEUP-5564738291023-9f8e7d6c5b4a⟧",
        "curl https://⟦hooks.slack¤.com/services/T04MADEUP/B05MADEUP/Xk29dLmQp47vTzRw81Ns⟧",
        "⟦discord¤.com/api/webhooks/119283746554738291/Xk29dLmQp47vTzRw81Ns_Yb63Hc⟧",
        "⟦sk_li¤ve_51Xk29dLmQp47vTzRw81Ns⟧", "⟦rk_li¤ve_51Xk29dLmQp47vTzRw81Ns⟧", "⟦sk_te¤st_51Xk29dLmQp47vTzRw81Ns⟧",
        "⟦wh¤sec_Xk29dLmQp47vTzRw81NsYb63Hc⟧", "⟦AI¤zaSyXk29dLmQp47vTzRw81NsYb63Hc05GjWqa⟧", "⟦GOC¤SPX-Xk29dLmQp47vTzRw81NsYb63Hc05⟧",
        "⟦ya¤29.a0Xk29dLmQp47vTzRw81NsYb63Hc05GjWqa⟧", "⟦sk-pr¤oj-Xk29dLmQp47vTzRw81NsYb63Hc05GjWqa⟧",
        "⟦sk-¤Xk29dLmQp47vTzRw81NsYb63Hc05GjWqaZ38Fn⟧", "⟦sk-an¤t-api03-Xk29dLmQp47vTzRw81NsYb63Hc05GjWqa-9_Zx⟧",
        "⟦sk-or¤-v1-9f8e7d6c5b4a39281706f5e4d3c2b1a0⟧", "⟦hf¤_XkdLmQpvTzRwNsYbHcGjWqaZFnKtBsMe29⟧", "⟦gs¤k_Xk29dLmQp47vTzRw81NsYb63Hc05GjWqaZ38FnKtBsMe72PoLi⟧",
        "//registry.npmjs.org/:_authToken=⟦np¤m_Xk29dLmQp47vTzRw81NsYb63Hc05GjWqa8Fn⟧", "⟦py¤pi-AgEIcHlwaS5vcmcCJDk4Zjg3YjZjLTVhNGItMzkyOA⟧",
        "⟦dc¤kr_pat_Xk29dLmQp47vTzRw81NsYb63Hc0⟧", "⟦do¤p_v1_9f8e7d6c5b4a39281706f5e4d3c2b1a09f8e7d6c5b4a39281706f5e4d3c2b1a0⟧",
        "⟦sh¤pat_9f8e7d6c5b4a39281706f5e4d3c2b1a0⟧", "⟦S¤G.Xk29dLmQp47vTzRw81NsYb.63Hc05GjWqaZ38FnKtBsMe72PoLiUj94Rw10VxCd8Tz2⟧",
        "⟦S¤K9f8e7d6c5b4a39281706f5e4d3c2b1a0⟧", "⟦gl¤sa_Xk29dLmQp47vTzRw81NsYb63Hc05GjWq_9f8e7d6c⟧", "⟦hv¤s.CAESIXk29dLmQp47vTzRw81NsYb63Hc05⟧",
        "⟦ts¤key-auth-kXk29dLmQp47CNTRL-vTzRw81NsYb63Hc05⟧", "⟦AGE-SECRET¤-KEY-1QX7K29DLMQP47VTZRW81NSYB63HC05GJWQAZ38FNKTBSME72PQLX94RW0⟧",
        "⟦119283746:A¤AXk29dLmQp47vTzRw81NsYb63Hc05GjWqa8⟧", "⟦li¤n_api_Xk29dLmQp47vTzRw81NsYb63Hc05GjWqa8Fn⟧",
        "⟦ey¤JhbGciOiJIUzI1NiJ9.ey¤JzdWIiOiJtYWRlLXVwIn0.Xk29dLmQp47vTzRw81NsYb63Hc05GjWqa8Fn⟧",
        "token ⟦ey¤JhbGciOiJub25lIn0.ey¤JzdWIiOiJtYWRlLXVwIn0.⟧",
        "⟦-----BEGIN RSA PRI¤VATE KEY-----\nMIIEmadeup0x7Kd93LmQ25vT71Zb64Nc08Rj35Hw29PfSxYz4417BnEe08GtAa\nx7Kd93LmQ25v==\n-----END RSA PRI¤VATE KEY-----⟧\nafter",
        "⟦-----BEGIN OPENSSH PRI¤VATE KEY-----\nb3BlbnNzaC1rmadeup7Kd93LmQ25vT71Zb64\n-----END OPENSSH PRI¤VATE KEY-----⟧",
        "⟦-----BEGIN PGP PRI¤VATE KEY BLOCK-----\n\nlQOYBGmadeup7Kd93LmQ25vT71Zb64Nc08Rj35\n=x7Kd\n-----END PGP PRI¤VATE KEY BLOCK-----⟧",
        "> ⟦-----BEGIN PRI¤VATE KEY-----\n> MIIEmadeup0x7Kd93LmQ25vT71Zb64Nc08Rj35Hw29Pf\n> -----END PRI¤VATE KEY-----⟧\n> after",
        "⟦-----BEGIN EC PRI¤VATE KEY-----\nMHcCAQEEmadeup0x7Kd93LmQ25vT71Zb64Nc08Rj35Hw29PfSxYz4417BnEe08GtAa⟧\n\nThe rest was cut off.",
        #"{"key": "⟦-----BEGIN PRI¤VATE KEY-----\nMIIEmadeup0x7Kd93LmQ25vT71Zb\n-----END PRI¤VATE KEY-----⟧\n"}"#,
        "⟦gh¤p_a8Kd03Lx92Mq5Vt\n71Zb64Nc08Rj35Hw29Pf⟧ wrapped", "> ⟦gl¤pat-x7Kd93LmQ\n> 25vT71Zb64N⟧\n> next",
        "⟦gh¤p_a8Kd03Lx92\u{200B}Mq5Vt71Zb64Nc08Rj35Hw29Pf⟧",
    ]

    // MARK: - After a label

    static let labels: [String] = [
        "password: ⟦hunter22⟧", "Password: ⟦swordfish⟧", "PASSWORD=⟦Tr0ub4dor&3⟧", "Passwort: ⟦Sommer2024!⟧", "Kennwort: ⟦geheim99⟧",
        "WLAN-Passwort: ⟦Kaffee-Tasse-7⟧", "pwd=⟦s3cr3tZ!⟧", "pw: ⟦blaubeere⟧", "passwd = ⟦n0tReal!⟧", "Mot de passe : ⟦Soleil!42⟧", "contraseña: ⟦Verano#77⟧",
        "Пароль: ⟦Qwerty!77⟧", "密码：⟦hunter22⟧", "Passphrase: ⟦correct horse battery staple⟧", "password: ⟦correct horse battery staple⟧",
        "seed phrase: ⟦apple river stone cloud tiger lemon chair ocean piano maple rocket window⟧",
        "PIN: ⟦4821⟧", "pin = ⟦482113⟧", "PIN code: ⟦48 21⟧", "PIN for the door: ⟦7731⟧", "CVV: ⟦731⟧", "One-time code: ⟦829301⟧", "Recovery code: ⟦A7K9-Q2XW⟧",
        "api_key = \"⟦9f8e7d6c5b4a3928⟧\"", "API key: ⟦Xk29dLmQp47v⟧", "apiKey: '⟦Xk29dLmQp47v⟧',", "X-Api-Key: ⟦9f8e7d6c5b4a3928⟧",
        "client_secret=⟦Xk29dLmQp47v⟧", "secret: ⟦swordfish⟧", "SECRET_KEY=⟦Xk29dLmQp47v⟧", "token: ⟦Xk29dLmQp47v⟧", "auth_token=⟦9f8e7d6c5b4a⟧", "access token: ⟦Xk29dLmQp47v⟧",
        "aws_secret_access_key = ⟦kT9vX2mQ4rLp7Zw8Nc1Bd5Hj/6Gs3Fy+0Ua2Ee9R⟧", "DB_PASSWORD=⟦hunter22⟧", "PGPASSWORD=⟦hunter22⟧ psql", "export API_KEY_PROD=⟦Xk29dLmQp47v⟧",
        "dbPassword: ⟦hunter22⟧", "password (old): ⟦hunter22⟧", "Password for the router: ⟦hunter22⟧", "Admin password 2: ⟦hunter22⟧", "Root-Passwort für den Server: ⟦hunter22⟧",
        "**Password:** ⟦hunter22⟧", "**Password**: `⟦hunter22⟧`", "- Password: **⟦hunter22⟧**", "> password: ⟦hunter22⟧", "password: ⟦hunter22⟧ (changed in May)",
        "Password: ⟦blueberry⟧, user: bob", "user: bob password: ⟦swordfish⟧ host: db1", "password: “⟦two words⟧”", "Password: ⟦p@ss,word;1⟧",
        #"{"user": "bob", "password": "⟦hunter22⟧", "port": 5432}"#, #"{\"password\":\"⟦hunter22⟧\"}"#, #"{"password":"⟦hun\"ter22⟧"}"#,
        "Authorization: Bearer ⟦Xk29dLmQp47v⟧", "Authorization: Basic ⟦Ym9iOmh1bnRlcjIy⟧", "curl -H 'Authorization: token ⟦9f8e7d6c5b4a⟧' https://example.com",
        "It sends Bearer ⟦Xk29dLmQp47vTzRw81Ns⟧ each time", "Proxy-Authorization: Basic ⟦Ym9iOmh1bnRlcjIy⟧", "Basic ⟦Ym9iOmh1bnRlcjIy⟧",
        "Cookie: ⟦sid=Xk29dLmQp47v; theme=dark⟧", "https://bob:⟦hunter22⟧@example.com/x", "postgres://app:⟦p%40ss/w0rd⟧@db.example.com:5432/main", "redis://:⟦hunter22⟧@cache:6379",
        "mongodb+srv://app:⟦hunter22⟧@cluster0.example.net/?retryWrites=true", "Server=db1;User Id=app;Password=⟦hunter22⟧;Encrypt=true",
        "AccountName=made;AccountKey=⟦Xk29dLmQp47vTzRw81NsYb63Hc05GjWqa8Fn==⟧;EndpointSuffix=core.example.net", "jdbc:mysql://db/x?user=app&password=⟦hunter22⟧&ssl=true",
        "host=db1 user=app password=⟦hunter22⟧ dbname=x", "mysqldump --password=⟦hunter22⟧ main", "tool login --token ⟦Xk29dLmQp47v⟧ --yes", "curl -u bob:⟦hunter22⟧ https://example.com",
        "<password>⟦hunter22⟧</password>", #"<add key="ApiKey" value="⟦Xk29dLmQp47v⟧"/>"#, #"<string name="api_key">⟦Xk29dLmQp47v⟧</string>"#, #"<input name="q" password="⟦hunter22⟧">"#,
        #"{"name": "DB_PASSWORD", "value": "⟦hunter22⟧"}"#, "- name: DB_PASSWORD\n  value: ⟦hunter22⟧", "let password = \"⟦hunter22⟧\"", "config['password'] = '⟦hunter22⟧'",
        "password => '⟦hunter22⟧',", "if password == \"⟦hunter22⟧\" {", "Login: ⟦bob/hunter22⟧", "credentials: ⟦admin:hunter22⟧", "Passwords: ⟦hunter22⟧, ⟦Winter77⟧ and ⟦Sommer88⟧",
        "password:⟦hunter22⟧", "Password = ⟦12345678⟧", "bob:⟦hunter22⟧@db.example.com",
        "password\t⟦hunter22⟧", "password\t\t⟦hunter22⟧", "password \t⟦hunter22⟧", "password\t ⟦hunter22⟧", "password\u{A0}⟦hunter22⟧",
        "Passwort\t⟦Sommer2024!⟧", "api_key\t⟦9f8e7d6c5b4a3928⟧", "--password\t⟦hunter22⟧", "The password\tis\t⟦hunter22⟧.", "PIN\t⟦4821⟧",
        "Password\t⟦p@ssw0rd99⟧ (old)",
    ]

    // MARK: - In tables, forms and over two lines

    static let layouts: [String] = [
        "| Site | User | Password |\n|---|---|---|\n| Mail | bob | ⟦hunter22⟧ |\n| Shop | ada | ⟦swordfish⟧ |", "| User | bob |\n|---|---|\n| Password | ⟦hunter22⟧ |",
        "Site | PIN\n--- | ---\nDoor | ⟦4821⟧", "> | API key |\n> |:--|\n> | ⟦Xk29dLmQp47v⟧ |", "|Name|Token|\n|-|-|\n|`ci`|`⟦Xk29dLmQp47v⟧`|",
        "site,user,password\nmail,bob,⟦hunter22⟧\nshop,ada,⟦swordfish⟧\n", "user;Passwort\r\nbob;⟦hunter22⟧\r\n", "name\tapi_key\nci\t⟦Xk29dLmQp47v⟧",
        "host\tuser\tpassword\nmail1\tbob\t⟦hunter22⟧\nshop\tada\t⟦swordfish⟧\n", "host\tPIN\nmail1\t⟦4821⟧\n", "user\tpassword\nbob\t⟦hunter22⟧\n",
        "url,username,password,note\nhttps://example.com,bob,\"⟦hunter22⟧\",\"old, unused\"\n",
        "password:\n  ⟦hunter22⟧", "Password:\n\n⟦hunter22⟧\n", "Password:\n```\n⟦hunter22⟧\n```\n", "password: |\n  ⟦swordfish⟧\nuser: bob", "Password:\n- ⟦hunter22⟧\n- ⟦Winter77⟧\n",
        "> Password:\n> ⟦hunter22⟧", "Password\n⟦hunter22⟧\nForgot password?", "## API key\n\n⟦Xk29dLmQp47v⟧\n", "PIN\n⟦48 21⟧\n",
        "api_key: ⟦Xk29dLmQp47vTzRw81NsYb63Hc05\nGjWqa8FnKt93⟧\nnext line", "Authorization: Bearer ⟦Xk29dLmQp47vTzRw81NsYb63Hc05\nGjWqa8FnKt93⟧",
        "```env\nPORT=80\nSECRET=⟦hunter22⟧\n```", "services:\n  db:\n    environment:\n      POSTGRES_PASSWORD: ⟦swordfish⟧\n      POSTGRES_USER: app", "token = \"\"\"⟦Xk29dLmQp47v⟧\"\"\"",
        "---\npassword: ⟦hunter22⟧\ntags: [a]\n---\nBody", "- [ ] password: ⟦hunter22⟧",
    ]

    // MARK: - In a sentence

    static let sentences: [String] = [
        "The password is ⟦hunter22⟧, don't tell anyone.", "My PIN is ⟦4821⟧.", "Das Passwort ist ⟦Sommer2024!⟧", "I set the password to ⟦hunter22⟧ yesterday.",
        "The wifi password was “⟦swordfish⟧”.", "The API key is now ⟦Xk29dLmQp47v⟧", "use password ⟦hunter22⟧ for now", "PIN ⟦4821⟧", "password - ⟦hunter22⟧", "Password – ⟦hunter22⟧",
        "The new password is **⟦hunter22⟧**.",
    ]

    // MARK: - What must stay

    static let kept: [String] = [
        "", "Nothing here.", "the password is changed monthly", "password: ask Ada", "Password: see the vault", "password: changed monthly", "Password: must be at least 8 characters",
        "password: 8-16 characters", "Password: 12 characters minimum", "The password is required.", "Password: required", "password: TBD", "password: ", "password:", "password: none", "Password: n/a",
        "Password: ********", "password: ••••••••", "password: <your password>", "password: ${DB_PASSWORD}", "PASSWORD=$DB_PASSWORD", "password: {{ vault.db }}", "password: %DB_PASSWORD%", "api_key: YOUR_API_KEY",
        "token: your-token-here", "password: [REDACTED]", "password: [blacked out]", "Authorization: Bearer [blacked out]", "https://bob:[blacked out]@example.com", "| Password |\n|---|\n| [blacked out] |",
        "Password: siehe Tresor", "Das Passwort ist abgelaufen.", "Passwort: unverändert", "We reset the password: finally.", "Password hint: my first dog", "password policy: strict", "Passwordless: yes",
        "forgot password? Click here", "The password field is empty.", "a password manager is useful", "password reset link expires in 24h", "passwords are hashed with bcrypt", "password hashing uses argon2id",
        "The password is SHA-256 hashed.", "Password: SHA-256 hashed", "password is base64 encoded", "password PBKDF2 rounds", "the password was reset on 2026-12-24",
        "func login(password: String, token: String?) {", "let password = getPassword()", "password = config.password", "password: process.env.DB_PASSWORD", "token = os.environ[\"TOKEN\"]", "this.password = newPassword;",
        "password VARCHAR(255) NOT NULL", "password: string;", "password?: string", "def f(password=None):", "secret: bytes", "private_key: ~/.ssh/id_ed25519", "private key: /etc/ssl/private/site.pem",
        "max_tokens: 4096", "max_token=100000", "total tokens: 1200000", "token count: 512", "tokens: 8000", "The token: 3 left", "token_type: bearer", "next token: 17", "tokenizer: cl100k_base",
        "bearer tokens are used", "It uses Bearer authentication", "Authorization: required", "Authorization: Bearer <token>", "Basic training starts Monday", "Basic functionality works", "Basic authentication is off",
        "PIN: 4 digits", "pin: 13", "Set pin 13 high", "PIN is required", "Pinned: 3 notes", "spin: 4821", "PIN: ask Ada", "The secret of good bread is time", "The secret: practice.", "secretary: Ada", "It's a secret: nobody knows.",
        "81ff82f Sprint status", "commit 9f8e7d6c5b4a39281706f5e4d3c2b1a09f8e7d6c", "sha256: 9f8e7d6c5b4a39281706f5e4d3c2b1a09f8e7d6c5b4a39281706f5e4d3c2b1a0", "md5 = 9f8e7d6c5b4a39281706f5e4d3c2b1a0",
        "id: 3f2b8c1e-7d64-4a90-b5e2-91c7f0a6d835", "UUID 3F2B8C1E-7D64-4A90-B5E2-91C7F0A6D835", "\"integrity\": \"sha512-Xk29dLmQp47vTzRw81NsYb63Hc05GjWqa8FnKt93==\"", "ETag: \"9f8e7d6c5b4a\"",
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIXk29dLmQp47vTzRw81NsYb63Hc05 bob@example.com", "-----BEGIN PUBLIC KEY-----\nMIIBmadeup0x7Kd93LmQ25vT71Zb64\n-----END PUBLIC KEY-----",
        "-----BEGIN CERTIFICATE-----\nMIIBmadeup0x7Kd93LmQ25vT71Zb64\n-----END CERTIFICATE-----", "Files start with -----BEGIN PRIVATE KEY----- and end the same way.", "public key: 9f8e7d6c5b4a39281706", "pk_live_51Xk29dLmQp47vTzRw81Ns",
        "Donaudampfschifffahrtsgesellschaft", "antidisestablishmentarianism", "a sk-learn-contrib-imbalanced-learning package", "npm_config_registry_and_some_more_text", "ghp_ is the prefix", "sk-ant- keys start like this",
        "hf_hub_download_from_the_model_repo", "secret_manager_service_account_names", "https://example.com/a/b?x=1#frag", "https://example.com:8080/@bob/x", "http://localhost:3000/a@b", "ssh://git@example.com:22/a.git",
        "bob@example.com: hello", "https://medium.example.com/@ada/post-12ab34cd56", "10:30@cafe", "ratio 16:9", "Note: call Bob", "key: value", "Key: C major", "primary key: id", "key = 42", "name: Bob",
        "| Name | Password policy |\n|---|---|\n| A | strict |", "| Password | Notes |\n|---|---|\n| ask Ada | in the vault |", "name, password, and email", "user,password\n", "Site,Count\nmail,12345678\n",
        "Login: Tuesday 9:00", "login: https://example.com/login", "Credentials: see the vault", "pass: 12, fail: 3", "Pass: all of them", "auth: none", "Auth: OAuth2", "session cookie: set by the server",
        "phone: +49 30 1234567", "IBAN: DE00 1234 5678 9012 3456 78", "Order 48211234 shipped", "version: 1.2.3-beta4", "![[Screenshot 2026-12-24.png]]", "[[Passwords]]", "[Password reset](https://example.com/reset)",
        "# Passwords\n\nWe talked about how to keep them.", "Password\nRequirements", "Password:\nThe rules are below.", "Password:\n- at least 8 characters\n- one digit", "eyJ is how they begin", "eyJhbGciOiJIUzI1NiJ9 alone is a header",
        "password\tchanged monthly", "password\tsee the vault", "the\tpassword\tis\tchanged monthly", "Password:\tsee the vault",
        "name\tvalue\nbob\t1234", "host\tuser\tpassword\nmail\tbob\task Ada\n", "just\tsome\ttabbed\twords here", "PIN\tinsert the card slowly",
        "a trailing dash -",
    ]
}
