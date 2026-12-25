import Foundation

/// Where in the writing the cursor is, for a suggestion nobody asked
/// for. `none` is also the answer whenever it is unclear.
public enum SuggestMoment: Equatable, Sendable {
    case sentenceEnd, midSentence, emptyLine, none

    /// Judged from everything before the cursor. Reads the whole text,
    /// so call it off the main thread. The caller has already made sure
    /// that nothing but a line end follows the cursor.
    public static func at(endOf text: String) -> SuggestMoment {
        var text = text
        return text.withUTF8 { bytes in
            guard let start = proseStart(bytes) else { return .none }
            let lines = lastLines(of: bytes, from: start)
            guard let last = lines.last, !isInTableOrCode(lines) else { return .none }
            // A soft line break (Shift-Return) starts a new visible line.
            return inLine(last.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? last)
        }
    }

    // MARK: - The whole note

    /// Where the text after the last fence or the front matter starts, or
    /// nil when the end is inside one. Only a fence far above can still
    /// matter here, so this looks at bytes and turns just the lines that
    /// may be fences into text.
    private static func proseStart(_ bytes: UnsafeBufferPointer<UInt8>) -> Int? {
        let newline = UInt8(ascii: "\n"), carriageReturn = UInt8(ascii: "\r")
        let backtick = UInt8(ascii: "`"), tilde = UInt8(ascii: "~")
        var start = 0, lineStart = 0, run = 0
        var mayBeFence = false, inFrontMatter = false
        var fence: (mark: Character, length: Int, isQuoted: Bool)?
        for i in 0...bytes.count {
            if i < bytes.count, bytes[i] != newline, bytes[i] != carriageReturn {
                if bytes[i] == backtick || bytes[i] == tilde {
                    run += 1
                    if run == 3 { mayBeFence = true }
                } else {
                    run = 0
                }
                continue
            }
            defer { lineStart = i + 1; run = 0; mayBeFence = false }
            // The second half of a Windows line end isn't a line.
            if i > 0, i < bytes.count, i == lineStart, bytes[i] == newline, bytes[i - 1] == carriageReturn {
                if start == i { start = i + 1 }
                continue
            }
            if lineStart == 0 || inFrontMatter {
                let line = String(decoding: bytes[lineStart..<i], as: UTF8.self)
                if lineStart == 0, line == "---" { inFrontMatter = true; continue }
                if inFrontMatter {
                    if line == "---" || line == "...", i < bytes.count { inFrontMatter = false; start = i + 1 }
                    continue
                }
            }
            guard mayBeFence || fence?.isQuoted == true else { continue }
            let line = String(decoding: bytes[lineStart..<i], as: UTF8.self)[...]
            let isQuoted = line.drop(while: isSpace).first == ">"
            // A quote's fence ends with the quote.
            if fence?.isQuoted == true, !isQuoted { fence = nil; start = lineStart }
            if let open = fence {
                let content = line.drop { isSpace($0) || $0 == ">" }
                let run = content.prefix { $0 == open.mark }.count
                if run >= open.length, content.dropFirst(run).allSatisfy(isSpace), i < bytes.count { fence = nil; start = i + 1 }
            } else {
                let content = withoutMarkers(line).content
                guard let mark = content.first, mark == "`" || mark == "~" else { continue }
                let run = content.prefix { $0 == mark }.count
                if run >= 3, mark == "~" || !content.dropFirst(run).contains("`") { fence = (mark, run, isQuoted) }
            }
        }
        return fence == nil && !inFrontMatter ? start : nil
    }

    /// The last 200 lines. What a table or an indented line belongs to is
    /// close by; if not, it is taken for code and nothing is offered.
    private static func lastLines(of bytes: UnsafeBufferPointer<UInt8>, from start: Int) -> [Substring] {
        var from = bytes.count, count = 0
        while from > start {
            if bytes[from - 1] == UInt8(ascii: "\n") || bytes[from - 1] == UInt8(ascii: "\r") { count += 1 }
            if count == 200 { break }
            from -= 1
        }
        return String(decoding: bytes[from...], as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
    }

    private static func isInTableOrCode(_ lines: [Substring]) -> Bool {
        var inTable = false, inList = false, inIndentedCode = false, afterBlank = true
        for line in lines {
            let isBlank = line.allSatisfy(isSpace)
            defer { afterBlank = isBlank }
            if isBlank { inTable = false; continue }
            let (content, isListItem) = withoutMarkers(line)
            if content.contains("|"), content.contains("-"), content.allSatisfy({ "|-: \t".contains($0) }) { inTable = true }
            let isIndented = line.hasPrefix("    ") || line.prefix(while: isSpace).contains("\t")
            inIndentedCode = isIndented && !(isListItem && inList) && (afterBlank || inIndentedCode)
            if isListItem { inList = !inIndentedCode } else if !isIndented { inList = false }
        }
        return inTable || (inIndentedCode && !afterBlank)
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
        if content.allSatisfy(\.isWhitespace) { return line.allSatisfy(\.isWhitespace) ? .emptyLine : .none }
        let hashes = content.prefix { $0 == "#" }.count
        if (1...6).contains(hashes), content.dropFirst(hashes).first.map(isSpace) ?? true { return .none }
        // A table, or code or a link that is still open.
        if content.contains("|") || content.count(where: { $0 == "`" }) % 2 == 1 { return .none }
        if let link = content.range(of: "[[", options: .backwards), !content[link.upperBound...].contains("]]") { return .none }

        let endsWithSpace = content.last?.isWhitespace == true // Or a no-break space.
        let words = content.split(whereSeparator: \.isWhitespace)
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

    /// A stop that may not end the sentence: "e.g.", "J.", "U.S.A.", "am 3.".
    private static func isUnclearStop(_ word: Substring) -> Bool {
        var word = word
        while let last = word.last, last != "." { word = word.dropLast() }
        if word.hasSuffix("..") { return false }
        word = word.dropLast().drop { !$0.isLetter && !$0.isNumber }
        if word.count <= 1 { return word.first.map { $0.isLetter || $0.isNumber } ?? false }
        if word.count == 2, word.allSatisfy(\.isNumber) { return true }
        if word.split(separator: ".").allSatisfy({ $0.count == 1 && $0.first?.isLetter == true }) { return true }
        // "no." ends a sentence, "No. 5" doesn't.
        if ["No", "Nos", "Jan", "Mar", "Jun", "Fig", "Ed", "Est"].contains(word) { return true }
        return abbreviations.contains(word.lowercased())
    }

    private static let abbreviations: Set<String> = [
        "etc", "vs", "viz", "cf", "al", "approx", "dept", "vol", "pp",
        "dr", "mr", "mrs", "ms", "prof", "sr", "jr", "st", "mt", "ft",
        "feb", "apr", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "ph.d",
        // German and French.
        "bzw", "ca", "nr", "evtl", "ggf", "inkl", "bzgl", "usw", "str", "mme", "mlle",
    ]
}
