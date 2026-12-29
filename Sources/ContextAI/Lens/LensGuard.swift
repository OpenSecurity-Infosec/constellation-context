import Foundation
import NaturalLanguage

/// Holds what a model wrote against the page: every number, date, name and severity
/// of the passage is in it, in the same order, and no other. Code decides
/// this, not the model. When in doubt the answer is refused, and the lens
/// shows the page's own words.
///
/// What it can't see is a claim that is wrong without one of these: "is not
/// reachable" for "is reachable". Nor a name that looks like any other word:
/// "tom" in small letters, or a company called Apple at the start of a
/// sentence, on a page that has it nowhere else. And "one" and "a" count only
/// before a unit: "a week", and "next month", but not "a few days". In German every capitalised word that `GermanWords` doesn't know is
/// taken for a name, so there more lines keep the page's own words.
public enum LensGuard {
    /// What must be the same.
    struct Facts: Equatable {
        /// Numbers with what they count, and severities, in order.
        var amounts: [String]
        /// Months and days of the week, in order.
        var dates: [String] = []
        /// Each once, in the order they come up.
        var names: [String]
        /// Servers, accounts, files and addresses, in small letters.
        var marks: [String] = []
    }

    /// `known` are the names of the whole page (`names(ofPage:)`): at the
    /// start of a sentence every word has a capital letter.
    public static func holds(_ answer: String, original: String, known: Set<String> = []) -> Bool {
        let page = facts(original, known: known)
        // A path may be left out, like the short words of the trade. Another
        // one may not come.
        return facts(answer, known: known.union(page.names)) == page && Set(technical(answer).paths).isSubset(of: technical(original).paths)
    }

    static func facts(_ text: String, known: Set<String>) -> Facts {
        // "ü" may be one letter or two.
        let text = text.precomposedStringWithCanonicalMapping
        return Facts(amounts: amounts(text), dates: dates(text).map(\.name), names: names(text, known: known), marks: technical(text).marks)
    }

    /// The words that can only be names, wherever they stand on the page, and
    /// those of its title and of the client it is for.
    public static func names(ofPage text: String) -> Set<String> {
        var found: Set<String> = []
        // In German every noun has a capital letter.
        let isGerman = Self.isGerman(String(text.prefix(2_000)))
        var number = 0, isInHeader = false, title: String?
        text.enumerateLines { line, _ in
            // Stars and brackets before a word would make it a name.
            let words = LensText.plain(line)
            defer { number += 1 }
            if words == "---", number == 0 || isInHeader { isInHeader.toggle(); return }
            if isInHeader {
                let parts = words.split(separator: ":", maxSplits: 1)
                if parts.count == 2, clientKeys.contains(parts[0].lowercased()) { found.formUnion(Self.words(String(parts[1])).filter { !$0.isTerm }.map(\.text)) }
            } else if title == nil, words.contains(where: \.isLetter) { title = words }
            for word in Self.words(words) where !word.isTerm {
                if isGerman ? isGermanName(word, in: words as NSString) : !word.isAmbiguous || !Vocabulary.has(word.text) { found.insert(word.text) }
            }
        }
        guard !isGerman, let title else { return found }
        let nouns = tagged(title, .lexicalClass, [.noun, .otherWord])
        for word in words(title) where !word.isTerm && nouns.contains(where: { NSIntersectionRange($0, word.range).length > 0 }) && !titleWords.contains(word.text.lowercased()) && !found.contains(word.text) {
            // What the page also has in small letters is no name.
            if text.range(of: "\\b\(NSRegularExpression.escapedPattern(for: word.text.lowercased()))\\b", options: .regularExpression) == nil { found.insert(word.text) }
        }
        return found
    }

    private static let clientKeys: Set<String> = ["client", "clients", "customer", "company", "organization", "organisation", "account", "kunde", "firma"]
    /// What a title says about the page and not about its subject.
    private static let titleWords: Set<String> = [
        "the", "a", "an", "our", "my", "your", "all", "how", "what", "why", "new", "old", "first", "final", "draft", "notes", "note", "finding", "findings", "report", "reports",
        "review", "summary", "plan", "plans", "meeting", "kickoff", "call", "security", "access", "network", "test", "tests", "testing", "pentest", "audit", "assessment", "project",
        "ideas", "list", "weekly", "daily", "monthly", "open", "questions", "status", "update", "updates", "results", "log", "overview", "scope", "rules", "guide", "steps", "next",
    ]

    // MARK: - Numbers and severities

    private static let units: [String: String] = {
        var all: [String: String] = [
            "sec": "second", "secs": "second", "min": "minute", "mins": "minute", "hr": "hour", "hrs": "hour", "percent": "%", "a.m": "am", "p.m": "pm",
            "am": "am", "pm": "pm", "kb": "kb", "mb": "mb", "gb": "gb", "tb": "tb", "k": "thousand", "euro": "euro", "euros": "euro", "bn": "billion",
        ]
        for unit in ["second", "minute", "hour", "day", "week", "month", "year", "dollar", "pound", "thousand", "million", "billion"] {
            (all[unit], all[unit + "s"]) = (unit, unit)
        }
        for (unit, words) in [
            "second": "sekunde sekunden sek", "minute": "minuten", "hour": "stunde stunden std", "day": "tag tage tagen tages", "week": "woche wochen",
            "month": "monat monate monaten monats", "year": "jahr jahre jahren jahres", "%": "prozent", "uhr": "uhr", "pound": "pfund", "franken": "franken",
            // A German "Billion" is another number than an English one, and a
            // "Milliarde" is none of the two.
            "thousand": "tausend", "million": "millionen mio", "milliarde": "milliarde milliarden mrd", "billionen": "billionen",
        ] { for word in words.split(separator: " ") { all[String(word)] = unit } }
        return all
    }()

    /// Letters right behind a number: "90d".
    private static let stuck = ["d": "day", "h": "hour", "s": "second", "w": "week", "y": "year"]

    private static let spelled: [String: String] = {
        var all: [String: String] = ["zero": "0", "dozen": "12", "dutzend": "12", "eins": "1", "zwo": "2", "null": "0"]
        let small = ["ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
        let ones = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine"], tens = ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
        let places = ["first": "1 st", "second": "2 nd", "third": "3 rd", "fourth": "4 th", "fifth": "5 th", "sixth": "6 th", "seventh": "7 th", "eighth": "8 th", "ninth": "9 th"]
        for (index, word) in ones.enumerated().dropFirst() { all[word] = "\(index + 1)" }
        for (index, word) in small.enumerated() { (all[word], all[word + "th"]) = ("\(index + 10)", "\(index + 10) th") }
        all["twelfth"] = "12 th"
        // "First" alone counts nothing: "First, sign in."
        for (word, value) in places where word != "first" { all[word] = value }
        for (index, ten) in tens.enumerated() {
            let value = "\((index + 2) * 10)"
            all[ten] = value
            all[String(ten.dropLast()) + "ieth"] = value + " th"
            for gap in ["-", " "] {
                for (one, word) in ones.enumerated() { all[ten + gap + word] = "\((index + 2) * 10 + one + 1)" }
                for (word, value) in places { all[ten + gap + word] = "\(index + 2)" + value }
            }
        }
        for word in ["hundred", "thousand", "million", "billion", "half", "twice", "double", "triple", "once", "quarter", "quarters", "thirds", "fifths", "tenths",
                     "dozens", "hundreds", "thousands", "millions", "billions", "trillion", "trillions", "drittel", "viertel"] { all[word] = word }

        let eins = ["ein", "zwei", "drei", "vier", "fünf", "sechs", "sieben", "acht", "neun"]
        var german = ["zehn": 10, "elf": 11, "zwölf": 12, "dreizehn": 13, "vierzehn": 14, "fünfzehn": 15, "sechzehn": 16, "siebzehn": 17, "achtzehn": 18, "neunzehn": 19]
        for (index, word) in eins.enumerated().dropFirst() { german[word] = index + 1 }
        for (word, value) in ["zwanzig": 20, "dreißig": 30, "dreissig": 30, "vierzig": 40, "fünfzig": 50, "sechzig": 60, "siebzig": 70, "achtzig": 80, "neunzig": 90] {
            german[word] = value
            for (one, first) in eins.enumerated() { german[first + "und" + word] = value + one + 1 }
        }
        for (word, value) in german { (all[word], all[word + "tausend"]) = ("\(value)", "\(value) thousand") }
        for (index, word) in eins.enumerated() { (all[word + "hundert"], all[word + "hunderttausend"]) = ("\(index + 1) hundred", "\(index + 1) hundred thousand") }
        let endings = ["e", "en", "er", "es", "em"]
        for (stem, value) in ["zweit": "2 nd", "dritt": "3 rd", "viert": "4 th", "fünft": "5 th", "sechst": "6 th", "siebt": "7 th", "acht": "8 th", "neunt": "9 th", "zehnt": "10 th", "halb": "half", "doppelt": "double"] {
            for ending in endings { all[stem + ending] = value }
        }
        for (word, value) in ["hundert": "hundred", "tausend": "thousand", "hunderte": "hundreds", "hunderten": "hundreds", "tausende": "thousands", "tausenden": "thousands", "millionen": "millions",
                              "milliarde": "milliarde", "milliarden": "milliarden", "billionen": "billionen", "dutzende": "dozens", "dutzenden": "dozens", "halb": "half", "hälfte": "half", "doppelt": "double",
                              "anderthalb": "1.5", "eineinhalb": "1.5", "einmal": "once", "zweimal": "twice", "dreimal": "3 mal", "viermal": "4 mal", "fünfmal": "5 mal", "zehnmal": "10 mal"] { all[word] = value }
        return all
    }()

    /// "A week", "next month", "every day": no number, and still an amount.
    private static let spans: [String: String] = units.filter { ["minute", "hour", "day", "week", "month", "year"].contains($0.value) && $0.key.count > 2 && !["min", "mins", "hrs", "std"].contains($0.key) }
    private static let often: [String: String] = {
        var all = ["hourly": "hour", "daily": "day", "weekly": "week", "monthly": "month", "yearly": "year", "annual": "year", "annually": "year"]
        for (stem, unit) in ["stündlich": "hour", "täglich": "day", "wöchentlich": "week", "monatlich": "month", "jährlich": "year"] {
            for ending in ["", "e", "en", "er", "es", "em"] { all[stem + ending] = unit }
        }
        return all
    }()
    /// Which one it is. "A", "per" and "every" say no more than that there is one.
    private static func which(_ word: String) -> String {
        for (start, name) in [("next", "next "), ("coming", "next "), ("nächst", "next "), ("kommend", "next "), ("last", "last "), ("past", "last "), ("letzt", "last "), ("vorig", "last "), ("vergangen", "last "),
                              ("this", "this "), ("dies", "this ")] where word.hasPrefix(start) { return name }
        return "a "
    }

    /// They count only before a unit: "one day", but not "the one that matters".
    private static let ones: Set<String> = ["one", "ein", "eine", "einen", "einer", "einem", "eines"]
    /// And these only before a month: "the first of May".
    private static let firsts: Set<String> = ["first", "erste", "ersten", "erster"]

    /// Each with the endings that German gives it. "Higher" is none: more
    /// traffic is no severity.
    private static let severities: [String: String] = {
        var all: [String: String] = [:]
        for word in ["critical", "severe", "high", "medium", "moderate", "low", "informational", "major", "minor", "highest", "lowest", "urgent"] { all[word] = word }
        for (word, stem) in [("kritisch", "kritisch"), ("hoch", "hoh"), ("mittel", "mittler"), ("niedrig", "niedrig"), ("gering", "gering"), ("schwerwiegend", "schwerwiegend"), ("dringend", "dringend"),
                             ("höchst", "höchst"), ("niedrigst", "niedrigst"), ("geringst", "geringst"), ("kritischst", "kritischst")] {
            all[word] = word
            for ending in ["e", "en", "er", "es", "em"] { all[stem + ending] = word }
        }
        return all
    }()

    private static let amount: NSRegularExpression? = {
        func any(_ words: some Sequence<String>) -> String { words.sorted { ($0.count, $0) > ($1.count, $1) }.map(NSRegularExpression.escapedPattern).joined(separator: "|") }
        // "12 million euros" has two of them.
        func unit(_ name: String) -> String {
            let one = any(units.keys)
            return "[\\s\\u00A0-]?(?:(?<\(name)k>business|working|calendar)[\\s-]+)?(?<\(name)>" + one + ")(?![\\p{L}\\p{N}])(?:[\\s\\u00A0-](?<\(name)b>" + one + ")(?![\\p{L}\\p{N}]))?"
        }
        return try? NSRegularExpression(
            pattern: "(?<sign>(?<![\\p{L}\\p{N}])[-−–](?=[$€£¥]?[0-9]))?(?<money>[$€£¥]\\s?)?(?<digits>[0-9]+(?:[.,:][0-9]+)*)(?<behind>\\s?[%€$£¥])?(?:" + unit("unit") + "|(?<stuck>[\\p{L}]+))?"
                + "|(?<![\\p{L}\\p{N}])(?<which>an?|next|coming|last|past|this|every|each|per|(?:nächst|kommend|letzt|vorig|vergangen|dies|jed)e[nrsm]?)\\s+(?:(?<spank>business|working|calendar)\\s+)?(?<span>" + any(spans.keys) + ")(?![\\p{L}\\p{N}])"
                + "|(?<![\\p{L}\\p{N}])(?<often>" + any(often.keys) + ")(?![\\p{L}\\p{N}])"
                + "|(?<![\\p{L}\\p{N}])(?<word>" + any(Array(spelled.keys) + ones + firsts) + ")(?![\\p{L}\\p{N}])(?:" + unit("count") + ")?"
                // "½", and all that is no digit but a number.
                + "|(?<part>\\p{No})(?:" + unit("piece") + ")?"
                + "|(?<![\\p{L}\\p{N}])(?<severity>" + any(severities.keys) + ")(?![\\p{L}\\p{N}])",
            options: .caseInsensitive)
    }()

    static func amounts(_ text: String) -> [String] { found(text).map(\.value) }

    /// The amounts, and where each stands.
    static func found(_ text: String) -> [(range: NSRange, value: String)] {
        // The hyphen that never breaks is one like any other.
        let ns = text.replacingOccurrences(of: "\u{2011}", with: "-") as NSString
        return (amount?.matches(in: ns as String, range: NSRange(location: 0, length: ns.length)) ?? []).compactMap { match in
            func group(_ name: String) -> String? {
                let range = match.range(withName: name)
                return range.location == NSNotFound ? nil : ns.substring(with: range).trimmingCharacters(in: .whitespaces).lowercased()
            }
            // A business day is no day like any other.
            func work(_ name: String) -> [String] { ["business", "working"].contains(group(name + "k")) ? ["work"] : [] }
            func count(_ name: String) -> [String] { work(name) + [group(name), group(name + "b")].compactMap { $0 }.map { units[$0] ?? $0 } }
            func value(_ first: String, _ what: [String]) -> (range: NSRange, value: String) { (range: match.range, value: ([first] + what.sorted()).joined(separator: " ")) }
            if let severity = group("severity") { return (range: match.range, value: severities[severity] ?? severity) }
            if let digits = group("digits") {
                let money = (group("money") ?? group("behind")).map { ["$": "dollar", "€": "euro", "£": "pound", "¥": "yen"][$0] ?? $0 }
                let letters = group("stuck").map { $0 == "m" && money != nil ? "million" : stuck[$0] ?? $0 }
                return value((group("sign") == nil ? "" : "-") + plain(digits), [money, letters].compactMap { $0 } + count("unit"))
            }
            if let part = group("part") { return value(["½": "half", "¼": "quarter"][part] ?? part, count("piece")) }
            if let span = group("span") { return value(which(group("which") ?? "") + (spans[span] ?? span), work("span")) }
            if let how = group("often") { return value("a " + (often[how] ?? how), []) }
            guard let word = group("word") else { return nil }
            let what = count("count"), before = ns.substring(to: match.range.location).suffix(24).lowercased()
            let after = ns.substring(from: NSMaxRange(match.range(withName: "word"))).prefix(24).lowercased()
            if ones.contains(word) {
                let isRest = before.range(of: "(?:hundred|thousand|million|billion)(?:\\s+and)?\\s+$", options: .regularExpression) != nil
                if what.isEmpty, !isRest { return nil }
                return value("1", what)
            }
            if firsts.contains(word) {
                let next = after.drop(while: \.isWhitespace), month = (next.hasPrefix("of ") ? next.dropFirst(3) : next).prefix(while: \.isLetter)
                return calendar[String(month)].map { months.contains($0) } == true ? value("1 st", []) : nil
            }
            // "Once you sign in", "once patched" and "at once" count nothing.
            if word == "once", before.hasSuffix("at ") || after.range(of: "^\\s+(?:the|you|your|it|its|they|their|we|he|she|this|that|these|those|someone|anyone|inside|in|out|done|set|built|known|found|\\p{L}{2,}ed)(?!\\p{L})", options: .regularExpression) != nil { return nil }
            // Nor do a zero-day, zero trust and a null pointer.
            if word == "zero", after.range(of: "^(?:-day|[\\s-](?:day|trust|knowledge|touch))\\b", options: .regularExpression) != nil { return nil }
            // Nor do two-factor, a third party and to double-check.
            if let rest = ["two": "(?:factor|step)", "zwei": "faktor", "third": "part(?:y|ies)", "double": "check"][word], after.range(of: "^[\\s-]\(rest)", options: .regularExpression) != nil { return nil }
            if word == "null", !isGerman(text) { return nil }
            return value(spelled[word] ?? word, what)
        }
    }

    /// "10,000" and "10000" are the same number; "8:00" and "8" are not.
    private static func plain(_ digits: String) -> String {
        let parts = digits.split(separator: ",", omittingEmptySubsequences: false)
        return parts.count > 1 && parts.dropFirst().allSatisfy { $0.prefix { $0.isNumber }.count == 3 } ? parts.joined() : digits
    }

    // MARK: - Months and days

    static func isMonth(_ name: String) -> Bool { months.contains(name) }

    private static let months: Set<String> = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    /// In small letters too: "due on friday".
    private static let calendar: [String: String] = {
        var all: [String: String] = [:]
        for (name, words) in [
            "monday": "montag", "tuesday": "dienstag", "wednesday": "mittwoch", "thursday": "donnerstag", "friday": "freitag", "saturday": "samstag sonnabend", "sunday": "sonntag",
        ] { for word in [name] + words.split(separator: " ").map(String.init) { (all[word], all[word + "s"]) = (name, name) } }
        for (name, words) in [
            "january": "januar jänner", "february": "februar feber", "march": "märz", "april": "", "may": "mai", "june": "juni", "july": "juli", "august": "", "september": "", "october": "oktober",
            "november": "", "december": "dezember", "today": "heute", "tomorrow": "morgen", "yesterday": "gestern", "übermorgen": "", "vorgestern": "",
        ] { for word in [name] + words.split(separator: " ").map(String.init) { all[word] = name } }
        return all
    }()

    /// Only beside a number, or they are other words or names.
    private static let shortDates: [String: String] = [
        "jan": "january", "feb": "february", "mar": "march", "mär": "march", "mrz": "march", "apr": "april", "jun": "june", "jul": "july", "aug": "august", "sep": "september", "sept": "september",
        "oct": "october", "okt": "october", "nov": "november", "dec": "december", "dez": "december",
        "mon": "monday", "tue": "tuesday", "tues": "tuesday", "wed": "wednesday", "thu": "thursday", "thur": "thursday", "thurs": "thursday", "fri": "friday", "sat": "saturday", "sun": "sunday",
    ]

    private static let date = try? NSRegularExpression(
        pattern: "(?<!\\p{L})(?:" + (Array(calendar.keys) + shortDates.keys).sorted { ($0.count, $0) > ($1.count, $1) }.joined(separator: "|") + ")(?!\\p{L})", options: .caseInsensitive)

    /// The months and days of the week in a text. "March" and "may" are words
    /// too, so what stands around them decides.
    static func dates(_ text: String) -> [(name: String, range: NSRange)] {
        let ns = text as NSString
        return (date?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? []).compactMap { match in
            let word = ns.substring(with: match.range), small = word.lowercased(), end = NSMaxRange(match.range)
            let start = max(0, match.range.location - 16), before = ns.substring(with: NSRange(location: start, length: match.range.location - start))
            let after = ns.substring(with: NSRange(location: end, length: min(24, ns.length - end)))
            func has(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
            let next = after.first?.isWhitespace == true ? String(after.drop(while: \.isWhitespace).prefix(while: \.isLetter)).lowercased() : ""
            let isBeforeNumber = has(after, "^\\.?,?\\s*(?:the\\s+)?[0-9]") || spelled[next]?.first?.isNumber == true
            let isAfterNumber = has(before, "[0-9](?:st|nd|rd|th|\\.)?\\s*(?:of\\s+)?$")
            let isAfterWord = has(before, "(?<!\\p{L})(?:in|by|since|until|till|from|of|before|after|during|early|late|mid|last|next|through|between|on)[\\s-]+$")
            let isCapital = word.first?.isUppercase == true
            if let name = shortDates[small] {
                guard isBeforeNumber || isAfterNumber else { return nil }
                return (name: name, range: match.range)
            }
            guard let name = calendar[small] else { return nil }
            if small == "march", !isCapital, !isBeforeNumber, !isAfterNumber, !isAfterWord { return nil }
            if small == "may" {
                // "May was quiet" and "the May release", but not "May expose it".
                let goesOn = next.isEmpty || ["is", "was", "will", "has", "and", "or", "to", "until"].contains(next)
                let isMonth = isBeforeNumber || isAfterWord || (isAfterNumber && (isCapital || goesOn))
                    || (isCapital && (goesOn || (!beginsSentence(match.range.location, in: ns) && after.drop(while: \.isWhitespace).first?.isLowercase == true)))
                if !isMonth { return nil }
            }
            return (name: name, range: match.range)
        }
    }

    // MARK: - Names

    /// Short words in capitals that are nobody's name. They may come and go:
    /// to leave them out is what a plain version is for.
    private static let terms: Set<String> = [
        "TTL", "JWT", "VPN", "VLAN", "HTTP", "HTTPS", "TLS", "SSL", "API", "URL", "URI", "DNS", "DHCP", "IP", "LAN", "WAN", "WLAN", "SSH", "FTP", "SMB", "RDP",
        "SQL", "XSS", "CSRF", "SSRF", "RCE", "MFA", "2FA", "OTP", "SSO", "SAML", "LDAP", "TCP", "UDP", "ICMP", "CPU", "RAM", "USB", "PDF", "CSV", "JSON", "XML",
        "HTML", "CSS", "ID", "UI", "OS", "PC", "IT", "CVE", "CVSS", "CWE", "EOL", "SLA", "PIN", "SMS", "QR", "DOS", "DDOS", "NTLM", "ACL", "IAM", "WAF", "IDS",
        "IPS", "SIEM", "EDR", "WI-FI", "WIFI", "OK", "AM", "PM", "POC", "FAQ", "TV", "SPF", "DKIM", "DMARC", "SNMP", "NTP", "RSA", "AES", "MD5", "SHA",
    ]

    struct Word: Equatable {
        var text: String
        var range: NSRange
        /// It may have its capital letter only for where it stands.
        var isAmbiguous: Bool
        var isTerm: Bool
    }

    private static let wordPattern = try? NSRegularExpression(pattern: "[\\p{L}][\\p{L}\\p{N}]*(?:[’'&-][\\p{L}\\p{N}]+)*")

    /// The words with a capital letter in them, but for the severities, the
    /// numbers, the days and the months.
    static func words(_ text: String) -> [Word] {
        guard let wordPattern else { return [] }
        let ns = text as NSString
        // To find the dates takes long, and most words are none.
        lazy var dates = Self.dates(text).map(\.range)
        let all = wordPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
        let long = all.filter { $0.length >= 4 }
        // In a Heading Written Like This a capital says nothing.
        let capitals = long.count { ns.substring(with: $0).first?.isUppercase == true }
        let isTitled = long.count >= 3 && capitals * 10 >= long.count * 7
        return all.compactMap { range in
            var word = ns.substring(with: range)
            for ending in ["'s", "’s", "'", "’"] where word.hasSuffix(ending) { word = String(word.dropLast(ending.count)); break }
            let small = word.lowercased(), length = (word as NSString).length
            guard word != small, !["I", "I'm", "I’m", "I'll", "I’ll", "I'd", "I’d", "I've", "I’ve"].contains(word),
                  severities[small] == nil, spelled[small] == nil, !ones.contains(small), units[small] == nil else { return nil }
            let letters = word.filter(\.isLetter)
            // IBM and SonicWall are what they are anywhere; "Password" isn't.
            let isOwn = letters.count > 1 && letters.allSatisfy(\.isUppercase)
                || zip(word, word.dropFirst()).contains { $0.isLowercase && $1.isUppercase }
            guard isOwn || word.first?.isUppercase == true else { return nil }
            if small.split(whereSeparator: { "-&'’".contains($0) }).contains(where: { calendar[String($0)] != nil || shortDates[String($0)] != nil }),
               dates.contains(where: { NSIntersectionRange($0, range).length > 0 }) { return nil }
            return Word(
                text: word, range: NSRange(location: range.location, length: length),
                isAmbiguous: !isOwn && (isTitled || beginsSentence(range.location, in: ns)),
                isTerm: terms.contains(word.uppercased()) || (isOwn && word.hasSuffix("s") && terms.contains(word.dropLast().uppercased())))
        }
    }

    private static func beginsSentence(_ place: Int, in text: NSString) -> Bool {
        var at = place - 1
        while at >= 0, let scalar = UnicodeScalar(text.character(at: at)), CharacterSet.whitespacesAndNewlines.contains(scalar) { at -= 1 }
        guard at >= 0 else { return true }
        return ".!?:;•|–—-(\"“‘'[]…>/#".utf16.contains(text.character(at: at))
    }

    static func names(_ text: String, known: Set<String>) -> [String] {
        let words = words(text)
        guard !words.isEmpty else { return [] }
        let tagged = words.contains { $0.isAmbiguous && !known.contains($0.text) } ? tagged(text, .nameType, [.personalName, .placeName, .organizationName]) : []
        let isGerman = (words.count > 2 || text.contains { "äöüßÄÖÜ".contains($0) }) && Self.isGerman(text)
        var out: [String] = []
        for word in words where !word.isTerm {
            let isName = known.contains(word.text) || tagged.contains { NSIntersectionRange($0, word.range).length > 0 }
                || (isGerman ? isGermanName(word, in: text as NSString) : !word.isAmbiguous || !Vocabulary.has(word.text))
            if isName, !out.contains(word.text) { out.append(word.text) }
        }
        return out
    }

    private static func isGerman(_ text: String) -> Bool { NLLanguageRecognizer.dominantLanguage(for: text) == .german }

    /// A name is what isn't known as a German word, and whatever stands after
    /// "Herr" or "Firma".
    private static func isGermanName(_ word: Word, in text: NSString) -> Bool {
        if !word.isAmbiguous, word.text.dropFirst().contains(where: \.isUppercase) { return true }
        let start = max(0, word.range.location - 24), before = text.substring(with: NSRange(location: start, length: word.range.location - start))
        if before.range(of: "(?<!\\p{L})(?:Herrn?|Frau|Firma|Familie|Dr\\.|Prof\\.|Kolleg(?:e|en|in)|Kund(?:e|en|in))\\s+(?:\\p{Lu}[\\p{L}.-]*\\s+)?$", options: .regularExpression) != nil { return true }
        return !GermanWords.has(word.text, isFirst: word.isAmbiguous)
    }

    /// The words that macOS takes for one of these: a person, a noun.
    private static func tagged(_ text: String, _ scheme: NLTagScheme, _ tags: Set<NLTag>) -> [NSRange] {
        let tagger = NLTagger(tagSchemes: [scheme])
        tagger.string = text
        var found: [NSRange] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: scheme, options: [.omitPunctuation, .omitWhitespace, .joinNames]) { tag, range in
            if let tag, tags.contains(tag) { found.append(NSRange(range, in: text)) }
            return true
        }
        return found
    }

    // MARK: - Servers, accounts, files, addresses

    private static let token = try? NSRegularExpression(pattern: "[^\\s,;()\\[\\]{}<>\"“”‘’«»|!?*`'—–…]+")

    /// `srv-mail`, `svc_backup`, `mail.halden.example`, `ada@halden.example`,
    /// `vlan40`; and apart from them paths: `/remote/login`.
    static func technical(_ text: String) -> (marks: [String], paths: [String]) {
        var marks: [String] = [], paths: [String] = []
        func add(_ word: String, to list: inout [String]) { if !word.isEmpty, !list.contains(word) { list.append(word) } }
        func read(_ word: String) {
            let word = word.trimmingCharacters(in: CharacterSet(charactersIn: ".:-=+&$€£¥#~%"))
            if isMark(word) { add(word, to: &marks) }
        }
        for match in token?.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) ?? [] {
            var word = (text as NSString).substring(with: match.range).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".:"))
            guard word.contains(where: \.isLetter) else { continue }
            if let scheme = word.range(of: "://") {
                word = String(word[scheme.upperBound...])
                let end = word.firstIndex { $0 == "/" || $0 == "?" } ?? word.endIndex
                // A host is one, however plain its name.
                add(word[..<end].trimmingCharacters(in: CharacterSet(charactersIn: ".:")), to: &marks)
                add(word[end...].trimmingCharacters(in: CharacterSet(charactersIn: ".:/")), to: &paths)
                continue
            }
            let slash = word.replacingOccurrences(of: "\\", with: "/")
            guard slash.contains("/") else { word.split(separator: ":").forEach { read(String($0)) }; continue }
            let parts = slash.split(separator: "/").map(String.init)
            // "and/or" is no path.
            if slash.hasPrefix("/") || slash.hasPrefix("~/") || parts.count > 2 || parts.contains(where: isMark) {
                if !slash.hasPrefix("/"), let first = parts.first, first.contains("."), isMark(first) { add(first, to: &marks) }
                add(slash.trimmingCharacters(in: CharacterSet(charactersIn: ".:/")), to: &paths)
            }
        }
        return (marks, paths)
    }

    private static func isMark(_ word: String) -> Bool {
        guard let first = word.first, word.contains(where: \.isLetter) else { return false }
        if word.contains("@") || word.contains("_") { return true }
        // Not "e.g" and "a.m", and not "2.1m".
        if word.contains(".") { return word.split(separator: ".").count { $0.contains(where: \.isLetter) && $0.count > 1 } > (first.isNumber ? 1 : 0) }
        guard first.isLetter, !terms.contains(word.uppercased()) else { return false }
        if word.contains(where: \.isNumber) { return true }
        guard word.contains("-") else { return false }
        return word.split(separator: "-").contains { $0.count > 1 && !shortWords.contains(String($0)) && !Vocabulary.has(String($0)) }
    }

    /// Beside a hyphen these are words: "re-use", "pre-auth", "wi-fi".
    private static let shortWords: Set<String> = [
        "re", "co", "un", "pre", "non", "anti", "de", "ex", "sub", "semi", "multi", "auth", "admin", "wi", "fi", "app", "apps", "info", "id", "ip", "it", "up", "in", "on", "to", "so", "vpn", "api", "url", "ssh", "tls", "ssl",
    ]

    /// Numbers, dates, names and severities, to tell the model what to keep.
    static func toKeep(_ text: String, known: Set<String>) -> [String] {
        let ns = text as NSString
        return found(text).map { ns.substring(with: $0.range) } + dates(text).map { ns.substring(with: $0.range) } + names(text, known: known) + technical(text).marks
    }
}

/// Whether a word is one that every reader knows, as macOS has it. Names are
/// not: "Halden", "Tom".
enum Vocabulary {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var seen: [String: Bool] = [:]
    /// Without its words, macOS knows none at all, and then nothing can be said.
    private static let isThere = look("password") && look("open")

    /// Words of which macOS says that the plain form is "I", and some of the
    /// trade that it doesn't know.
    private static let own: Set<String> = [
        "we", "us", "me", "mine", "wo", "ca", "wifi", "ransomware", "malware", "frontend", "hostname", "pentester", "pentest", "username", "allowlist", "denylist", "subdomain", "autofill",
    ]

    static func has(_ word: String) -> Bool {
        var word = word.lowercased().replacingOccurrences(of: "’", with: "'")
        // "Don't" and "we're" are "do" and "we".
        for ending in ["n't", "'re", "'ve", "'ll", "'d", "'m", "'s"] where word.hasSuffix(ending) { word = String(word.dropLast(ending.count)); break }
        if own.contains(word) { return true }
        if let known = lock.withLock({ seen[word] }) { return known }
        guard isThere else { return true }
        // "Password-free" is as plain as its parts, and "misconfigured" as the
        // word in it.
        var isKnown = look(word)
        if !isKnown {
            let parts = word.split { "-'&".contains($0) }
            isKnown = parts.count > 1 && parts.allSatisfy { $0.count == 1 || look(String($0)) }
        }
        if !isKnown { isKnown = ["un", "mis", "non", "re", "over", "under", "pre", "dis", "multi"].contains { word.hasPrefix($0) && word.count > $0.count + 3 && look(String(word.dropFirst($0.count))) } }
        lock.withLock {
            if seen.count > 20_000 { seen = [:] }
            seen[word] = isKnown
        }
        return isKnown
    }

    /// macOS gives a word's plain form: "passwords" is from "password". For a
    /// name it gives none, or one with a capital letter.
    private static func look(_ word: String) -> Bool {
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = word
        tagger.setLanguage(.english, range: word.startIndex..<word.endIndex)
        guard let plain = tagger.tag(at: word.startIndex, unit: .word, scheme: .lemma).0?.rawValue, let first = plain.first else { return false }
        return !first.isUppercase
    }
}
