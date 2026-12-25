import Foundation
import NaturalLanguage

/// Turns a model's reply into the text that may be shown at the cursor.
enum SuggestText {
    /// The reply as one line of plain prose that joins onto `before`, or
    /// nil when it must not be shown. `after` is the rest of the line.
    static func offer(from reply: String, before: String, after: String = "", limit: Int) -> String? {
        guard var text = reply.drop(while: \.isWhitespace).split(whereSeparator: \.isNewline).first, !isMarkup(text) else { return nil }
        text = trimmed(text)
        let line = before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? ""
        let quote = openQuote(in: line)

        if let first = text.first, quotes[first] != nil {
            if let quote, line.last == quote, first == quote {
                text = text.dropFirst() // The writer has already opened it.
            } else if quote.flatMap({ quotes[$0] })?.contains(first) != true {
                return nil
            }
        }
        if quote == nil, isGreeting(text) { return nil }
        guard let rest = withoutEcho(text, before: line) else { return nil }
        let isExact = rest.isJoined
        text = cut(rest.text, limit: limit)
        guard let first = text.first, let last = text.last else { return nil }

        let needsSpace = !isExact && spaceBelongs(
            between: line, and: first, openQuote: quote, replyHadSpace: reply.first?.isWhitespace == true
        )
        let runsIntoWord = after.first.map { isSpacedWord($0) } == true && isSpacedWord(last)
        return (needsSpace ? " " : "") + text + (runsIntoWord ? " " : "")
    }

    /// The next word, with the space before it and the punctuation after.
    static func firstWord(of text: String) -> String {
        guard let word = words(in: text).first else { return text }
        let rest = text[word.upperBound...]
        let end = rest.firstIndex { $0.isWhitespace || $0.isLetter || $0.isNumber } ?? text.endIndex
        return String(text[..<end])
    }

    // MARK: - Characters

    /// The mark that ends a sentence at the end of `text`, looking past
    /// closing quotes and brackets.
    static func sentenceStop(of text: Substring) -> Character? {
        text.reversed().first { !"\"”“’')]}»«›」』）】".contains($0) }.flatMap { ".!?…。！？؟۔।".contains($0) ? $0 : nil }
    }

    static func isHanOrKana(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x3040...0x30FF).contains(v) || (0x31F0...0x31FF).contains(v) || (0x3400...0x9FFF).contains(v)
            || v == 0x3005 || (0xF900...0xFAFF).contains(v) || (0x20000...0x3FFFF).contains(v)
    }

    /// Han, kana and their full-width punctuation, which take no spaces.
    static func isUnspaced(_ c: Character) -> Bool {
        isHanOrKana(c) || c.unicodeScalars.first.map { (0x3001...0x3020).contains($0.value) || (0xFF01...0xFF60).contains($0.value) } == true
    }

    private static func isSpacedWord(_ c: Character) -> Bool { (c.isLetter || c.isNumber) && !isHanOrKana(c) }

    /// Opening quote marks and what closes each.
    private static let quotes: [Character: String] = [
        "\"": "\"", "“": "”", "„": "“”", "«": "»", "»": "«", "‹": "›", "‘": "’", "‚": "‘’", "「": "」", "『": "』",
    ]

    private static func openQuote(in line: Substring) -> Character? {
        var open: [Character] = []
        for c in line {
            if let last = open.last, quotes[last]?.contains(c) == true { open.removeLast() } else if quotes[c] != nil { open.append(c) }
        }
        return open.last
    }

    // MARK: - Dropping and shortening

    private static func isMarkup(_ text: Substring) -> Bool {
        text.range(of: #"^(```|~~~|#{1,6}\s|[-*+]\s|\d{1,3}[.)]\s|>|\|)"#, options: .regularExpression) != nil
    }

    private static func isGreeting(_ text: Substring) -> Bool {
        text.range(of: #"^(Hello|Hi|Hey|Dear|Greetings|Good (morning|afternoon|evening)|Hallo|Guten (Morgen|Tag|Abend)|Liebe[r]?|Bonjour|Salut)\b(?!-)"#,
                   options: .regularExpression) != nil
    }

    /// Takes off words the reply repeats from just before the cursor.
    /// Nil when it repeats five or more, or it is unclear what is new.
    /// `isJoined` means the rest follows the cursor with no space added.
    private static func withoutEcho(_ text: Substring, before line: Substring) -> (text: Substring, isJoined: Bool)? {
        if let last = line.last, isHanOrKana(last) {
            let count = (2...20).last { text.count >= $0 && line.hasSuffix(text.prefix($0)) } ?? 0
            return count > 8 ? nil : (text.dropFirst(count), false)
        }
        func plain(_ word: Substring) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }
        let old = line.suffix(400).split(whereSeparator: \.isWhitespace).suffix(20).map(plain)
        let new = text.split(whereSeparator: \.isWhitespace)
        let count = (1...20).last { $0 <= old.count && $0 <= new.count && old.suffix($0) == new.prefix($0).map(plain)[...] && old.last != "" } ?? 0
        guard count < 5 else { return nil }
        let endsInWord = line.last.map { $0.isLetter || $0.isNumber } == true
        if count > 0 {
            if endsInWord || line.last?.isWhitespace == true, sentenceStop(of: trimmed(line)) == nil {
                let rest = text[new[count - 1].endIndex...]
                return endsInWord ? (rest, true) : (rest.drop(while: \.isWhitespace), true)
            }
            return count == 1 ? (text, false) : nil
        }
        // "strat" and then "strategy works": the writer has "strat" already.
        if endsInWord, let part = line.split(whereSeparator: { !$0.isLetter }).last, part.count >= 3,
           let whole = new.first, whole.lowercased().hasPrefix(part.lowercased()) {
            return (text.dropFirst(part.count), true)
        }
        return (text, false)
    }

    private static func cut(_ text: Substring, limit: Int) -> Substring {
        guard text.count > limit else { return text }
        let end = text.index(text.startIndex, offsetBy: limit)
        let whole = String(text)
        guard let word = words(in: whole).last(where: { $0.upperBound <= end }) else { return "" }
        return text[..<word.upperBound]
    }

    /// Words as the system finds them, in Chinese and Japanese as well.
    private static func words(in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, range, _, _ in found.append(range) }
        return found
    }

    private static func trimmed(_ text: Substring) -> Substring {
        var text = text
        while text.last?.isWhitespace == true { text = text.dropLast() }
        return text
    }

    // MARK: - Joining

    private static func spaceBelongs(
        between line: Substring, and first: Character, openQuote: Character?, replyHadSpace: Bool
    ) -> Bool {
        guard let last = line.last, !last.isWhitespace else { return false }
        if ";:!?»".contains(first) || last == "«" { return isFrench(line) }
        if ",.;:!?%)]}…".contains(first) || (openQuote.flatMap { quotes[$0] }?.contains(first) == true) { return false }
        if last == openQuote || "([{/@#_—".contains(last) { return false }
        if isUnspaced(last) || isUnspaced(first) {
            return replyHadSpace && isUnspaced(last) != isUnspaced(first)
        }
        // "l’" and "well-" go on; a closing quote or a dash doesn't.
        if "'’-".contains(last), line.dropLast().last?.isLetter == true { return false }
        return true
    }

    private static func isFrench(_ line: Substring) -> Bool {
        NLLanguageRecognizer.dominantLanguage(for: String(line.suffix(300))) == .french
    }
}
