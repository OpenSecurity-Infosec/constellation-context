import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// A companion (ADR-0003) is not a note of its own in a pad: `Plan.md.md`
/// beside `Plan.md` leaves the list, its file untouched, and may come back
/// when `Plan.md` goes away. An ordinary note that merely uses the
/// companion's keys, with no such file beside it, never disappears.
@Suite(.serialized) struct CompanionScanTests {
    private final class Bench {
        let vault = tempVault()
        var store: NoteStore?

        init() throws { try vault.ensure() }
        func open() -> NoteStore { let s = NoteStore(vault: vault); store = s; return s }
        func url(_ name: String) -> URL { vault.scratch.appendingPathComponent(name) }
        func save(_ name: String, _ text: String, at seconds: Double = 1_700_000_000) throws {
            let url = self.url(name)
            try Data(text.utf8).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: seconds)], ofItemAtPath: url.path)
        }
        func names(_ store: NoteStore) -> [String] {
            store.liveNotes.compactMap { store.fileURL(id: $0.id)?.lastPathComponent }.sorted()
        }
        func done() { try? FileManager.default.removeItem(at: vault.root) }
    }

    private let hash = String(repeating: "a", count: 64)
    private func companion(_ source: String) -> String {
        "---\nsource: \(source)\nsource_hash: \(hash)\nleave_out: [abc]\n---\nmarks for \(source)\n"
    }
    private func ordinaryLeaveOut() -> String { "---\nleave_out: [abc]\n---\njust a note\n" }

    @Test func smallPadLeavesCompanionOutAndNewestIsTheSource() throws {
        let b = try Bench(); defer { b.done() }
        try b.save("Plan.md", "the plan\n", at: 1_700_000_100)
        try b.save("Plan.md.md", companion("Plan.md"), at: 1_700_000_200)
        try b.save("Other.md", "other\n", at: 1_700_000_050)
        let store = b.open()
        #expect(b.names(store) == ["Other.md", "Plan.md"])
        #expect(store.newestNote?.text == "the plan\n", "the companion is not the newest note")
        #expect(read(b.url("Plan.md.md")) == companion("Plan.md"), "its file is untouched")
        #expect(((try? FileManager.default.contentsOfDirectory(at: b.vault.trash, includingPropertiesForKeys: nil)) ?? []).isEmpty,
                "nothing goes to the trash")
    }

    @Test func ordinaryLeaveOutNoteWithoutSourceBesideItStays() throws {
        let b = try Bench(); defer { b.done() }
        try b.save("Plain.md", ordinaryLeaveOut())                    // no "Plain" beside it
        try b.save("Dotted.md.md", ordinaryLeaveOut())                // no "Dotted.md" beside it
        try b.save("Real.md", "real\n")
        try b.save("Real.md.md", "not a companion, just dotted\n")    // source beside it, ordinary text
        let store = b.open()
        let names = b.names(store)
        #expect(names.contains("Plain.md"))
        #expect(names.contains("Dotted.md.md"), "leave_out alone, with no source beside it, stays a note")
        #expect(names.contains("Real.md.md"))
        #expect(!names.contains("Plan.md.md"))
        store.reloadFromDisk()
        #expect(b.names(store).contains("Plain.md"))
    }

    @Test func sourceAppearingLaterExpelsItAndSourceGoingAwayBringsItBackWithItsId() throws {
        let b = try Bench(); defer { b.done() }
        try b.save("Plan.md.md", companion("Plan.md"))
        let store = b.open()
        let id = try #require(store.liveNotes.first?.id)
        #expect(store.note(id: id)?.text == companion("Plan.md"))
        // The source appears beside it: it leaves the list, file untouched.
        try b.save("Plan.md", "the plan\n")
        store.reloadFromDisk()
        #expect(store.note(id: id) == nil)
        #expect(!b.names(store).contains("Plan.md.md"))
        #expect(b.names(store).contains("Plan.md"))
        #expect(read(b.url("Plan.md.md")) == companion("Plan.md"))
        #expect(((try? FileManager.default.contentsOfDirectory(at: b.vault.trash, includingPropertiesForKeys: nil)) ?? []).isEmpty)
        // A fresh store agrees, and keeps the index record.
        #expect(!b.names(NoteStore(vault: b.vault)).contains("Plan.md.md"))
        // The source goes away: it shows up again, same id.
        try FileManager.default.removeItem(at: b.url("Plan.md"))
        store.reloadFromDisk()
        #expect(store.note(id: id)?.text == companion("Plan.md"))
        #expect(b.names(store).contains("Plan.md.md"))
    }

    @Test func textBecomingACompanionLeavesTheList() throws {
        let b = try Bench(); defer { b.done() }
        try b.save("Plan.md", "the plan\n")
        try b.save("Plan.md.md", "ordinary dotted note\n")
        let store = b.open()
        let id = try #require(store.liveNotes.first { $0.text == "ordinary dotted note\n" }?.id)
        try b.save("Plan.md.md", companion("Plan.md"), at: 1_700_000_500)
        #expect(store.reload(id: id))
        #expect(store.note(id: id) == nil)
        #expect(read(b.url("Plan.md.md")) == companion("Plan.md"))
    }

    @Test func directoryBesideItIsNotARegularSourceFile() throws {
        let b = try Bench(); defer { b.done() }
        try FileManager.default.createDirectory(at: b.url("Plan.md"), withIntermediateDirectories: true)
        try b.save("Plan.md.md", companion("Plan.md"))
        let store = b.open()
        #expect(b.names(store).contains("Plan.md.md"))
    }

    @Test func quickFirstTwentyAndBackgroundFillLeaveItOut() throws {
        let b = try Bench(); defer { b.done() }
        for n in 0..<600 { try b.save("Note \(n).md", "note \(n)\n", at: 1_700_000_000 + Double(n)) }
        try b.save("Plan.md", "the plan\n", at: 1_700_001_000)
        try b.save("Plan.md.md", companion("Plan.md"), at: 1_700_002_000)
        let store = b.open()
        // Before the fill finishes, the newest known note is the source.
        #expect(store.newestNote?.text == "the plan\n")
        let live = store.liveNotes
        #expect(live.count == 601)
        #expect(!live.map(\.text).contains(companion("Plan.md")))
        #expect(live.first?.text == "the plan\n")
        #expect(read(b.url("Plan.md.md")) == companion("Plan.md"))
    }

    @Test func oneFileChecksLeaveItOut() throws {
        let b = try Bench(); defer { b.done() }
        try b.save("Plan.md", "the plan\n")
        try b.save("Plan.md.md", companion("Plan.md"))
        try b.save("Dotted.md.md", ordinaryLeaveOut())   // no Dotted.md beside it
        let store = b.open()
        #expect(store.reload(at: b.url("Plan.md.md")) == nil)
        #expect(store.reload(at: b.url("Dotted.md.md")) != nil)
        // Known id, then the source appears: reload(id:) and reload(at:) refuse it.
        try FileManager.default.removeItem(at: b.url("Plan.md"))
        store.reloadFromDisk()
        let id = try #require(store.liveNotes.first { $0.text == companion("Plan.md") }?.id)
        try b.save("Plan.md", "the plan\n")
        #expect(store.reload(at: b.url("Plan.md.md")) == nil)
        #expect(store.note(id: id) == nil)
        #expect(read(b.url("Plan.md.md")) == companion("Plan.md"))
    }

    @Test func slowFallbackListingLeavesItOutToo() throws {
        let b = try Bench(); defer { b.done() }
        try b.save("Plan.md", "the plan\n", at: 1_700_000_100)
        try b.save("Plan.md.md", companion("Plan.md"), at: 1_700_000_200)
        try b.save("Plain.md", ordinaryLeaveOut())
        FolderListing.forceOneByOne = true
        defer { FolderListing.forceOneByOne = false }
        let store = b.open()
        #expect(b.names(store) == ["Plain.md", "Plan.md"])
        #expect(store.newestNote?.text == "the plan\n")
        // And on a later scan through the same slow listing.
        try b.save("Late.md.md", companion("Late.md"), at: 1_700_000_300)
        try b.save("Late.md", "late source\n", at: 1_700_000_250)
        store.reloadFromDisk()
        #expect(!b.names(store).contains("Late.md.md"))
        #expect(b.names(store).contains("Late.md"))
    }
}
