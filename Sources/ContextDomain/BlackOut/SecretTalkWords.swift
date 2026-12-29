/// The words that `SecretTalk` goes by, in English, German, French and Spanish.
extension SecretTalk {
    private static func set(_ list: String) -> Set<String> { SecretWords.set(list) }

    /// Whether these words name a password or a code.
    static func namesOne(_ words: [String]) -> Bool { SecretWords.firstTerm(words) { !unsure.contains($0) } != nil || words.contains { codes.contains($0) || logins.contains($0) || alone.contains($0) || networks.contains($0) } }

    static let numberWords = set("number nummer numéro número zahl")
    static let cards = set("card karte carte tarjeta")
    static let logins = set("login logins zugang zugänge accès accesos usuario username")
    static let keys = set("key schlüssel schluessel clé clef llave")
    /// Mostly something else than a secret.
    static let loose = set("secret secrets token tokens losung seed geheimnis secreto jeton wallet")
    /// "What's the key?", and "the key is sunflower"
    static let looseThings = keys.union(loose).union(set("pass contra clave login"))
    static let combinations = set("combination combinations combo kombination combinaison combinación")
    static let who = set("who whom wem where when wer wo wann qui où quand quién dónde cuándo")
    static let one = set("a ein einen un une")
    /// "Try the 4417": a number that is spoken of like a name.
    static let the = set("the die le el")
    /// The safe one is no safe.
    static let safeThings = set("option choice side place bet distance way mode area zone space driver house pair one and or bei")
    static let digits = set("digit digits chiffres dígitos ziffern stellen")
    static let codes = set("code codes authenticator combination combinations combo kode zahlencode kombination zahlenkombination combinaison código códigos codigo combinación")
    static let networks = set("wifi wlan router hotspot network netzwerk réseau")
    static let locks = set("barrier barrière schranke locked verschlossen abgeschlossen verrouillé alarme alarms lock locks locker lockers padlock lockbox vault safe keypad alarm schloss zahlenschloss spind tresor tresors schlüsselkasten schlüsselbox alarmanlage cadenas coffre casier candado caja taquilla alarma")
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
    static let isAre = set("is s was are be ist war lautet est était es era")
    /// "It's still X", "C'était pas X", "Probier mal X"
    static let fillers = set("it in there as still just again not now always only maybe perhaps like mal doch noch jetzt immer nicht nochmal einfach pas toujours encore plus maintenant simplement con mit with avec siempre todavía ahora no solo")
    static let to = set("to auf à a en por")
    /// "Mine was X"
    static let ones = set("one now jetzt maintenant ahora que should must might could would will muss sollte müsste doit devrait debe debería new neue neues alte nouveau nouvelle nueva nuevo vieja viejo eins mine ours yours unseres meins mío nuestra mienne nôtre")
    static let again = set("again nochmal noch re")
    static let what = set("what whats which wie was welche welcher welchen welches quel quelle quoi lequel laquelle cuál cual qué que")
    static let how = set("how wie comment cómo como")
    /// "How big?", "wie schnell?"
    static let sizes = set("long often about big large small old fast slow high wide far deep heavy lange oft groß alt schnell hoch breit weit lang schwer grand vieux haut")
    static let sent = set("sent send sending text texted emailed get got receive received need geschickt schicke sende bekommen bekommst kriegst envoyé envoie reçu recevoir enviado mandado recibido recibes")
    static let typing = set("""
        type types typed enter entered press pressed punch dial tap input tipp tippe tippst tippen eingeben eingibst gib gibst gebe drücke drückst drück drücken \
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
        is s was es ist war est son take use try say says type enter press put punch dial nimm nimmst nehmt prends prenez tape tapez tapes toma tome usa pon marca marcas pulsa teclea probier versuch essaie essaye essayez remets prueba
        """)
    static let with = set("in with mit avec con")
    static let joining = set("and then slash und dann et puis y luego")
    static let changing = set("set changed change reset switched went programmed geändert gesetzt zurückgesetzt changé remis mis cambié cambiado cambiamos cambiaron")
    static let taking = set("take use try nimm nimmst nehmt probier versuch gib prends prenez essaie essayez toma tome usa prueba pon")
    static let putting = taking.union(typing).union(set("says say put pon pones poner meter metes mete puse puso pusimos sagt dice mets mettez mis set used using picked chose made went programmed nehmen nahmen"))
    static let giving = putting.union(set("shows show has have get gets got uses bekommt bekommen kriegt nimmt reçoit utilise utilisent recibe recibimos usan need needs knows knew kennt sait sabe dices das dame dime dar decir pasas pasa pasar tienes tiene tengo tenemos necesito necesitas sabes mandas manda fais faites"))
    /// "All lower case", "with a capital K"
    static let spelling = set("""
        lower lowercase upper uppercase capital capitals caps small letters word words together exclamation underscore dash hyphen spelled \
        klein kleingeschrieben groß großem großgeschrieben geschrieben zusammen zusammengeschrieben ausrufezeichen \
        minuscule minuscules majuscule majuscules collé attaché minúscula minúsculas mayúscula mayúsculas junto
        """)
    /// What people answer with all day.
    static let ordinary = set("""
        thanks thank perfect great good fine cool lovely nice noted exactly correct true maybe later soon tomorrow today yesterday tonight morning evening monday tuesday wednesday thursday friday saturday sunday \
        nothing everything anything nobody everybody everyone somebody somewhere upstairs downstairs outside done fixed merged ready working works broken late early busy sick away home next last first second third hello bye goodbye hang hold hey let look one two moment course \
        part ours yours mine own not only very really still always never cheaper better easy hard important much many more few lots safe open closed over back also super pretty quite too \
        they them did does been being was were has had could would might got getting going gone went come coming came made makes make making take taken said say saying like know known mean means want wanted sounds seems feels fair enough sense worries problem problems \
        once twice four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen twenty thirty forty fifty sixty seventy eighty ninety hundred thousand million half couple several january february march april june july august september october november december \
        year years month months week weeks day days hour hours minute minutes time times ages ever anyway anymore already almost else instead perhaps somehow sometimes often yet again pardon sorry excuse hopefully whatever whenever \
        annoying typical excellent strict everywhere anywhere different difficult terrible horrible awful bad worse worst best big small long short new old slow fast quick simple ugly messy clean wild crazy funny weird strange silly stupid serious interesting useful useless boring right left full empty free cheap expensive possible impossible clear unclear sad happy glad afraid sure certain huge tiny normal usual standard secure insecure complicated painful ridiculous brilliant wonderful amazing awesome alright meaning \
        locked blocked stuck expired rotated shared leaked stolen reused disabled approved updated finished started needed supposed allowed gonna wanna ones bit lot kind sort stuff thing things people person team office rent deposit budget launch agreed whole both another other others neither either separate separately together unbelievable bold written record low high dead break weekend summer winter spring autumn holiday holidays classic progress news idea ideas luck job world life money cash school work house room meeting shame joke wrong same plenty none loads anytime cheers congrats welcome bless ouch phew sigh wow yikes oops huh ugh return \
        danke genau gerne gern prima passt später morgen heute gestern montag dienstag mittwoch donnerstag freitag samstag sonntag nichts niemand alle alles etwas nein hallo tschüss notiert haha erste ersten zweite dritte oben unten draußen fertig richtig natürlich sofort gleich leider wichtig teuer besser \
        jetzt schon wieder immer nie niemals mal eben halt eigentlich wirklich ziemlich echt gar sehr sowieso irgendwann manchmal oft bald vielleicht ungefähr ernsthaft endlich trotzdem deshalb deswegen nämlich hoffentlich \
        wir sie ihr mich dich uns euch mir dir hat hatte haben hast war waren wurde wurden kommt geht ging macht machen gemacht weiß wissen sagt gesagt klingt stimmt schade mist doof blöd nervig typisch schlecht schlimm gut gute guter neu neue alt alte kompliziert einfach schwer streng sicher unsicher langsam schnell billig kurz lang voll leer frei möglich klar egal komisch \
        gesperrt vergessen geändert abgelaufen gestohlen erledigt weg kaputt verstanden abgemacht einverstanden entschuldigung verzeihung zeichen woche wochen monat monate jahr jahre tag tage stunde stunden minuten eins zwei drei vier fünf sechs sieben acht neun zehn elf zwölf vierzehn fünfzehn zwanzig dreißig neunzig hundert tausend \
        januar februar märz juni juli oktober dezember leute büro ding sache sachen klassiker furchtbar toll geil krass quatsch unsinn wahnsinn unglaublich ernst serie frage idee glück pech geld pause arbeit schule haus zimmer termin urlaub herbst sommer frühling ende anfang mitte viele wenige wieso weshalb bloß tja ach puh uff autsch eingabe wegen seit bis ohne \
        merci parfait parfaite demain hier aujourd lundi mardi mercredi jeudi vendredi samedi dimanche rien personne prêt bien sûr salut allô fermé ouvert noté gênant exact exactement entendu bonjour tard mieux \
        plutôt désolé désolée encore déjà jamais toujours souvent parfois bientôt maintenant enfin aussi très trop peu beaucoup presque vite surtout voire assez tant pis sérieux dommage pareil logique pénible chiant ennuyeux compliqué facile difficile stricte dur bon bonne mauvais mauvaise nouveau nouvelle vieux vieille cher libre clair bizarre génial chouette nickel \
        ils elles nous vous moi toi lui eux avons avez ont était été fait faire dit dire sait vient viennent arrive marche bloqué bloquée oublié oubliée changé changée expiré volé fini compris semaine semaines mois année années jour jours heure heures caractères deux trois quatre cinq sept huit neuf dix onze douze quatorze quinze vingt trente cent mille gens équipe bureau chose choses truc trucs tout toute tous toutes séparé sur sous dans chez sans depuis ouf aïe oups zut entrée grave pourquoi parce crois pense idée horreur honte chance argent travail école maison réunion vacances hiver printemps automne fin début milieu incroyable classique dingue affreux volontiers \
        janvier février mars avril juin juillet août septembre octobre novembre décembre \
        gracias perfecto perfecta mañana hoy ayer lunes martes miércoles jueves viernes sábado domingo nada nadie listo lista exacto cierto tranquilo grande pequeño primera segunda tercera apuntado hola tarde luego importante mejor momento espera \
        otra otro otras otros vez veces perdón perdona perdone disculpa ahora ya nunca jamás siempre casi pronto quizá quizás también tampoco muy mucho mucha muchos poco poca pocos demasiado bastante todavía además incluso igual genial raro lástima pena menos mala malo buena bueno buen nuevo nueva viejo vieja fácil difícil lento rápido caro barato posible imposible claro estricto complicado pesado típico lógico \
        ellos ellas nosotros usted ustedes hemos han había sido hecho hacer dicho decir saben viene vienen llega llegan funciona entiendo entendido bloqueado bloqueada olvidado olvidada cambiado cambiada caducado robado terminado semana semanas mes meses año años día días hora horas minutos caracteres dos tres cuatro cinco seis siete ocho nueve diez doce catorce quince veinte treinta noventa cien mil gente equipo oficina cosa cosas acuerdo todo toda todos todas sobre desde hasta sin uf vaya madre intro hazlo creo pienso serio porque suerte dinero pausa trabajo escuela casa reunión vacaciones verano invierno primavera otoño principio medio increíble clásico vergüenza encantado \
        enero febrero marzo abril mayo junio julio agosto septiembre octubre noviembre diciembre
        """)
    /// The ends of adverbs: "apparently", "wahrscheinlich", "franchement".
    static let adverbs = ["ntly", "ally", "tely", "bly", "ously", "lich", "lichen", "weise", "ement", "emment", "amment", "aiment", "mente"]
    /// "Check spam", "Frag Kari": what to do, and no password.
    static let orders = set("""
        check ask click look wait call email mail message ping google restart reload refresh update install search find go come see watch leave stop start keep put forget remember remind ignore continue \
        schau schaut guck frag fragt klick klicke ruf warte geh komm mach macht lass such suche vergiss starte weiter \
        regarde regardez demande demandez clique cliquez attends attendez appelle appelez va viens vérifie laisse oublie continuez cherche redémarre \
        mira mirad pregunta haz llama espera ve ven revisa comprueba busca deja olvida sigue continúa reinicia
        """)
    /// Each shows it by itself, or beside the next word.
    static let alone = set("mdp keypad lockbox digicode codeword codewort geheimwort geheimnummer geheimcode zahlenkombination tastenfeld sicherheitsfrage kartennummer wiederherstellungsphrase wiederherstellungswörter phrasederécupération phrasederecuperation phrasedesécurité frasederecuperación frasederecuperacion frasedeseguridad frasedepaso")
    static let pairs = Set([
        "memorable word", "memorable information", "security word", "security question", "security questions", "code word", "safe word", "magic word", "secret word", "secret code", "secret number", "secret phrase", "secret answer",
        "card number", "recovery words", "backup words", "seed words", "twelve words", "backup key", "code secret", "mot secret", "palabra secreta", "código secreto", "die tan", "eine tan", "login details", "login info",
        "code pin", "maiden name", "combination lock",
    ])
    static let plainCodes = set("order product item part article post postal zip area country error status dress source legacy bar html css promo voucher color colour paint language exit response object machine byte existing dead clean shared open sample example test some more fire electrical health tax penal civil criminal morse time tracking serial batch")
    static let codeThings = set("review reviews base freeze quality complete completion coverage conduct honour honor ethics practice conducta conduite style owner owners path paths smell snippet snippets example examples editor generation postal source fuente barres barras promo couleur route travail civil penal vestimentaire vestimenta descuento réduction module moduls modul módulo programme programms programa")
    /// Beside one of these no code in the sentence is a secret.
    static let plainTalk = set("qr discount discounts percent rabatt remise descuento coupon repo git github commit commits merge merged deploy deployed compile refactor refactored bug bugs script parser function functions pr lint")
    static let programming = set("push pushed pushing write wrote written writing ship shipped run fix fixed review reviewed debug rewrite")
    static let loginThings = set("page pages screen screens button form forms flow flows issue issues bug bugs number numbers problem problems process window site times traffic")
    /// What goes with passwords that everybody has, and none of them is said.
    static let talk = set("""
        policy policies rule rules reset resets expiry expire expires expired length strength hashes hashing manager managers forgot forgotten training \
        richtlinie richtlinien regel regeln vergessen abgelaufen zurücksetzen ändern changer cambiar politique politiques règle règles oublié expiré réinitialiser réinitialisation gestionnaire \
        política políticas regla reglas caducado caducada olvidado olvidada olvidé restablecer gestor
        """)
    /// The same, right behind the word.
    static let things = set("field page screen prompt flow form email mail link links change changes meeting protection security audit hygiene safe vault app entry team reuse sharing")
    static let many = set("passwords passwörter kennwörter motsdepasse contraseñas credentials creds")
    /// Somebody wants one, or has it for somebody.
    static let needing = set("need needs here ask asks wants brauche brauchst brauchen hier voici voilà faut demande fragt verlangt will dame dime pásame aquí pide necesito necesitas necesitamos")
    static let having = set("there gibt hay have got know remember hast habt kennst weißt weisst as avez connais sais tienes tenéis sabes recuerdas")
    static let handing = set("give tell read text send share spell show gib gibst sag sagst lies liest schick schickst nenn nennst donne donnes dis lis envoie envoies das dices mandas pasas lees")
    static let persons = set("me us you mir uns dir euch nous te moi nos")
    static let which = set("which one welches welcher welche welchen zwar lequel laquelle cuál")
    /// Loose words that are enough as the name of a column: "Token".
    static let columns = set("secret secrets token tokens pass secreto secretos geheimnis jeton")
    /// "Mot de passe", without its gaps.
    static let phrases = set("motdepasse motsdepasse phrasedepasse phrasederécupération phrasederecuperation phrasedesécurité frasederecuperación frasederecuperacion frasedeseguridad frasedepaso")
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
