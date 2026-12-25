import Foundation

/// Where in the writing the cursor is, for a suggestion nobody asked
/// for. `none` is also the answer whenever it is unclear.
public enum SuggestMoment: Equatable, Sendable {
    case sentenceEnd, midSentence, emptyLine, none

    /// Judged from everything before the cursor. Reads the whole text,
    /// so call it off the main thread. The caller has already made sure
    /// that nothing but a line end follows the cursor.
    public static func at(endOf text: String) -> SuggestMoment {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        guard let last = lines.last, !isInsideBlock(lines) else { return .none }
        // A soft line break (Shift-Return) starts a new visible line.
        return inLine(last.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? last)
    }

    // MARK: - The whole note

    /// Whether the last line sits in front matter, a fence, a table or
    /// indented code.
    private static func isInsideBlock(_ lines: [Substring]) -> Bool {
        var start = 0
        if lines[0] == "---" {
            // Not closed yet: it is probably being typed.
            guard let end = lines.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }), end < lines.count - 1
            else { return true }
            start = end + 1
        }
        var fence: (mark: Character, length: Int, isQuoted: Bool)?
        var inTable = false, inList = false, inIndentedCode = false, afterBlank = true
        for line in lines[start...] {
            let isQuoted = line.drop(while: isSpace).first == ">"
            // A quote's fence ends with the quote.
            if fence?.isQuoted == true, !isQuoted { fence = nil }
            if let open = fence {
                let content = line.drop { isSpace($0) || $0 == ">" }
                let run = content.prefix { $0 == open.mark }.count
                if run >= open.length, content.dropFirst(run).allSatisfy(isSpace) { fence = nil; inTable = false }
                afterBlank = false
                continue
            }
            let (content, isListItem) = withoutMarkers(line)
            if let mark = content.first, mark == "`" || mark == "~" {
                let run = content.prefix { $0 == mark }.count
                if run >= 3, mark == "~" || !content.dropFirst(run).contains("`") {
                    fence = (mark, run, isQuoted)
                    continue
                }
            }
            let isBlank = line.allSatisfy(isSpace)
            if isBlank {
                inTable = false
            } else {
                if content.contains("|"), content.contains("-"), content.allSatisfy({ "|-: \t".contains($0) }) { inTable = true }
                let isIndented = line.hasPrefix("    ") || line.prefix { $0 == " " || $0 == "\t" }.contains("\t")
                inIndentedCode = isIndented && !(isListItem && inList) && (afterBlank || inIndentedCode)
                if isListItem { inList = !inIndentedCode } else if !isIndented { inList = false }
            }
            afterBlank = isBlank
        }
        return fence != nil || inTable || (inIndentedCode && !afterBlank)
    }

    private static func isSpace(_ c: Character) -> Bool { c == " " || c == "\t" }

    /// The line without its indent, quote marks, list marker and checkbox.
    private static func withoutMarkers(_ line: Substring) -> (content: Substring, isListItem: Bool) {
        var rest = line.drop(while: isSpace), isListItem = false
        while true {
            let digits = rest.prefix { $0.isASCII && $0.isNumber }.count
            let afterDigits = rest.dropFirst(digits)
            if rest.first == ">" {
                rest = rest.dropFirst()
            } else if let mark = rest.first, "-*+".contains(mark), rest.dropFirst().first.map(isSpace) == true {
                rest = rest.dropFirst(); isListItem = true
            } else if (1...9).contains(digits), let dot = afterDigits.first, dot == "." || dot == ")",
                      afterDigits.dropFirst().first.map(isSpace) == true {
                rest = afterDigits.dropFirst(); isListItem = true
            } else if isListItem, rest.first == "[", rest.dropFirst(2).first == "]" {
                rest = rest.dropFirst(3)
            } else {
                return (rest, isListItem)
            }
            rest = rest.drop(while: isSpace)
        }
    }

    // MARK: - The line

    private static func inLine(_ line: Substring) -> SuggestMoment {
        let content = withoutMarkers(line).content
        if content.isEmpty { return line.allSatisfy(isSpace) ? .emptyLine : .none }
        let hashes = content.prefix { $0 == "#" }.count
        if (1...6).contains(hashes), content.dropFirst(hashes).first.map(isSpace) ?? true { return .none }
        // A table, or code or a link that is still open.
        if content.contains("|") || content.count(where: { $0 == "`" }) % 2 == 1 { return .none }
        if let link = content.range(of: "[[", options: .backwards), !content[link.upperBound...].contains("]]") { return .none }

        let endsWithSpace = content.last.map(isSpace) == true
        let words = content.split(whereSeparator: isSpace)
        guard let lastWord = words.last else { return .none }
        if !endsWithSpace, lastWord.contains("://") || lastWord.hasPrefix("www.") { return .none }
        if let end = SuggestText.sentenceStop(of: lastWord) {
            return end == "." && isUnclearStop(lastWord) ? .none : .sentenceEnd
        }

        // What was written since the last sentence end.
        var sentence = words[...]
        if let end = words.lastIndex(where: { word in
            SuggestText.sentenceStop(of: word).map { $0 != "." || !isUnclearStop(word) } == true
        }) {
            sentence = words[(end + 1)...]
        }
        if endsWithSpace, sentence.count(where: { $0.contains { $0.isLetter || $0.isNumber } }) >= 4 { return .midSentence }
        // Chinese and Japanese have no spaces: about four words' worth
        // of characters, or a pause after a comma.
        let tail = sentence.joined().reversed().prefix { !"。！？!?".contains($0) }
        if let last = tail.first, SuggestText.isUnspaced(last), tail.count(where: SuggestText.isHanOrKana) >= 12 { return .midSentence }
        return .none
    }

    /// A stop that may not end the sentence: "e.g.", "J.", "am 3.".
    private static func isUnclearStop(_ word: Substring) -> Bool {
        var word = word
        while let last = word.last, last != "." { word = word.dropLast() }
        if word.hasSuffix("..") { return false }
        word = word.dropLast().drop { !$0.isLetter && !$0.isNumber }
        if word.count <= 1 { return word.first.map { $0.isLetter || $0.isNumber } ?? false }
        if word.count == 2, word.allSatisfy(\.isNumber) { return true }
        // "no." ends a sentence, "No. 5" doesn't.
        if ["No", "Nos", "Jan", "Mar", "Jun", "Fig", "Ed", "Est"].contains(word) { return true }
        return abbreviations.contains(word.lowercased())
    }

    private static let abbreviations: Set<String> = [
        "e.g", "i.e", "etc", "vs", "viz", "cf", "al", "approx", "dept", "vol", "pp",
        "dr", "mr", "mrs", "ms", "prof", "sr", "jr", "st", "mt", "ft",
        "feb", "apr", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "a.m", "p.m", "u.s", "u.k", "ph.d", "m.d",
        // German and French.
        "z.b", "d.h", "u.a", "bzw", "ca", "nr", "evtl", "ggf", "inkl", "bzgl", "usw", "str", "mme", "mlle",
    ]
}
