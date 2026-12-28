import Foundation
import NaturalLanguage

/// Holds what a model wrote against the page: every number, name and severity
/// of the passage is in it, in the same order, and no other. Code decides
/// this, not the model. When in doubt the answer is refused, and the lens
/// shows the page's own words.
///
/// What it can't see is a claim that is wrong without one of the three:
/// "is not reachable" for "is reachable". Nor a name that looks like any other
/// word: "tom" in small letters, or a company called Apple at the start of a
/// sentence, on a page that has it nowhere else.
public enum LensGuard {
    /// What must be the same.
    struct Facts: Equatable {
        /// Numbers with what they count, and severities, in order.
        var amounts: [String]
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
        Facts(amounts: amounts(text), names: names(text, known: known), marks: technical(text).marks)
    }

    /// The words that can only be names, wherever they stand on the page, and
    /// those of its title and of the client it is for.
    public static func names(ofPage text: String) -> Set<String> {
        var found: Set<String> = []
        // In German every noun has a capital letter.
        let isGerman = NLLanguageRecognizer.dominantLanguage(for: String(text.prefix(2_000))) == .german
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
                let isOne = isGerman ? !word.isAmbiguous && word.text.dropFirst().contains(where: \.isUppercase) : !word.isAmbiguous || !Vocabulary.has(word.text)
                if isOne { found.insert(word.text) }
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
        return all
    }()

    /// Letters right behind a number: "90d".
    private static let stuck = ["d": "day", "h": "hour", "s": "second", "w": "week", "y": "year"]

    private static let spelled: [String: String] = {
        var all = [
            "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10", "eleven": "11", "twelve": "12",
            "thirteen": "13", "fourteen": "14", "fifteen": "15", "sixteen": "16", "seventeen": "17", "eighteen": "18", "nineteen": "19", "twenty": "20",
            "thirty": "30", "forty": "40", "fifty": "50", "sixty": "60", "seventy": "70", "eighty": "80", "ninety": "90", "dozen": "12",
            "second": "2 nd", "third": "3 rd", "fourth": "4 th", "fifth": "5 th", "sixth": "6 th", "seventh": "7 th", "eighth": "8 th", "ninth": "9 th", "tenth": "10 th",
        ]
        for word in ["hundred", "thousand", "million", "billion", "half", "twice", "double", "triple"] { all[word] = word }
        return all
    }()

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
        let unit = "(?:[\\s\\u00A0-]?(" + any(units.keys) + ")(?![\\p{L}\\p{N}]))?"
        return try? NSRegularExpression(
            pattern: "((?<![\\p{L}\\p{N}])[-−–](?=[$€£¥]?[0-9]))?([$€£¥]\\s?)?([0-9]+(?:[.,:][0-9]+)*)(\\s?[%€$£¥])?(?:" + unit.dropLast() + "|([\\p{L}]+))?"
                + "|(?<![\\p{L}\\p{N}])(" + any(spelled.keys) + "|one)(?![\\p{L}\\p{N}])" + unit
                + "|(?<![\\p{L}\\p{N}])(" + any(severities.keys) + ")(?![\\p{L}\\p{N}])",
            options: .caseInsensitive)
    }()

    static func amounts(_ text: String) -> [String] {
        let ns = text as NSString
        return (amount?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? []).compactMap { match in
            func group(_ index: Int) -> String? {
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : ns.substring(with: range).trimmingCharacters(in: .whitespaces).lowercased()
            }
            if let severity = group(9) { return severities[severity] ?? severity }
            if let digits = group(3) {
                let money = [group(2), group(4)].compactMap { $0 }.first.map { ["$": "dollar", "€": "euro", "£": "pound", "¥": "yen"][$0] ?? $0 }
                let behind = group(6).map { $0 == "m" && money != nil ? "million" : stuck[$0] ?? $0 }
                return (group(1) == nil ? "" : "-") + [plain(digits), money, group(5).map { units[$0] ?? $0 } ?? behind].compactMap { $0 }.joined(separator: " ")
            }
            guard let word = group(7) else { return nil }
            let unit = group(8).map { units[$0] ?? $0 }
            // "One" alone counts nothing: "the one that matters".
            if word == "one" { return unit.map { "1 " + $0 } }
            return [spelled[word] ?? word, unit].compactMap { $0 }.joined(separator: " ")
        }
    }

    /// "10,000" and "10000" are the same number; "8:00" and "8" are not.
    private static func plain(_ digits: String) -> String {
        let parts = digits.split(separator: ",", omittingEmptySubsequences: false)
        return parts.count > 1 && parts.dropFirst().allSatisfy { $0.prefix { $0.isNumber }.count == 3 } ? parts.joined() : digits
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

    /// Names in small letters too: "due on friday". Not "march" and "may".
    private static let days: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "april", "june", "july", "august", "september", "october", "november", "december",
    ]

    struct Word: Equatable {
        var text: String
        var range: NSRange
        /// It may have its capital letter only for where it stands.
        var isAmbiguous: Bool
        var isTerm: Bool
    }

    private static let wordPattern = try? NSRegularExpression(pattern: "[\\p{L}][\\p{L}\\p{N}]*(?:[’'&-][\\p{L}\\p{N}]+)*")

    /// The words with a capital letter in them, but for the severities, and
    /// the days and months.
    static func words(_ text: String) -> [Word] {
        guard let wordPattern else { return [] }
        let ns = text as NSString
        let all = wordPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
        let long = all.filter { $0.length >= 4 }
        // In a Heading Written Like This a capital says nothing.
        let capitals = long.count { ns.substring(with: $0).first?.isUppercase == true }
        let isTitled = long.count >= 3 && capitals * 10 >= long.count * 7
        return all.compactMap { range in
            var word = ns.substring(with: range)
            for ending in ["'s", "’s", "'", "’"] where word.hasSuffix(ending) { word = String(word.dropLast(ending.count)); break }
            let small = word.lowercased(), length = (word as NSString).length
            if days.contains(small) { return Word(text: small.capitalized, range: NSRange(location: range.location, length: length), isAmbiguous: false, isTerm: false) }
            guard word != small, !["I", "I'm", "I’m", "I'll", "I’ll", "I'd", "I’d", "I've", "I’ve"].contains(word),
                  severities[small] == nil, spelled[small] == nil, small != "one", units[small] == nil else { return nil }
            let letters = word.filter(\.isLetter)
            // IBM and SonicWall are what they are anywhere; "Password" isn't.
            let isOwn = letters.count > 1 && letters.allSatisfy(\.isUppercase)
                || zip(word, word.dropFirst()).contains { $0.isLowercase && $1.isUppercase }
            guard isOwn || word.first?.isUppercase == true else { return nil }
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
        let isGerman = (words.count > 2 || text.contains { "äöüßÄÖÜ".contains($0) }) && NLLanguageRecognizer.dominantLanguage(for: text) == .german
        var out: [String] = []
        for word in words where !word.isTerm {
            let isName = known.contains(word.text) || tagged.contains { NSIntersectionRange($0, word.range).length > 0 }
                || (isGerman ? !word.isAmbiguous && word.text.dropFirst().contains(where: \.isUppercase) : !word.isAmbiguous || !Vocabulary.has(word.text))
            if isName, !out.contains(word.text) { out.append(word.text) }
        }
        return out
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

    /// Numbers, names and severities, to tell the model what to keep.
    static func toKeep(_ text: String, known: Set<String>) -> [String] {
        let ns = text as NSString
        let amounts = (amount?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? []).map { ns.substring(with: $0.range) }.filter { $0.lowercased() != "one" }
        return amounts + names(text, known: known) + technical(text).marks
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
