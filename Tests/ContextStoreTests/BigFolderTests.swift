import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// A pad with many notes: one file is looked at without the others, and a
/// scan of all of them that finishes late undoes nothing.
@Suite struct BigFolderTests {
    @Test func theIndexIsReadAsItWasWritten() throws {
        var index = NoteStore.Index()
        for (n, seconds) in [0, 951_782_400, 951_868_799, 1_709_164_800, 1_709_251_200, 1_800_000_001, -86_401, 4_102_444_799].enumerated() {
            let date = Date(timeIntervalSince1970: Double(seconds))
            index.notes["Scratch/\(n) \"é\" e\u{301}\\\t.md"] = .init(id: UUID(), createdAt: date, trashedAt: n % 2 == 0 ? date : nil, expiresAt: n % 3 == 0 ? date : nil)
        }
        let data = NoteIndexFile.data(index)
        for read in [try #require(NoteIndexFile.index(data)), try JSONDecoder.iso.decode(NoteStore.Index.self, from: data),
                     try #require(NoteIndexFile.index(JSONEncoder.iso.encode(index)))] {
            #expect(read.notes.count == index.notes.count)
            for (path, record) in index.notes {
                #expect(read.notes[path]?.id == record.id)
                #expect(read.notes[path]?.createdAt == record.createdAt)
                #expect(read.notes[path]?.trashedAt == record.trashedAt)
                #expect(read.notes[path]?.expiresAt == record.expiresAt)
            }
        }
        #expect(NoteIndexFile.index(Data("[]".utf8)) == nil)
    }

    private struct Bench {
        let vault = tempVault(), store: NoteStore

        init(files: Int = 0) throws {
            try vault.ensure()
            for n in 0..<files {
                let url = vault.scratch.appendingPathComponent("Note \(n).md")
                try Data("note \(n)\n".utf8).write(to: url)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(n))], ofItemAtPath: url.path)
            }
            store = NoteStore(vault: vault)
        }

        func url(_ name: String) -> URL { vault.scratch.appendingPathComponent(name + ".md") }
        func save(_ text: String, _ url: URL) throws { try Data(text.utf8).write(to: url, options: .atomic) }
        func done() { try? FileManager.default.removeItem(at: vault.root) }
    }

    // MARK: - One file

    @Test func oneNoteIsReadWithoutTheOthers() throws {
        let b = try Bench(files: 3)
        defer { b.done() }
        let ids = Dictionary(uniqueKeysWithValues: b.store.liveNotes.map { ($0.text, $0.id) }), id = try #require(ids["note 1\n"])
        for n in 0..<3 { try b.save("new \(n)\n", b.url("Note \(n)")) }
        #expect(b.store.reload(id: id))
        #expect(Set(b.store.liveNotes.map(\.text)) == ["note 0\n", "new 1\n", "note 2\n"])
        #expect(!b.store.reload(id: id))
        // Another name, with typing on the way.
        b.store.stage(id: id, text: "new 1\ntyped\n")
        try FileManager.default.moveItem(at: b.url("Note 1"), to: b.url("Other"))
        b.store.reload(id: id)
        #expect(b.store.fileURL(id: id)?.lastPathComponent == "Other.md")
        b.store.flush()
        #expect(read(b.url("Other")) == "new 1\ntyped\n")
        // Gone.
        try FileManager.default.removeItem(at: b.url("Other"))
        #expect(b.store.reload(id: id))
        #expect(b.store.note(id: id) == nil)
        // By its file, known or not.
        try b.save("late\n", b.url("Late"))
        let late = try #require(b.store.reload(at: b.url("Late")))
        #expect(b.store.note(id: late)?.text == "late\n")
        #expect(b.store.reload(at: b.url("Late")) == late)
        #expect(b.store.reload(at: b.url("None")) == nil)
        #expect(NoteStore(vault: b.vault).note(id: late)?.text == "late\n")
    }

    @Test func aListingSaysWhatEachFileSays() throws {
        let b = try Bench(files: 40)
        defer { b.done() }
        try FileManager.default.createSymbolicLink(at: b.url("Link"), withDestinationURL: b.url("Note 1"))
        try b.save("x", b.url("é e\u{301} 日本"))
        try b.save("", b.url("Empty"))
        try b.save("x", b.url("Hidden"))
        chflags(b.url("Hidden").path, UInt32(UF_HIDDEN))
        try b.save("x", b.vault.scratch.appendingPathComponent(".dot.md"))
        try b.save("x", b.vault.scratch.appendingPathComponent("Other.txt"))
        let listing = FolderListing([b.vault.scratch, b.vault.trash, b.vault.root.appendingPathComponent("None")])
        #expect(listing.stamps.count == 43)
        for (path, stamp) in listing.stamps { #expect(stamp == FileStamp(of: URL(fileURLWithPath: path))) }
        #expect(listing.stamps[b.url("Link").path] == .some(nil))
        #expect(listing.misses(b.url("None").path))
        #expect(!listing.misses(b.vault.root.appendingPathComponent("None/Note.md").path), "that folder can't be read")
    }

    // MARK: - A big pad opens

    @Test func aBigPadIsNeverSeenInPart() throws {
        let count = NoteStore.many + 300
        let b = try Bench(files: count)
        defer { b.done() }
        #expect(b.store.newestNote?.text == "note \(count - 1)\n")
        #expect(b.store.liveNotes.count == count)
        // All of this may come before the rest is read.
        let store = NoteStore(vault: b.vault), last = try #require(store.newestNote)
        store.stage(id: last.id, text: "typed\n")
        store.flush()
        let made = store.create(text: "made\n")
        store.trash(id: last.id)
        store.collectGarbage()
        let notes = store.liveNotes
        #expect(notes.count == count)
        #expect(notes.first?.id == made.id)
        #expect(store.voidNotes.map(\.text) == ["typed\n"])
        #expect(store.place(of: made.id)?.count == count)
        #expect(!store.reloadFromDisk())
        // Every note keeps its id.
        let ids = Set(b.store.allNotes.map(\.id))
        let again = NoteStore(vault: b.vault), first = try #require(ids.subtracting([last.id]).first)
        #expect(again.note(id: first) != nil)
        #expect(Set(again.allNotes.map(\.id)) == ids.union([made.id]))
    }

    // MARK: - A scan that finishes late

    @Test func whatHappensDuringAScanWins() throws {
        let b = try Bench(files: 6)
        defer { b.done() }
        let store = b.store
        let ids = Dictionary(uniqueKeysWithValues: store.liveNotes.map { ($0.text, $0.id) })
        func id(_ n: Int) throws -> UUID { try #require(ids["note \(n)\n"]) }
        // What the scan finds: 0 to 4 changed, 5 gone, and a new one.
        for n in 0..<5 { try b.save("outside \(n)\n", b.url("Note \(n)")) }
        try FileManager.default.removeItem(at: b.url("Note 5"))
        try b.save("new\n", b.url("New"))
        let saved = try id(0), typed = try id(1), trashed = try id(2), renamed = try id(3), gone = try id(5), url = b.url("New"), text = b.url("Note 5")
        let made = Box<UUID?>(nil)
        store.whileScanning = {
            store.whileScanning = nil
            try? store.update(id: saved, text: "note 0\nsaved\n")
            store.stage(id: typed, text: "note 1\ntyped\n")
            store.trash(id: trashed)
            try? store.rename(id: renamed, name: "Renamed")
            made.value = store.create(text: "made\n").id
            try? FileManager.default.removeItem(at: url)
            try? Data("back\n".utf8).write(to: text)
        }
        store.reloadFromDisk()
        #expect(store.note(id: saved)?.text.contains("saved") == true)
        #expect(store.note(id: typed)?.text.contains("typed") == true)
        #expect(store.note(id: trashed)?.isTrashed == true)
        #expect(store.fileURL(id: renamed)?.lastPathComponent == "Renamed.md")
        #expect(store.note(id: renamed)?.text == "outside 3\n")
        #expect(made.value.flatMap(store.note(id:))?.text == "made\n")
        #expect(store.note(id: gone)?.text != nil)
        #expect(!store.allNotes.contains { $0.text == "new\n" })
        store.reloadFromDisk()
        #expect(store.note(id: gone)?.text == "back\n")
        #expect(!store.reloadFromDisk())
    }

    private final class Box<Value>: @unchecked Sendable {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    /// An editor reads a note and puts a key in; nothing may come in between.
    @Test func aHeldNoteIsLeftAlone() async throws {
        let b = try Bench(files: 2)
        defer { b.done() }
        let store = b.store, ids = store.liveNotes.map(\.id)
        store.hold([ids[0]])
        for id in ids { try b.save("outside\n", try #require(store.fileURL(id: id))) }
        #expect(await store.reloadInBackground())
        #expect(ids.map { store.note(id: $0)?.text } == ["note 1\n", "outside\n"])
        store.reload(id: ids[0])
        #expect(store.note(id: ids[0])?.text == "outside\n")
        // A command that read the note before the outside change came in.
        try store.update(id: ids[1], text: "note 0\nmore\n", from: "note 0\n")
        #expect(store.note(id: ids[1])?.text == "outside\nmore\n")
    }

    /// Random doings here and by another program, most of them between a scan's
    /// listing and its end. Every word anyone wrote is still somewhere, and in
    /// the end memory says what the files say.
    @Test(arguments: 1...(ProcessInfo.processInfo.environment["STRESS_SEEDS"].flatMap(UInt64.init) ?? 8)) func lateScansLoseNothing(seed: UInt64) throws {
        struct Dice: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
        }
        let b = try Bench(files: 12)
        defer { b.done() }
        let store = b.store, dice = Box(Dice(state: seed &* 0x9E37_79B9_7F4A_7C15 | 1)), words = Box<Set<String>>([]), log = Box<[String]>([])
        let vault = b.vault
        func files() -> [URL] {
            (try? FileManager.default.contentsOfDirectory(at: vault.scratch, includingPropertiesForKeys: nil))?.filter { $0.pathExtension == "md" }.sorted { $0.path < $1.path } ?? []
        }
        @Sendable func word() -> String {
            let word = "w\(1000 + words.value.count)"
            words.value.insert(word)
            return word
        }
        let act: @Sendable () -> Void = {
            func one<Element>(_ all: [Element]) -> Element? { all.randomElement(using: &dice.value) }
            let files = ((try? FileManager.default.contentsOfDirectory(at: vault.scratch, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "md" }.sorted { $0.path < $1.path }
            let notes = store.liveNotes.sorted { $0.id.uuidString < $1.id.uuidString }
            let kind = Int.random(in: 0..<12, using: &dice.value)
            log.value.append("\(kind)")
            switch kind {
            case 0...2: if let note = one(notes) { store.stage(id: note.id, text: note.text + word() + "\n") }
            case 3: store.flush()
            case 4: store.create(text: word() + "\n")
            case 5: if let note = one(notes) { store.trash(id: note.id) }
            case 6: if let note = store.voidNotes.first { store.restore(id: note.id) }
            case 7, 8:
                if let file = one(files), let text = try? String(contentsOf: file, encoding: .utf8) { try? Data((word() + "\n" + text).utf8).write(to: file, options: .atomic) }
            case 9: if let file = one(files) { try? FileManager.default.moveItem(at: file, to: vault.scratch.appendingPathComponent("Moved \(words.value.count) \(log.value.count).md")) }
            case 10: try? Data((word() + "\n").utf8).write(to: vault.scratch.appendingPathComponent("Outside \(words.value.count).md"))
            default: if let note = one(notes) { store.reload(id: note.id) }
            }
        }
        for step in 0..<60 {
            store.whileScanning = {
                store.whileScanning = nil
                for _ in 0..<Int.random(in: 0...4, using: &dice.value) { act() }
            }
            act()
            store.reloadFromDisk()
            let paths = store.allNotes.compactMap { store.fileURL(id: $0.id)?.path }
            #expect(Set(paths).count == paths.count, "one note for one file")
            let live = store.liveNotes
            #expect(zip(live, live.dropFirst()).allSatisfy { $0.updatedAt >= $1.updatedAt } && Set(live.map(\.id)).count == live.count)
            var all = store.allNotes.map(\.text).joined()
            for folder in [vault.scratch, vault.trash] {
                for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] { all += (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
            }
            let lost = words.value.filter { !all.contains($0) }
            try #require(lost.isEmpty, "seed \(seed) step \(step) lost \(lost) after \(log.value.suffix(20))")
        }
        store.flush()
        store.reloadFromDisk()
        store.reloadFromDisk()
        #expect(Set(files().map(\.lastPathComponent)) == Set(store.liveNotes.compactMap { store.fileURL(id: $0.id)?.lastPathComponent }), "seed \(seed) \(log.value.suffix(20))")
        for note in store.liveNotes where !note.text.isEmpty { #expect(store.fileURL(id: note.id).map { read($0) } == note.text) }
    }

    /// The same for real: scans in the background while someone types.
    @Test func typingWhileTheFolderIsScanned() async throws {
        let b = try Bench(files: 700)
        defer { b.done() }
        let store = b.store, id = try #require(store.newestNote).id, url = try #require(store.fileURL(id: id))
        async let scans: Void = { for _ in 0..<30 { await store.reloadInBackground() } }()
        async let outside: Void = {
            for n in 0..<60 {
                try? Data("outside \(n)\n".utf8).write(to: b.url("Note \(n)"), options: .atomic)
                try? Data("fresh \(n)\n".utf8).write(to: b.url("Fresh \(n)"), options: .atomic)
                await Task.yield()
            }
        }()
        var text = "note\n"
        for n in 0..<400 {
            text += "k\(n) "
            store.stage(id: id, text: text)
            if n % 7 == 0 { store.flush() }
            if n % 40 == 0 { store.create(text: "made \(n)\n") }
            #expect(store.note(id: id)?.text == text)
        }
        _ = await (scans, outside)
        store.flush()
        store.reloadFromDisk()
        #expect(read(url) == text)
        let texts = Set(store.liveNotes.map(\.text))
        #expect(store.liveNotes.count == 770)
        for n in 0..<60 { #expect(texts.contains("outside \(n)\n") && texts.contains("fresh \(n)\n")) }
        #expect(!texts.contains { $0.contains("(conflict)") })
    }
}
