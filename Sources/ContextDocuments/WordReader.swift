import ContextDomain
import Foundation

/// Reads the text of `.docx` files.
///
/// `NSAttributedString` and `textutil` were tried first. They pass hidden
/// text on as if it were normal, lose footnotes and headers, and flatten
/// tables. So the parts are read here, by one parser with one set of rules
/// (`WordText`), under two promises:
///
/// - Text that Word hides or has deleted never comes out. When it isn't
///   certain that Word shows something, it is left out and the last passage
///   says so. A file whose styles or relationships can't be read is refused.
/// - Everything unpacked and everything kept is counted in bytes, over the
///   whole file, and reading stops soon after the task is cancelled.
public struct WordReader: DocumentReader {
    /// The `.docx` itself.
    public static let largestFile = 50 * 1_048_576
    /// The document, and each header, footer or notes part, unpacked. An
    /// ordinary contract with many tracked formats has reached 12 MB.
    public static let largestPart = 32 * 1_048_576
    /// Styles, numbering, settings and relationships.
    static let largestAuxiliaryPart = 5 * 1_048_576
    /// All parts together, unpacked.
    static let largestUnpacked = 64 * 1_048_576
    /// All text together, in UTF-8 bytes.
    static let largestText = 5 * 1_048_576

    public init() {}

    public var formats: Set<DocumentFormat> { [.docx] }

    /// Runs off the main thread, as every `nonisolated async` function does,
    /// and in the caller's own task, so cancelling reaches it.
    public func passages(of file: DocumentFile) async throws -> [Passage] {
        try Self.read(file, meter: UnpackMeter(limit: Self.largestUnpacked))
    }

    static func read(_ file: DocumentFile, meter: UnpackMeter) throws -> [Passage] {
        guard file.size <= largestFile else { throw DocumentError.tooLarge(limit: largestFile) }
        let parts = try WordParts(ZipDirectory(of: file), meter: meter)
        // Settings say nothing about hidden text, so a broken one is not worth
        // losing the document over. Even-page headers then stay out.
        var hasEvenPages: Bool? = false
        do {
            if let settings = try parts.auxiliary("settings") { hasEvenPages = try WordSettings.hasEvenPages(settings) }
        } catch DocumentError.unreadable { hasEvenPages = nil }
        let output = WordOutput(
            styles: try parts.auxiliary("styles").map { try WordStyles(reading: $0) } ?? WordStyles(),
            numbering: try parts.auxiliary("numbering").map { try WordNumbering(reading: $0) } ?? WordNumbering(),
            hasEvenPages: hasEvenPages ?? false)
        if hasEvenPages == nil { output.notices.insert(.unsure) }

        guard let document = try parts.scanner(parts.main) else { throw DocumentError.unreadable }
        try WordText.read(document, as: .body, into: output)

        for kind in WordNoteKind.allCases {
            let wanted = output.notes[kind] ?? [:]
            guard !wanted.isEmpty else { continue }
            if let name = parts.target(of: kind.rawValue + "s"), let part = try parts.scanner(name) {
                try WordText.read(part, as: .notes(kind), into: output)
            }
            output.finishNotes(kind)
        }
        for kind in WordMarginKind.allCases {
            var targets: [String] = []
            var seen: Set<String> = []
            for id in output.margins[kind] ?? [] {
                guard let name = parts.target(of: kind.rawValue, id: id) else {
                    output.notices.insert(.notRead)
                    continue
                }
                if seen.insert(name).inserted { targets.append(name) }
            }
            for (index, name) in targets.enumerated() {
                guard let part = try parts.scanner(name) else {
                    output.notices.insert(.notRead)
                    continue
                }
                let place = targets.count > 1 ? "\(kind.title) \(index + 1)" : kind.title
                try WordText.read(part, as: .margin(kind, place: place), into: output)
            }
        }
        return output.finish()
    }
}

/// Finds a Word file's parts through its relationships, as Word does.
private struct WordParts {
    let main: String
    private let zip: ZipDirectory
    private let meter: UnpackMeter
    /// Nil when the document has no list of relationships.
    private let relationships: [PartRelationship]?
    private let byID: [String: PartRelationship]

    init(_ zip: ZipDirectory, meter: UnpackMeter) throws {
        guard let main = try zip.mainPart(meter) else { throw DocumentError.unreadable }
        self.zip = zip
        self.main = main
        self.meter = meter
        relationships = try zip.relationships(of: main, limit: WordReader.largestAuxiliaryPart, meter: meter)
        // The ids are all different, or reading them would have failed.
        byID = Dictionary((relationships ?? []).map { ($0.id, $0) }) { first, _ in first }
        // Which of two style sheets counts would be a guess.
        for type in ["styles", "numbering", "settings", "footnotes", "endnotes"] {
            guard (relationships ?? []).filter({ $0.type == type }).count <= 1 else { throw DocumentError.unreadable }
        }
    }

    /// The only part of that type. Without any relationships, the usual name.
    func target(of type: String) -> String? {
        guard let relationships else { return "word/\(type).xml" }
        return relationships.first { $0.type == type }?.target
    }

    func target(of type: String, id: String) -> String? {
        byID[id].flatMap { $0.type == type ? $0.target : nil }
    }

    func scanner(_ name: String, limit: Int = WordReader.largestPart) throws -> XMLScanner? {
        guard let entry = try zip.entry(named: name) else { return nil }
        return try XMLScanner(zip.unpack(entry, limit: limit, meter: meter))
    }

    /// Nil when the file has none. One that is named but missing, or that
    /// can't be read, fails the file: it may be what says text is hidden.
    func auxiliary(_ type: String) throws -> XMLScanner? {
        let isNamed = relationships?.contains { $0.type == type } == true
        let name = isNamed ? target(of: type) : "word/\(type).xml"
        guard let name else { throw DocumentError.unreadable }
        let part = try scanner(name, limit: WordReader.largestAuxiliaryPart)
        guard part != nil || !isNamed else { throw DocumentError.unreadable }
        return part
    }
}
