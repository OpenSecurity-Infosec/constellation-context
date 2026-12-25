import Foundation

/// One find-and-replace change a model asks for in the note.
public struct AskChange: Equatable, Sendable {
    public var find: String
    public var replace: String
    public var why: String

    public init(find: String, replace: String, why: String = "") {
        self.find = find
        self.replace = replace
        self.why = why
    }
}

/// What a reply to a question turned out to be. Only `.change` ever reaches a
/// note, and then only as changes held for the person to keep.
public enum AskReply: Equatable, Sendable {
    /// Small find-and-replace changes, each proven to be in the subject.
    case change(summary: String, changes: [AskChange])
    /// Words for the person to read. Nothing in them is ever applied.
    case answer(String)

    public var answerText: String? {
        if case .answer(let text) = self { text } else { nil }
    }
}

/// The reply format, strict on purpose. The first line is `ANSWER` or
/// `CHANGE`. After `ANSWER` comes the answer in Markdown. After `CHANGE`
/// comes one JSON object:
///
///     {"summary": "…", "changes": [{"find": "…", "replace": "…", "why": "…"}]}
///
/// Anything else, and any change that does not fit the text it is for, is an
/// answer: shown, never applied.
public enum AskReplyParser {
    public static let maxChanges = 40
    /// Characters in all finds and replaces together.
    public static let maxChangeCharacters = 60_000
    /// Characters of an answer that are kept. A longer one is cut.
    public static let maxAnswer = 40_000
    /// A reply longer than this is cut before it is looked at.
    public static let maxReply = 400_000

    enum Header { case answer, change }

    /// The header and the rest, if the reply starts with one.
    static func split(_ reply: String) -> (Header, String)? {
        let trimmed = reply.drop { $0.isWhitespace }
        guard let end = trimmed.firstIndex(where: \.isNewline) ?? (trimmed.count <= 8 ? trimmed.endIndex : nil) else { return nil }
        let word = trimmed[trimmed.startIndex..<end].trimmingCharacters(in: .whitespaces)
        let rest = end < trimmed.endIndex ? String(trimmed[trimmed.index(after: end)...]) : ""
        switch word {
        case "ANSWER": return (.answer, rest)
        case "CHANGE": return (.change, rest)
        default: return nil
        }
    }

    /// The answer as far as it has come, once the reply says it is one. Nil
    /// while that is not known, and for a change: nothing is shown early that
    /// might turn out to be something else.
    public static func answerSoFar(_ partial: String) -> String? {
        guard let (header, rest) = split(partial), header == .answer else { return nil }
        return String(rest.prefix(maxAnswer))
    }

    /// `subject` is the text a change may touch. `canChange` is false where
    /// there is no note to hold changes for.
    public static func parse(_ raw: String, subject: String, canChange: Bool, holdsMark: (String) -> Bool = { _ in false }) -> AskReply {
        let reply = raw.count > maxReply ? String(raw.prefix(maxReply)) : raw
        guard let (header, body) = split(reply) else { return .answer(cut(reply.trimmingCharacters(in: .whitespacesAndNewlines))) }
        switch header {
        case .answer:
            return .answer(cut(body.trimmingCharacters(in: .whitespacesAndNewlines)))
        case .change:
            let parsed = changes(in: body, subject: subject, holdsMark: holdsMark)
            if canChange, let parsed, parsed.fits { return .change(summary: parsed.summary, changes: parsed.changes) }
            let words = parsed?.summary ?? ""
            let shown = words.isEmpty ? body.trimmingCharacters(in: .whitespacesAndNewlines) : words
            return .answer(cut(shown + "\n\n(Not applied: this reply did not fit the note.)"))
        }
    }

    private static func cut(_ text: String) -> String {
        text.count > maxAnswer ? String(text.prefix(maxAnswer)) + "…" : text
    }

    private static func changes(in body: String, subject: String, holdsMark: (String) -> Bool) -> (summary: String, changes: [AskChange], fits: Bool)? {
        var json = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasPrefix("```") {
            var lines = json.components(separatedBy: "\n")
            lines.removeFirst()
            if lines.last?.trimmingCharacters(in: .whitespaces) == "```" { lines.removeLast() }
            json = lines.joined(separator: "\n")
        }
        guard let data = json.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = object["changes"] as? [[String: Any]]
        else { return nil }
        let summary = (object["summary"] as? String).map { String($0.prefix(300)) } ?? ""
        guard (1...maxChanges).contains(list.count) else { return (summary, [], false) }
        var out: [AskChange] = []
        var spots: [Range<String.Index>] = []
        var total = 0
        for entry in list {
            guard let find = entry["find"] as? String, let replace = entry["replace"] as? String,
                  !find.isEmpty, find != replace else { return (summary, [], false) }
            total += find.count + replace.count
            guard total <= maxChangeCharacters, !holdsMark(find), !holdsMark(replace) else { return (summary, [], false) }
            // It is in the subject, once: a find that could mean two places is no find.
            guard let first = subject.range(of: find), subject.range(of: find, range: first.upperBound..<subject.endIndex) == nil else { return (summary, [], false) }
            if spots.contains(where: { $0.overlaps(first) }) { return (summary, [], false) }
            spots.append(first)
            out.append(AskChange(find: find, replace: replace, why: (entry["why"] as? String).map { String($0.prefix(200)) } ?? ""))
        }
        return (summary, out, true)
    }
}
