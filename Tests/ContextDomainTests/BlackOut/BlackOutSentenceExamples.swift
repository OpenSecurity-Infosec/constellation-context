/// "The password is x" in nine languages, and names with passwords on a
/// command line. Written before the rules for them. The first try missed 45 of
/// 62 and flagged 0 of 67. A second set, tried after the first was mended,
/// missed 5 of 30 and flagged 0 of 30. Then the rules were mended again.
extension BlackOutExamples {
    static let sentenceCovered: [String] = [
        "密码是⟦Kofu88tt⟧", "密码是：⟦Kofu_88tt⟧", "数据库密码是⟦Brasa-19q⟧，用户名是ada", "密码为⟦tiger99moon⟧", "密码为 ⟦Kofu_88tt⟧。", "新密码是“⟦Ql7#vale⟧”", "密碼是⟦Kofu_88tt⟧", "登录密码：⟦Brasa-19q⟧", "口令是⟦Kofu_88tt⟧", "验证码是⟦482113⟧", "密钥是⟦8f3kQ2mZx7LpWn4T⟧",
        "パスワードは⟦Kofu88tt⟧です", "パスワードは⟦Kofu_88tt⟧です。", "パスワードは「⟦Brasa-19q⟧」です。", "パスワード：⟦Kofu_88tt⟧", "WiFiのパスワードは ⟦tiger99moon⟧ です", "暗証番号は⟦4821⟧です", "パスワードが⟦Kofu_88tt⟧に変わりました", "新しいパスワードは⟦Ql7#vale⟧になります",
        "비밀번호는 ⟦Kofu_88tt⟧입니다", "비밀번호는 ⟦Brasa-19q⟧ 입니다.", "와이파이 비밀번호: ⟦Kofu_88tt⟧", "암호는 ⟦tiger99moon⟧이에요", "비밀번호가 ⟦Kofu_88tt⟧로 변경됨",
        "A senha é ⟦Kofu_88tt⟧", "A senha do wifi é ⟦tiger99moon⟧.", "a nova senha é: ⟦Kofu_88tt⟧", "a senha era ⟦Brasa-19q⟧ até ontem", "As credenciais são admin e ⟦Kofu_88tt⟧", "A palavra-passe é ⟦Ql7#vale⟧",
        "La contraseña es ⟦Kofu_88tt⟧", "La contraseña del router es ⟦tiger99moon⟧.", "la clave es ⟦Brasa-19q⟧", "La contraseña nueva será ⟦Kofu_88tt⟧", "Las credenciales son admin y ⟦Kofu_88tt⟧",
        "Le mot de passe est ⟦Kofu_88tt⟧", "Le mot de passe du wifi est ⟦tiger99moon⟧.", "Le mot de passe, c'est ⟦Brasa-19q⟧", "Les identifiants sont admin et ⟦Kofu_88tt⟧", "Mon mot de passe était « ⟦Ql7#vale⟧ »",
        "Das Passwort ist ⟦Kofu_88tt⟧.", "Das Kennwort für den Router lautet ⟦tiger99moon⟧", "Die Zugangsdaten sind admin und ⟦Kofu_88tt⟧", "Das neue Passwort wäre dann ⟦Brasa-19q⟧",
        "La password è ⟦Kofu_88tt⟧", "La password del wifi è: ⟦tiger99moon⟧", "La parola d'ordine è ⟦Brasa-19q⟧", "Le credenziali sono admin e ⟦Kofu_88tt⟧",
        "credentials for the db are admin and ⟦Kofu_88tt⟧", "The credentials are admin / ⟦tiger99moon⟧", "The login is ada and ⟦Kofu_88tt⟧", "creds for staging: admin / ⟦Brasa-19q⟧", "login details for the NAS are ada, ⟦Kofu_88tt⟧",
        "http -a admin:⟦Kofu_88tt⟧ GET example.com/x", "https --auth=admin:⟦tiger99moon⟧ example.com/x", "http --auth admin:⟦Kofu_88tt⟧ example.com", "curl --user admin:⟦Brasa-19q⟧ https://example.com", "curl -uadmin:⟦Kofu_88tt⟧ https://example.com", "curl --user=admin:⟦tiger99moon⟧ https://example.com", "curl -sS -u 'admin:⟦Ql7#vale⟧' https://example.com", "curl --proxy-user ada:⟦Kofu_88tt⟧ https://example.com", "curl -u admin:⟦moonlight⟧ https://example.com",

        "服务器的密码是⟦Lampe-73k⟧。", "WiFi密码：⟦Lampe_73k⟧，访客专用", "密码现在是⟦Lampe-73k⟧", "支付密码是⟦739214⟧", "管理员账号是admin，密码是⟦Lampe-73k⟧", "密码 ⟦Lampe-73k⟧",
        "ログインパスワードは⟦Lampe-73k⟧。", "パスワード: 「⟦Lampe-73k⟧」", "PINは⟦7392⟧です", "IDはada、パスワードは⟦Lampe-73k⟧です", "비번은 ⟦Lampe-73k⟧", "관리자 비밀번호는 ⟦Lampe-73k⟧입니다.",
        "A senha do servidor é \"⟦Lampe-73k⟧\"", "Senha: ⟦Lampe-73k⟧", "O login é ada e a senha é ⟦Lampe-73k⟧", "Minha senha agora é ⟦Lampe-73k⟧", "El usuario es ada y la contraseña es ⟦Lampe-73k⟧", "Tu contraseña temporal es ⟦Lampe-73k⟧.", "contraseña ⟦Lampe-73k⟧",
        "Votre mot de passe est : ⟦Lampe-73k⟧", "le mot de passe c'est ⟦Lampe-73k⟧", "Das WLAN-Passwort ist jetzt ⟦Lampe-73k⟧", "Mein Passwort war früher ⟦Lampe-73k⟧", "La mia password è ⟦Lampe-73k!⟧", "La password temporanea è ⟦Lampe-73k⟧", "The PIN is ⟦7392⟧.",
        "Credentials: admin and ⟦Lampe-73k⟧", "credentials are ⟦admin:Lampe-73k⟧", "http --auth-type digest -a ada:⟦Lampe-73k⟧ example.com", "curl -X POST -u \"ada:⟦Lampe-73k⟧\" https://example.com",
    ]

    static let sentenceKept: [String] = [
        "密码是必填项", "密码是每90天更换一次", "密码为空", "忘记密码？请联系管理员", "密码必须包含8个字符", "密码是SHA256加密的", "口令是什么意思", "验证码是六位数字", "密钥是公开的", "密码是在2024年更改的", "用户名是ada2024",
        "パスワードは8文字以上です", "パスワードは必須です", "パスワードは毎月変更します", "パスワードを忘れた場合", "パスワードはSHA256で保存されます", "暗証番号は4桁です", "ユーザー名はada2024です", "パスワードは90日ごとに変わります",
        "비밀번호는 8자 이상입니다", "비밀번호는 필수입니다", "비밀번호를 잊으셨나요?", "암호는 매달 변경합니다", "사용자 이름은 ada2024입니다", "비밀번호는 90일마다 바뀝니다",
        "A senha é obrigatória", "A senha é válida por 90 dias", "A senha é a mesma de sempre", "Esqueceu a senha? Clique aqui", "As credenciais são enviadas por e-mail", "As credenciais são únicas e pessoais", "O nome é Kofu_88tt",
        "La contraseña es obligatoria", "La contraseña es de 12 caracteres", "La clave es la paciencia", "La clave es trabajar 8 horas", "Las credenciales son personales y secretas", "La contraseña será enviada mañana",
        "Le mot de passe est obligatoire", "Le mot de passe est trop court", "Les identifiants sont personnels et confidentiels", "Le mot de passe était faux", "La clé est sur la table", "C'est Kofu_88tt",
        "Das Passwort ist falsch", "Das Passwort ist 12 Zeichen lang", "Die Zugangsdaten sind vertraulich und persönlich", "Das Passwort lautet überall gleich", "La password è obbligatoria", "La password è scaduta da 90 giorni", "Le credenziali sono personali e riservate",
        "The credentials are stored and rotated", "The credentials are in 1Password and Bitwarden", "Credentials for the db are rotated and encrypted", "The login is broken and slow", "Logins are up 20% and rising", "The credentials are SHA-256 and salted", "The login is OAuth2 and SAML2",
        "http -a means auth", "ls -a dir:sub", "tar -a file:name", "docker run --user 1000:1000 nginx", "docker run -u 1000:1000 nginx", "chown --user ada:staff x", "curl --user-agent Mozilla:5 https://example.com", "curl -u admin https://example.com", "git log --author ada:x",

        "密码是由系统生成的", "密码是6到20位字符", "密码是区分大小写的", "请在30天内修改密码", "パスワードは12文字以上必要です", "パスワードはメールで送られます", "PINは4桁の数字です", "비밀번호는 12자리입니다", "비밀번호는 이메일로 전송됩니다", "A senha é sensível a maiúsculas",
        "A senha é enviada em 24 horas", "O código é 404", "La contraseña es sensible a mayúsculas", "Su contraseña es segura", "La clave es de 256 bits", "El secreto es la masa", "Le mot de passe est valable 30 jours", "Le secret est dans la sauce", "Das Passwort ist abgelaufen", "Das Geheimnis war gelüftet",
        "La password è sicura", "Il token è scaduto", "The PIN is 4 digits", "The password is 20 characters", "Credentials: ask Ada and Bob", "The credentials are for staging and prod2", "The login is fast and responsive", "The logins are slow and flaky", "http -a flag: auth", "curl -u user: prompts for it",
    ]
}
