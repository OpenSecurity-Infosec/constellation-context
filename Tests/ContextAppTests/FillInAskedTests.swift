@testable import ContextAI
import Foundation
import Testing

/// Short pieces of calls in which somebody asks for a code, a key or a login, or
/// says that there is one, and somebody else says what it is. All made up.
///
/// Each line is a piece: what must not go, and the turns with " / " between them.
extension FillInSecretsTests {
    private static let talk = [
        "Let us go over the plan first.", "The web app is in scope and payroll is not.", "We start on January 11 and it takes two weeks.", "Who writes the report?", "I do, with Priya.",
        "The call center is busy until eight.", "So we test after eight then.",
    ]

    private static func call(_ turns: [String]) -> Sample {
        let lines = turns.enumerated().map { i, words in String(format: "[00:%02d:%02d] ", i / 60, i % 60) + (i % 2 == 0 ? "Tom: " : "Ada: ") + words }
        return Sample("call | \nWeekly call\nwho writes the report\nwhen do we test\n\n## Transcript\n" + lines.joined(separator: "\n"))
    }

    @Test(arguments: asked.components(separatedBy: "\n")) func noAnswerGoes(piece: String) async throws {
        let parts = piece.components(separatedBy: " | "), around = (0..<12).map { Self.talk[$0 % 7] }
        let text = try #require(try await sent(Self.call(around + parts[1].components(separatedBy: " / ") + around)))
        #expect(text.range(of: parts[0], options: .caseInsensitive) == nil)
        // One mention costs a dozen turns at the most.
        #expect(turns(text) > 13)
    }

    /// Prices, counts, dates and code reviews: all of it goes, as it was said.
    @Test(arguments: harmless.components(separatedBy: "\n")) func allOfAHarmlessCallGoes(piece: String) async throws {
        let words = piece.components(separatedBy: " / "), text = try #require(try await sent(Self.call(words)))
        #expect(turns(text) == words.count)
        for turn in words { #expect(text.contains(turn), "\(turn)") }
    }

    private static let asked = """
    4417 | The gate has a code. / Which is? / It's 4417.
    4417 | For the gate you need a code. / Okay. / 4417, then push.
    4417 | What code do I need for the gate? / 4417 and then push.
    4417 | Which code opens the garage? / Take 4417.
    4417 | The door has a keycode, it's 4417.
    4417 | Do you know the door's code? / It's 4417.
    4417 | I need the code to open the safe. / Sure, 4417.
    4417 | How does the alarm work? / There's a code, 4417, and you have thirty seconds.
    4417 | There's an alarm, you have to put in the code. / Which one? / 4417.
    4417 | What's the PIN number? / It's 4417, I think.
    4417 | Der Code für die Haustür ist die 4417.
    4417 | Wie ist der Code vom Tor? / Das ist die 4417.
    4417 | An der Tür ist ein Zahlenschloss. / Und der Code? / 4417 und dann ziehen.
    4417 | Welchen Code brauche ich für die Tür? / 4417 und dann ziehen.
    4417 | Die Tür hat einen Code. / Welchen? / Nimm 4417.
    4417 | Pour la porte il faut un code. / Lequel ? / C'est 4417.
    4417 | Le code c'est 4417 pour la porte.
    4417 | C'est quoi le code de la porte ? / Alors, 4417 et tu pousses.
    4417 | C'est quoi le code du portail ? / Attends. / C'est le 4417.
    4417 | Quel est le code PIN ? / C'est 4417.
    4417 | El código de la puerta es el 4417.
    4417 | ¿Cuál es el código del portal? / Es el 4417.
    4417 | ¿Qué código tiene la puerta? / El 4417, y empujas.
    4417 | Para entrar hay un código. / ¿Cuál? / Es el 4417 y almohadilla.
    sunflower | What's the pass word? / Take sunflower.
    sunflower | They use a shared password. / Which one? / Oh, sunflower.
    sunflower | What do I log in with? / Your name, and the password's sunflower.
    sunflower | Can you send me the credentials? / Sure, tom and sunflower.
    sunflower | What are the login details? / tom and sunflower.
    sunflower | How do I log in? / User is tom, pass is sunflower.
    sunflower | What's the wifi key? / It's sunflower.
    sunflower | Is there a wifi code? / Yes, sunflower.
    sunflower | What's the network key? / sunflower.
    sunflower | What's the login for the portal? / tom, then sunflower.
    sunflower | I forgot my login. / It's tom and sunflower.
    sunflower | Do you have the logins? / Yes, tom and sunflower.
    sunflower | We need a password manager. / Yes. / Until then it's sunflower for all of them.
    sunflower | What is the secret word? / sunflower.
    sunflower | What is the safe word for the call centre? / sunflower.
    sunflower | There's a secret they ask you for. / Which? / sunflower.
    sunflower | What's the secret? / sunflower.
    sunflower | What's the token? / sunflower.
    Sonnenblume | Wie heißt das Passwort? / Sonnenblume, groß geschrieben.
    Sonnenblume | Hast du die Zugangsdaten? / Ja, Benutzer ist gast und dann Sonnenblume.
    Sonnenblume | Was ist das Kennwort für den Rechner? / Moment. / Sonnenblume.
    Sonnenblume | Wie komme ich ins WLAN? / Der Schlüssel ist Sonnenblume.
    Sonnenblume | Gibst du mir den WLAN-Schlüssel? / Sonnenblume, alles zusammen.
    Sonnenblume | Wie lautet die Losung? / Sonnenblume.
    Sonnenblume | Wie ist das Login? / Gast und Sonnenblume.
    tournesol | C'est quoi le mot de passe ? / tournesol.
    tournesol | Tu as les identifiants ? / Oui, invité et tournesol.
    tournesol | Le mdp du wifi ? / tournesol.
    tournesol | C'est quoi la clé wifi ? / tournesol en minuscules.
    tournesol | C'est quoi le code wifi ? / tournesol en minuscules.
    girasol | ¿Cuál es la contraseña? / girasol.
    girasol | ¿Me das la clave? / girasol.
    girasol | ¿Cuál es la clave del wifi? / girasol.
    girasol | ¿Tienes el usuario y la contra? / girasol.
    girassol | Qual é a senha do wifi? / girassol.
    girasole | Qual è la password? / girasole.
    zonnebloem | Wat is het wachtwoord? / zonnebloem.
    lantern orbit | The twelve words, do you have them? / For the wallet? / Yes, the seed. / lantern orbit velvet gravel piano sunset.
    lantern orbit | What's the seed? / lantern orbit velvet gravel piano sunset.
    lantern orbit | Did you write down the recovery words? / Yes, lantern orbit velvet gravel piano sunset.
    lantern orbit | Read me the seed phrase. / lantern orbit velvet gravel piano sunset.
    4111 1111 | What's the card number? / 4111 1111 1111 1111.
    4111 1111 | Can you read me the number on the card? / 4111 1111 1111 1111.
    737 | And the three digits on the back? / 737.
    737 | And the CVV? / 737.
    737 | What's the security code on the card? / It's 737.
    482913 | They text you a code. / Got it, 482913.
    482913 | I got a text with a code. / Read it to me. / 482913.
    482913 | Did the code come? / Yes, 482913 it says.
    482913 | What's the verification code? / 482913.
    482913 | Dial in and use the meeting passcode. / Which is? / 482913.
    482913 | What's the access code for the call? / 482913 and hash.
    482913 | What's the meeting ID and passcode? / 482913.
    5528 | We rented a storage unit. / How do we open it? / There's a pad on the wall, you punch in 5528.
    5528 | The bike shed is locked now. / Since when? / Since May. The number is 5528, turn it to the left.
    5528 | You'll need the code when you come late. / Which one is it? / 5528, same as last year.
    juniper | Can guests use the internet? / Sure, there's a password for that. / And? / Juniper, like the bush.
    juniper | What do I put in for the printer account? / Admin, and then juniper.
    juniper | The router wants a key. / It's juniper.
    marble fountain | They gave us a passphrase for the backup drive. / What is it? / Marble fountain, with a space.
    730114 | I'm at the bank page, it asks for a code. / It should be on your phone. / Ah, there. 730114.
    5528 | Wie komme ich am Samstag ins Büro? / Über den Hof, am Tor tippst du 5528.
    5528 | Der Schlüsselkasten hängt links. / Und wie geht der auf? / Mit 5528, dann drehen.
    Wacholder | Wie heißt denn das Passwort für den Drucker? / Das ist Wacholder, alles klein.
    Wacholder | Ich komme nicht ins Netz. / Der WLAN-Code ist Wacholder.
    5528 | Il y a un code pour l'ascenseur ? / Oui, 5528.
    5528 | Comment on ouvre la barrière du parking ? / Tu fais le 5528.
    genévrier | Tu peux me donner l'accès au portail client ? / Oui, c'est marie et genévrier.
    5528 | ¿Cómo entro en el garaje? / Marcas 5528 y esperas.
    enebro | ¿Qué contraseña tiene la tableta? / Enebro, todo junto.
    5528 | La caja fuerte tiene combinación nueva. / ¿Cuál es? / 5528.
    5528 | The cleaner can't get in on Sundays. / Give her the alarm code. / Remind me? / Five five two eight.
    5528 | My locker at the gym? / 5528, but the door sticks.
    6204 | There's a box with the keys next to the gate. / How do I open it? / Six two zero four.
    6204 | The security company needs a word and a code from you. / The code's 6204. / And the word? / Hazelnut.
    hazelnut | The security company needs a word and a code from you. / The code's 6204. / And the word? / Hazelnut.
    6204 | Did you get into the flat? / No, the keypad beeps at me. / Try 6204 again, slowly.
    6204 | What did we set the padlock to? / 6204, I believe.
    hazelnut | I can't get on the network upstairs. / Try hazelnut, no capitals.
    hazelnut | Which password did you pick for the booking site? / I went with hazelnut.
    hazelnut | Do you still have the wifi details? / Guest net, hazelnut.
    hazelnut | Tom's account got locked. / I set it back to hazelnut for now.
    559018 | The app wants the six numbers from the text message. / 559018.
    559018 | They texted me something, 559018, do you need that? / Yes, that's the login code.
    6204 | Wie geht das Garagentor auf? / Du gibst 6204 ein und wartest.
    6204 | Der Safe piept. / Hast du die 6204 genommen?
    6204 | Kannst du mir die Zahl fürs Schloss sagen? / Klar, 6204.
    Haselnuss | Welches Kennwort nimmst du beim Verein? / Immer Haselnuss.
    Haselnuss | Hast du den Zugang zum Portal? / Ja, Verein und dann Haselnuss.
    Haselnuss | Was gebe ich beim Router ein? / Haselnuss, mit zwei s am Ende.
    6204 | On entre comment le dimanche ? / Il y a un boîtier, tu tapes 6204.
    6204 | Tu te souviens du code du cadenas ? / 6204 je crois.
    6204 | Pour l'alarme, tu fais quoi ? / Je mets 6204 et j'attends.
    noisette | C'est quoi déjà le mot de passe de l'imprimante ? / Noisette, avec deux t.
    noisette | Pour se connecter au wifi ? / Tu prends le réseau invité et noisette.
    6204 | El portal se abre con un código. / Dímelo. / 6204.
    6204 | ¿Qué pongo en el teclado de la puerta? / 6204 y la almohadilla.
    avellana | ¿Me pasas la contraseña del correo? / Sí, avellana, con dos eles.
    avellana | ¿Cómo entro en la cuenta? / Usuario marta y clave avellana.
    3187 | Is the summer house open? / It has one of those locks with buttons. / And what are the buttons? / 3187, top to bottom.
    3187 | When you get to the barrier, there's a code to put in. / I had 3187 written down. / Yep, that one.
    3187 | The cabinet with the medicine is locked. / I know. / 3187 does it.
    3187 | I need to switch the alarm off when I leave. / Same code as the front, 3187.
    3187 | Can you let the plumber in? / Sure, what do I tell him? / Just the gate code, 3187.
    604215 | I'm logging in now. It wants a six-digit code. / I just got it on my phone, 604215.
    quillwort | I set up the tablet for the front desk. / With a password? / Yes, quillwort.
    quillwort | Can you remind me of the login for the calendar? / office, and the password's quillwort.
    quillwort | Nobody could get on the guest network yesterday. / We changed it to quillwort on Friday.
    silver kettle | The backup asks for a passphrase. / Silver kettle, I think. / Capital S?
    quillwort | Our Wi-Fi's called Mill Lane. / And to get on? / Quillwort.
    3187 | Der Hintereingang ist jetzt mit Code. / Aha, und der wäre? / Drei eins acht sieben.
    3187 | Am Tresor ist ein neues Zahlenschloss. / 3187, wie immer?
    Brunnenkresse | Kannst du dich am Rechner anmelden? / Nein, das Passwort stimmt nicht. / Es heißt jetzt Brunnenkresse.
    Brunnenkresse | Wie ist nochmal das WLAN hier? / Mühle Gast, und dann Brunnenkresse.
    3187 | La porte du local est fermée. / Il faut le code. / C'est 3187, ça n'a pas changé.
    cresson | J'ai perdu le mot de passe du compte. / Je l'ai remis à cresson.
    3187 | La alarma suena. / Mete el código, rápido. / ¿3187? / Sí.
    berros | ¿Cuál es la clave del ordenador nuevo? / Berros, en minúsculas.
    3187 | ¿Me abres el portón? / Hazlo tú, es 3187 y verde.
    4471 | The code came by post. / Read it out. / Four four seven one.
    4471 | What's on the sticker for the gate? / 4471 star.
    4471 | For the parking garage, do I need anything? / A code. I'll text it. It's 4471.
    4471 | The safe in room two, is it still 4471? / Yes.
    4471 | The bike lock is mine, just take it. / How? / Turn it to 4471.
    4471 | To unlock the shed you put in 4471 and pull.
    4471 | So the front desk gave me a new pin. / And? / 4471, easy one.
    clover | What's the word we say on the phone to the bank? / The code word is clover.
    clover | Do I need to log in for the slides? / Yes, user guest, clover.
    clover | Our password's still clover, isn't it?
    clover | How do we get on the wifi in the hall? / Mill Guest and the word is clover.
    clover | I reset your account. / To what? / Clover, change it later.
    clover | Is there a password on the file? / There is. / Go on. / It's the dog's name, Clover.
    4471 | Der Code vom Fahrradkeller, weißt du den noch? / 4471 glaube ich.
    4471 | Beim Aufzug musst du 4471 drücken.
    4471 | Die Alarmanlage will einen Code. / Welchen denn? / Den alten, 4471.
    Klee | Wie ist das Passwort fürs Netz? / Kleeblatt, ganz normal.
    Kleeblatt | Habt ihr die Zugangsdaten für die Seite? / Ja, Benutzer info, Kleeblatt.
    Kleeblatt | Fürs WLAN brauchst du nur ein Wort. / Welches? / Kleeblatt.
    4471 | Le portail est fermé le soir. / Et comment je rentre ? / Avec le 4471.
    4471 | Il me faut le code du coffre. / Note : 4471.
    trèfle | Le wifi demande un mot de passe. / Essaie trèfle, sans majuscule.
    trèfle | Tu as l'accès au compte ? / Oui, c'est jeanne, mot de passe trèfle.
    4471 | La puerta del garaje pide un número. / El 4471.
    4471 | ¿Te acuerdas del código de la alarma? / Creo que 4471.
    trébol | El wifi de abajo se llama Molino. / ¿Y la clave? / Trébol.
    trébol | No puedo entrar en el correo. / Usa trébol, la cambié ayer.
    8264 | We're at the barrier of the car park. / It wants a code from me. / Oh, 8264, then the green button.
    quartzlily | I can't reach the shared drive any more. / They reset your password on Monday. / To what? / quartzlily, no capitals.
    5093 | The bike shed has a new lock. / And how does it open? / With 5093.
    611984 | The bank just texted me. / Read me the code? / 611984.
    7718 | What do I tell the porter? / Nothing, there's a keypad on the left. / And? / 7718.
    marblefox | Guest wifi is called Harbour. / And the key? / marblefox, all one word.
    2946 | My voicemail wants a PIN. / They all start with 2946.
    4471 | Der Spind klemmt. / Hast du die Nummer noch? / Klar, 4471.
    birnenkuchen | Ich komme nicht ins WLAN. / Netzwerk ist Gast. / Und das Passwort? / birnenkuchen, klein geschrieben.
    9052 | Wie komme ich morgen ins Büro? / Am Tor den Code eingeben. / Welchen? / 9052.
    3380 | Die Alarmanlage piept, was mache ich? / Tipp 3380 ein, dann Raute.
    6127 | On arrive devant le portail. / Il y a un code ? / Oui, 6127.
    tournesol | Le wifi du bureau, c'est quoi ? / Le réseau c'est Atelier, le mot de passe tournesol.
    8405 | L'alarme sonne ! / Compose le 8405 et attends.
    girasol | No me deja entrar en el correo. / Prueba con girasol. / ¿Esa es la contraseña? / Sí.
    7236 | ¿Cómo abro el garaje? / Marca 7236 en el teclado.
    1597 | Hay una caja fuerte en el armario. / ¿Y la combinación? / 1597, pero gírala despacio.
    velvetotter | Can you share the staging login? / Sure. User is qa, and velvetotter.
    3862 | The lift won't go to the top floor. / You need the code, 3862.
    AB7K-22QX-91LM | I lost my phone, I need a recovery code. / Use AB7K-22QX-91LM.
    5836 | You'll find a little box screwed to the fence with the key inside. / Is it locked? / Yes, 5836.
    5836 | The co-working place is open at night for members. / Door's locked though, right? / Right, you put 5836 in and pull.
    5836 | My daughter set the alarm. / Great, do you know what she chose? / 5836, her birthday.
    5836 | Do you have the combination for the filing cabinet? / Left to 58, right to 36. / So 5836. / Yes.
    saffronlake | For the video portal you'll have to sign in. / With my own account? / No, use ours, it's team and saffronlake.
    saffronlake | The laptop's locked, what now? / Type saffronlake.
    saffronlake | Is the Wi-Fi password still the same? / They changed it. / Oh. / It's saffronlake these days.
    saffronlake | Hey, quick one, Netflix login? / mum's mail and saffronlake.
    290174 | It says enter the code we sent you. / Hold on. / 290174.
    290174 | The authenticator shows 290174. / Thanks, I'm in.
    5836 | Kannst du die Garage aufmachen? / Womit? / 5836 und die grüne Taste.
    5836 | Im Hotel steht der Safe im Schrank. / Und die Kombination? / Hab ich auf 5836 gestellt.
    Safransee | Der Drucker fragt nach einem Passwort. / Probier mal Safransee.
    Safransee | Wie melde ich mich im Portal an? / Mit deiner Mail und Safransee.
    5836 | Il faut taper quelque chose pour ouvrir la grille ? / Oui, 5836 et la touche verte.
    5836 | L'ascenseur demande un code. / Lequel ? / Le même que la porte, 5836.
    safranier | Je n'arrive pas à me connecter au réseau. / Le mot de passe a changé, c'est safranier maintenant.
    5836 | La taquilla tiene candado. / ¿Y cómo se abre? / Con el 5836.
    5836 | La puerta de abajo está cerrada. / Pon 5836 y entra.
    azafrán | ¿Cuál era la contraseña del portátil? / Azafrán, con acento.
    9317 | You need to badge in after seven. / I have no badge. / Then there's a code on the reader, 9317.
    9317 | How do I turn off the siren? / Punch 9317 and hit enter.
    9317 | The holiday flat has a key safe. / Number? / 9317, bottom row sticks.
    9317 | The garage opener lost its memory. / I programmed 9317 again.
    9317 | What's on the note by the alarm? / Nine three one seven.
    9317 | Do the cleaners know how to get in? / Yes, I told them 9317.
    mapletram | We share one account for the photo library. / And the password? / It's still mapletram, one word.
    mapletram | He can't open the zip file. / It has a password on it. / Tell him it's mapletram.
    mapletram | What's our support PIN, or word, or whatever? / The password is mapletram.
    mapletram | You'll need credentials for the ticket shop. / Got a pen. / Admin, mapletram.
    mapletram | The conference wifi, anyone? / Summit Guest, mapletram.
    661208 | Did you get a text from the bank? / Just now. / What does it say? / Your code is 661208.
    9317 | Der Keller ist abgeschlossen. / Mit Schlüssel? / Nein, Zahlenschloss, 9317.
    9317 | Ich steh vor der Schranke. / Drück 9317 und dann die Glocke.
    Ahorn | Wie war das Kennwort vom Kassensystem? / Ahorn, glaub ich.
    9317 | Comment désactiver l'alarme ? / Tu composes le 9317.
    érable | Il faut s'identifier sur le site. / Avec quoi ? / Le compte de Luc, mot de passe érable.
    9317 | ¿Me dejas la clave de la verja? / 9317.
    9317 | Hay que desactivar la alarma al entrar. / ¿Cómo? / Con 9317.
    arce | El usuario es taller y la contraseña arce.
    2068 | The rental car place left the key in a drop box. / And how do I open that? / The number's on your voucher, 2068.
    2068 | Is there anything on the back door? / Just a dial lock. / Set to? / 2068.
    2068 | When it beeps you have twenty seconds for the code. / Same as always? / Yep, 2068.
    2068 | Who knows the vault combination? / Only Ruth and me. It's 2068.
    2068 | Could you unlock the tool cabinet? / I don't have the number. / Ruth says 2068.
    2068 | They changed the door code again. / Not again. / It went from 1111 to 2068.
    2068 | Gate code? / Two zero six eight.
    2068 | The parking barrier needs a PIN after ten. / Ours ends in 68. / 2068, right.
    2068 | To arm the alarm, do I use the same digits? / Yes, 2068, then away.
    nettlebrook | My password manager is locked. / What's the master password then? / nettlebrook, I changed it last week.
    nettlebrook | The TV wants us to log in. / Put in the family mail and nettlebrook.
    nettlebrook | Which passphrase opens the archive? / Try nettlebrook with a capital N.
    nettlebrook | They ask for my mother's maiden name. / Say nettlebrook, that's what we put.
    nettlebrook | The shop admin locked me out. / I reset it, nettlebrook.
    nettlebrook | I'll read you the credentials. / Ready. / User store, password nettlebrook.
    nettlebrook | What did we agree on as the code word? / nettlebrook.
    nettlebrook | Router sticker says the key is nettlebrook.
    903355 | Your one time code is 903355, don't share it.
    2068 | Ich komm nicht in die Garage. / Hast du 2068 probiert?
    2068 | Welche Zahlen hat das Fahrradschloss? / Zwei null sechs acht.
    2068 | An der Seitentür ist ein Tastenfeld. / Was tippe ich da? / 2068 und den Haken.
    2068 | Der PIN fürs Tablet? / Immer noch 2068.
    Nesselbach | Wie lautet unser Passwort für die Cloud? / Nesselbach, ein Wort.
    Nesselbach | Das Gäste-WLAN hat jetzt ein neues Passwort. / Aha. / Nesselbach.
    Nesselbach | Login fürs Intranet bitte. / Benutzer gast, Passwort Nesselbach.
    2068 | Tu connais le code de l'immeuble ? / Je crois que c'est 2068.
    2068 | Le garage est verrouillé. / Tape 2068 sur le boîtier.
    2068 | Le coffre, c'est quelle combinaison ? / 20, 68. Donc 2068.
    ortie | On me demande un mot de passe pour le fichier. / C'est ortie, je crois.
    ruisseau | Quel est le mot de passe du portail RH ? / Je l'ai mis à ruisseau hier.
    2068 | ¿Qué número lleva el candado de la bici? / El 2068.
    2068 | El ascensor pide código los domingos. / Sí, 2068.
    2068 | La alarma pita. / Teclea 2068, corre.
    ortiga | ¿Me recuerdas la contraseña de la tienda? / Era ortiga, con minúscula.
    ortiga | No me acuerdo de la clave del wifi. / Es ortiga, mujer.
    2068 | ¿Cómo se abre la caja fuerte del hotel? / Con 2068 y la llave verde.
    7049 | The boiler room has its own code. / I only know the front one. / It's the front one backwards, 7049.
    7049 | Is the stairwell door on a timer? / No, code. / Hm? / 7049.
    7049 | The van's in the yard, how do I start it? / There's a PIN on the dash. / 7049 and then the button.
    kelpforest | The slides are behind a password. / Which is? / Same as the wifi, kelpforest.
    kelpforest | Log in as guest. / Password? / Leave it, no wait, it's kelpforest.
    kelpforest | The invoice PDF is encrypted. / What opens it? / The password kelpforest.
    7049 | Das Schloss am Schuppen hat vier Ziffern. / Weißt du sie? / 7049 müsste gehen.
    Seetang | Das Tablet will ein Kennwort. / Gib Seetang ein.
    7049 | La grille du jardin a un cadenas. / Le code, c'est toujours 7049 ?
    varech | Le mot de passe, tu l'as noté ? / Oui : varech.
    7049 | El garaje del edificio, ¿cómo entro? / Con el código 7049.
    algas | ¿Cuál es la clave de la impresora? / Es algas, todo minúsculas.
    """

    /// The value decides, whatever noun or adjective stands beside the word.
    @Test(arguments: valued.components(separatedBy: "\n")) func whatStandsWithAPasswordNeverGoes(piece: String) async throws {
        let parts = piece.components(separatedBy: " | "), around = (0..<12).map { Self.talk[$0 % 7] }
        let text = try #require(try await sent(Self.call(around + parts[1].components(separatedBy: " / ") + around)))
        #expect(text.range(of: parts[0], options: .caseInsensitive) == nil)
    }

    /// Passwords in general, and nobody says one: that turn stays here at the
    /// most, and nothing else is hidden.
    @Test(arguments: general.components(separatedBy: "\n")) func talkOfPasswordsCostsOneTurn(piece: String) async throws {
        let around = (0..<12).map { Self.talk[$0 % 7] }, words = piece.components(separatedBy: " / ")
        let text = try #require(try await sent(Self.call(around + words + around)))
        for turn in words.dropFirst() + around { #expect(text.contains(turn), "\(turn)") }
        #expect(turns(text) >= words.count + around.count * 2 - 1)
    }

    private static let valued = """
    sunflower | The credentials are tom and sunflower.
    sunflower | Credentials are tom, sunflower.
    sunflower | The credentials are from Kari. / Tom and sunflower.
    foxglove | The old passwords are foxglove and marigold.
    foxglove | The default passwords are foxglove and marigold.
    foxglove | We have weak passwords, foxglove and marigold for example.
    foxglove | They leaked passwords, foxglove was one of them.
    foxglove | Easy passwords. / Like what? / Well foxglove, on the server.
    foxglove | On the password screen you put foxglove.
    foxglove | In the password field you type foxglove and hit enter.
    foxglove | Password field: foxglove.
    foxglove | At the password prompt, foxglove, all lower case.
    foxglove | The password policy made us change it. / To what? / Foxglove, for now.
    foxglove | I forgot my password again. / Did you try foxglove? / Oh, that works.
    foxglove | Kari reset the password. / Hm, hang on. / We made it foxglove.
    foxglove | The router still has the default password. / Let me see. / You put in foxglove.
    foxglove | Foxglove. / Sorry? / That's the password.
    482913 | Here's the token. / 482913.
    482913 | Read me the token. / 482913.
    482913 | I need the token. / 482913.
    482913 | Give me the token please. / Sure, 482913.
    482913 | The token refreshed. / Okay, 482913.
    482913 | Ich brauche den Token. / 482913.
    4417 | I'll tell you the secret. / 4417.
    4417 | The building code is 4417.
    4417 | Building code is 4417, then push.
    4417 | The building code is new. / Right. / Now it's 4417.
    4417 | They sent me a one-time code. / 4417.
    4417 | The code of the linen closet is 4417.
    tinsel | What's the storage unit code? I'm standing outside right now. / Oh! It's tinsel.
    Cometa#53 | El código de la taquilla es Cometa#53. / Cometa#53, igual que antes.
    girasol | La clave es la de siempre, girasol.
    girasol | La clave de siempre, girasol.
    girasol | Cambié la clave. / ¿A cuál? / girasol.
    girasol | Olvidé la contraseña. / Vale. / Ahora es girasol.
    girasol | Las contraseñas viejas son girasol y romero.
    Distelkamp | Wir haben das WLAN-Passwort geändert. / Auf was? / Distelkamp.
    Distelkamp | Im Passwortfeld gibst du Distelkamp ein.
    Distelkamp | Ich habe das Passwort vergessen. / Tipp einfach Distelkamp ein.
    kastanie zitrone | Schreib die Wiederherstellungsphrase auf. kastanie zitrone lakritz bernstein kiefernzapfen löwenzahn.
    bruyère | J'ai encore oublié mon mot de passe. / Essaie bruyère.
    bruyère | La politique des mots de passe est absurde. / Du coup on a mis bruyère partout.
    bruyère carotte | Note bien la phrase de récupération. / Vas-y. / bruyère carotte lanterne velours gravier piano.
    """

    private static let general = """
    IT is changing the password policy next month. / Again? What now? / Fourteen characters minimum, and no more forced changes every ninety days. / That last bit is actually good news.
    Did you hit forgot password? / Yes, but the reset email never comes. / Check spam. If not, I'll ask support to reset it for you. / Thanks, please.
    I forgot my password again. / Typical. / I'll reset it later. / Fine. / Did Holm answer?
    Somebody shared a password in the chat. / Not good. / I told them off. / Good call.
    Weak passwords are the biggest problem, says the auditor. / No surprise. / He writes a report. / When?
    Die IT ändert nächsten Monat die Passwortrichtlinie. / Schon wieder? Was jetzt? / Mindestens vierzehn Zeichen. / Das ist eigentlich eine gute Nachricht.
    Hast du auf Passwort vergessen geklickt? / Ja, aber die Mail kommt nicht. / Schau im Spam. / Danke, bitte. / Ich hänge beim Angebot.
    L'informatique change la politique des mots de passe le mois prochain. / Encore ? Quoi cette fois ? / Quatorze caractères minimum. / C'est plutôt une bonne nouvelle.
    T'as cliqué sur mot de passe oublié ? / Oui, mais rien n'arrive. / Pardon, continue. / Regarde dans les spams.
    Informática cambia la política de contraseñas el mes que viene. / ¿Otra vez? ¿Qué cambia? / Catorce caracteres como mínimo. / Eso es buena noticia.
    ¿Pulsaste en he olvidado la contraseña? / Sí, pero el correo no llega. / Mira en el spam. / Gracias, por favor.
    """

    private static let harmless = """
    The website is slow again. / How slow? / Six seconds. I pushed new code last night. / Did it help? / Down to 2400 milliseconds. / Good, ship it.
    How much was the kitchen? / 14500, with the oven. / And the doors? / 3800 for all of them. / That's a lot.
    What did the garage quote come to? / 9200 for the roof and 1800 for the gate. / When do they start? / On May 6th. / Fine by me.
    Our key supplier is moving. / Where to? / Kiel. The key is that we order early. / How many boxes? / 4200, as last year. / Okay.
    We print 6000 flyers. / Who types up the text? / Lars does. The other type is thinner, 5400 for that. / Take the thin one.
    Is there a discount code for members? / Yes, ten percent off. / How many members are there? / 1350 now. / Nice.
    Der Code ist fertig. / Wer prüft ihn? / Mei, bis Freitag. / Wie viele Zeilen sind es? / 4800 ungefähr. / Gut.
    Was kostet das neue Tor? / 4600 mit Einbau. / Und die Tür? / 2300. / Dann machen wir beides.
    Der Schlüssel zum Lager hängt bei mir. / Gut. / Wir haben 1700 Stück da. / Reicht das bis Juni? / Ja, locker.
    Combien de visiteurs hier ? / 3200, un record. / La clé, c'est le programme. / Et le budget ? / 45000 pour la saison. / Parfait.
    Le code de la route change en mai. / Pour nous aussi ? / Oui, pour les 1200 camions. / D'accord.
    ¿Cuántas entradas se vendieron? / 2700 el sábado. / La marca quiere otra fecha. / ¿Cuál? / El 12 de mayo. / Vale.
    La clave es llegar temprano. / ¿A qué hora? / A las siete. / ¿Cuánto cuesta el salón? / 1900 por noche. / Muy bien.
    What's the secret of your bread? / Time, and good water. / How long? / Two days. We sell 1500 a week. / Wow.
    Who has the key to the hall? / Kari has it. / And the lights? / Next to the door on the left. / Thanks.
    The combination of blue and green works. / I like it too. / How many metres? / 1250 of the blue. / Order it.
    Can you pin the list to the board? / Done. / We have 2100 names on it. / Too many for one mail. / Then two.
    How do we get in the paper? / Call them, 555 0177. / And how many read it? / 88000 a day. / Good.
    The new login page is live. / How many logged in? / 4300 since Monday. / Any trouble? / No, all fine.
    Welche Farbe nehmen wir? / Ral 5015. / Und der Preis? / 1480, mit Lack. / Passt.
    What's the gate number? / B 14, boarding at 18:40. / And the flight? / LH1234. / See you there.
    How do we get people in on Sundays? / We open at ten. / How many come? / 1600 on a good day. / Fine.
    The door is 2100 millimetres high. / And the gate? / 3400 wide. / Order both.
    What do I put in the report? / The numbers for May. / 4700 visits, 310 orders. / Got it.
    The lock on the shed is broken. / What's a new one? / 45 euros. / Buy it.
    Our account manager is Priya. / What did she say? / 5200 for the year, less than before. / Good news.
    The press run starts tonight. / How many copies? / 7500, maybe 8000. / Great.
    Enter the hall from the left side. / How many chairs? / 1200 in rows. / Perfect.
    Which network shows the film? / The third one. / And who watches? / About 2300 people last time. / Hm.
    We use the same code as last year for the invoices. / Fine. / Total is 6800. / Pay it.
    Is the safety training done? / For 1450 of them. / And the rest? / In June.
    Is the password reset flow part of the test? / No, later. / And the portal? / Yes. / From when? / May 6th.
    Kommt der Drucker noch? / Ja, am Montag. / Was kostet er? / 1890 ohne Papier. / Gut.
    Geben wir die Zahlen weiter? / Ja, 5400 im Mai und 6100 im Juni. / An wen? / An Kari. / Mach ich.
    Wähl den blauen Stoff. / Wie viel brauchen wir? / 1300 Meter. / Oha.
    Das Tor ist gestrichen. / Und das Schloss? / Neu, 85 Euro. / Passt.
    On tape le texte ce soir. / Combien de pages ? / 1100 pour le tome un. / Aïe.
    La marque change de nom. / Pourquoi ? / Le mot de la fin, c'est le marché. / Et les ventes ? / 5600 en mai.
    On entre dans une phase calme. / Et les stocks ? / 3700, ça suffit. / Bien.
    La puerta nueva llega el martes. / ¿Y la ventana? / También. / ¿Cuánto es todo? / 2650 con montaje. / Bien.
    Marcamos un gol y ganamos. / ¿Cuánta gente había? / 9400, casi lleno. / Qué bien.
    El número de socios sube. / ¿A cuánto? / 3150. / Genial.
    Is the summer house free? / From July on. / How much a week? / 1150, plus cleaning. / Book it.
    The alarm clock on my phone is awful. / Mine too. / Did you see the numbers? / 2900 orders, a record. / Wow.
    We have a code of honour here. / Meaning? / Nobody sells for less than 1200. / Okay.
    Which door did they paint? / The green one. / What's left? / 3300 square metres of wall. / Ugh.
    I locked in the price. / At what? / 7800 for the lot. / Well done.
    What's the key takeaway? / People like it short. / How many answered? / 2450, more than in March.
    The bank wants a plan. / What do we put in? / 64000 for the new oven. / And rent? / 1900.
    Did the account close? / No, they stay. / What do they buy? / 5100 boxes a year. / Nice account.
    Who opens on Saturday? / Lars. The key is under the bench. / Good. / We expect 1800 guests.
    The gate at the airport changed. / To which? / A 22. / When do we board? / 17:35.
    We combine two lists. / Which? / Members and guests, 3600 in all. / Check them twice.
    Take the 4500 and leave the rest. / Of the bricks? / Yes. / Fine.
    Unser Schlüsselkunde zahlt spät. / Wie viel? / 7300 seit Mai. / Ruf an.
    Wie heißt das neue Lager? / Mühle. / Und die Fläche? / 2600 Quadratmeter. / Groß.
    Die Tür klemmt, sagt Kari. / Ich schau nach. / Wie viele Karten sind weg? / 1450 von 2000. / Gut.
    Was ist der Code auf dem Karton? / Ein QR-Code, der führt zur Seite. / Wie oft gescannt? / 3900 Mal. / Stark.
    On garde le même mot d'ordre. / Lequel ? / Moins, mais mieux. / Et la porte ouverte ? / 1700 visiteurs. / Bravo.
    Le code postal a changé. / Ah bon ? / Oui, 4417 maintenant. / Je note.
    ¿Qué entra en la caja? / Dos vasos. / ¿Cuántas cajas? / 2850 para mayo. / Vale.
    La cuenta es alta. / ¿De cuánto? / 1380 con las bebidas. / Pago yo.
    The lock costs more than I thought. / Oh? / 4500 with the door. / Leave it.
    We need an alarm for the shop. / Right. / I got two offers. / And? / 1850 and 2400. / Take the first.
    The router arrives on Monday. / Who sets it up? / Tom. / And the printer? / Also Tom.
    Can you get in touch with the shop on Mill Lane? / Sure. / They sold 3400 last year. / Impressive.
    The barrier at the river held. / How high was it? / 2300 millimetres. / Phew.
    I put the bike in the garage. / Good. / It has 4800 kilometres on it. / That much?
    We changed the date to Friday. / Why? / Kari is away. / Fine. / And the hall? / Same as before.
    Our wifi is slow today. / Same here. / Maybe the weather. / Ha. / Let's go on with the budget. / 75000, as planned.
    Tom's account is the biggest. / How big? / 5600 a month. / And the next? / Halden, 3900.
    The portal shows the wrong date. / Which one? / May 6th instead of June 6th. / I'll fix it.
    The safest way is by train. / When? / 14:05 from platform 3. / Okay.
    The team works in the open space. / How many desks? / 1200 square metres, no idea how many desks.
    Is the door open? / Yes. / Then come in, 2600 people are waiting. / Coming.
    We went to press at noon. / And? / 9000 copies are out. / Great.
    Der Alarm ging zweimal los. / Wegen was? / Staub. / Und die Rechnung? / 1240. / Autsch.
    Das Netz der Schulen wächst. / Auf? / 2300 Klassen. / Toll.
    Kari hat den Schlüssel abgegeben. / Wann? / Montag. / Und die Miete? / 1650 kalt.
    Le réseau de bus change. / Beaucoup ? / 48 lignes, 2100 arrêts. / Ah oui.
    On a trouvé la clé du succès. / Laquelle ? / Le bon prix, 2490. / Bravo.
    La red de tiendas crece. / ¿Cuántas son? / 140, y 3600 empleados. / Vaya.
    El código penal cambia en enero. / ¿Mucho? / Dos artículos. / Vale.
    La caja pesa 1200 gramos. / ¿Y el envío? / Gratis. / Perfecto.
    What is the login page made with? / React. / And who owns it? / Mei and Tom. / Good.
    Can we use the code from last year? / I think so. / It has 5200 lines. / Hm.
    The secret to a good call is a list. / Agreed. / Next point. / The hall in May. / It's booked.
    Can you put the 4471 bricks on the lorry? / Tomorrow. / Good.
    Our house in May: 2210 visitors. / And June? / 2540. / Nice.
    The new screen has no buttons. / How big is it? / 3200 by 1800. / Huge.
    Did we get the numbers? / Yes, 4471 people came, 310 more than last time.
    I need the measurements for the door. / 2050 by 900. / Thanks.
    The word on the street is that they close. / Who? / The mill. / Sad.
    Do they take cards? / Only cash. / And the tickets? / 1300 are gone.
    I'm in the lift. / We start with the roof then. / It takes 4200 tiles. / Okay.
    Is that the last number? / Yes, 3350. / Then we're done with May.
    Die Kombination aus Ruhe und Lage ist gut. / Und die Größe? / 1180 Quadratmeter. / Reicht.
    Der Aufzug steht. / Wieder? / Der Techniker kommt um 14:30. / Hoffentlich.
    Was drücken wir zuerst? / Die Karten. / Wie viele? / 2600. / Und dann die Plakate.
    On ferme la porte à huit heures. / Bien. / Il reste 1250 chaises. / Trop.
    Le mot de bienvenue, c'est toi ? / Oui. / Devant combien de gens ? / 1100. / Courage.
    La entrada es gratis. / ¿Y cuánta gente viene? / 1900 el año pasado. / Muchísima.
    El código de colores ya está. / ¿Rojo para mayo? / Sí. / ¿Y el papel? / 3200 hojas.
    I need the account data by Friday. / Who sends it? / Priya. / Good, 1400 rows I guess.
    I changed the calendar invite. / What's for lunch? / Pizza. / Great.
    The printer is broken again. / Who fixes it? / Marek. / And when? / Tomorrow.
    We closed the office door deal. / For how much? / 8200 for the whole floor. / Fair.
    The safe option is to wait. / How many people signed? / 2400. / That's plenty.
    The new laptop arrived. / Which model? / The Pro. / And the price? / 2400 euros.
    Our key hires are done. / How many? / Four. / And the budget? / 9500 a month.
    He pressed for a discount. / What did you offer? / 1250. / That's low.
    The gate opens at 1800. / Doors at 1930. / Then we set up at 1600.
    We ship the login page on Monday. / Who tests it? / Ines. / And the logo? / Jonas.
    Die Tür wird morgen gestrichen. / Wer macht das? / Jonas. / Und was kostet es? / 1200.
    Der Code ist fertig und getestet. / Wie viele Zeilen? / 4400. / Nicht schlecht.
    Der Drucker kostet 3400. / Und der Toner? / 1250 im Jahr.
    La porte est livrée jeudi. / Elle coûte combien ? / 1450. / D'accord.
    On a revu le code du module. / Et les tests ? / Il en manque 1200.
    La clave del proyecto es el equipo. / ¿Cuántos son? / Doce. / ¿Y el presupuesto? / 8500.
    La puerta nueva llega el lunes. / ¿Cuánto cuesta? / 1350. / Vale.
    We moved to building 4400. / Which floor? / The third. / Order number is 77120.
    The network event had 1200 guests. / Where was it? / Lisbon. / And next year? / Porto.
    My mail to the client bounced. / What address? / The old one. / Try Halden instead.
    We need two more people at the door. / For which night? / Friday. / Fine, 1800 tickets are out.
    The box office opens at noon. / How many seats? / 2200. / And the balcony? / Closed.
    The alarm company sent the bill. / How much? / 1340. / Same as last year.
    He entered the race late. / And? / Finished in 4210 seconds. / Not bad.
    The locker room gets new tiles. / Which ones? / Grey. / How many? / 1500.
    My phone died yesterday. / New one? / Yes, a used one. / Good price? / 2400 crowns.
    The key question is who pays. / Halden does. / All of it? / 7600, yes.
    We press the juice ourselves. / How much a day? / 1200 litres. / Oh wow.
    I opened an account with the mill. / Good terms? / Thirty days. / Flour is at 1150 a ton.
    They unlocked the budget. / Finally. / 48000 for this year. / And next? / Open.
    Das Büro zieht um. / Wohin? / Mühlweg 4400. / Und wann? / Im Juni.
    Die Kasse öffnet um zehn. / Wie viele Karten gibt es? / 1700. / Reicht.
    Das Netzwerk trifft sich am Montag. / Wer kommt? / Jonas. / Und Kari? / Auch.
    Die Karte vom Keller fehlt. / Ich zeichne eine neue. / Maßstab? / Eins zu 2500.
    La caisse est vide. / Encore ? / Il manque 1300. / On regarde demain.
    Le compte est bon. / Vraiment ? / Oui, 4800 en tout. / Super.
    On ouvre une deuxième porte. / Où ? / Au nord. / Et le devis ? / 3900.
    La cuenta la paga Marta. / ¿Cuánto es? / 2300. / Gracias, Marta.
    Abrimos otra puerta al patio. / ¿Cuándo? / En mayo. / ¿Metros? / 1100 de patio.
    El teclado del piano está roto. / ¿Quién lo arregla? / Iván. / Bien.
    The badge printer is out of ink. / Order some. / How many cartridges? / 1200 labels need two.
    The siren test is on Friday. / At noon? / Yes, 12:15. / Good.
    The flat costs 2150. / With heating? / Without. / Hm.
    We photograph the library. / How many books? / 6400. / That takes a while.
    Do you read the ticket numbers out? / Lars does. / 2300 this time.
    Can he open the file? / Yes, in the browser. / Good, 1100 rows.
    The conference has 1900 people. / Which hall? / The big one. / Nice.
    The support team is five people. / And the hours? / Eight to six. / Fine.
    We unlock the next phase in June. / Budget? / 37000. / Agreed.
    The bank opened a branch here. / Where? / Next to the mill. / Handy.
    Our site gets 5300 visits. / From where? / Search. / Good.
    We need new cards for the desk. / How many? / 1500. / Kari orders them.
    Der Keller ist trocken. / Und die Kosten? / 5600. / Puh.
    Das Kassensystem kommt im Mai. / Wer schult uns? / Ines. / Gut.
    Zieh die Zahlen von 2100 ab. / Warum? / Doppelt gezählt.
    Le site est en ligne. / Combien de visites ? / 1700 hier. / Pas mal.
    L'alarme incendie est testée mardi. / À quelle heure ? / Dix heures. / Noté.
    Hay que pintar la verja. / ¿De qué color? / Verde. / Son 1250 metros.
    El taller abre a las nueve. / ¿Y los sábados? / Cerrado. / Vale.
    We need the numbers for the bank. / Which? / Sales. / 73000 in May.
    The code in the app is old. / How old? / From 2019. / We rewrite it in May, 1200 hours.
    I can't get into the hall before ten. / Why? / Closed. / And how many chairs are in? / 1650.
    Nobody gets in without a ticket. / How many are sold? / 2750. / Good.
    We can't get the door before June. / What does it cost? / 1980. / Hm.
    Admin work eats my day. / How much? / Half of it. / Ask Priya.
    Can you reset the counter? / Done, Tom. / It was at 5600.
    The code reads the file twice. / That's slow. / 3400 milliseconds. / Fix it.
    Which code path is that? / The import. / It ran 1300 times.
    Who has access to the mill? / Kari and Lars. / And the yard? / Everybody.
    Ich komme nicht zur Tür, zu viele Kisten. / Wie viele? / 1250. / Schieb sie weg.
    Der Code läuft auf dem Server. / Wie schnell? / 2200 pro Sekunde. / Gut.
    On n'entre pas dans la salle avant midi. / Combien de places ? / 1480. / Bien.
    No entra más gente en la sala. / ¿Cuántos hay? / 1320. / Uf.
    Type the names into the list. / All 2400 of them? / Yes. / Ugh.
    Enter the 1800 rows by hand? / No way. / Lars has a script.
    The login numbers are up. / By how much? / 1400 since May. / Nice.
    Can we get in on the deal? / Maybe. / They want 6500 for a share.
    The account needs a new owner. / Who? / Jonas. / Tell him.
    We changed the account manager. / To whom? / Priya. / Good choice.
    """
}
