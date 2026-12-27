import Foundation
import NaturalLanguage

/// Holds what a model wrote against the page: every number, name and severity
/// of the passage is in it, in the same order, and no other. Code decides
/// this, not the model. When in doubt the answer is refused, and the lens
/// shows the page's own words.
///
/// What it can't see is a claim that is wrong without one of the three:
/// "is not reachable" for "is reachable".
public enum LensGuard {
    /// What must be the same.
    struct Facts: Equatable {
        /// Numbers with what they count, and severities, in order.
        var amounts: [String]
        /// Each once, in the order they come up.
        var names: [String]
    }

    /// `known` are the names of the whole page (`names(ofPage:)`): at the
    /// start of a sentence every word has a capital letter.
    public static func holds(_ answer: String, original: String, known: Set<String> = []) -> Bool {
        let page = facts(original, known: known)
        return facts(answer, known: known.union(page.names)) == page
    }

    static func facts(_ text: String, known: Set<String>) -> Facts {
        Facts(amounts: amounts(text), names: names(text, known: known))
    }

    /// The words that can only be names, wherever they stand on the page.
    public static func names(ofPage text: String) -> Set<String> {
        var found: Set<String> = []
        // In German every noun has a capital letter.
        let isGerman = NLLanguageRecognizer.dominantLanguage(for: String(text.prefix(2_000))) == .german
        text.enumerateLines { line, _ in
            for word in words(line) where !word.isAmbiguous && !word.isTerm && (!isGerman || word.text.dropFirst().contains(where: \.isUppercase)) { found.insert(word.text) }
        }
        return found
    }

    // MARK: - Numbers and severities

    private static let units: [String: String] = {
        var all: [String: String] = [
            "sec": "second", "secs": "second", "min": "minute", "mins": "minute", "hr": "hour", "hrs": "hour", "percent": "%", "a.m": "am", "p.m": "pm",
            "am": "am", "pm": "pm", "kb": "kb", "mb": "mb", "gb": "gb", "tb": "tb", "k": "thousand", "euro": "euro", "euros": "euro",
        ]
        for unit in ["second", "minute", "hour", "day", "week", "month", "year", "dollar", "pound", "thousand", "million", "billion"] {
            (all[unit], all[unit + "s"]) = (unit, unit)
        }
        return all
    }()

    private static let spelled: [String: String] = {
        var all = [
            "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10", "eleven": "11", "twelve": "12",
            "thirteen": "13", "fourteen": "14", "fifteen": "15", "sixteen": "16", "seventeen": "17", "eighteen": "18", "nineteen": "19", "twenty": "20",
            "thirty": "30", "forty": "40", "fifty": "50", "sixty": "60", "seventy": "70", "eighty": "80", "ninety": "90", "dozen": "12",
        ]
        for word in ["hundred", "thousand", "million", "billion", "half", "twice", "double", "triple"] { all[word] = word }
        return all
    }()

    static let severities: Set<String> = [
        "critical", "severe", "high", "medium", "moderate", "low", "informational", "major", "minor", "kritisch", "hoch", "mittel", "niedrig", "gering",
    ]

    private static let amount: NSRegularExpression? = {
        func any(_ words: some Sequence<String>) -> String { words.sorted { ($0.count, $0) > ($1.count, $1) }.map(NSRegularExpression.escapedPattern).joined(separator: "|") }
        let unit = "(?:[\\s\\u00A0-]?(" + any(units.keys) + ")(?![\\p{L}\\p{N}]))?"
        return try? NSRegularExpression(
            pattern: "([$€£¥]\\s?)?([0-9]+(?:[.,:][0-9]+)*)(\\s?[%€$£¥])?" + unit
                + "|(?<![\\p{L}\\p{N}])(" + any(spelled.keys) + "|one)(?![\\p{L}\\p{N}])" + unit
                + "|(?<![\\p{L}\\p{N}])(" + any(severities) + ")(?![\\p{L}\\p{N}])",
            options: .caseInsensitive)
    }()

    static func amounts(_ text: String) -> [String] {
        let ns = text as NSString
        return (amount?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? []).compactMap { match in
            func group(_ index: Int) -> String? {
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : ns.substring(with: range).trimmingCharacters(in: .whitespaces).lowercased()
            }
            if let severity = group(7) { return severity }
            if let digits = group(2) {
                let unit = [group(1), group(3)].compactMap { $0 }.first.map { ["$": "dollar", "€": "euro", "£": "pound", "¥": "yen"][$0] ?? $0 }
                return [plain(digits), unit, group(4).map { units[$0] ?? $0 }].compactMap { $0 }.joined(separator: " ")
            }
            guard let word = group(5) else { return nil }
            let unit = group(6).map { units[$0] ?? $0 }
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

    struct Word: Equatable {
        var text: String
        var range: NSRange
        /// It may have its capital letter only for where it stands.
        var isAmbiguous: Bool
        var isTerm: Bool
    }

    private static let wordPattern = try? NSRegularExpression(pattern: "[\\p{L}][\\p{L}\\p{N}]*(?:[’'&-][\\p{L}\\p{N}]+)*")

    /// The words with a capital letter in them, but for the severities.
    static func words(_ text: String) -> [Word] {
        guard let wordPattern, text.contains(where: \.isUppercase) else { return [] }
        let ns = text as NSString
        let all = wordPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
        let long = all.filter { $0.length >= 4 }
        // In a Heading Written Like This a capital says nothing.
        let capitals = long.count { ns.substring(with: $0).first?.isUppercase == true }
        let isTitled = long.count >= 3 && capitals * 10 >= long.count * 7
        return all.compactMap { range in
            var word = ns.substring(with: range)
            for ending in ["'s", "’s", "'", "’"] where word.hasSuffix(ending) { word = String(word.dropLast(ending.count)); break }
            guard word.contains(where: \.isUppercase), !["I", "I'm", "I’m", "I'll", "I’ll", "I'd", "I’d", "I've", "I’ve"].contains(word),
                  !severities.contains(word.lowercased()), spelled[word.lowercased()] == nil, word.lowercased() != "one", units[word.lowercased()] == nil else { return nil }
            let letters = word.filter(\.isLetter)
            // IBM and SonicWall are what they are anywhere; "Password" isn't.
            let isOwn = letters.count > 1 && letters.allSatisfy(\.isUppercase)
                || zip(word, word.dropFirst()).contains { $0.isLowercase && $1.isUppercase }
            guard isOwn || word.first?.isUppercase == true else { return nil }
            return Word(
                text: word, range: NSRange(location: range.location, length: (word as NSString).length),
                isAmbiguous: !isOwn && (isTitled || beginsSentence(range.location, in: ns)),
                isTerm: terms.contains(word.uppercased()) || (isOwn && word.hasSuffix("s") && terms.contains(word.dropLast().uppercased())))
        }
    }

    private static func beginsSentence(_ place: Int, in text: NSString) -> Bool {
        var at = place - 1
        while at >= 0, let scalar = UnicodeScalar(text.character(at: at)), CharacterSet.whitespacesAndNewlines.contains(scalar) { at -= 1 }
        guard at >= 0 else { return true }
        return ".!?:;•|–—-(\"“‘'[…>/".utf16.contains(text.character(at: at))
    }

    static func names(_ text: String, known: Set<String>) -> [String] {
        let words = words(text)
        guard !words.isEmpty else { return [] }
        let tagged = words.contains { $0.isAmbiguous && !known.contains($0.text) } ? taggedNames(text) : []
        let isGerman = words.count > 2 && NLLanguageRecognizer.dominantLanguage(for: text) == .german
        var out: [String] = []
        for word in words where !word.isTerm {
            let isName = known.contains(word.text) || tagged.contains { NSIntersectionRange($0, word.range).length > 0 }
                || (!word.isAmbiguous && (!isGerman || word.text.dropFirst().contains(where: \.isUppercase)))
            if isName, !out.contains(word.text) { out.append(word.text) }
        }
        return out
    }

    /// People, places and companies, as macOS knows them.
    private static func taggedNames(_ text: String) -> [NSRange] {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var found: [NSRange] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: [.omitPunctuation, .omitWhitespace, .joinNames]) { tag, range in
            if let tag, [.personalName, .placeName, .organizationName].contains(tag) { found.append(NSRange(range, in: text)) }
            return true
        }
        return found
    }

    /// Numbers, names and severities, to tell the model what to keep.
    static func toKeep(_ text: String, known: Set<String>) -> [String] {
        let ns = text as NSString
        let amounts = (amount?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? []).map { ns.substring(with: $0.range) }.filter { $0.lowercased() != "one" }
        return amounts + names(text, known: known)
    }
}
