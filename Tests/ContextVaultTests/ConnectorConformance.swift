import ContextVault
import Foundation
import Testing

/// What the source's own app does behind the connector.
struct SourceApp {
    /// Gives a note another body, and this date.
    var write: (_ ref: VaultNoteRef, _ body: String, _ date: Date) throws -> Void
    var delete: (_ ref: VaultNoteRef) throws -> Void
}

/// Behavior every `VaultConnector` must show before it ships (ADR-0002).
/// Each connector's tests call this with a fresh, empty vault.
func checkConnectorConformance(_ connector: any VaultConnector, app: SourceApp) async throws {
    // Create, list, read.
    let created = try await connector.create(title: "Conformance Alpha", body: "Hello **world**\n\n- [ ] task\n")
    let listed = try await connector.list()
    #expect(listed.contains { $0.ref == created.ref }, "created note is listed")
    let read = try await connector.read(created.ref)
    #expect(read.document.body.contains("Hello **world**"), "body survives create/read")
    #expect(read.title == "Conformance Alpha", "title survives create/read")

    // Search by title.
    let hits = try await connector.search("Alpha")
    #expect(hits.contains { $0.ref == created.ref }, "search finds by title")

    // Unchanged write is a no-op.
    try await connector.write(read)
    let again = try await connector.read(created.ref)
    #expect(again.document.text == read.document.text, "unchanged write keeps text identical")

    // Body edit persists; metadata does not drift.
    var edited = again
    edited.document.body = again.document.body + "\nAdded by Context.\n"
    try await connector.write(edited)
    let after = try await connector.read(created.ref)
    #expect(after.document.body == edited.document.body, "body edit persists")
    #expect(after.document.keys == again.document.keys, "frontmatter keys unchanged")
    for key in again.document.keys {
        #expect(after.document.value(for: key) == again.document.value(for: key), "frontmatter \(key) unchanged")
    }
    if let before = again.modified, let now = after.modified {
        #expect(now >= before, "modified date moves forward")
    }

    // Missing notes report notFound.
    do {
        _ = try await connector.read(VaultNoteRef(vaultID: connector.id, noteID: "does-not-exist"))
        Issue.record("reading a missing note should throw")
    } catch let error as VaultError {
        #expect(error == .notFound)
    }

    // What is there and isn't what was read stays, whatever its date.
    func typed(_ note: VaultNote, _ words: String) -> VaultNote {
        var note = note
        note.document.body += words + "\n"
        return note
    }
    func refusal(_ note: VaultNote) async -> VaultError? {
        do { try await connector.write(note) } catch { return error as? VaultError }
        return nil
    }
    for (age, seconds) in [("older", -3_600.0), ("much older", -90_000), ("the same", 0), ("newer", 3_600)] {
        let mine = try await connector.read(created.ref), date = (mine.modified ?? Date()).addingTimeInterval(seconds)
        let theirs = "Hello **world**\n\n- [x] task, \(age)\n"
        try app.write(created.ref, theirs, date)
        #expect(await refusal(typed(mine, "Mine.")) == .conflict, "\(age)")
        #expect(try await connector.read(created.ref).document.body == theirs, "\(age): the other version stays")
    }

    // What a write answers can be written on, and what came before it can't.
    let first = try await connector.read(created.ref)
    let second = try await connector.write(typed(first, "One."))
    let third = try await connector.write(typed(second, "Two."))
    #expect(third.document.body == first.document.body + "One.\nTwo.\n")
    #expect(await refusal(typed(first, "Three.")) == .conflict)
    #expect(await refusal(VaultNote(ref: created.ref, document: MarkdownDocument(parsing: "Never read.\n"))) == .conflict)
    #expect(try await connector.read(created.ref).document.body == third.document.body)

    // The same words with another date are no change.
    try app.write(created.ref, third.document.body, Date(timeIntervalSinceNow: 7_200))
    #expect(await refusal(typed(third, "Four.")) == nil)

    // Deleted: it stays gone.
    let last = try await connector.read(created.ref)
    try app.delete(created.ref)
    #expect(await refusal(last) == .notFound)
    #expect(await refusal(typed(last, "Five.")) == .notFound)
    #expect(try await !connector.list().contains { $0.ref == created.ref })
}
