import Foundation

/// Notes, plain text and code. The passages, joined in order, are exactly
/// the file's text, so "the AI gets the file itself" stays true.
public struct TextDocumentReader: DocumentReader {
    public static let largestFile = 20 * 1_048_576

    public init() {}

    public var formats: Set<DocumentFormat> { [.markdown, .plainText, .sourceCode] }

    public func passages(of file: DocumentFile) async throws -> [Passage] {
        guard let text = TextDecoding.whole([UInt8](try file.data(limit: Self.largestFile))) else {
            throw DocumentError.notText
        }
        return Self.split(text, as: file.format)
    }

    /// A passage is a run of lines ended by a blank line. In code, one goes on
    /// until the next blank line followed by a line that is not indented, so a
    /// function stays whole. In a note, front matter is its own passage and a
    /// fenced block is never cut.
    static func split(_ text: String, as format: DocumentFormat) -> [Passage] {
        var lines: [Substring] = []
        var rest = text[...]
        while let newline = rest.utf8.firstIndex(of: UInt8(ascii: "\n")) {
            let next = rest.utf8.index(after: newline)
            lines.append(rest[..<next])
            rest = rest[next...]
        }
        if !rest.isEmpty { lines.append(rest) }

        let content = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var starts: [Int] = []
        var bodyStart = 0
        if format == .markdown, content.first == "---",
           let end = content.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }) {
            starts = [0]
            bodyStart = end + 1
        }
        /// The next line with text begins a passage, whatever it looks like.
        var mustStart = true
        var afterGap = false
        var fence: String?
        for i in bodyStart..<lines.count {
            let line = content[i]
            guard let first = line.first else {
                afterGap = true
                continue
            }
            let continues = format == .sourceCode && (lines[i].first?.isWhitespace == true || "})]".contains(first))
            if mustStart || (afterGap && fence == nil && !continues) {
                // Blank lines at the very top belong to the first passage.
                starts.append(starts.isEmpty ? 0 : i)
            }
            mustStart = false
            afterGap = false
            guard format == .markdown else { continue }
            if let open = fence {
                if line.hasPrefix(open), line.allSatisfy({ $0 == first }) { fence = nil }
            } else if line.hasPrefix("```") || line.hasPrefix("~~~") {
                fence = String(line.prefix { $0 == first })
            }
        }
        return starts.enumerated().map { n, start in
            let end = n + 1 < starts.count ? starts[n + 1] : lines.count
            let first = (start..<end).first { !content[$0].isEmpty } ?? start
            let last = (start..<end).last { !content[$0].isEmpty } ?? start
            return Passage(
                id: Passage.id("t", 1, n + 1),
                text: lines[start..<end].joined(),
                place: first == last ? "Line \(first + 1)" : "Lines \(first + 1)–\(last + 1)"
            )
        }
    }
}
