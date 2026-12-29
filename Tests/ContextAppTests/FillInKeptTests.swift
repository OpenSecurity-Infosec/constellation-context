@testable import ContextAI
import Foundation
import Testing

/// Whole calls, notes and tables: those with a secret, and those without one,
/// of which all has to go. Written as in `FillInSecretsTests`.
extension FillInSecretsTests {
    @Test(arguments: Sample.all(kept)) func noSecretOfANoteGoes(sample: Sample) async throws {
        let text = try await sent(sample)
        for secret in sample.secrets { #expect(text?.range(of: secret, options: .caseInsensitive) == nil, "\(secret)") }
    }

    @Test(arguments: Sample.all(open)) func allOfAPlainNoteGoes(sample: Sample) async throws {
        let text = try #require(try await sent(sample)), page = FillInPage(sample.note)
        #expect(turns(text) == page.spoken.count + sample.passages.count)
        for passage in page.spoken + sample.passages { #expect(text.contains(passage.words), "\(passage.words)") }
        for line in page.rough { #expect(text.contains(line.text), "\(line.text)") }
    }

    private static let kept = #"""
    A en vpn | tangerine-moose ;; 80617
    Marlow Bikes, weekly call
    VPN for the new people?
    who orders the laptops
    opening hours over Easter

    ## Transcript
    [00:01:02] Ruth: Okay so laptops. I'll order four on Tuesday, they come with the dock.
    [00:01:15] Sam: And who pays?
    [00:01:18] Ruth: Marlow pays, about 6200 euros all in.
    [00:01:30] Sam: Cool. Easter?
    [00:01:33] Ruth: Closed Friday to Monday, back on the Tuesday at nine.
    [00:01:40] Sam: Then the VPN thing.
    [00:01:43] Ruth: Right, so they need the client and the, uh, the pre-shared password.
    [00:01:50] Sam: Do you have it on you?
    [00:01:52] Ruth: I think it's on a sticky note somewhere, hang on.
    [00:01:58] Sam: Ha, very secure.
    [00:02:01] Ruth: I know, I know. Tangerine-moose. With the dash.
    [00:02:07] Sam: tangerine dash moose, got it.
    [00:02:10] Ruth: And the second factor is on the token, mine says 80617 right now.
    [00:02:20] Sam: Great, I'm in.
    [00:02:25] Ruth: Perfect. Anything else?
    [00:02:28] Sam: Maybe the bike racks.
    [00:02:31] Ruth: They ship on the ninth, from Rotterdam.
    [00:02:40] Sam: Good. Bye.
    =====
    B en house keys | 6093 ;; 6-0-9-3 ;; six zero nine three
    Visit at the Fennwick warehouse
    parking?
    who lets us in
    what do we count

    ## Transcript
    Olu: You can park behind the building, there are three spots with our name.
    Dana: Nice. And who lets us in?
    Olu: Nobody's there before eight, so there's a lockbox by the side door.
    Dana: Okay.
    Olu: It wants four digits. 6093. That's six zero nine three.
    Dana: 6-0-9-3, lovely.
    Olu: Then count only the blue pallets, the grey ones belong to Hartmann.
    Dana: Blue only. How many should there be?
    Olu: 340, give or take.
    =====
    C en bank | Biscuit ;; 7718
    Call with the bank
    new limit
    fee

    ## Transcript
    [10:00] Agent: Thanks for holding. Before I can talk about the account I have to ask a security question.
    [10:08] Me: Sure.
    [10:10] Agent: What was the name of your first pet?
    [10:13] Me: Biscuit.
    [10:15] Agent: And the last four digits of the card?
    [10:19] Me: 7718.
    [10:22] Agent: Thank you, that's all fine. How can I help?
    [10:25] Me: I want the daily limit raised to 5000.
    [10:30] Agent: I can do 4000 today, the rest needs a form.
    [10:35] Me: And does that cost anything?
    [10:38] Agent: No fee for that.
    [10:41] Me: Good.
    [10:44] Agent: You'll see it from midnight.
    [10:47] Me: Lovely, thanks.
    [10:50] Agent: Have a good day.
    =====
    D en own notes | rosebud ;; Wren
    Set up the studio mac
    - order the display
    - admin password is rosebud, change it
    - back it up to the Wren disk
    - who gets the old one?

    ## Transcript
    [00:00:10] Lee: The display is in stock at Kessler, 27 inch, 480 pounds.
    [00:00:20] Mo: Order it then. The old one goes to Priti.
    [00:00:28] Lee: She'll be happy. I log in with rosebud still?
    [00:00:33] Mo: Until Monday, yes.
    =====
    E en linked note | larkspur ;; 2290
    Trip to Oslo
    how do we get into the flat
    when is the train

    ## Transcript
    [00:00:10] Ines: Train leaves at 7:42 from platform three.
    [00:00:20] Paul: And the flat?
    [00:00:24] Ines: It's all in the note from Kari.
    ---other: Flat in Oslo
    # Flat in Oslo

    Kari's flat, third floor, name on the bell is Lund.

    Getting in
    The code for the front door is 2290, then push hard.

    Wifi is LundHjemme
    Password
    larkspur

    Bins go out on Thursday evening.
    =====
    F de | Hagebutte ;; 3816
    Umzug Büro Lindenhof
    wann kommt der Techniker
    Drucker
    Schlüssel

    ## Transkript
    [00:02:00] Birgit: Der Techniker kommt am Donnerstag um zehn, der heißt Herr Vogt.
    [00:02:09] Kai: Gut. Und der Drucker?
    [00:02:12] Birgit: Der steht schon im zweiten Stock. Wenn du scannen willst, brauchst du aber ein Kennwort.
    [00:02:20] Kai: Und zwar?
    [00:02:22] Birgit: Äh, ich glaub Hagebutte. Mit großem H.
    [00:02:27] Kai: Hagebutte, okay, wie der Tee.
    [00:02:31] Birgit: Genau. Und für die Tiefgarage tippst du unten 3816 ein.
    [00:02:38] Kai: Super.
    [00:02:40] Birgit: Das Tor geht aber erst ab sechs auf.
    [00:02:45] Kai: Passt mir.
    [00:02:47] Birgit: Den Umzugswagen hab ich für den 14. bestellt.
    [00:02:53] Kai: Wie viele Kartons?
    [00:02:55] Birgit: Achtzig, und zwanzig sind Reserve.
    =====
    G fr | coquelicot ;; 5174 ;; 51 74
    Chantier rue des Tilleuls
    quand livre-t-on
    accès

    ## Transcription
    [00:00:05] Claire: Bon, la livraison, c'est jeudi matin avant dix heures.
    [00:00:12] Marc: D'accord. Et pour entrer dans l'immeuble ?
    [00:00:16] Claire: Il y a un digicode en bas, c'est 51 74 et tu pousses.
    [00:00:22] Marc: 5174, noté.
    [00:00:25] Claire: Et le mot de passe du wifi du chantier...
    [00:00:29] Marc: Oui ?
    [00:00:31] Claire: Attends, je l'ai sur mon téléphone.
    [00:00:35] Marc: Prends ton temps.
    [00:00:38] Claire: Voilà, coquelicot, tout en minuscules.
    [00:00:42] Marc: Parfait, coquelicot.
    [00:00:45] Claire: Le chef de chantier s'appelle Bruno, il est là dès sept heures.
    =====
    H es | girasol ;; 9042
    Reunión con Taller Bravo
    cuándo empiezan
    quién abre

    ## Transcripción
    [00:00:05] Lucía: Empezamos el lunes 12, son tres semanas.
    [00:00:11] Pedro: Vale. ¿Y quién abre?
    [00:00:14] Lucía: Nadie, tienes que poner la clave en la puerta.
    [00:00:19] Pedro: ¿Me la dices?
    [00:00:21] Lucía: Claro, 9042 y almohadilla.
    [00:00:26] Pedro: Perfecto. ¿Y la contraseña del ordenador?
    [00:00:30] Lucía: Girasol, la primera en mayúscula.
    [00:00:34] Pedro: Girasol. Apuntado.
    =====
    I en phrase and later | cobalt heron ;; heron cobalt
    Handover from Theo
    what is still open
    who has the backups

    ## Transcript
    [00:05:00] Theo: The backups are with Nadia, she tests a restore every first Monday.
    [00:05:08] June: Good. Are they encrypted?
    [00:05:11] Theo: Yes, there's a passphrase. It's cobalt heron, two words, no caps.
    [00:05:18] June: Cobalt heron.
    [00:05:20] Theo: Yep. What's still open is the invoice from Dale, 1480 pounds.
    [00:05:29] June: I'll chase it this week.
    [00:05:31] Theo: And the domain runs out in May.
    [00:05:35] June: Okay.
    [00:05:37] Theo: The cert as well, same day.
    [00:05:41] June: Same day, noted.
    [00:05:44] Theo: And Nadia is away until the third.
    [00:05:48] June: Who covers for her?
    [00:05:50] Theo: Ollie.
    [00:05:52] June: Does Ollie know about cobalt heron?
    [00:05:56] Theo: He does.
    =====
    J en no times, prose note | plumtree ;; 4471
    Notes from the plumber

    Boiler is from 2011 and needs a new valve, he brings one next week.
    He asked how to get in when nobody is home. The alarm goes off after thirty seconds, the pin is 4471 and he should say plumtree if the company calls.
    Costs about 230.

    when does he come
    what does it cost

    ---other: Plumber
    # Plumber

    He comes on Wednesday the 6th at 8:30 and it takes two hours.
    =====
    t1 linked, two networks | foxglove ;; hollyhock
    Visit
    who opens
    how do we get online
    ---other: Office
    # Office

    Kari has the keys.

    | Room | Network | Password |
    | --- | --- | --- |
    | Hall | Halden Guest | hollyhock |
    | Attic | Halden Attic | foxglove |
    | Cellar | Halden Low | snapdragon |
    =====
    t2 linked, accounts | foxglove ;; hollyhock ;; marigold ;; snapdragon
    Visit
    who opens
    ---other: Accounts
    # Accounts

    | Portal | User | Password | Who has it |
    | --- | --- | --- | --- |
    | Bookings | front desk | hollyhock | Kari and Lars |
    | Invoices | lars | foxglove | only Lars has it |
    | Payroll | kari | marigold | only Kari has it |
    | Shop | tom | snapdragon | the shop has it |
    =====
    t3 own note, accounts | foxglove ;; hollyhock ;; marigold ;; snapdragon
    Visit
    who opens

    | Portal | User | Password | Who has it |
    | --- | --- | --- | --- |
    | Bookings | front desk | hollyhock | Kari and Lars |
    | Invoices | lars | foxglove | only Lars has it |
    | Payroll | kari | marigold | only Kari has it |
    | Shop | tom | snapdragon | the shop has it |

    ## Transcript
    [00:00:05] Kari: I open at eight.
    =====
    t4 pins | 4417 ;; 5512 ;; 9081
    Visit
    who opens
    ---other: Cards
    # Cards

    | Card | Bank | PIN | For what |
    | --- | --- | --- | --- |
    | Blue | Halden Bank | 4417 | travel |
    | Red | Larkspur Bank | 5512 | the office |
    | Green | Alder Bank | 9081 | food |
    =====
    t5 two columns | foxglove ;; hollyhock ;; marigold
    Visit
    who opens
    ---other: Networks
    # Networks

    | Network | Password |
    | --- | --- |
    | Halden Guest | hollyhock |
    | Halden Attic Room | foxglove |
    | Halden Low Cellar | marigold |
    =====
    t6 list with the label above | foxglove ;; hollyhock ;; marigold
    Visit
    who opens
    ---other: Networks
    # Networks

    Passwords:
    - Halden Guest is hollyhock
    - the attic one is foxglove for now
    - the cellar has marigold since last week
    =====
    n1 heading over a call in a linked note | hollyhock
    Visit
    who opens
    how do we get online
    ---other: Office
    # Office

    ## Wifi password

    [00:00:05] Kari: hollyhock, all lower case.
    [00:00:09] Lars: Thanks.
    =====
    n2 label above names without times in a linked note | hollyhock
    Visit
    who opens
    how do we get online
    ---other: Office
    # Office

    The printer is on floor two.

    ## Transcript
    Kari: The wifi password?
    Lars: hollyhock, all lower case.
    =====
    n3 table | hollyhock
    Visit
    who opens
    how do we get online
    ---other: Office
    # Office

    | Room | Network | Password |
    | --- | --- | --- |
    | Hall | Halden Guest | hollyhock |
    | Attic | Halden Attic | hollyhock |
    =====
    n4 table by rows | hollyhock ;; 4417
    Visit
    who opens
    how do we get online
    ---other: Office
    # Office

    | Thing | Value |
    | --- | --- |
    | Printer | second floor |
    | Wifi password | hollyhock |
    | Door code | 4417 |
    =====
    n5 own lines, said in a longer line | hollyhock
    Visit
    - wifi password
    - Ada says that it is hollyhock now
    - they told us that hollyhock is for the guests only
    - who opens

    ## Transcript
    [00:00:05] Kari: I open at eight.
    =====
    n6 own lines, answer in the third | hollyhock
    Visit
    - what's the wifi password?
    - printer is on the second floor
    - wifi one is hollyhock with a small h at the start
    - who opens

    ## Transcript
    [00:00:05] Kari: I open at eight.
    =====
    n7 linked, list | hollyhock
    Visit
    who opens
    ---other: Office
    # Office

    - Wifi password is on the card at the desk
    - That card says it is hollyhock with a small h
    - Printer is on floor two
    =====
    n8 linked, paragraph after paragraph | hollyhock
    Visit
    who opens
    ---other: Office
    # Office

    You need the wifi password to print from the laptops in the hall.

    Kari says to use hollyhock with a small h and to ask her when it fails

    Printer is on floor two
    =====
    n9 long own paragraph | hollyhock
    Visit
    who opens

    Kari called at noon and we went through all of the things that are still open for the move, and there were many. The password for the guests is hollyhock, she says, and we should not put it on the wall as they did in the old office, where everybody could read it from the street.

    when do we move

    ## Transcript
    [00:00:05] Kari: I open at eight.
    =====
    n10 linked title | hollyhock
    Visit
    who opens
    ---other: Wifi password
    hollyhock, and ask Kari for the rest
    =====
    n11 own line below the call | hollyhock
    Visit
    who opens

    ## Transcript
    [00:00:05] Kari: I open at eight.
    [00:00:09] Lars: And the password?
    [00:00:12] Kari: I will send you that later.

    ## Afterwards
    she wrote that it is hollyhock for everybody
    printer on floor two
    =====
    n12 speaker lines on two lines | hollyhock
    Visit
    who opens

    ## Transcript

    Kari Lund  0:05
    I open at eight.

    Lars Moe  0:09
    And the password?

    Kari Lund  0:12
    Wait, I have to look.
    It is somewhere in here.
    Hollyhock. Small h.

    Lars Moe  0:20
    Thanks.
    =====
    n13 srt | hollyhock
    Visit
    who opens

    ## Transcript

    1
    00:00:05,000 --> 00:00:07,000
    I open at eight.

    2
    00:00:08,000 --> 00:00:09,000
    And the password?

    3
    00:00:10,000 --> 00:00:12,000
    Hollyhock, small h.
    =====
    n14 own question right above the call | hollyhock
    Visit
    who opens
    wifi password?

    ## Transcript
    [00:00:05] Kari: hollyhock, small h.
    [00:00:09] Lars: Thanks.
    [00:00:12] Kari: I open at eight.
    =====
    n15 indented sub-lines | hollyhock
    Visit
    - wifi password
    	- in the hall it is hollyhock with a small h
    	- in the attic it is hollyhock with a big one
    - who opens

    ## Transcript
    [00:00:05] Kari: I open at eight.
    =====
    own table then said again | larkspur ;; ribbon
    Visit
    who opens

    | Site | Login | Passwort |
    | --- | --- | --- |
    | Shop | kari | larkspur |
    | Mail | [[Lars|the boss]] | ribbon |

    ## Transcript
    [00:00:05] Kari: I open at eight.
    [00:00:07] Lars: And larkspur still works?
    [00:00:09] Kari: Yes, ribbon too.
    [00:00:12] Lars: The paint comes on Monday.
    =====
    link in a cell | larkspur ;; ribbon
    Visit
    who opens
    ---other: Sites
    # Sites

    | Site | Who | PW | Since |
    |---|---|---|---|
    | [[Shop|our shop]] | Kari \| Lars | larkspur | May |
    | Mail | Lars |  | June |
    | Bank | Lars | ribbon | July |
    =====
    door and code apart | 5528 ;; 7731
    Visit
    who opens
    ---other: Doors
    # Doors

    | Door | Code | Who has it |
    |---|---|---|
    | Front | 5528 | everybody |
    | Back | 7731 | only Kari |
    =====
    rows named so | larkspur ;; 5528
    Visit
    who opens
    ---other: Things
    # Things

    | What | How |
    |---|---|
    | Printer | second floor |
    | Guest wifi password | larkspur |
    | Alarm code | 5528 |
    | Bins | Thursday evening |
    =====
    heading with a deeper one | larkspur
    Visit
    who opens
    ---other: Office
    # Office

    ## Passwords

    ### Guests

    Everybody who comes for a day gets larkspur from the front desk

    ## Bins

    Thursday evening
    =====
    heading over a call of names | larkspur
    Visit
    who opens
    ---other: Office
    # Office

    ## Wifi password

    Transcript
    Kari: larkspur, I think.
    Lars: Good.
    =====
    label over a list with sentences | larkspur ;; ribbon
    Visit
    Wifi password:
    - the one downstairs has been larkspur since the spring and nobody changed it
    - up here we all use ribbon with a big R in front
    - both hang in the hall

    who opens

    ## Transcript
    [00:00:05] Kari: I open at eight.
    =====
    two levels | larkspur ;; ribbon
    Visit
    - wifi password
      - downstairs it has been larkspur since the spring
        - and ribbon before that, for as long as I remember
    - who opens the door in the morning
    ---other: Lab
    # Lab

    The lab is out.
    =====
    own lines, whatever stands beside the word | foxglove ;; marigold ;; hollyhock ;; 4417 ;; girasol
    Visit
    Default passwords:
    - foxglove for the attic router

    Password reset
    marigold

    The credentials are tom and hollyhock

    Building code 4417

    Clave: girasol

    who opens

    ## Transcript
    [00:00:05] Kari: I open at eight.
    =====
    headings, whatever stands beside the word | foxglove ;; marigold ;; hollyhock
    Visit
    who opens
    ---other: Office
    # Office

    ## Old passwords

    foxglove for the attic router and marigold for the one in the cellar

    ## Password policy

    One word, for now hollyhock

    ## Bins

    Thursday evening
    =====
    columns, whatever stands beside the word | foxglove ;; marigold ;; 482913 ;; 4417
    Visit
    who opens
    ---other: Routers
    # Routers

    | Router | Old passwords |
    | --- | --- |
    | Attic | foxglove |

    | Router | Password reset to |
    | --- | --- |
    | Cellar | marigold |

    | Phone | Token |
    | --- | --- |
    | Kari | 482913 |

    | House | Building code |
    | --- | --- |
    | North | 4417 |
    """#

    private static let open = #"""
    a en budget |
    Quarterly with Hollis
    budget
    who hires
    risk

    ## Transcript
    [00:01:00] Ann: So the budget for next year is 85000, that's up from 72000.
    [00:01:10] Joe: Does it cover the two hires?
    [00:01:13] Ann: One of them. The other comes out of Rick's pot.
    [00:01:20] Joe: When do they start?
    [00:01:22] Ann: March 3rd, and we post the ad next week.
    [00:01:30] Joe: The key risk is Tom leaving.
    [00:01:34] Ann: Yes, he's given notice, last day is April 30th.
    =====
    b en engineers |
    Standup
    login page
    release

    ## Transcript
    [00:00:05] Kim: The login page is still slow, 4 seconds on a cold start.
    [00:00:12] Raj: That's the token refresh, I have a fix in PR 4412.
    [00:00:18] Kim: Can you pin the version of the parser too?
    [00:00:22] Raj: Pinned to 3.2.1 this morning.
    [00:00:26] Kim: Code review is with Mei.
    [00:00:29] Mei: I'll do it before lunch. The key point is the cache key.
    [00:00:35] Kim: Release is Thursday at 14:00.
    [00:00:39] Raj: 1800 errors yesterday, down from 3400.
    =====
    c en house |
    Flat viewing Ostrander Street
    rent and deposit
    when can we move in
    heating

    ## Transcript
    Agent: The rent is 1450 a month and the deposit is 4350.
    Me: When do we get the keys?
    Agent: On March 1st, from the caretaker, Mr. Doyle.
    Me: And the heating?
    Agent: Gas, about 120 a month in winter.
    Me: What's the post code?
    Agent: 8004.
    =====
    d en wedding |
    Venue call Alder Barn
    how many guests
    music until when
    dress code?

    ## Transcript
    [00:10] Fern: We can seat 140, standing it's 200.
    [00:20] Me: And the music?
    [00:22] Fern: Off at midnight, the neighbours are strict.
    [00:29] Me: Is there a dress code?
    [00:31] Fern: Smart, no heels on the lawn.
    [00:36] Me: What about the combination of buffet and bar?
    [00:41] Fern: 78 a head for both.
    =====
    e en doctor |
    Dr. Amsel
    dose
    next visit

    ## Transcript
    [00:10] Doctor: Take 40 milligrams in the morning, not with grapefruit.
    [00:18] Me: For how long?
    [00:20] Doctor: Six weeks. Then we do bloods, come in on February 9th.
    [00:28] Me: Do I call the desk?
    [00:31] Doctor: Yes, 555 0134, press 2.
    =====
    f de |
    Telefonat mit Schreinerei Holm
    Liefertermin
    Preis Tisch

    ## Transkript
    [00:00:05] Holm: Der Tisch ist am 22. fertig, liefern können wir am 24.
    [00:00:12] Ich: Und was kostet er jetzt genau?
    [00:00:15] Holm: 2380 mit Öl, 2150 ohne.
    [00:00:21] Ich: Mit Öl. Der Schlüssel zum Lager liegt beim Nachbarn.
    [00:00:27] Holm: Gut, dann klingeln wir da.
    [00:00:30] Ich: Hausnummer 14, zweiter Stock.
    =====
    g de |
    Elternabend 4b
    Klassenfahrt
    Kuchen

    ## Transkript
    [00:00:05] Frau Senn: Die Klassenfahrt geht vom 3. bis 7. Juni nach Husum.
    [00:00:12] Vater: Was kostet das?
    [00:00:14] Frau Senn: 210 Euro, bitte bis Ende April überweisen.
    [00:00:20] Mutter: Wer bringt Kuchen mit?
    [00:00:22] Frau Senn: Drei Familien, die Liste hängt an der Tür.
    [00:00:28] Vater: Ein Schlüsselbund wurde gefunden, wem gehört der?
    [00:00:33] Mutter: Mir, danke!
    =====
    h fr |
    Appel avec l'imprimeur
    délai
    prix des affiches

    ## Transcription
    [00:00:05] Luc: Les affiches sont prêtes mardi, on livre mercredi avant midi.
    [00:00:12] Moi: Et le prix ?
    [00:00:14] Luc: 640 euros les 500, 980 les 1000.
    [00:00:20] Moi: On en prend 1000. Le point clé, c'est la couleur.
    [00:00:25] Luc: Pantone 2728, c'est noté.
    [00:00:29] Moi: La marque veut du mat.
    [00:00:32] Luc: Mat, sans supplément.
    =====
    i es |
    Llamada con la imprenta Sol
    plazo
    precio

    ## Transcripción
    [00:00:05] Marta: Los folletos salen el jueves, llegan el viernes.
    [00:00:12] Yo: ¿Cuánto cuestan?
    [00:00:14] Marta: 3200 en total, con el diseño.
    [00:00:19] Yo: La marca pide 4500 folletos.
    [00:00:23] Marta: Entonces son 3900.
    [00:00:27] Yo: El punto clave es el papel.
    [00:00:31] Marta: Reciclado, de 170 gramos.
    =====
    j en linked |
    Garden plan
    which roses
    who digs
    ---other: Garden
    # Garden

    The bed by the wall is 12 metres long.

    - Roses from Tilley, 14 plants, 210 pounds
    - Digging starts on April 4th, Jakob does it
    - Compost comes from the farm

    The secret of good soil is patience, says Jakob.
    =====
    p1 brand call es |
    Llamada con Taller Sol
    ventas
    quién viene
    stock

    ## Transcripción
    [00:00:05] Marta: La marca vendió 4500 en mayo.
    [00:00:12] Yo: ¿Y en junio?
    [00:00:14] Marta: En junio la marca llegó a 5200.
    [00:00:19] Yo: ¿Quién viene el lunes?
    [00:00:23] Marta: Viene Paco a las nueve.
    [00:00:27] Yo: Bien.
    [00:00:31] Marta: Quedan 300 en stock.
    [00:00:33] Yo: Vale.
    =====
    p2 sales en |
    Quarter review
    units
    who calls Hartmann

    ## Transcript
    [00:00:05] Ann: We typed up the numbers, May was 4500.
    [00:00:12] Joe: And June?
    [00:00:14] Ann: June, 5200. The input was 6000 and we shipped nearly all.
    [00:00:19] Joe: Who calls Hartmann?
    [00:00:23] Ann: I do, tomorrow at ten.
    [00:00:27] Joe: Fine.
    [00:00:31] Ann: The press asked for 3500 copies too.
    [00:00:40] Joe: Their combination of price and speed wins.
    =====
    p3 fr sales |
    Appel ventes
    chiffres de mai
    qui vient

    ## Transcription
    [00:00:05] Luc: La marque a fait 4500 en mai.
    [00:00:12] Moi: Et en juin ?
    [00:00:14] Luc: En juin la marque fait 5200.
    [00:00:20] Moi: Qui vient lundi ?
    [00:00:25] Luc: Bruno, à neuf heures.
    [00:00:29] Moi: Parfait.
    =====
    p4 de building |
    Baustelle Holm
    Aufzug
    Schloss
    wer kommt

    ## Transkript
    [00:00:05] Holm: Der Aufzug kommt am 22., der wiegt 1200 Kilo.
    [00:00:12] Ich: Und das Schloss an der Haustür?
    [00:00:15] Holm: Tauschen wir, kostet 180 Euro.
    [00:00:21] Ich: Die Kombination aus Holz und Stahl gefällt mir.
    [00:00:27] Holm: Mir auch. Wählt ihr noch die Farbe?
    [00:00:30] Ich: Ral 7016.
    [00:00:35] Holm: Drückst du mir bis Freitag die 4500 durch?
    [00:00:40] Ich: Mach ich.
    =====
    p5 security test call |
    Larkspur kickoff
    start
    scope
    contact
    report

    ## Transcript
    [00:01:10] Ada: We start on January 11 and finish on the 22nd.
    [00:01:20] Tom: Scope is the web app and the VPN.
    [00:01:30] Ada: Do you test for weak passwords?
    [00:01:35] Tom: Yes, that's part of it.
    [00:01:40] Ada: Good.
    [00:01:45] Tom: Payroll is out.
    [00:01:50] Ada: Right, they're another company.
    [00:01:55] Tom: Who do we call at night?
    [00:02:00] Ada: Me, until ten, then Priya.
    [00:02:05] Tom: And the report?
    [00:02:10] Ada: By February 5th, PDF and a call.
    [00:02:15] Tom: Fine.
    [00:02:20] Ada: And no tests before 8pm.
    [00:02:25] Tom: Noted.
    =====
    p6 secret |
    Bakery visit
    flour
    opening

    ## Transcript
    [00:00:05] Ann: The secret is the flour, we get 1200 kilos from Holm.
    [00:00:12] Joe: And the opening?
    [00:00:14] Ann: June 5th. We have 3400 on the list.
    [00:00:19] Joe: The budget?
    [00:00:23] Ann: That's 85000.
    =====
    u1 es brand call, 26 turns, no secret |
    Llamada con Aceites Olmo
    presupuesto de la campaña
    fecha de lanzamiento
    quién hace las fotos
    tiendas

    ## Transcripción
    [00:00:05] Marta: Empezamos con las ventas del año.
    [00:00:12] Yo: Dale.
    [00:00:14] Marta: La marca vendió 4500 en mayo, un poco más que en abril.
    [00:00:19] Yo: ¿Y las tiendas?
    [00:00:23] Marta: Son doce, y en otoño abren dos más, en Burgos y en León.
    [00:00:27] Yo: Bien. ¿Quién hace las fotos?
    [00:00:31] Marta: Las hace Paco, el martes en el estudio.
    [00:00:33] Yo: Perfecto.
    [00:00:36] Marta: El lanzamiento es el 3 de junio.
    [00:00:40] Yo: ¿Y el presupuesto?
    [00:00:43] Marta: Son 8000, con las fotos dentro.
    [00:00:49] Yo: La clave es el precio, ¿no?
    [00:00:53] Marta: Sí, y la botella nueva.
    [00:00:57] Yo: ¿Quién la dibuja?
    [00:01:01] Marta: Lola, la entrega el viernes.
    [00:01:06] Yo: ¿Y la web?
    [00:01:09] Marta: La web la lleva Iván desde Bilbao.
    [00:01:14] Yo: ¿Cuándo está lista?
    [00:01:17] Marta: A finales de mayo.
    [00:01:22] Yo: Vale. ¿Hablamos el jueves?
    [00:01:26] Marta: El jueves a las diez.
    =====
    u2 en shop call, no secret |
    Call with Tilley Roofing
    price
    start date
    who comes

    ## Transcript
    [00:00:05] Nora: Thanks for calling back.
    [00:00:09] Me: Sure. What type of roof is it now?
    [00:00:13] Nora: Slate. That type is 9400, the other type is 7200 and it's lighter.
    [00:00:20] Me: Hm, okay.
    [00:00:24] Nora: We can start on May 6th.
    [00:00:28] Me: How long does it take?
    [00:00:31] Nora: Eight days if it stays dry.
    [00:00:35] Me: And who comes?
    [00:00:38] Nora: My brother Finn and two others.
    [00:00:42] Me: Do we need a permit?
    [00:00:45] Nora: No, only for the scaffold, that's 85 pounds.
    [00:00:50] Me: Good, let's do the lighter one.
    =====
    u3 fr, no secret |
    Appel avec Vélos Garance
    prix
    livraison
    essai

    ## Transcription
    [00:00:05] Luc: Bonjour, alors on a deux modèles.
    [00:00:10] Moi: Dites-moi.
    [00:00:13] Luc: Celui de l'autre marque est à 2800, le nôtre à 2400.
    [00:00:20] Moi: Et la livraison ?
    [00:00:24] Luc: Deux semaines, on livre le mardi.
    [00:00:29] Moi: On peut essayer avant ?
    [00:00:33] Luc: Oui, samedi de dix heures à midi, au magasin de Lille.
    [00:00:40] Moi: La garantie ?
    [00:00:43] Luc: Trois ans, la batterie deux.
    [00:00:48] Moi: Très bien, à samedi.
    =====
    plain tables |
    Visit
    who opens

    | Item | Price | Key date |
    |---|---|---|
    | Paint | 4500 | May 6 |
    | Doors | 9200 | June 1 |

    ## Transcript
    [00:00:05] Kari: I open at eight, the paint is 4500.
    [00:00:09] Lars: And the doors are 9200 euros.
    ---other: Orders
    # Orders

    | Item | Price | Who |
    |---|---|---|
    | Paint | 4500 | Kari |
    | Doors | 9200 | Lars |

    ## The key points

    - We order in May
    - Kari pays 4500 now
    =====
    plain rough lines after a key |
    Visit
    key dates
    budget 4500
    who has the keys
    login page

    ## Transcript
    [00:00:05] Kari: The budget is 4500.
    [00:00:09] Lars: I have the keys.
    [00:00:12] Kari: The login page is done.
    """#
}
