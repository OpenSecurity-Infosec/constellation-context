import Foundation

/// Cleaning a model reply before it may be shown. Everything works
/// in characters (grapheme clusters), so emoji are never split and
/// lengths are character counts.
public enum SuggestCleaner {
    /// Quote marks that open a reply. A reply opening with one is
    /// dropped unless the text before the cursor already ends with
    /// an opening quote or bracket.
    static let openingQuoteMarks: Set<Character> = ["“", "\"", "‘", "«", "‹", "‚", "„"]
    static let openingBrackets: Set<Character> = ["(", "[", "{"]

    static let greetings: Set<String> = [
        "hello", "hi", "hey", "dear", "greetings", "good",
        "hallo", "servus", // German openers a model reaches for
        "bonjour", "salut",
    ]

    /// The default black-out check: the black-out mark, or the words
    /// "blacked out" in any case. Callers may inject their own
    /// (the app's secret redaction), which is asked instead.
    public static func containsBlackedOut(_ text: String) -> Bool {
        if text.contains("▮") { return true }
        return text.range(of: "blacked out", options: .caseInsensitive) != nil
    }

    /// The cleaned text to show after the cursor, or nil when the
    /// reply must be dropped. `before` is the text up to the cursor
    /// at request time (plus anything typed since, when shortened).
    /// `blackoutCheck` decides whether a reply holds blacked-out
    /// material; it is asked on the raw reply.
    public static func cleaned(
        reply: String,
        before: String,
        maxLengthCharacters: Int,
        blackoutCheck: @Sendable (String) -> Bool = SuggestCleaner.containsBlackedOut
    ) -> String? {
        guard !blackoutCheck(reply) else { return nil }

        // Collapse leading whitespace the model padded with, and
        // trailing whitespace; a reply of nothing is nothing.
        var text = reply.drop { $0.isWhitespace }
        while let last = text.last, last.isWhitespace { text = text.dropLast() }
        guard !text.isEmpty else { return nil }

        // Opens with a greeting: the model is writing a letter back.
        let firstWord = text.prefix { $0.isLetter || $0 == "'" }
        if greetings.contains(firstWord.lowercased()), wordFollowsGreeting(text, firstWord) {
            return nil
        }

        // Opens with a quote mark that was not open.
        if let first = text.first, openingQuoteMarks.contains(first) {
            let beforeTrimmed = before.reversed().drop { $0.isWhitespace }.first
            let alreadyOpen = beforeTrimmed.map { openingQuoteMarks.contains($0) || openingBrackets.contains($0) } ?? false
            if !alreadyOpen { return nil }
        }

        // Repeats the last five words before the cursor.
        let beforeWords = normalizedWords(before.suffix(400))
        let replyWords = normalizedWords(text.prefix(400))
        if beforeWords.count >= 5, replyWords.count >= 5,
           Array(replyWords.prefix(5)) == Array(beforeWords.suffix(5)) {
            return nil
        }

        // Cut at the chosen length, at a word boundary where one
        // exists inside the limit; CJK text with no spaces cuts at
        // the character limit instead. All in grapheme clusters.
        let limit = max(1, maxLengthCharacters)
        var body = String(text)
        if body.count > limit {
            let head = body.prefix(limit)
            if let boundary = head.lastIndex(where: \.isWhitespace) {
                body = String(head[..<boundary])
            } else {
                body = String(head)
            }
            while let last = body.last, last.isWhitespace { body.removeLast() }
            guard !body.isEmpty else { return nil }
        }

        return joined(before: before, reply: body)
    }

    /// "Good morning, ..." needs the second word to count as a
    /// greeting; a lone "Good" starting a sentence ("Good ideas …")
    /// is the writer's own next words, not an opener.
    static func wordFollowsGreeting(_ text: Substring, _ firstWord: Substring) -> Bool {
        if firstWord.lowercased() == "good" {
            let rest = text.dropFirst(firstWord.count).drop { $0.isWhitespace }
            let second = rest.prefix { $0.isLetter }.lowercased()
            return ["morning", "afternoon", "evening"].contains(second)
        }
        // "Hello"/"Hi"/"Dear" are greetings when followed by a pause
        // or a name-like word; "High hopes" is not an opener. The
        // next character after the word decides: punctuation, or a
        // capitalised name, means greeting; a lowercase continuation
        // word ("high", "heyday") was already excluded by taking the
        // whole letter run. Require a non-letter or end after it.
        let after = text.dropFirst(firstWord.count).first
        return after.map { !$0.isLetter } ?? true
    }

    static func normalizedWords(_ text: Substring) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { word in
            word.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”‘’«»()[]{}.,;:!?…"))
                .lowercased()
        }
    }

    /// The space where the reply joins the text before the cursor:
    /// one space to separate words, none before punctuation, none
    /// between CJK characters, none after an opening quote or
    /// bracket, and none at the start of a line. The result is the
    /// text that goes after the cursor (the ghost, and what Tab
    /// inserts); existing trailing space before the cursor is the
    /// document's, so it is not repeated here.
    public static func joined(before: String, reply: String) -> String {
        guard let first = reply.first else { return reply }
        if SuggestRules.noSpaceBefore.contains(first) { return reply }
        guard let last = before.reversed().drop(while: { $0 == "\r" }).first else { return reply }
        if last == "\n" || last == " " || last == "\t" { return reply }
        if openingQuoteMarks.contains(last) || openingBrackets.contains(last) { return reply }
        if SuggestRules.isCJK(last), SuggestRules.isCJK(first) { return reply }
        return " " + reply
    }
}
