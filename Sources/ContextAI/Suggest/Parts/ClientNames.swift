import Foundation

/// Finds the names of clients in a text, so that a page about one client is
/// never written from a page about another. It looks for too much rather than
/// too little: a page left out by mistake is seen in the list and can be
/// explained, a name in the wrong letter can't be taken back.
///
/// "The Halden Group", "Halden Shipping AS" and `client/halden-shipping` are
/// all found by "Halden", because that is what people write.
public struct ClientNames: Sendable {
    /// How a name has to stand in a text to count.
    private enum Rule: Sendable {
        /// In any letter case; from the start of a word on, when it is long.
        case any
        /// A word of its own with a capital: "Target", not "a target".
        case capital
        /// All in capitals: "EY", "H&M", "3M".
        case capitals
    }

    private struct Pattern: Sendable {
        var name: Int
        /// Letters and digits only, folded: "Nord Lys AS" is "nordlysas".
        var bytes: [UInt8]
        var rule: Rule
    }

    public private(set) var all: [String] = []
    private var patterns: [Pattern] = []
    /// The patterns by their first two letters, so that a text is gone
    /// through once, however many clients there are.
    private var starting: [UInt16: [Int]] = [:]
    /// Which spelling stands for a client that is written in two ways.
    private var same: [String: String] = [:]

    public init(_ list: [String]) {
        var seen = Set<String>(), names: [String] = [], cores: [String: [String]] = [:]
        for raw in list {
            let name = Self.plain(raw), words = Self.words(name).map(\.folded), squeezed = words.joined()
            let core = Self.core(words)
            if !core.isEmpty { cores[core.joined()] = cores[core.joined()] ?? core }
            // One letter would be found everywhere.
            guard squeezed.utf8.count > 1, seen.insert(squeezed).inserted else { continue }
            names.append(name)
            add(squeezed, squeezed.utf8.count > 2 ? .any : .capitals, of: names.count - 1)
            if core.count > 1 {
                add(core.joined(), .any, of: names.count - 1)
                if let first = core.first, let rule = Self.rule(ofFirst: first) { add(first, rule, of: names.count - 1) }
            } else if let one = core.first, one != squeezed, !Self.common.contains(one) {
                add(one, one.utf8.count < 3 ? .capitals : Self.ordinary.contains(one) ? .capital : .any, of: names.count - 1)
            }
        }
        all = names
        // "Larkspur" is "Larkspur Logistics" while no other client is called
        // Larkspur something, and while the word can only be a name.
        let byFirst = Dictionary(grouping: cores) { $0.value.first ?? "" }
        for (key, core) in cores {
            guard let first = core.first, first.utf8.count > 2, !Self.common.contains(first), !Self.ordinary.contains(first) else { continue }
            let longer = (byFirst[first] ?? []).filter { $0.key != key && $0.value.starts(with: core) }
            if longer.count == 1, let one = longer.first { same[key] = one.key }
        }
    }

    private mutating func add(_ text: String, _ rule: Rule, of name: Int) {
        let bytes = Array(text.utf8)
        guard bytes.count > 1 else { return }
        patterns.append(Pattern(name: name, bytes: bytes, rule: rule))
        starting[Self.start(bytes[0], bytes[1]), default: []].append(patterns.count - 1)
    }

    private static func start(_ a: UInt8, _ b: UInt8) -> UInt16 { UInt16(a) << 8 | UInt16(b) }

    /// The same for every way a client is written: "Halden AS", "halden".
    public func id(_ raw: String) -> String {
        let core = Self.core(Self.words(Self.plain(raw)).map(\.folded)).joined()
        var id = core
        for _ in 0..<8 { guard let next = same[id] else { break }; id = next }
        return id
    }

    /// "[[Larkspur Logistics|Larkspur]]" and "client/larkspur" as a name.
    public static func plain(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\"'#"))
        if name.hasPrefix("[["), name.hasSuffix("]]") {
            name = String(name.dropFirst(2).dropLast(2))
            if let bar = name.firstIndex(of: "|") { name = String(name[..<bar]) }
            if let hash = name.firstIndex(of: "#") { name = String(name[..<hash]) }
        }
        if let slash = name.lastIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
        if name.lowercased().hasSuffix(".md") { name = String(name.dropLast(3)) }
        return name.trimmingCharacters(in: .whitespaces)
    }

    /// The clients that `text` names, by the names given to `init`.
    public func found(in text: String) -> Set<String> {
        guard !patterns.isEmpty else { return [] }
        var joined: [UInt8] = [], starts: [Bool] = [], capitals: [Bool] = [], wordOf: [Int] = []
        for (number, word) in Self.words(text).enumerated() {
            let bytes = Array(word.folded.utf8)
            for (index, byte) in bytes.enumerated() {
                joined.append(byte)
                starts.append(index == 0)
                capitals.append(word.isAllCapitals || (index == 0 && word.hasCapital))
                wordOf.append(number)
            }
        }
        guard joined.count > 1 else { return [] }
        var found = Set<Int>()
        for at in 0..<(joined.count - 1) {
            guard let here = starting[Self.start(joined[at], joined[at + 1])] else { continue }
            for index in here where !found.contains(patterns[index].name) {
                let name = patterns[index].bytes, end = at + name.count
                guard end <= joined.count, joined[at..<end].elementsEqual(name) else { continue }
                let isWord = starts[at] && (end == joined.count || starts[end])
                // "Acmes".
                let isPlural = starts[at] && !isWord && joined[end] == UInt8(ascii: "s") && (end + 1 == joined.count || starts[end + 1])
                let counts = switch patterns[index].rule {
                // From the start of a word on ("Larkspur's", "larkspurvpn"), or
                // inside one word ("mylarkspur"). Not from the middle of a word
                // into the next. A short name is a word of its own.
                case .any: isWord || isPlural || (name.count >= 6 && (starts[at] || wordOf[at] == wordOf[end - 1]))
                case .capital: (isWord || isPlural) && capitals[at]
                case .capitals: (isWord || isPlural) && capitals[at..<end].allSatisfy(\.self)
                }
                if counts { found.insert(patterns[index].name) }
            }
        }
        return Set(found.map { all[$0] })
    }

    private struct Word {
        var folded: String
        var hasCapital: Bool
        /// A digit is as good as a capital.
        var isAllCapitals: Bool
    }

    private static func words(_ text: String) -> [Word] {
        text.split { !($0.isLetter || $0.isNumber) }.map { word in
            Word(
                folded: String(word).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased(),
                // A letter that has no case, as in Chinese, counts as one.
                hasCapital: word.first.map { !$0.isLowercase } ?? false, isAllCapitals: word.allSatisfy { !$0.isLowercase })
        }
    }

    /// What of a name is the name: no "The" before it and no "Group" or "AS"
    /// after it. The whole name when nothing else is left.
    private static func core(_ words: [String]) -> [String] {
        var core = words[...]
        if core.count > 1, core.first == "the" { core = core.dropFirst() }
        while core.count > 1, let last = core.last, forms.contains(last) { core = core.dropLast() }
        return Array(core)
    }

    /// Whether the first word of a longer name says enough by itself.
    private static func rule(ofFirst word: String) -> Rule? {
        if common.contains(word) { return nil }
        switch word.utf8.count {
        case ..<2: return nil
        case 2: return notNames.contains(word) ? nil : .capitals
        case 3, 4: return .capital
        default: return ordinary.contains(word) ? .capital : .any
        }
    }

    /// Kinds of company, and what stands after a name without being a part of it.
    private static let forms: Set<String> = [
        "as", "asa", "ab", "ag", "aps", "bv", "nv", "oy", "oyj", "sa", "sas", "sarl", "srl", "spa", "kg", "gmbh", "se", "plc", "ltd", "limited", "llc", "llp",
        "lp", "inc", "incorporated", "corp", "corporation", "co", "company", "pty", "pte", "group", "holding", "holdings",
    ]

    /// Two capitals that are mostly something else.
    private static let notNames: Set<String> = [
        "ai", "am", "an", "as", "at", "be", "by", "do", "eu", "go", "hr", "id", "if", "in", "ip", "is", "it", "me", "my", "no", "of", "ok", "on", "or", "os",
        "pc", "pm", "pr", "qa", "so", "to", "tv", "ui", "uk", "up", "us", "we",
    ]

    /// First words that many names share and that say nothing alone.
    private static let common: Set<String> = [
        "north", "south", "northern", "southern", "eastern", "western", "first", "second", "third", "national", "international", "united",
        "american", "european", "british", "general", "global", "group", "royal", "saint", "blue", "green", "black", "white", "silver", "golden",
        "great", "grand", "little", "department", "ministry", "university", "college", "hospital", "bank", "insurance", "company", "city",
        "county", "state", "republic", "central", "public", "digital", "security", "health", "school", "institute", "church", "museum",
        "smart", "super", "today", "modern", "community", "foundation", "association", "society", "office", "agency", "council", "people",
        // Short ones that start a sentence.
        "a", "all", "and", "any", "are", "art", "at", "best", "big", "but", "can", "care", "data", "day", "did", "do", "each", "east", "easy", "every", "fast", "for",
        "free", "from", "full", "get", "gold", "good", "had", "has", "have", "her", "here", "high", "his", "home", "how", "in", "it", "its", "just", "last",
        "let", "life", "like", "live", "long", "low", "main", "many", "mid", "more", "most", "my", "net", "new", "next", "no", "not", "now", "off",
        "old", "on", "one", "only", "open", "our", "out", "over", "pro", "real", "red", "sea", "she", "some", "sun", "team", "test", "that", "the", "then",
        "they", "this", "time", "top", "true", "two", "up", "us", "very", "was", "we", "web", "west", "what", "when", "who", "why", "will", "with", "work", "you",
        "your", "port", "city", "fire", "food", "land", "park", "plan", "safe", "tech", "world",
    ]

    /// Names that are words too: they count only with a capital.
    private static let ordinary: Set<String> = [
        "advance", "agile", "alert", "allied", "alpha", "anchor", "apple", "arrow", "atlas", "beacon", "block", "bridge", "bright", "broad", "brook", "build",
        "business", "canal", "capital", "castle", "cedar", "change", "channel", "charter", "chart", "circle", "clean", "clear", "cloud", "coast", "common", "connect", "copper",
        "corner", "country", "cross", "crown", "delta", "design", "direct", "dynamic", "eagle", "early", "earth", "energy", "engine", "every", "exact", "express", "falcon",
        "family", "field", "final", "focus", "forest", "forward", "fresh", "future", "garden", "gateway", "giant", "glass", "grove", "guard", "guide", "harbor", "harbour",
        "heart", "hidden", "honest", "house", "human", "impact", "iron", "island", "joint", "journey", "junior", "knight", "label", "large", "leader", "legal", "level",
        "liberty", "light", "local", "lunar", "major", "maker", "maple", "marine", "market", "master", "match", "media", "medical", "metro", "midnight", "mobile", "model",
        "motion", "mountain", "native", "network", "noble", "novel", "ocean", "online", "orange", "orbit", "order", "other", "outside", "paper", "partner", "patient", "phase",
        "phone", "pilot", "pioneer", "planet", "point", "power", "precision", "premier", "press", "price", "prime", "private", "project", "proper", "quality", "quick", "radio",
        "rapid", "ready", "regional", "remote", "report", "retail", "right", "river", "rocket", "round", "safety", "scale", "secure", "select", "senior", "service", "shadow",
        "sharp", "shell", "shield", "signal", "simple", "single", "social", "solar", "solid", "sound", "source", "space", "spark", "special", "spring", "square", "stable",
        "standard", "stone", "store", "storm", "stream", "street", "strong", "studio", "summer", "summit", "sunrise", "supply", "swift", "system", "systems", "table",
        "target", "their", "there", "these", "thing", "three", "tiger", "total", "tower", "trade", "transport", "travel", "trust", "union", "unity", "universal", "urban", "value",
        "valley", "vector", "victory", "vision", "visual", "vital", "water", "where", "which", "whole", "winter", "wonder", "young",
    ]
}
