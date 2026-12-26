import Foundation

/// An answer made ready to be written onto a board: plain lines of a width,
/// no Markdown marks, not too many.
public enum AnswerText {
    public static let width = 38
    public static let maxLines = 14

    public static func lines(_ answer: String, width: Int = AnswerText.width, maxLines: Int = AnswerText.maxLines) -> [String] {
        let width = max(width, 8)
        var out: [String] = []
        for raw in answer.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            while line.hasPrefix("#") { line.removeFirst() }
            line = line.trimmingCharacters(in: .whitespaces)
            for mark in ["**", "__", "`"] { line = line.replacingOccurrences(of: mark, with: "") }
            if line.hasPrefix("* ") { line = "- " + line.dropFirst(2) }
            if line.isEmpty {
                if out.last?.isEmpty == false { out.append("") }
                continue
            }
            var current = ""
            for word in line.split(separator: " ", omittingEmptySubsequences: true) {
                var word = Substring(word)
                while word.count > width {
                    if !current.isEmpty { out.append(current); current = "" }
                    out.append(String(word.prefix(width)))
                    word = word.dropFirst(width)
                }
                if current.isEmpty { current = String(word) } else if current.count + 1 + word.count <= width { current += " " + word } else {
                    out.append(current)
                    current = String(word)
                }
            }
            if !current.isEmpty { out.append(current) }
        }
        while out.last?.isEmpty == true { out.removeLast() }
        guard out.count > maxLines else { return out }
        var cut = Array(out.prefix(maxLines))
        while cut.last?.isEmpty == true { cut.removeLast() }
        cut[cut.count - 1] = String(cut[cut.count - 1].prefix(width - 1)) + "…"
        return cut
    }

    /// The lines as one text, for the board.
    public static func text(_ answer: String) -> String { lines(answer).joined(separator: "\n") }
}
