import Foundation

/// What a person added to, or left out of, a file for the AI. It is a
/// Markdown note named after the file (`Scope.pdf.md`), so the original is
/// never touched (ADR-0003).
public struct Companion: Equatable, Sendable {
    public let url: URL
    /// The whole note, with any front matter we don't know about.
    public let document: MarkdownDocument
    /// SHA-256 of the file when it was marked, as lowercase hex.
    public let sourceHash: String
    /// Ids of the passages to keep from the AI.
    public let leaveOut: [String]

    /// What the person wrote about the file.
    public var note: String { document.body }

    /// True when the file is no longer the version that was marked. Show
    /// "This file changed since you marked it", and never move the marks.
    public func changedSinceMarked(fileHash: String) -> Bool { sourceHash != fileHash }

    /// For lists, search and project documents, which must not show a
    /// companion as a note of its own. True for a damaged one too.
    public static func isCompanion(_ text: String) -> Bool {
        !Set(keys(MarkdownDocument(parsing: text))).isDisjoint(with: marks) || hidesMarks(text)
    }

    // MARK: - Telling a companion from a note

    /// Front matter only a companion has. `source` is not one of them:
    /// people use it in their own notes.
    private static let marks: Set = ["source_hash", "leave_out"]

    /// Nil means a normal note that happens to have the name. Throws
    /// `.damaged` for a companion we can't fully trust, because reading past
    /// a problem could send the AI something the person left out.
    init?(url: URL, text: String, fileName: String) throws {
        let document = MarkdownDocument(parsing: text)
        guard Self.isCompanion(text) else { return nil }
        let keys = Self.keys(document)
        for key in ["source", "source_hash", "leave_out"] {
            let count = keys.filter { $0 == key }.count
            guard count == 1 || (count == 0 && key == "leave_out"),
                  document.keys.filter({ $0 == key }).count == count
            else { throw CompanionError.damaged }
        }
        guard let hash = document.value(for: "source_hash"), Self.isHash(hash),
              let source = document.value(for: "source"),
              source == fileName || source == Self.asWritten(fileName)
        else { throw CompanionError.damaged }
        let leaveOut = document.list(for: "leave_out")
        guard leaveOut.allSatisfy(Self.isPassageID), Self.marksAreAList(document) else { throw CompanionError.damaged }
        self.init(url: url, document: document, sourceHash: hash, leaveOut: leaveOut)
    }

    init(url: URL, document: MarkdownDocument, sourceHash: String, leaveOut: [String]) {
        self.url = url
        self.document = document
        self.sourceHash = sourceHash
        self.leaveOut = leaveOut
    }

    /// Top-level keys, with `"leave_out":` read the way YAML reads it.
    private static func keys(_ document: MarkdownDocument) -> [String] {
        document.keys.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
    }

    /// Front matter that `MarkdownDocument` can't see, because it follows a
    /// byte-order mark or never ends, but that has our keys in it.
    private static func hidesMarks(_ text: String) -> Bool {
        let text = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.first == "---" else { return false }
        return lines.dropFirst().prefix { $0 != "---" && $0 != "..." }
            .contains { line in marks.contains { line.hasPrefix($0 + ":") } }
    }

    /// `MarkdownDocument` skips lines under a key that aren't list items.
    /// Under `leave_out` that would drop a mark without a word.
    private static func marksAreAList(_ document: MarkdownDocument) -> Bool {
        let lines = (document.yaml ?? "").components(separatedBy: "\n")
        guard let span = MarkdownDocument.spans(lines).first(where: { $0.key == "leave_out" }) else { return true }
        return lines[(span.start + 1)..<(span.end + 1)].allSatisfy {
            let line = $0.trimmingCharacters(in: .whitespaces)
            return line.isEmpty || line.hasPrefix("#") || line.hasPrefix("-")
        }
    }

    /// `MarkdownDocument` escapes quotes and backslashes when it writes a
    /// value but not when it reads one back, so compare like with like.
    private static func asWritten(_ name: String) -> String? {
        var document = MarkdownDocument(body: "")
        document.setValue(name, for: "source")
        return document.value(for: "source")
    }

    static func isHash(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// The same rule as `Passage.isValid(id:)` in ContextDomain, which this
    /// module does not depend on.
    static func isPassageID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [35, 45, 46, 95].contains($0)
        }
    }
}

/// Carries no paths and no text, so it is safe to log.
public enum CompanionError: Error, Equatable, Sendable {
    /// A normal note already has the companion's name.
    case nameTaken
    /// There is a companion, but its front matter can't be trusted. Nothing
    /// from the file may go to an AI until the person fixes it.
    case damaged
    /// The companion is not the version the person was looking at.
    case conflict
    /// The file changed since it was marked. Marks must be made again.
    case changedSinceMarked
    /// Hidden folders such as `.obsidian` and `.trash`, or a name that can't
    /// be saved in front matter.
    case notAllowed
    case invalidMark
    case unreadable
    case notSaved

    public var message: String {
        switch self {
        case .nameTaken: "A note already has the name Context needs here. Rename that note to save your marks."
        case .damaged: "The note that holds your marks for this file can't be read. Fix or delete it."
        case .conflict: "Your marks for this file changed somewhere else. Reopen it to see the latest."
        case .changedSinceMarked: "This file changed since you marked it."
        case .notAllowed: "Context can't save marks for a file here."
        case .invalidMark: "That part of the file can't be marked."
        case .unreadable: "Context can't read your marks for this file. Check permissions."
        case .notSaved: "Your marks couldn't be saved. Check the folder's permissions and free space."
        }
    }
}
