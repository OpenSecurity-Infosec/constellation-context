import Foundation

/// Which parts of a note can be pulled longer or shorter: running text, and
/// long enough that there is something to leave out. Headings, lists, quotes,
/// tables, code, math and the header are never touched.
public enum StretchParagraphs {
    /// With fewer words than this there is nothing shorter to say.
    public static let fewestWords = 24
    /// With more it is not a paragraph anyone pulls, and too much to send.
    public static let mostWords = 4_000

    /// The paragraphs, top to bottom, without their last line break.
    ///
    /// A long line is a paragraph of its own, as the page draws it. Short
    /// lines one after another are one paragraph, as Markdown has it: text
    /// that was wrapped by hand, or thoughts typed line by line.
    ///
    /// - Parameters:
    ///   - skipsFirstLine: the first line is drawn as the note's title.
    ///   - isStretched: a line that was made shorter before. It is a paragraph
    ///     however short, so that its words can come back.
    public static func find(in text: NSString, skipsFirstLine: Bool, isStretched: (String) -> Bool = { _ in false }) -> [NSRange] {
        var lines: [(range: NSRange, text: String)] = []
        var at = 0
        while at < text.length {
            var end = 0, contentsEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: at, length: 0))
            let range = NSRange(location: at, length: contentsEnd - at)
            lines.append((range, text.substring(with: range)))
            at = end
        }
        var plain = Array(repeating: false, count: lines.count)
        var index = headerEnd(lines.map(\.text))
        if index == 0, skipsFirstLine { index = 1 }
        var fence: Character?, fenceLength = 0, inMath = false, inComment = false, inHTML = false, inList = false
        while index < lines.count {
            defer { index += 1 }
            let line = lines[index].text, bare = line.trimmingCharacters(in: .whitespaces)
            if let mark = fence {
                let run = bare.prefix { $0 == mark }.count
                if run >= fenceLength, run == bare.count { fence = nil }
                continue
            }
            if inMath { if bare.hasSuffix("$$") { inMath = false }; continue }
            if inComment { if bare.contains("%%") { inComment = false }; continue }
            if bare.isEmpty { inHTML = false; continue }
            if inHTML { continue }
            if let mark = bare.first, mark == "`" || mark == "~" {
                let run = bare.prefix { $0 == mark }.count
                if run >= 3 { (fence, fenceLength) = (mark, run); continue }
            }
            if bare.hasPrefix("$$") { inMath = !(bare.count > 3 && bare.hasSuffix("$$")); continue }
            if bare.hasPrefix("%%") { inComment = !bare.dropFirst(2).contains("%%"); continue }
            if bare.hasPrefix("<"), let next = bare.dropFirst().first, next.isLetter || next == "!" || next == "/" { inHTML = true; continue }
            let indent = line.prefix { $0 == " " || $0 == "\t" }
            if isListItem(bare) { inList = true; continue }
            if indent.contains("\t") || indent.count >= 4 || (inList && indent.count >= 2) { continue }
            inList = false
            plain[index] = isPlain(bare)
        }
        // A table without outer bars is known by the line under its head.
        for i in lines.indices where lines[i].text.contains("|") && lines[i].text.contains("-") && lines[i].text.allSatisfy({ "|:- \t".contains($0) }) {
            if i > 0 { plain[i - 1] = false }
            var next = i
            while next < lines.count, lines[next].text.contains("|") { plain[next] = false; next += 1 }
        }
        var found: [NSRange] = [], run: [Int] = []
        func endRun() {
            defer { run = [] }
            guard let first = run.first, let last = run.last else { return }
            guard (fewestWords...mostWords).contains(run.reduce(0, { $0 + words(in: lines[$1].text) })) else { return }
            found.append(NSUnionRange(lines[first].range, lines[last].range))
        }
        for i in lines.indices {
            guard plain[i] else { endRun(); continue }
            if words(in: lines[i].text) >= fewestWords || isStretched(lines[i].text) {
                endRun()
                if words(in: lines[i].text) <= mostWords { found.append(lines[i].range) }
            } else {
                run.append(i)
            }
        }
        endRun()
        return found
    }

    public static func words(in text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    /// The line after the header, or 0 without one.
    private static func headerEnd(_ lines: [String]) -> Int {
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return 0 }
        let end = lines.dropFirst().firstIndex { ["---", "..."].contains($0.trimmingCharacters(in: .whitespaces)) }
        return end.map { $0 + 1 } ?? 0
    }

    static func isListItem(_ bare: String) -> Bool {
        if let first = bare.first, "-*+".contains(first) { return bare.dropFirst().first.map { $0 == " " || $0 == "\t" } ?? true }
        let digits = bare.prefix { $0.isASCII && $0.isNumber }
        guard (1...9).contains(digits.count) else { return false }
        let rest = bare.dropFirst(digits.count)
        return (rest.first == "." || rest.first == ")") && (rest.dropFirst().first.map { $0 == " " || $0 == "\t" } ?? true)
    }

    /// Whether a line on its own is running text and no other Markdown.
    static func isPlain(_ bare: String) -> Bool {
        guard let first = bare.first, !isListItem(bare) else { return false }
        if first == ">" || first == "|" || bare.hasPrefix("![") || bare.hasPrefix("::") { return false }
        if first == "#", bare.drop(while: { $0 == "#" }).first.map({ $0 == " " || $0 == "\t" }) ?? true { return false }
        // Only tags: they say what the note is about and are not a sentence.
        if bare.split(separator: " ").allSatisfy({ $0.hasPrefix("#") }) { return false }
        // A footnote or a link's address.
        if first == "[", let close = bare.range(of: "]:"), !bare[..<close.lowerBound].contains(" ") { return false }
        let marks = Set(bare.filter { $0 != " " })
        return !(marks.count == 1 && ["-", "*", "_", "="].contains(first))
    }
}
