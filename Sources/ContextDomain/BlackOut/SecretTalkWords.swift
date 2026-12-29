/// The words that `SecretTalk` goes by, in English, German, French and Spanish.
extension SecretTalk {
    private static func set(_ list: String) -> Set<String> { SecretWords.set(list) }

    static let numberWords = set("number nummer numéro número zahl")
    static let cards = set("card karte carte tarjeta")
    static let logins = set("login logins zugang zugänge accès accesos usuario username")
    static let keys = set("key schlüssel schluessel clé clef llave")
    /// Mostly something else than a secret.
    static let loose = set("secret secrets token losung seed geheimnis secreto wallet")
    /// "What's the key?", and "the key is sunflower"
    static let looseThings = keys.union(loose).union(set("pass contra clave login"))
    static let combinations = set("combination combinations combo kombination combinaison combinación")
    static let who = set("who where when wer wo wann qui où quand quién dónde cuándo")
    static let one = set("a ein einen un une")
    /// "Try the 4417": a number that is spoken of like a name.
    static let the = set("the die le el")
    /// The safe one is no safe.
    static let safeThings = set("option choice side place bet distance way mode area zone space driver house pair one and or bei")
    static let digits = set("digit digits chiffres dígitos ziffern stellen")
    static let codes = set("code codes authenticator combination combinations combo kode zahlencode kombination zahlenkombination combinaison código códigos codigo combinación")
    static let networks = set("wifi wlan router hotspot network netzwerk réseau")
    static let locks = set("barrier barrière schranke locked verschlossen abgeschlossen verrouillé alarme alarms lock locks locker lockers padlock lockbox vault safe keypad alarm schloss zahlenschloss spind tresor tresors alarmanlage cadenas coffre candado caja alarma")
    /// "The door is closed" is about its lock too.
    static let closed = set("closed shut zu geschlossen fermé fermée cerrada cerrado")
    /// A code beside one of these is a secret, in whatever order.
    static let places = networks.union(locks).union(set("""
        door doors gate gates garage \
        türe türen haustüre tor hoftor garagentor \
        porte portes portail grille puerta puertas portal portón garaje verja
        """))
    /// Only when the code is said to be for it: "the code for the office".
    static let devices = set("""
        entry entrance lift elevator bike building office house flat apartment cellar basement shed room gym parking store shop warehouse hall stairs \
        card cards phone voicemail laptop tablet computer printer copier sim bank account accounts app meeting call unlock box car van \
        eingang keller aufzug fahrrad gebäude büro wohnung haus lager karte handy konto drucker rechner reinkommen \
        entrée immeuble cave ascenseur bureau maison carte téléphone compte imprimante \
        entrada edificio ascensor oficina casa piso tarjeta móvil teléfono cuenta ordenador impresora
        """)
    /// "The code for the entry form" is a program.
    static let made = set("form forms page pages site website app plugin module service screen project team")
    /// "The key to it", "the secret of your bread"
    static let reasons = set("of to behind des der von zum zur de du del à")
    static let cannot = set("t cannot nicht pas no nobody niemand personne nadie"), comes = set("get getting come komm komme kommen kommt entre entrer entro entrar")
    static let troubles = set("nobody couldn niemand personne nadie reset changed set word wort mot palabra need brauchst braucht faut necesitas locked forgot forgotten details info data credentials t cannot nicht gesperrt vergessen daten pas bloqué oublié infos puedo bloqueada bloqueado olvidado datos")
    /// One gets into these with a name and a password.
    static let accounts = set("admin mail email correo courriel postfach calendar kalender account accounts portal printer laptop computer server vpn mailbox konto drucker rechner compte imprimante ordinateur cuenta impresora ordenador")
    static let links = set("for to on at of in with für fürs zum zur am an vom von der im mit pour de du des d para del al en con")
    static let articles = set("the a an your my our his her their this that new old same which every its der die das den dem ein eine einen einem dein mein euer unser le la l les un une votre ton mon notre el los las una tu su mi nueva esa esta")
    static let isAre = set("is s was are be ist war lautet est es era")
    static let again = set("again nochmal noch re")
    static let what = set("what whats which wie was welche welcher welchen welches quel quelle quoi lequel laquelle cuál cual qué que")
    static let how = set("how wie comment cómo como")
    /// "How big?", "wie schnell?"
    static let sizes = set("long often about big large small old fast slow high wide far deep heavy lange oft groß alt schnell hoch breit weit lang schwer grand vieux haut")
    static let sent = set("sent send sending text texted emailed get got receive received need geschickt schicke sende bekommen bekommst kriegst envoyé envoie reçu recevoir enviado mandado recibido recibes")
    static let typing = set("""
        type types typed enter entered press pressed punch dial tap input tippe tippst tippen eingeben eingibst gib gibst gebe drücke drückst drück drücken \
        tape tapes taper tapez compose composes composer composez appuie appuyez marca marcas marcar marque marco pulsa pulsas pulso pulse teclea tecleas tecleo
        """)
    /// "The other type", "la marca", "the input"
    static let nounMakers = articles.subtracting(["tu"]).union(set("other what any each of de autre otra otro both"))
    static let between = set(", in then the a and just first here there code please unten oben hier dann du die den le puis el luego 1")
    static let hash = set("hash raute sternchen dièse almohadilla asterisco asterisk star key button taste haken touche tecla botón")
    /// "How do we get in?"
    static let entering = set("""
        in into inside open opens unlock enter login disarm arm on online connect rein reinkommen hinein öffnen öffne aufmachen auf ins anmelden melde einloggen \
        entrer entre ouvrir ouvre ouvres connecte connecter entrar entro entramos abrir abro abre abres conecto conectar
        """)
    static let opening = set("open opener unlock abres abre abrir ouvres ouvrez ouvrir öffnen aufmachen aufsperren")
    static let using = set("put use nehme nehmen mets pongo uso")
    static let users = set("user username benutzer benutzername utilisateur usuario identifiant")
    /// What stands before the answer itself.
    static let leads = set("""
        yes yeah yep yup still always name user username sure oh uh uhm um ah hm okay ok well so right now then just got it sorry wait here i think have believe that this one there \
        ja klar noch immer benutzer äh ähm also na gut moment dann das die der den ich glaube glaub hab habe \
        oui toujours encore utilisateur alors bon ben euh voilà attends c ce le la les tiens sí si todavía siempre usuario claro bueno pues vale el los apunta \
        is s was es ist war est son take use try say says type enter press put punch dial nimm nimmst nehmt prends prenez tape tapez tapes toma tome usa pon marca marcas pulsa teclea
        """)
    static let with = set("in with mit avec con")
    static let joining = set("and then slash und dann et puis y luego")
    static let changing = set("set changed change reset switched went programmed")
    static let taking = set("take use try nimm nimmst nehmt prends prenez toma tome usa")
    static let giving = taking.union(set("says say shows show put type enter press dial has have need needs dice dices das dame dime dar decir pasas pasa pasar tienes tiene tengo tenemos pon pones poner meter metes mete necesito necesitas sagt sabes mandas manda mets mettez fais faites set used using picked chose programmed"))
    /// "All lower case", "with a capital K"
    static let spelling = set("""
        lower lowercase upper uppercase capital capitals caps small letters word words together exclamation underscore dash hyphen spelled \
        klein kleingeschrieben groß großem großgeschrieben geschrieben zusammen zusammengeschrieben ausrufezeichen \
        minuscule minuscules majuscule majuscules collé attaché minúscula minúsculas mayúscula mayúsculas junto
        """)
    /// What people answer with all day.
    static let ordinary = set("""
        thanks thank perfect great good fine cool lovely nice noted exactly correct true maybe later soon tomorrow today yesterday tonight morning evening monday tuesday wednesday thursday friday saturday sunday \
        nothing nobody everybody everyone somebody somewhere upstairs downstairs outside done fixed merged ready working works broken late early busy sick away home next last first second hello bye goodbye hang hold hey let look one two moment course \
        part ours yours mine own not only very really still always never cheaper better easy hard important much many more few lots safe open closed over back very also super pretty quite too \
        danke super genau gerne gern prima passt später morgen heute gestern montag dienstag mittwoch donnerstag freitag samstag sonntag nichts niemand alle oben unten draußen fertig richtig natürlich sofort gleich leider wichtig teuer besser \
        merci parfait parfaite demain hier aujourd lundi mardi mercredi jeudi vendredi samedi dimanche rien personne prêt bien sûr exact exactement entendu noté bonjour tard important mieux \
        gracias perfecto perfecta mañana hoy ayer lunes martes miércoles jueves viernes sábado domingo nada nadie listo lista bien exacto apuntado hola tarde luego importante mejor momento espera
        """)
    /// Each shows it by itself, or beside the next word.
    static let alone = set("mdp keypad lockbox digicode codeword codewort geheimwort geheimnummer geheimcode zahlenkombination tastenfeld sicherheitsfrage kartennummer")
    static let pairs = Set([
        "memorable word", "memorable information", "security word", "security question", "security questions", "code word", "safe word", "magic word", "secret word", "secret code", "secret number", "secret phrase", "secret answer",
        "card number", "recovery words", "backup words", "seed words", "twelve words", "backup key", "code secret", "mot secret", "palabra secreta", "código secreto", "die tan", "eine tan", "login details", "login info",
        "code pin", "maiden name", "combination lock",
    ])
    static let plainCodes = set("order product item part article post postal zip area country error status dress source legacy bar html css promo voucher color colour paint language exit response object machine byte existing dead clean shared open sample example test some more fire electrical health tax penal civil criminal morse time tracking serial batch")
    static let codeThings = set("review reviews base freeze quality complete completion coverage of conduct conducta conduite style owner owners path paths smell snippet snippets example examples editor generation postal source fuente barres barras promo couleur route travail civil penal vestimentaire vestimenta descuento réduction module moduls modul módulo programme programms programa")
    /// Beside one of these no code in the sentence is a secret.
    static let plainTalk = set("qr discount discounts percent rabatt remise descuento coupon repo git github commit commits merge merged deploy deployed compile refactor refactored bug bugs script parser function functions pr lint")
    static let programming = set("push pushed pushing write wrote written writing ship shipped run fix fixed review reviewed debug rewrite")
    static let loginThings = set("page pages screen screens button form forms flow flows issue issues bug bugs number numbers problem problems process window site times traffic")
    static let passwordThings = set("policy policies rule rules reset resets expiry expire expires length strength hashes hashing field page screen prompt flow form richtlinie")
    static let weak = set("weak strong bad easy default leaked reused old")
    static let pinThings = set("it this that them the a our your my down these those")
    static let pinKinds = set("drop dropped rolling bowling safety hair enamel lapel drawing en bois")
    static let keyKinds = set("api access secret private encryption recovery license licence wifi master signing ssh wpa backup")
    static let keyThings = set("""
        account accounts point points metric metrics question questions feature features contact contacts person people player players takeaway takeaways result results date dates finding findings \
        issue issues risk risks part parts role roles decision decisions stakeholder stakeholders message messages driver drivers difference customer customers client clients area areas figure figures number numbers \
        milestone milestones deliverable deliverables topic topics performance requirement requirements insight insights learning learnings factor factors goal goals piece visual art note notes thing things \
        value moment market markets partner partners user users component components member members idea ideas focus team
        """)
}
