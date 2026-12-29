import ContextDomain
import ContextStore
import ContextVault
import CryptoKit
import Foundation

/// `create_note`: writes a new note into Scratch through `Workspace.apply`
/// and answers only once the file is on disk holding the exact text.
///
/// `key` (optional) makes the call safe to retry: the key is stored only
/// as its SHA-256 hash with the resulting path and a hash of the text, in
/// the vault's `.context/`, for 30 days. The whole check-create-record
/// sequence runs under an exclusive file lock, so concurrent processes
/// sending the same key produce exactly one note. The intent (key hash +
/// text hash, no path yet) is recorded before the note is created and
/// completed afterwards; if the process dies between the two writes, a
/// retry adopts the note it finds holding the recorded text hash instead
/// of writing a second one. What remains if it dies mid-write of the note
/// file itself: the atomic write either landed whole or not at all, and
/// the intent lets the retry tell which.
///
/// Text with `BlackOut.mark` is refused. An AI that copies what it read would
/// otherwise make a note that looks whole but has lost the password, and the
/// person might then delete the original.
public struct CreateNoteTool: ContextTool {
    public init() {}

    public let name = "create_note"
    public let title = "Create note"
    public let description = """
        Create a note in Scratch with the given Markdown text and return its \
        vault-relative path. Pass `key` to make retries safe: the same key \
        returns the first note (created: false) instead of a second one. Pass \
        `sources`, the paths of the notes and files you made it from, and the \
        note will show "Made from" them. With permission, include the person's \
        one-line `request`. Saving does not open the note. Call show_note separately.
        """
    public let readOnlyHint = false

    static let maxTextCharacters = 200_000
    static let maxKeyCharacters = 128
    static let maxSources = 20
    static let maxRequest = 512
    static let keyLifetime: TimeInterval = 30 * 24 * 3600

    public var inputSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "text": .object([
                    "type": .string("string"),
                    "description": .string("The note as Markdown. The first line is the title."),
                ]),
                "key": .object([
                    "type": .string("string"),
                    "description": .string("Optional idempotency key, 1 to 128 characters."),
                ]),
                "request": .object([
                    "type": .string("string"), "maxLength": .integer(Int64(Self.maxRequest)),
                    "description": .string("Optional original request. Saved in the note and shared with it. Omit sensitive requests."),
                ]),
                "sources": .object([
                    "type": .string("array"),
                    "items": .object(["type": .string("string")]),
                    "maxItems": .integer(Int64(Self.maxSources)),
                    "description": .string("Optional vault-relative paths of what this note was made from, as returned by search_context."),
                ]),
            ]),
            "required": .array([.string("text")]),
            "additionalProperties": .bool(false),
        ])
    }

    public func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply {
        try arguments.rejectedUnknownArguments(["text", "key", "sources", "request"])
        let text = try arguments.requiredString("text")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolError.message(
                "Argument `text` must not be blank. Pass the note text as Markdown and try again.")
        }
        guard text.count <= Self.maxTextCharacters else {
            throw ToolError.message(
                "Argument `text` is \(text.count) characters; the limit is \(Self.maxTextCharacters). "
                + "Shorten the note or split it into two create_note calls.")
        }
        guard !BlackOut.holdsMark(text) else { throw ToolError.message(BlackOut.markRefusal) }
        let key = try arguments.optionalString("key")
        if let key {
            guard !key.isEmpty, key.count <= Self.maxKeyCharacters else {
                throw ToolError.message(
                    "Argument `key` must be 1 to \(Self.maxKeyCharacters) characters. "
                    + "Pass a shorter key, or omit it.")
            }
        }

        let request = try arguments.optionalString("request")
        if let request {
            guard !request.isEmpty, request.unicodeScalars.count <= Self.maxRequest,
                  CleanText.line(request, limit: Self.maxRequest + 1) == request,
                  !BlackOut.holdsMark(request), BlackOut.cover(request).text == request else {
                throw ToolError.message("Omit `request` or use one line of up to 512 characters without secrets or hidden text.")
            }
        }
        let sources = try Self.sources(arguments, context: context)
        let stamped = Self.stamped(text, sources: sources, origin: context.displayName, request: request)
        let workspace = context.workspace
        let result: (path: String, created: Bool)
        if let key {
            result = try await Self.createWithKey(key, text: stamped, workspace: workspace, now: context.now(), agent: context.agent)
        } else {
            result = (try Self.createVerified(text: stamped, workspace: workspace).path, true)
        }
        let path = blackedOut(result.path)
        guard let link = NotePath.showURL(path) else {
            throw ToolError.message("The note was saved but its link could not be built.")
        }
        let structured: JSONValue = .object([
            "path": .string(path),
            "open_url": .string(link.absoluteString),
            "created": .bool(result.created),
        ])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let plain = (try? encoder.encode(structured)).map { String(decoding: $0, as: UTF8.self) } ?? path
        return ToolReply(content: [.text(plain)], structuredContent: structured)
    }

    // MARK: - Made from, opened by

    /// The paths given, each one an AI may see. One that is private, or not
    /// there, gets the answer `read_note` gives for a missing note, so that
    /// naming it tells nothing.
    static func sources(_ arguments: [String: JSONValue], context: ToolContext) throws -> [String] {
        guard let value = arguments["sources"], !value.isNull else { return [] }
        guard let items = value.arrayValue else {
            throw ToolError.wrongType(argument: "sources", expected: "an array of paths", actual: value.typeName)
        }
        guard items.count <= maxSources else {
            throw ToolError.message("Argument `sources` has \(items.count) paths; the limit is \(maxSources). Name the main ones.")
        }
        let gate = FileGate(vault: context.workspace.vault, agent: context.agent)
        var out: [String] = []
        for item in items {
            guard let raw = item.stringValue else {
                throw ToolError.wrongType(argument: "sources", expected: "an array of paths", actual: item.typeName)
            }
            guard let clean = LookupPath.clean(raw), let path = try? gate.open(clean).path else {
                throw ToolError.message(NoteNotFound.message(path: raw))
            }
            if !out.contains(path) { out.append(path) }
        }
        return out
    }

    /// The text with `made_from` and `opened_by` in its front matter, which
    /// Obsidian reads as properties. Every other key, and the body, are kept as
    /// they were. With nothing to add the text is returned as it came.
    static func stamped(_ text: String, sources: [String], origin: String?, request: String?) -> String {
        guard !sources.isEmpty || origin != nil || request != nil else { return text }
        var document = MarkdownDocument(parsing: text)
        if !sources.isEmpty { document.setList(sources.map(Self.wikilink), for: "made_from") }
        if let origin { document.setValue(origin, for: "opened_by") }
        if let request { document.setValue(request, for: "request") }
        return document.text
    }

    /// `[[Folder/Note]]` for a note, and the whole name for any other file.
    static func wikilink(_ path: String) -> String {
        let lower = path.lowercased()
        let target = lower.hasSuffix(".md") ? String(path.dropLast(3)) : path
        return "[[\(target)]]"
    }

    // MARK: - Creating and verifying

    /// Creates the note in Scratch and returns its vault-relative path,
    /// succeeding only when the file on disk holds exactly `text`.
    /// `NoteStore.flush` leaves a note staged when the disk refuses the
    /// write, so the bytes are read back and compared before answering.
    static func createVerified(text: String, workspace: Workspace) throws -> (path: String, id: UUID) {
        guard case .note(let id) = try workspace.apply(.createNote(.scratch, text: text)) else {
            throw ToolError.message("The note could not be saved. Check the vault is writable and try again.")
        }
        let store = workspace.store(for: .scratch)
        store.flush()
        if let file = store.fileURL(id: id),
           let data = try? Data(contentsOf: file),
           NoteFileText.decode(data) == text || String(decoding: data, as: UTF8.self) == text,
           let path = workspace.vault.relativePath(of: file) {
            return (path, id)
        }
        // Failure is reported, so nothing may remain staged: a later
        // flush would write this note and a retry would make two.
        store.destroy(id: id)
        throw ToolError.message(
            "The note could not be saved to disk. Check the vault is writable and try again.")
    }

    // MARK: - Keyed creation

    static func createWithKey(
        _ key: String, text: String, workspace: Workspace, now: Date, agent: String?
    ) async throws -> (path: String, created: Bool) {
        let lockURL = workspace.vault.state.appendingPathComponent("create-note.lock")
        // Held for the whole sequence, which never suspends.
        let lock = try await ExclusiveFileLock.wait(for: lockURL)
        return try withExtendedLifetime(lock) {
            try createLocked(key, text: text, workspace: workspace, now: now, agent: agent)
        }
    }

    private static func createLocked(
        _ key: String, text: String, workspace: Workspace, now: Date, agent: String?
    ) throws -> (path: String, created: Bool) {
        let keysURL = workspace.vault.state.appendingPathComponent("create-note-keys.json")
        var file = try CreateNoteKeys.load(from: keysURL)
        let before = file.entries
        file.entries = file.entries.filter { now.timeIntervalSince($0.value.createdAt) <= keyLifetime }
        let keyHash = sha256Hex(key)
        let textHash = sha256Hex(text)

        if var entry = file.entries[keyHash] {
            // A person may have renamed and edited the note before a retry.
            // Prefer its identity, even if the old name is now in use again.
            let gate = FileGate(vault: workspace.vault, agent: agent)
            if let id = entry.noteID {
                let store = workspace.store(for: .scratch)
                _ = store.reloadFromDisk()
                if let note = store.note(id: id), !note.isTrashed, let url = store.fileURL(id: id),
                   let current = workspace.vault.relativePath(of: url) {
                    guard (try? gate.open(current)) != nil else { throw CreateNoteKeys.unknown }
                    entry.path = current
                    file.entries[keyHash] = entry
                    if file.entries != before { try file.save(to: keysURL) }
                    return (current, false)
                }
            }
            if let path = entry.path, try workspace.locate(relativePath: path) != nil || isOnDisk(path, in: workspace.vault) {
                guard (try? gate.open(path)) != nil else { throw CreateNoteKeys.unknown }
                if file.entries != before { try file.save(to: keysURL) }
                return (path, false)
            }
            // A rerun can yield different words. Recover the original intent
            // after an interrupted write, even if the new draft differs.
            if let adopted = adopt(textHash: entry.textHash, workspace: workspace) {
                guard (try? gate.open(adopted)) != nil else { throw CreateNoteKeys.unknown }
                if case .note(_, let id) = workspace.locate(relativePath: adopted) { entry.noteID = id }
                entry.path = adopted
                file.entries[keyHash] = entry
                try file.save(to: keysURL)
                return (adopted, false)
            }
            // The keyed note was since deleted (or a crashed intent left
            // nothing to adopt): a key makes retries safe, it is not a
            // tombstone, so create fresh. Record the intent first, here
            // too, so a death during this recreation is adoptable on
            // retry instead of duplicated by it.
            file.entries[keyHash] = CreateNoteKeys.Entry(path: nil, textHash: textHash, createdAt: now)
            try file.save(to: keysURL)
        } else {
            // Record intent before creating, so a death between the note
            // write and the completed record can be adopted on retry.
            file.entries[keyHash] = CreateNoteKeys.Entry(path: nil, textHash: textHash, createdAt: now)
            try file.save(to: keysURL)
        }

        let (path, id) = try createVerified(text: text, workspace: workspace)
        file.entries[keyHash] = CreateNoteKeys.Entry(path: path, textHash: textHash, createdAt: now, noteID: id)
        try file.save(to: keysURL)
        return (path, true)
    }

    /// For a note that could not be listed or read just now. It is gone only
    /// when the disk says so.
    private static func isOnDisk(_ path: String, in vault: BaseVault) throws -> Bool {
        var info = stat()
        if lstat(vault.url(forRelativePath: path).path, &info) == 0 { return true }
        guard errno == ENOENT || errno == ENOTDIR else { throw CreateNoteKeys.unknown }
        return false
    }

    /// A live Scratch note holding the hashed text, for adopting a note a
    /// crashed process created but never recorded.
    private static func adopt(textHash: String, workspace: Workspace) -> String? {
        let store = workspace.store(for: .scratch)
        _ = store.reloadFromDisk()
        for note in store.liveNotes {
            guard let file = store.fileURL(id: note.id),
                  let data = try? Data(contentsOf: file) else { continue }
            if sha256Hex(data) == textHash || NoteFileText.decode(data).map(sha256Hex) == textHash {
                return workspace.vault.relativePath(of: file)
            }
        }
        return nil
    }
}

/// SHA-256 of the string's UTF-8 (or of raw bytes), as lowercase hex.
func sha256Hex(_ string: String) -> String { sha256Hex(Data(string.utf8)) }

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// The `create_note` key ledger: key hash to entry. Hashes only — no key
/// text, no note text. Derived state; losing it only loses idempotency.
struct CreateNoteKeys: Codable, Equatable {
    var version = 1
    var entries: [String: Entry] = [:]

    struct Entry: Codable, Equatable {
        var path: String?
        var textHash: String
        var createdAt: Date
        var noteID: UUID?
    }

    static let unknown = ToolError.message(
        "Could not check whether this key already made a note, so none was created. Try again in a moment.")

    /// Throws when the ledger is there but can't be read: the key may have
    /// made its note already, and guessing would make a second one.
    static func load(from url: URL) throws -> CreateNoteKeys {
        let data: Data
        do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile {
            return CreateNoteKeys()
        } catch {
            throw unknown
        }
        guard let keys = try? JSONDecoder.createNoteKeys.decode(CreateNoteKeys.self, from: data), keys.version == 1 else {
            throw unknown
        }
        return keys
    }

    func save(to url: URL) throws {
        let data = try JSONEncoder.createNoteKeys.encode(self)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

extension JSONEncoder {
    static var createNoteKeys: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

extension JSONDecoder {
    static var createNoteKeys: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// An exclusive advisory lock on a file, held until deinit. Separate open
/// descriptions contend even within one process, so this serializes both
/// threads and processes. Waiting gives up after the timeout (5
/// seconds in production) with the busy error, so a process that hangs
/// while holding the lock can never hang every caller behind it.
final class ExclusiveFileLock {
    private let fd: Int32

    /// Suspends between tries, so waiting callers never use up Swift's
    /// shared threads.
    static func wait(for url: URL, timeout: TimeInterval = 5) async throws -> ExclusiveFileLock {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while true {
            if let lock = try ExclusiveFileLock(ifFree: url) { return lock }
            guard ContinuousClock.now < deadline else {
                throw ToolError.message("The note store is busy. Try again in a moment.")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Nil while somebody else holds it.
    init?(ifFree url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            throw ToolError.message("The note store is busy. Try again in a moment.")
        }
        // `deinit` runs for a failed `init` too and closes the file. Closing it
        // here as well could close a file another thread has just opened.
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return nil }
    }

    deinit {
        guard fd >= 0 else { return }
        flock(fd, LOCK_UN)
        close(fd)
    }
}
