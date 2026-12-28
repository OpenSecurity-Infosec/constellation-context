import Foundation

/// What goes below one line: one or more sentences, each with where it is from.
public struct FillInAddition: Equatable, Sendable {
    public struct Sentence: Equatable, Sendable {
        public var text: String
        public var sources: [Source]
    }

    public struct Source: Equatable, Sendable {
        public var passage: FillInPassage
        /// The words of the passage that say it.
        public var quote: String
    }

    /// The number of the line it goes below.
    public var line: Int
    public var sentences: [Sentence]
    public var text: String { sentences.map(\.text).joined(separator: " ") }
}

/// Holds what a model wrote against what it was given. Code decides this, not
/// the model: a sentence that names no source, or has a number, a date, a name
/// or an address that its source hasn't, is left out.
///
/// What it can't see is a claim that is wrong without one of these. That is why
/// each sentence shows its source, and why nothing is in the note before Keep.
enum FillInAnswer {
    static let mostSentences = 4, mostWords = 60

    static func check(
        _ reply: String, lines: [FillInLine], passages: [FillInPassage], page: FillInPage, known: Set<String> = [], holdsMark: (String) -> Bool
    ) -> [FillInAddition]? {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
              let json = try? JSONSerialization.jsonObject(with: Data(reply[start...end].utf8)) as? [String: Any], let items = json["items"] as? [[String: Any]] else { return nil }
        var out: [Int: FillInAddition] = [:]
        // What the note says already, and what was added further up.
        var said = Set((page.rough.map(\.text) + page.rest.values).flatMap { [$0] + sentences($0) }.map(plain))
        for item in items {
            guard let number = whole(item["line"]), lines.indices.contains(number - 1), let add = item["add"] as? [[String: Any]] else { continue }
            let line = lines[number - 1]
            for one in add {
                let have = out[line.number]?.sentences ?? []
                guard have.count < mostSentences, let raw = one["text"] as? String, !holdsMark(raw), let text = clean(raw),
                      LensText.wordCount(have.map(\.text).joined(separator: " ") + " " + text) <= mostWords else { continue }
                let from = (one["from"] as? [[String: Any]] ?? []).compactMap { source -> FillInAddition.Source? in
                    guard let id = whole(source["id"]), passages.indices.contains(id - 1) else { return nil }
                    return .init(passage: passages[id - 1], quote: quote(source["words"] as? String ?? "", in: passages[id - 1].words, for: text))
                }
                var seen = Set<Int>()
                let sources = from.filter { source in passages.firstIndex(of: source.passage).map { seen.insert($0).inserted } ?? false }
                guard !sources.isEmpty, !said.contains(plain(text)), isBacked(text, by: sources.map(\.passage), line: line.text, known: known) else { continue }
                said.insert(plain(text))
                out[line.number, default: FillInAddition(line: line.number, sentences: [])].sentences.append(.init(text: text, sources: Array(sources.prefix(3))))
            }
        }
        return out.values.sorted { $0.line < $1.line }
    }

    /// Every fact of the sentence is in what it is said to be from, or in the
    /// person's own line.
    static func isBacked(_ text: String, by passages: [FillInPassage], line: String, known: Set<String>) -> Bool {
        let given = passages.map { [$0.heading, $0.speaker.map { $0 + "." }, $0.words].compactMap(\.self).joined(separator: "\n") }.joined(separator: "\n") + "\n" + LensText.plain(line)
        let names = Set(LensGuard.words(given).filter { !$0.isTerm }.map(\.text))
        let want = LensGuard.facts(text, known: known.union(names)), have = LensGuard.facts(given, known: known.union(names))
        // "8" may stand for "8pm" or "eight o'clock", which are other amounts
        // to the guard. The number itself has to be there.
        func numbers(_ amounts: [String]) -> Set<String> { Set(amounts.compactMap { $0.split(separator: " ").first.map(String.init) }.map(bare)) }
        func units(_ amounts: [String]) -> Set<String> { Set(amounts.flatMap { $0.split(separator: " ").dropFirst().map(String.init) }).subtracting(["am", "pm", "o'clock", "uhr", "th", "st", "nd", "rd"]) }
        let small = given.lowercased()
        guard numbers(want.amounts).isSubset(of: numbers(have.amounts)), units(want.amounts).allSatisfy({ units(have.amounts).contains($0) || small.contains($0) }),
              Set(want.dates).isSubset(of: have.dates), want.names.allSatisfy({ name in openers.contains(name) && text.hasPrefix(name + " ") || isName(name, in: given, names) }), Set(want.marks).isSubset(of: have.marks),
              Set(LensGuard.technical(text).paths).isSubset(of: LensGuard.technical(given).paths) else { return false }
        // And it has to be about the same thing at all.
        let words = content(text), source = content(given)
        return words.isEmpty || words.contains { word in source.contains { $0 == word || word.count > 4 && $0.count > 4 && $0.prefix(5) == word.prefix(5) } }
    }

    /// "8:00" is "8".
    private static func bare(_ number: String) -> String { number.hasSuffix(":00") ? String(number.dropLast(3)) : number }

    private static func isName(_ name: String, in given: String, _ names: Set<String>) -> Bool {
        names.contains(name) || given.range(of: "(?<![\\p{L}\\p{N}])\(NSRegularExpression.escapedPattern(for: name))(?![\\p{L}\\p{N}])", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// In front of a short sentence macOS takes them for names: "Ends Jan 22."
    private static let openers: Set<String> = [
        "Ends", "Starts", "Begins", "Finishes", "Runs", "Lasts", "Takes", "Goes", "Comes", "Needs", "Wants", "Asks", "Says", "Sends", "Gets", "Gives", "Brings", "Owns", "Covers", "Includes", "Excludes", "Costs", "Due",
    ]

    private static let small: Set<String> = [
        "the", "and", "for", "that", "this", "with", "from", "will", "are", "was", "were", "has", "have", "had", "not", "but", "his", "her", "their", "they", "them", "she", "him", "you", "your", "our", "who", "what", "when", "where", "which", "does", "did", "than", "then", "there", "here", "its", "into", "about",
        "der", "die", "das", "und", "ist", "sind", "war", "wird", "werden", "nicht", "mit", "von", "für", "auf", "ein", "eine", "den", "dem", "des", "sie", "wir", "ihr", "aber", "oder", "auch", "bei", "zum", "zur",
    ]

    static func content(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { ($0.count > 2 || $0.contains(where: \.isNumber)) && !small.contains($0) })
    }

    // MARK: - Words

    /// One line of plain words that means nothing special in Markdown, or nil.
    static func clean(_ raw: String) -> String? {
        guard raw.count <= 600, let text = LensRequest.clean(raw), text.contains(where: \.isLetter),
              // A tag could make the whole note private, a link lead anywhere.
              StretchReply.pointers(in: text).allSatisfy({ $0.hasPrefix("http") }), !text.contains("::"), !text.contains("%%"), !text.contains("<"),
              text.prefixMatch(of: #/[\#>|+*\-]|[0-9]+[.)][ ]/#) == nil, !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format }) else { return nil }
        return ".!?…:".contains(text.last ?? " ") || text.hasSuffix("”") || text.hasSuffix("\"") ? text : text + "."
    }

    /// The words the model says it took, when they are in the passage, with the
    /// sentence they are part of. Else the sentence of the passage that has most
    /// in common with the new one.
    static func quote(_ words: String, in passage: String, for text: String, most: Int = 240) -> String {
        let all = sentences(passage), wanted = words.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\"“”„‘’'.…"))
        if wanted.count > 5, let found = passage.range(of: wanted, options: [.caseInsensitive, .diacriticInsensitive]) {
            var place = passage.startIndex..<passage.startIndex
            var parts: [String] = []
            for sentence in all {
                guard let next = passage.range(of: sentence, range: place.upperBound..<passage.endIndex) else { continue }
                place = next
                if next.overlaps(found) { parts.append(sentence) }
            }
            let whole = parts.joined(separator: " ")
            return whole.count <= most && !whole.isEmpty ? whole : cut(String(passage[found]), most)
        }
        let about = content(text)
        var best = 0, count = -1
        for (i, sentence) in all.enumerated() {
            let shared = content(sentence).intersection(about).count
            if shared > count { (best, count) = (i, shared) }
        }
        guard !all.isEmpty else { return cut(passage, most) }
        var out = all[best]
        // A short one says more with the next.
        if all.indices.contains(best + 1), out.count + all[best + 1].count < 110 { out += " " + all[best + 1] }
        return cut(out, most)
    }

    private static func cut(_ text: String, _ most: Int) -> String { text.count <= most ? text : text.prefix(most - 1).trimmingCharacters(in: .whitespaces) + "…" }

    static func sentences(_ text: String) -> [String] {
        var out: [String] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.bySentences]) { _, range, _, _ in
            let one = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !one.isEmpty { out.append(one) }
        }
        return out
    }

    private static func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
    private static func whole(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue ?? (value as? String).flatMap { Int($0) } }
}
