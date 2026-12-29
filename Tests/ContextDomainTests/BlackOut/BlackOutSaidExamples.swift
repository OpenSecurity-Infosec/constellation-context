/// Passwords in plain words. Between ⟦ and ⟧ is what has to go, and all of the
/// rest has to stay. Made up, every one of them.
enum BlackOutSaidExamples {
    /// Each is a whole text.
    static let covered: [String] = [
        "The wifi password is ⟦sunflower⟧.", "the wifi password is ⟦sunflower⟧", "Wifi password is still ⟦sunflower⟧ for now.", "The password for the shop is ⟦Foxglove⟧, ask Kari for the rest.",
        "The password was changed to ⟦foxglove⟧ on Monday.", "We changed the password to ⟦foxglove⟧.", "For the password, it's ⟦sunflower⟧.", "⟦Sunflower⟧ is the wifi password.",
        "Use ⟦sunflower⟧ as the password.", "The passphrase is ⟦sunflower-violet-meadow⟧.", "The laptop password is ⟦cobalt heron⟧, two words, no caps.",
        "The default passwords are ⟦foxglove⟧ and ⟦marigold⟧.", "It wants a password, put ⟦Quarry!Lamp9⟧ for now.",
        // In the middle of an ordinary sentence.
        "Kari says that the password is ⟦marigold⟧.", "The password for Kari's laptop is ⟦marigold⟧.", "The password on Kari’s old work laptop is ⟦marigold⟧.", "The password's ⟦marigold⟧.",
        "The password has been changed to ⟦marigold⟧.", "The wifi password has just been changed to ⟦marigold⟧.", "The password got changed to ⟦marigold⟧.",
        "The password is ⟦marigold⟧ but it changes soon.", "The password is ⟦marigold⟧ so remember it.", "The password is ⟦marigold⟧ because Kari likes flowers.", "The password is ⟦marigold⟧ if anyone asks.",
        "The password is ⟦marigold⟧ as usual.", "The password is ⟦marigold⟧ right now.", "The password is ⟦marigold⟧ everywhere.", "The PIN is ⟦4417⟧ but it changes soon.",
        // Noted down with a dash, or by its short name.
        "Wifi password - ⟦marigold⟧", "Wifi password – ⟦marigold⟧", "Wifi password — ⟦marigold⟧", "- Password - ⟦sunflower⟧", "**Password** — ⟦sunflower⟧", "Password -> ⟦sunflower⟧", "Wifi password (guest) - ⟦marigold⟧", "Password for the shop - ⟦marigold⟧",
        "pass: ⟦marigold⟧", "- Pass: ⟦marigold⟧", "Netflix\nuser: tom\npass: ⟦marigold⟧",
        // Nothing but one noun, however it ends.
        "The password is ⟦elephant⟧.", "The password is ⟦restaurant⟧", "The password is ⟦goldfish⟧.", "The password is ⟦pudding⟧.", "The password is ⟦fox⟧.", "The password for the wifi is ⟦library⟧.", "The password is ⟦summer⟧.", "The passphrase is ⟦correct horse battery staple⟧.",
        "Wifi passwords:\n- Kari's laptop is ⟦foxglove⟧\n- the attic one is ⟦marigold⟧",
        "The gate code is ⟦4417⟧.", "The code for the safe, it's ⟦4417⟧.", "PIN is ⟦4417⟧ and the shop opens at 9.",
        // Other languages.
        "Das WLAN-Passwort ist ⟦Sonnenblume⟧.", "Das Passwort lautet ⟦Pfefferminz⟧.", "Le mot de passe est ⟦tournesol⟧.", "La contraseña es ⟦girasol⟧.",
        "Kari sagt, dass das Passwort ⟦Ringelblume⟧ ist.", "Das Passwort ist ⟦Ringelblume⟧, weil Kari Blumen mag.", "Das Passwort ist ⟦Ringelblume⟧ wie immer.", "WLAN-Passwort – ⟦Ringelblume⟧", "Das Passwort ist ⟦Zeitung⟧.",
        "Kari dit que le mot de passe est ⟦tournesol⟧.", "Le mot de passe est ⟦tournesol⟧ mais il change bientôt.", "Le mot de passe a été changé en ⟦tournesol⟧.", "Mot de passe - ⟦tournesol⟧", "Le mot de passe est ⟦araignée⟧.",
        "Kari dice que la contraseña es ⟦girasol⟧.", "La contraseña es ⟦girasol⟧ pero cambia pronto.", "La contraseña ha sido cambiada a ⟦girasol⟧.", "La contraseña es ⟦helado⟧.",
        // Where words have no gaps, nothing but the password goes.
        "密码是⟦Kofu88tt⟧", "パスワードは⟦Kofu88tt⟧です", "비밀번호는 ⟦Kofu88tt⟧입니다",
        // A login: only the second half is one.
        "Credentials: tom / ⟦sunflower⟧", "Credentials from Kari: tom / ⟦sunflower⟧", "The login is tom and ⟦sunflower⟧.", "Credentials: tom, ⟦sunflower⟧",
        "Login: Tom, ⟦marigold⟧", "Credentials: Tom, ⟦marigold⟧", "Wifi login: Guest, ⟦marigold⟧", "Login: Kari@example.com, ⟦marigold⟧",
        // Asked, and answered below.
        "What's the wifi password?\n⟦sunflower⟧\n\nThe printer is on floor two.",
        "[00:01:02] Dana: What's the wifi password?\n[00:01:05] Kari: Hm, one second.\n[00:01:09] Kari: It's ⟦sunflower⟧.\n[00:01:12] Dana: ⟦Sunflower⟧, got it.",
        "Dana: Oh right, the wifi password.\nDana: It's ⟦7HcY2kD⟧.\nKari: ⟦7HcY2kD⟧?",
        "[00:01:38] Wren: What's the entrance code for the building?\n[00:01:40] Bram: Oh! It's ⟦9284⟧.",
        "[00:10] Ada: The alarm code is ⟦7391⟧.\n[00:14] Tom: ⟦Seven three nine one⟧. Thanks.",
        "Okay, write down the recovery phrase.\n⟦kettle lemon tundra harbour pelican violet⟧",
        // A list below its name.
        "## Wifi passwords\n- ⟦sunflower⟧\n- ⟦foxglove⟧ for the attic router\n\nLunch is at noon.", "Wifi passwords:\n- the attic one is ⟦foxglove⟧\n- the guest one is ⟦marigold⟧",
        // Said once, and hidden wherever it stands.
        "The wifi password is ⟦sunflower⟧.\n\n# Notes\n- try ⟦Sunflower⟧ first\n- sunflowers for the hall", "Password: ⟦foxglove⟧\n\nTom typed ⟦Foxglove⟧ and it worked.", "Password: ⟦Zebra-41x-Lamp⟧\nagain ⟦Zebra-41x-Lamp⟧",
        // The answer is there already, and what is below it is no other.
        "password: ⟦Zebra-41x⟧\nmilk coffee pear apple zebra lamp", "{\"password\": \"⟦hunter22⟧\", \"port\": 5432}",
        // Hidden there only: the word is in many places.
        "The password is ⟦admin⟧. The admin page is slow.",
        // A column says what its cells are.
        "| Router | User | Pass |\n| --- | --- | --- |\n| Attic | tom | ⟦foxglove⟧ |\n| Cellar | kari | ⟦marigold⟧ |\n\nTom used ⟦foxglove⟧ too.",
        "| Door | Building code |\n|---|---|\n| North | ⟦4417⟧ |\n| South | ⟦7391⟧ |",
    ]

    /// Talk of passwords, codes and tokens in which none is said, or it isn't
    /// clear that one is.
    static let kept: [String] = [
        "The password is mandatory.", "The password is ready for pickup.", "The password is on the fridge.", "The password is Kari's job.", "The password is wrong, try again.",
        "The password was changed on Monday.", "We changed the password to match.", "The password is tricky, let's talk.", "Passwords are evil.", "The passwords are gone.",
        "No password is needed.", "If the password is sunflower, change it.", "The password policy is strict.", "The password field is empty.", "The password manager is Bitwarden.",
        "What's the password?\nNo idea.\nAsk Kari.", "What's the wifi password?\n\nHalden has a new office.", "I forgot the password.\nAgain?\nYes.", "Password reset\nBudget\nLunch",
        "Passwords to change:\n- Gmail\n- Dropbox", "# Password rules\n- twelve letters\n- one sign", "To do\n- wifi password\n- parking\n- lunch",
        "Kari says that the password is wrong.", "Make sure that the password is long.", "The password for Kari's laptop is wrong.", "The password for Kari's laptop.", "The password for Kari's laptop is Kari's business.",
        "The password has been changed.", "The password has been changed to match.", "The password has to be long.", "The password has a hint, it is on the fridge.",
        "The password is mandatory but short.", "The password is required if you log in.", "The password is wrong so try again.", "The password is long as usual.",
        "Password - mandatory", "Password - required", "Password - 12 characters", "Password - Bitwarden", "Forgot password - Halden", "Password reset - Larkspur", "Weak password - Larkspur", "Reused password – Router", "Change password - Netflix", "Kari has the password - great", "Tom knows the password - Wren", "No password - Larkspur",
        "Pass: 3, fail: 2", "Pass: 3", "Pass: yes", "Boarding pass: seat 14C", "Boarding pass - seat 14C",
        // What is said of a password, also with an ending that nouns have.
        "The password is important.", "The password is temporary.", "The password is obligatory.", "The password is security.", "The password is a requirement.", "The password is encryption.", "The password is numeric.", "The password is due.", "The password is PII.", "The password is changing.",
        "The passphrase is never stored anywhere.", "The passphrase is made of twelve random English words.", "The password is company wide shared knowledge.",
        "Kari sagt, dass das Passwort falsch ist.", "Ich weiß, dass das Passwort abgelaufen ist.", "Das Passwort ist Voraussetzung.", "Le mot de passe est nécessaire.", "Kari dit que le mot de passe est faux.", "La contraseña es necesaria.",
        // The numbers and names of other things.
        "Project code: 4417", "The project code is 4417.", "What is the project code?\n4417", "Client code: 4417", "Course code: 4417", "Job code: 4417", "Department code: 4417", "Account code: 4417", "Billing code: 4417", "Cost code: 4417",
        "Liam Halden\nCredentials: PhD, Stanford\n\nHe left Stanford in 2019.", "Credentials: MBA, Larkspur", "Login: Google / Apple", "The login is Google and Apple.",
        "The code is clean.", "The code is Swift, mostly.", "The exit code is 4041.", "The code review is on Monday.", "The code for the sorter is merged.", "The area code is 4417.",
        "The token budget is 8000.", "The token is cheap.", "Token count: 4096", "The gate code changes in 2027.", "PINs are four digits long.", "Pin the list to the board.",
        "The PIN is mandatory.\n- rent is 4400 now", "Login is Tuesday's goal.", "The login is Google.", "The boarding pass is digital.", "The dialling code is 0049.", "Return code = 1204", "Pin 1204 is missing from the board.", "Pins 10-12 go along the seam.", "The pin is GPIO17 on this board.", "Der Code ist 1204 Zeilen lang.", "tokens: input 1200, output 300", "Le mot de passe est obligatoire.", "Das Passwort ist Pflicht.", "La clave es la paciencia.",
        // Programs.
        "`password` is the name of the field.", "Set `db_password` to connect.", "- pin serde to 1.0.219 (#4417)", "- redact credentials in logs ([#4417](https://example.com/pull/4417))",
        "```swift\n// The password is sunflower\nlet password = field.text\n```\n", "| Option | Password |\n|---|---|\n| basic | yes |\n| guest | no |", "| Token | Meaning |\n|---|---|\n| music | a prefix |",
        "The function reads the password, then calls hash(password) and returns.",
    ]
}
