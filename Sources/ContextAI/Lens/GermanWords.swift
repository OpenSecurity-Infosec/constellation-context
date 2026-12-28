import Foundation

/// The German words that are surely no names. In German every noun has a
/// capital letter, and macOS may have no German words to ask about, so this is
/// a list of its own: everyday ones, those of the trade, and what is
/// made of two of them. A word that isn't here counts as a name: then the
/// page's own words show, which is never wrong.
enum GermanWords {
    /// `isFirst` at the start of a sentence, where any word has a capital.
    static func has(_ word: String, isFirst: Bool) -> Bool {
        let word = word.lowercased().precomposedStringWithCanonicalMapping
        guard !names.contains(word) else { return false }
        return word.split(separator: "-").allSatisfy { isNoun(String($0)) } || isJoined(word) || (isFirst && (small.contains(word) || isDescribing(word)))
    }

    /// They end like other words.
    private static let names: Set<String> = ["samsung", "hartung", "ludwig", "hedwig", "könig", "herwig"]

    private static func isNoun(_ word: String) -> Bool {
        if nouns.contains(word) || ["s", "es", "n", "en", "e", "er", "ern"].contains(where: { word.count > $0.count + 2 && word.hasSuffix($0) && nouns.contains(String(word.dropLast($0.count))) }) { return true }
        return word.count >= 7 && ["ung", "ungen", "heit", "heiten", "keit", "keiten", "schaft", "schaften", "tion", "tionen", "tät", "täten", "nis", "nisse", "nissen"].contains(where: word.hasSuffix)
    }

    /// "Verwaltungsseite", "Benutzerkonten".
    private static func isJoined(_ word: String) -> Bool {
        guard word.count >= 7 else { return false }
        return (3...(word.count - 3)).contains { cut in
            guard isNoun(String(word.dropFirst(cut))) else { return false }
            let first = String(word.prefix(cut))
            return isNoun(first) || (first.count > 4 && first.hasSuffix("s") && isNoun(String(first.dropLast())))
        }
    }

    /// "Erreichbar", "Kritische", "Häufig".
    private static func isDescribing(_ word: String) -> Bool {
        word.count >= 6 && word.range(of: "(?:lich|ig|isch|bar|los|sam|haft|weise)(?:e|en|er|es|em)?$", options: .regularExpression) != nil
    }

    private static func list(_ words: String) -> Set<String> { Set(words.split(whereSeparator: \.isWhitespace).map(String.init)) }

    private static let small = list("""
    der die das den dem des ein eine einen einem einer eines kein keine keinen keiner wir sie ich er es ihr ihre ihren man wer was wie wo wann warum welche welcher welches dieser diese dieses diesen diesem \
    jeder jede jedes jeden jedem alle allen aller alles viele vielen einige manche mehrere beide in im an am auf aus bei beim bis durch für gegen hinter mit nach neben ohne über um unter von vom vor während \
    wegen zu zum zur zwischen seit seitdem ab als wenn weil dass daß ob damit obwohl bevor nachdem sobald solange falls und oder aber doch denn sondern sowie auch nur noch schon nicht nie immer oft heute morgen \
    gestern jetzt hier dort da dann danach davor dabei dadurch daher deshalb trotzdem außerdem zudem so sehr mehr weniger meist etwa rund fast ganz neu neue neuer neues neuen alt alte alter altes alten offen offene \
    unser unsere unseren sein seine mein meine wurde wurden war waren ist sind hat haben kann können muss müssen soll sollen darf dürfen wird werden gibt bitte ja nein leider jemand niemand nichts etwas weitere andere \
    anderen dazu davon dafür dagegen darüber darunter zuerst zuletzt später bisher bald erst besonders
    """)

    private static let nouns = list("""
    seite gast gäste kennwort kennwörter passwort passwörter netz netzwerk zugang zugänge zugriff server gateway router login update firewall software hardware portal browser link cloud system programm app daten datei \
    datenbank konto konten nutzer benutzer anwender kunde firma familie herr frau kollege kollegin mitarbeiter mitarbeiterin angreifer angriff hacker fehler lücke schwachstelle stelle punkt risiko risiken gefahr schaden \
    schäden folge grund gründe problem frage antwort bericht test liste tabelle zeile wort wörter text bild name adresse nummer zahl code schlüssel schloss tür fenster gebäude büro raum räume keller gerät rechner \
    computer laptop telefon handy drucker kamera kabel strom internet web website mail email nachricht schutz kopie version hersteller anbieter dienst betrieb geschäft arbeit aufgabe projekt plan pläne termin zeit \
    anfang ende beginn weg teil art form weise fall fälle beispiel wert preis kosten geld vertrag verträge recht regel gruppe team leiter chef person mensch leute welt ort straße gespräch treffen anruf pflege \
    austausch wechsel eingang ausgang zentrale speicher platz größe höhe menge anzahl rest summe verkehr schritt hilfe hinweis eintrag einträge feld knopf fremde unbefugte dritte besucher partner lieferant \
    unternehmen alltag maßnahme vertrieb freigabe laufwerk einkauf verkauf buchhaltung personal abteilung rechnung angebot auftrag bestellung kunden lager produktion lieferung zahlung umsatz budget ziel ergebnis \
    übersicht zusammenfassung anhang vorlage dokument unterlage ordner verzeichnis sicherung rechte rolle regelung vorgabe richtlinie prüfung umstellung einstellung sitzung besprechung absprache rückmeldung \
    monitor bildschirm tastatur anschluss leitung verbindung abfrage ausfall störung wartung reparatur ablauf vorgang schulung
    """)
}
