import Foundation

/// Reads one or more file formats. This is the contract every kind follows.
///
/// **How to add a file kind** (the reasons are in ADR-0003)
///
/// 1. Add one new file with a `Sendable` type that conforms to this protocol.
///    It goes in `Sources/ContextDomain/Documents/` if Foundation is enough,
///    or in the `ContextDocuments` module if it needs PDFKit, Vision, ImageIO,
///    AppKit or SQLite.
/// 2. List the formats it reads in `formats`. Don't test the bytes again:
///    `DocumentRecognizer` has already done that. A format that isn't in
///    `DocumentFormat` yet needs a case there, a rule in the recognizer and
///    a test for both.
/// 3. In `passages(of:)`, number passages by position: `Passage.id("p", 3, 2)`.
///    Give `areas` for anything that can also be shown as a picture, or the
///    picture can't be shared once a passage is left out.
/// 4. Never write to the file or beside it. Throw `DocumentError`.
///    SQLite can leave `-wal` and `-shm` files beside a database even when it
///    only reads. Open it with `immutable=1`, or open a private copy read-only.
///    If a `-wal` file is already there, `immutable=1` misses what is in it.
///    A reader that hands the URL to a system framework can't tell which
///    version the framework read. It relies on `checkUnchanged()`, which the
///    registry calls afterwards, so don't keep or show results before that.
/// 5. In your tests use `DocumentRegistry.standard.adding(YourReader())` and
///    prove three things: the right kind, the same ids on two reads, and the
///    file's bytes and modification date unchanged.
/// 6. Register it with one line in `Sources/ContextDocuments/DocumentReaders.swift`.
public protocol DocumentReader: Sendable {
    /// Formats this reader takes. A reader added later wins a shared format.
    var formats: Set<DocumentFormat> { get }
    /// Text in reading order. Empty when the file has no text.
    func passages(of file: DocumentFile) async throws -> [Passage]
}

/// A file that has been recognised and hashed, as it was at that moment.
public struct DocumentFile: Sendable {
    public let url: URL
    public let format: DocumentFormat
    public let language: CodeLanguage?
    public let size: Int
    /// SHA-256 of the bytes, as lowercase hex. A companion's `source_hash`.
    public let hash: String
    let version: ReadOnlyFile.Version

    public var name: String { url.lastPathComponent }
    public var kind: DocumentKind { format.kind }

    /// Reads the whole file once, in pieces. Call it off the main thread.
    public init(reading url: URL) throws {
        let file = try ReadOnlyFile(url)
        let recognition = try DocumentRecognizer.recognize(file)
        self.url = url
        format = recognition.format
        language = recognition.language
        size = file.size
        hash = try file.sha256()
        version = file.version
    }

    /// Every byte, or `.tooLarge`. Always the same version that was hashed.
    public func data(limit: Int) throws -> Data {
        guard size <= limit else { throw DocumentError.tooLarge(limit: limit) }
        let file = try reopened()
        let data = try file.bytes(at: 0, count: file.size)
        try file.checkUnchanged()
        return data
    }

    /// For readers that must hand the URL to a system framework: call this
    /// afterwards. The registry also calls it once the reader returns.
    public func checkUnchanged() throws { _ = try reopened() }

    private func reopened() throws -> ReadOnlyFile {
        let file: ReadOnlyFile
        do { file = try ReadOnlyFile(url) } catch DocumentError.unreadable {
            throw DocumentError.unreadable
        } catch { throw DocumentError.changedWhileReading }
        guard file.version == version else { throw DocumentError.changedWhileReading }
        return file
    }
}

/// An open file and its text. Text for an AI comes only from the methods that
/// take a `LeaveOut`, so nobody can hand it over and forget the marks.
public struct OpenedDocument: Sendable {
    public let file: DocumentFile
    /// Everything, marked or not. For the person's own screen and search.
    /// **Never send this to an AI.**
    public let passagesForPerson: [Passage]
    /// No reader takes this format, so there is only its name, kind and size.
    public let isNameOnly: Bool

    init(file: DocumentFile, passages: [Passage], isNameOnly: Bool) {
        self.file = file
        passagesForPerson = passages
        self.isNameOnly = isNameOnly
    }

    /// Throws if the marks were made on another version of the file.
    public func passagesForAI(leaving marks: LeaveOut) throws -> [Passage] {
        try marks.split(passagesForPerson, fileHash: file.hash).kept
    }

    public func textForAI(leaving marks: LeaveOut) throws -> String {
        try passagesForAI(leaving: marks).reduce(into: "") { text, passage in
            if !text.isEmpty, text.utf8.last != UInt8(ascii: "\n") { text += "\n" }
            text += passage.text
        }
    }

    /// What to paint over before a picture of this file goes to an AI. Throws
    /// if a left-out passage has no known area: then send words only. Paint
    /// onto a flattened copy, never as a layer over the original.
    public func areasToCover(leaving marks: LeaveOut) throws -> [PassageArea] {
        let left = try marks.split(passagesForPerson, fileHash: file.hash).left
        guard left.allSatisfy({ !$0.areas.isEmpty }) else { throw DocumentError.cannotCoverPicture }
        return left.flatMap(\.areas)
    }
}

/// Which reader takes which format. A plain value: build it once where the
/// app or tool starts, and pass it on.
public struct DocumentRegistry: Sendable {
    private var readers: [DocumentFormat: any DocumentReader] = [:]

    public init(_ readers: [any DocumentReader] = []) {
        for reader in readers { add(reader) }
    }

    /// The readers that need nothing but Foundation.
    public static let standard = DocumentRegistry([TextDocumentReader()])

    public func adding(_ readers: any DocumentReader...) -> DocumentRegistry {
        var copy = self
        for reader in readers { copy.add(reader) }
        return copy
    }

    private mutating func add(_ reader: any DocumentReader) {
        for format in reader.formats { readers[format] = reader }
    }

    public func open(_ url: URL) async throws -> OpenedDocument {
        let file = try DocumentFile(reading: url)
        guard let reader = readers[file.format] else {
            let line = "\(file.name) (\(file.kind.rawValue), \(file.size) bytes)"
            return OpenedDocument(
                file: file, passages: [Passage(id: Passage.id("f", 1, 1), text: line, place: "File")], isNameOnly: true)
        }
        let passages = try await reader.passages(of: file)
        try file.checkUnchanged()
        guard passages.allSatisfy({ Passage.isValid(id: $0.id) && $0.areas.allSatisfy(\.isValid) }),
              Set(passages.map(\.id)).count == passages.count
        else { throw DocumentError.invalidPassages }
        return OpenedDocument(file: file, passages: passages, isNameOnly: false)
    }
}
