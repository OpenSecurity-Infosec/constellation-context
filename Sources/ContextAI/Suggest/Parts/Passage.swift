import Foundation

/// Picks the part of a page that shows how its writer writes: whole paragraphs
/// of prose that follow one another. No headings, lists, tables or code, and
/// no paragraph an AI wrote.
enum Passage {
    /// What a page of the person's should give, in words.
    static let goodLength = 150...400
    /// How long one may get when there is room that nothing else takes.
    static let mostWords = 800

    /// Nil when there is no prose in it, or not `least` words of it.
    static func pick(from body: String, least: Int, mostWords: Int = goodLength.upperBound, mostTokens: Int, aiMarks: Set<UInt64>) -> String? {
        var best: (text: String, words: Int)?
        for run in runs(body, aiMarks: aiMarks) {
            for start in run.indices {
                var kept: [String] = [], words = 0
                for paragraph in run[start...] {
                    let count = Self.count(paragraph)
                    guard words + count <= mostWords, tokens((kept + [paragraph]).joined(separator: "\n\n")) <= mostTokens else { break }
                    kept.append(paragraph)
                    words += count
                }
                if kept.isEmpty, let cut = cut(run[start], mostWords: mostWords, mostTokens: mostTokens) { (kept, words) = ([cut], Self.count(cut)) }
                if words > (best?.words ?? 0) { best = (kept.joined(separator: "\n\n"), words) }
                // The first long enough one: a page says it best at its start.
                if words >= goodLength.lowerBound { return best?.text }
            }
        }
        return best.flatMap { $0.words >= least ? $0.text : nil }
    }

    static func count(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    /// The sentences of a paragraph from its start that still fit.
    static func cut(_ paragraph: String, mostWords: Int, mostTokens: Int) -> String? {
        var words = 0, end: String.Index?, inWord = false, characters = 0
        for index in paragraph.indices {
            let character = paragraph[index]
            characters += 1
            if characters > mostTokens * 4 { break }
            if character.isWhitespace { inWord = false } else if !inWord { (inWord, words) = (true, words + 1) }
            if words > mostWords { break }
            let next = paragraph.index(after: index)
            if "。！？".contains(character) || (".!?".contains(character) && (next == paragraph.endIndex || paragraph[next].isWhitespace)) { end = next }
        }
        return end.map { String(paragraph[..<$0]) }
    }

    /// Paragraphs of prose with nothing else between them but headings.
    private static func runs(_ body: String, aiMarks: Set<UInt64>) -> [[String]] {
        var runs: [[String]] = [[]], paragraph: [String] = [], isProse = true
        var fence: String?
        func endParagraph() {
            let text = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            defer { (paragraph, isProse) = ([], true) }
            guard !text.isEmpty else { return }
            if isProse, AIWords.share(of: text, writtenByAI: aiMarks) <= PartsRules.mostAIShare { runs[runs.count - 1].append(text) } else if !runs[runs.count - 1].isEmpty { runs.append([]) }
        }
        for line in body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open) { fence = nil }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                endParagraph()
                runs.append([])
                fence = String(trimmed.prefix(3))
            } else if trimmed.isEmpty {
                endParagraph()
            } else if isHeading(trimmed) {
                endParagraph()
            } else if isOther(trimmed) {
                paragraph.append(line)
                isProse = false
            } else {
                paragraph.append(line)
            }
        }
        endParagraph()
        return runs.filter { !$0.isEmpty }
    }

    private static func isHeading(_ line: String) -> Bool {
        guard line.hasPrefix("#") else { return false }
        let rest = line.drop { $0 == "#" }
        // A line of nothing but tags is no prose either.
        return rest.first == " " || line.split(separator: " ").allSatisfy { $0.hasPrefix("#") }
    }

    /// A list, a quote, a table, an embed, a rule or indented code.
    private static func isOther(_ line: String) -> Bool {
        if line.hasPrefix(">") || line.hasPrefix("|") || line.hasPrefix("![") || line.hasPrefix("<") || line.hasPrefix("::") { return true }
        if let first = line.first, "-*+\u{2022}".contains(first), line.dropFirst().first.map({ $0 == " " || $0 == first }) ?? true { return true }
        let digits = line.prefix(while: \.isNumber)
        if !digits.isEmpty, let mark = line.dropFirst(digits.count).first, ".)".contains(mark) { return true }
        return false
    }

    /// A note's text without its first line when that says only what stands
    /// above it already.
    static func body(of text: String, under titles: [String]) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines), line = text.prefix { !$0.isNewline }
        guard line.hasPrefix("# ") else { return text }
        let heading = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
        guard titles.contains(where: { $0.compare(heading, options: [.caseInsensitive]) == .orderedSame }) else { return text }
        return text[line.endIndex...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// About four characters to a token, the way the client counts them.
    static func tokens(_ text: String) -> Int { (text.count + 3) / 4 }

    /// The first lines of a text that fit in `most` tokens, never half a line.
    /// A single line too long is cut at a sentence.
    static func lines(of text: String, mostTokens most: Int) -> String {
        guard tokens(text) > most else { return text }
        var kept: [Substring] = [], used = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if used + line.count + 1 > most * 4 { break }
            kept.append(line)
            used += line.count + 1
        }
        let whole = kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return whole.isEmpty ? (cut(text, mostWords: .max, mostTokens: most) ?? "") : whole
    }
}
