import Foundation

/// What a person added to, or left out of, a file for the AI. It is a
/// Markdown note named after the file (`Scope.pdf.md`), so the original is
/// never touched (ADR-0003).
public struct Companion: Equatable, Sendable {
    public let url: URL
    /// The whole note, with any front matter we don't know about.
    public let document: MarkdownDocument
    /// Name of the file it was made for, as read from the front matter.
    public let source: String
    /// SHA-256 of the file when it was marked, as lowercase hex.
    public let sourceHash: String
    /// Ids of the passages to keep from the AI.
    public let leaveOut: [String]

    var data: Data { Data(document.text.utf8) }

    /// What the person wrote about the file.
    public var note: String { document.body }

    /// True when the file is no longer the version that was marked. Show
    /// "This file changed since you marked it", and never move the marks.
    public func changedSinceMarked(fileHash: String) -> Bool { sourceHash != fileHash }

    /// For lists, search and project documents, which must not show a
    /// companion as a note of its own. True for a damaged one too.
    public static func isCompanion(_ text: String) -> Bool {
        let header = headerLines(MarkdownDocument(parsing: text))
        return !marks(in: header).isEmpty || !marks(in: topOutsideCode(text)).isEmpty
    }

    /// True when the text opens front matter (`---` on the first line) that
    /// does not close within it. If this is only the head of a note, its
    /// marks may stand further on.
    static func hasUnclosedFrontMatter(_ head: String) -> Bool {
        func fence(_ line: Substring) -> String { String(line).trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
        let lines = head.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first.map({ fence($0) == "---" }) == true else { return false }
        return !lines.dropFirst().contains { fence($0) == "---" || fence($0) == "..." }
    }

    // MARK: - Telling a companion from a note

    /// Front matter only a companion has. `source` is not one of them:
    /// people use it in their own notes.
    private static let markKeys = ["source_hash", "leave_out"]

    /// Nil means a normal note that happens to have the name. Throws
    /// `.damaged` for a companion we can't fully trust, because reading past
    /// a problem could send the AI something the person left out.
    init?(url: URL, text: String) throws {
        guard Self.isCompanion(text) else { return nil }
        let document = MarkdownDocument(parsing: text)
        let lines = Self.headerLines(document)
        // Any other way of writing a key, such as indented or quoted, is a
        // mark we would not read.
        guard Self.marks(in: lines).sorted() == Self.markKeys.filter({ Self.count($0, in: lines) == 1 }).sorted(),
              let source = try Self.entry("source", in: lines), source.count == 1,
              let hash = try Self.entry("source_hash", in: lines), hash.count == 1, Self.isHash(hash[0])
        else { throw CompanionError.damaged }
        let leaveOut = try Self.entry("leave_out", in: lines) ?? []
        guard leaveOut.allSatisfy(Self.isPassageID) else { throw CompanionError.damaged }
        self.init(url: url, document: document, source: source[0], sourceHash: hash[0], leaveOut: leaveOut)
    }

    init(url: URL, document: MarkdownDocument, source: String, sourceHash: String, leaveOut: [String]) {
        self.url = url
        self.document = document
        self.source = source
        self.sourceHash = sourceHash
        self.leaveOut = leaveOut
    }

    private static func headerLines(_ document: MarkdownDocument) -> [String] {
        (document.yaml ?? "").components(separatedBy: "\n")
    }

    private static func count(_ key: String, in lines: [String]) -> Int {
        MarkdownDocument.spans(lines).filter { $0.key == key }.count
    }

    /// The values under one top-level key. Nil if the key is absent.
    ///
    /// `MarkdownDocument` skips what it can't parse, so this counts what is
    /// written and throws unless the same number came back. It also gives the
    /// parser this one key only: a key with nothing after it, such as an empty
    /// `aliases:`, stops the app inside `MarkdownDocument.entries()`.
    private static func entry(_ key: String, in lines: [String]) throws -> [String]? {
        let spans = MarkdownDocument.spans(lines)
        guard let at = spans.firstIndex(where: { $0.key == key }) else { return nil }
        let first = lines[spans[at].start]
        let end = at + 1 < spans.count ? spans[at + 1].start : lines.count
        let below = lines[(spans[at].start + 1)..<end].filter {
            let line = $0.trimmingCharacters(in: .whitespaces)
            return !line.isEmpty && !line.hasPrefix("#")
        }
        let rest = first.drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces)
        let written: Int
        if rest.isEmpty {
            written = below.count
        } else {
            guard below.isEmpty else { throw CompanionError.damaged }
            let isEmptyList = rest.hasPrefix("[") && rest.hasSuffix("]")
                && rest.dropFirst().dropLast().allSatisfy(\.isWhitespace)
            written = isEmptyList ? 0 : rest.hasPrefix("[") ? rest.filter { $0 == "," }.count + 1 : 1
        }
        guard written > 0 else { return [] }
        // One entry that reaches the last line, or the parser would skip some.
        let only = MarkdownDocument.spans([first] + below)
        guard only.count == 1, only[0].end == below.count else { throw CompanionError.damaged }
        let header = (["---", first] + below + ["---", ""]).joined(separator: "\n")
        let values = MarkdownDocument(header: header, body: "").list(for: key)
        guard values.count == written else { throw CompanionError.damaged }
        return values
    }

    /// Every `source_hash` or `leave_out` used as a key, however it is
    /// written: indented, quoted, in a list, in braces, in capitals, or after
    /// invisible characters. Not in a `#` comment or in a sentence.
    private static func marks(in lines: [String]) -> [String] {
        lines.flatMap { line -> [String] in
            let line = line.lowercased()
            let parts = line.contains("{") ? line.split(separator: ",").map(String.init) : [line]
            return parts.compactMap { part in
                let start = part.drop { !$0.isLetter && !$0.isNumber && $0 != "#" && $0 != "`" }
                return markKeys.first { key in
                    start.hasPrefix(key) && start.dropFirst(key.count).first { $0 == ":" || $0.isLetter || $0.isNumber } == ":"
                }
            }
        }
    }

    /// The first 200 lines without fenced code, where a note may well show
    /// what a companion looks like.
    private static func topOutsideCode(_ text: String) -> [String] {
        var isCode = false
        return text.split(maxSplits: 200, omittingEmptySubsequences: false, whereSeparator: \.isNewline).prefix(200).compactMap {
            let line = $0.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("```") || line.hasPrefix("~~~") else { return isCode ? nil : String($0) }
            isCode.toggle()
            return nil
        }
    }

    // MARK: - Which file

    func isFor(_ fileName: String) -> Bool { source == fileName || source == Self.asWritten(fileName) }

    /// `source` as a file name. `MarkdownDocument` escapes quotes and
    /// backslashes when it writes a value but not when it reads one back.
    var possibleSources: Set<String> {
        [source, source.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")]
    }

    static func asWritten(_ name: String) -> String? {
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

/// What one change did to the notes that hold marks, to take it back exactly.
public struct CompanionStep: Equatable, Sendable {
    struct Part: Equatable, Sendable {
        let url: URL
        /// Nil when there was no note.
        let before: Data?
        let after: Data?
    }

    let parts: [Part]
    /// The file that took over the marks of another name. Nil for all else.
    let file: URL?
    public var reversed: CompanionStep { CompanionStep(parts: parts.map { Part(url: $0.url, before: $0.after, after: $0.before) }, file: file) }

    init(parts: [Part], file: URL? = nil) { (self.parts, self.file) = (parts.filter { $0.before != $0.after }, file) }

    /// From one companion to another. Nil stands for none.
    public init(from old: Companion?, to new: Companion?, takenOverBy file: URL? = nil) {
        if let old, let new, old.url == new.url {
            self.init(parts: [Part(url: old.url, before: old.data, after: new.data)], file: file)
        } else {
            self.init(parts: [old.map { Part(url: $0.url, before: $0.data, after: nil) }, new.map { Part(url: $0.url, before: nil, after: $0.data) }].compactMap(\.self),
                      file: file)
        }
    }

    public var isEmpty: Bool { parts.isEmpty }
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
    /// The file looks like one that was marked under another name. The person
    /// must say whether the marks belong to it.
    case needsConfirmation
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
        case .needsConfirmation: "This may be a file you marked under another name. Check its marks first."
        case .changedSinceMarked: "This file changed since you marked it."
        case .notAllowed: "Context can't save marks for a file here."
        case .invalidMark: "That part of the file can't be marked."
        case .unreadable: "Context can't read your marks for this file. Check permissions."
        case .notSaved: "Your marks couldn't be saved. Check the folder's permissions and free space."
        }
    }
}
