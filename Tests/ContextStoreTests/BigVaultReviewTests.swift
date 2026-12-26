import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// Review of fix/big-vaults: a pad that fills in the background must never
/// lose or double a note, whatever types, renames or writes meanwhile, and
/// nothing that needs every note may answer from a part-filled pad.
@Suite struct BigVaultReviewTests {
    struct Bench {
        let vault: BaseVault
        var store: NoteStore

        init(files: Int = 0) throws {
            vault = tempVault()
            try vault.ensure()
            for n in 0..<files {
                let url = vault.scratch.appendingPathComponent("Note \(n).md")
                try Data("note \(n)\n".utf8).write(to: url)
                try FileManager.default.setAttributes(
                    [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(n))],
                    ofItemAtPath: url.path)
            }
            store = NoteStore(vault: vault)
        }

        func url(_ name: String) -> URL { vault.scratch.appendingPathComponent(name + ".md") }
        func save(_ text: String, _ url: URL) throws { try Data(text.utf8).write(to: url, options: .atomic) }
        func done() { try? FileManager.default.removeItem(at: vault.root) }
        func diskTexts() -> String {
            var all = ""
            for folder in [vault.scratch, vault.trash] {
                for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                    all += (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                }
            }
            return all
        }
        func scratchFiles() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(at: vault.scratch, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension.lowercased() == "md" && !$0.lastPathComponent.hasPrefix(".") }
                .map(\.path).sorted()
        }
    }

    private final class Box<Value>: @unchecked Sendable {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
    }

    /// After a full reload the store and the folder must say the same thing:
    /// one note per file, one file per live note (that has text), same words.
    /// `exact` only once no scan is in flight (a file made during a scan's
    /// listing legitimately appears at the next one). Words may live in
    /// file names as well as in texts.
    private func checkModel(_ b: Bench, _ store: NoteStore, words: Set<String>, context: String, exact: Bool = false) throws {
        let paths = store.allNotes.compactMap { store.fileURL(id: $0.id)?.path }
        #expect(Set(paths).count == paths.count, "\(context): one note for one file")
        let ids = store.allNotes.map(\.id)
        #expect(Set(ids).count == ids.count, "\(context): one id per note")
        let live = store.liveNotes
        #expect(zip(live, live.dropFirst()).allSatisfy { $0.updatedAt >= $1.updatedAt }, "\(context): newest first")
        if exact {
            let liveNames = Set(live.compactMap { store.fileURL(id: $0.id)?.lastPathComponent })
            let diskNames = Set(b.scratchFiles().map { URL(fileURLWithPath: $0).lastPathComponent })
            #expect(liveNames == diskNames, "\(context): live notes are the scratch files")
        }
        let all = store.allNotes.map(\.text).joined() + b.diskTexts()
            + b.scratchFiles().joined() + paths.joined()
        let lost = words.filter { !all.contains($0) }
        #expect(lost.isEmpty, "\(context): lost \(lost.sorted())")
    }

    // MARK: - Random sequences, small pad

    @Test(arguments: 1...(ProcessInfo.processInfo.environment["STRESS_SEEDS"].flatMap(UInt64.init) ?? 200))
    func smallRandomSequences(seed: UInt64) throws {
        let b = try Bench(files: 10)
        defer { b.done() }
        let store = b.store
        let dice = Box(Dice(state: seed &* 0x9E37_79B9_7F4A_7C15 | 1))
        let words = Box<Set<String>>([])
        let oplog = Box<[String]>([])
        // Filename-only words are not content: a later rename legitimately
        // makes such a name disappear, so they are not registered.
        @Sendable func word(content: Bool = true) -> String {
            let w = "s\(seed)w\(words.value.count)"
            if content { words.value.insert(w) }
            return w
        }
        @Sendable func act() {
            func one<Element>(_ all: [Element]) -> Element? { all.randomElement(using: &dice.value) }
            let notes = store.liveNotes.sorted { $0.id.uuidString < $1.id.uuidString }
            let files = ((try? FileManager.default.contentsOfDirectory(at: b.vault.scratch, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "md" }.sorted { $0.path < $1.path }
            let kind = Int.random(in: 0..<14, using: &dice.value)
            oplog.value.append("\(kind)")
            switch kind {
            case 0...2: if let n = one(notes) { store.stage(id: n.id, text: n.text + word() + "\n") }
            case 3: store.flush()
            case 4: store.create(text: word() + "\n")
            case 5: if let n = one(notes) { store.trash(id: n.id) }
            case 6: if let n = store.voidNotes.first { store.restore(id: n.id) }
            case 7, 8:
                if let f = one(files), let t = try? String(contentsOf: f, encoding: .utf8) {
                    try? Data((word() + "\n" + t).utf8).write(to: f, options: .atomic)
                }
            case 9: if let f = one(files) { try? FileManager.default.moveItem(at: f, to: b.vault.scratch.appendingPathComponent("Moved \(word(content: false)).md")) }
            case 10: try? Data((word() + "\n").utf8).write(to: b.vault.scratch.appendingPathComponent("Outside \(word(content: false)).md"))
            case 11: if let n = one(notes) { try? store.rename(id: n.id, name: "Renamed \(word(content: false))") }
            case 12: if let f = one(files) { _ = store.reload(at: f) }
            default:
                store.collectGarbage()
                if let n = one(notes) { store.reload(id: n.id) }
            }
        }
        for step in 0..<40 {
            store.whileScanning = {
                store.whileScanning = nil
                for _ in 0..<Int.random(in: 0...3, using: &dice.value) { act() }
            }
            act()
            store.reloadFromDisk()
            try checkModel(b, store, words: words.value, context: "seed \(seed) step \(step) ops \(oplog.value.suffix(20))")
        }
        store.flush()
        store.reloadFromDisk()
        store.reloadFromDisk()
        try checkModel(b, store, words: words.value, context: "seed \(seed) end", exact: true)
        for note in store.liveNotes where !note.text.isEmpty {
            #expect(read(store.fileURL(id: note.id)) == note.text, "seed \(seed): file says what the note says")
        }
    }

    // MARK: - Random sequences, pad above the fill threshold

    /// One big vault, a fresh filling store per round: typing, creating,
    /// trashing, renaming and outside writes all land while the fill runs.
    @Test func bigPadRandomRounds() throws {
        let rounds = ProcessInfo.processInfo.environment["BIG_ROUNDS"].flatMap(Int.init) ?? 50
        let b = try Bench(files: NoteStore.many + 100)
        defer { b.done() }
        var words = Set<String>()
        func word(_ round: Int) -> String { let w = "big\(round)w\(words.count)"; words.insert(w); return w }
        for round in 1...rounds {
            let store = NoteStore(vault: b.vault)
            let w1 = word(round), w2 = word(round), w3 = word(round), w4 = word(round)
            if let newest = store.newestNote {
                store.stage(id: newest.id, text: newest.text + w1 + "\n")
                store.flush()
                try? store.rename(id: newest.id, name: "Round \(round)")
            }
            let made = store.create(text: w2 + "\n")
            let empty = store.create()
            store.stage(id: empty.id, text: w3 + "\n")
            store.flush()
            store.trash(id: made.id)
            store.restore(id: made.id)
            let files = b.scratchFiles()
            if let f = files.randomElement() {
                let old = (try? String(contentsOf: URL(fileURLWithPath: f), encoding: .utf8)) ?? ""
                try? Data((w4 + "\n" + old).utf8).write(to: URL(fileURLWithPath: f), options: .atomic)
                _ = store.reload(at: URL(fileURLWithPath: f))
            }
            try? Data("outside\(round)\n".utf8).write(to: b.url("Outside \(round)"))
            words.insert("outside\(round)")
            store.collectGarbage()
            #expect(store.note(id: UUID()) == nil, "round \(round): unknown id is nil after the wait")
            store.reloadFromDisk()
            try checkModel(b, store, words: words, context: "round \(round)", exact: true)
        }
    }

    // MARK: - During the fill, one thing at a time

    @Test func emptyNoteCreatedDuringFillIsNotDoubled() throws {
        let b = try Bench(files: NoteStore.many + 100)
        defer { b.done() }
        let store = NoteStore(vault: b.vault)
        let made = store.create()
        store.stage(id: made.id, text: "filled while filling\n")
        store.flush()
        let notes = store.liveNotes
        #expect(notes.count == NoteStore.many + 101)
        #expect(notes.filter { $0.text == "filled while filling\n" }.map(\.id) == [made.id])
        #expect(read(store.fileURL(id: made.id)) == "filled while filling\n")
    }

    @Test func renameAndEditDuringFillAreFollowed() throws {
        let b = try Bench(files: NoteStore.many + 100)
        defer { b.done() }
        _ = b.store.liveNotes
        let moved = b.url("Note 3"), again = b.url("Renamed outside")
        let movedOnce = Box(false)
        // The fill starts before the hook can be set and may be past it by
        // then. Then nothing was moved, and another store tries.
        var filled: NoteStore?
        for _ in 0..<200 where filled == nil {
            let store = NoteStore(vault: b.vault)
            store.whileScanning = {
                guard !movedOnce.value else { return }
                movedOnce.value = true
                try? FileManager.default.moveItem(at: moved, to: again)
                try? Data("edited after the move\n".utf8).write(to: again)
                if let newest = store.newestNote { store.stage(id: newest.id, text: newest.text + "typed during fill\n") }
            }
            _ = store.liveNotes
            store.whileScanning = nil
            if movedOnce.value { filled = store }
        }
        let store = try #require(filled, "no fill reached the hook")
        store.reloadFromDisk()
        // Known gap: a file renamed while its note was not yet loaded comes
        // back under a new id (the index has no identity to follow it by),
        // but its words and its file survive and no second note is made.
        let renamed = store.liveNotes.filter { $0.text == "edited after the move\n" }
        #expect(renamed.count == 1)
        #expect(renamed.first.flatMap { store.fileURL(id: $0.id)?.lastPathComponent } == "Renamed outside.md")
        #expect(store.allNotes.map(\.text).joined().contains("typed during fill"))
        #expect(store.liveNotes.count == NoteStore.many + 100)
    }

    /// A rename that comes right after a scan listed the folder is not seen by
    /// that scan. The note stays as it was, and the next scan follows it: in
    /// the app the file's own event asks for one.
    @Test func aRenameDuringAReloadIsFollowedByTheNext() throws {
        let b = try Bench(files: NoteStore.many + 100)
        defer { b.done() }
        let store = NoteStore(vault: b.vault)
        let known = try #require(store.liveNotes.first { $0.text == "note 3\n" })
        let moved = b.url("Note 3"), again = b.url("Renamed outside")
        store.whileScanning = {
            store.whileScanning = nil
            try? FileManager.default.moveItem(at: moved, to: again)
            try? Data("edited after the move\n".utf8).write(to: again)
        }
        store.reloadFromDisk()
        #expect(store.note(id: known.id) != nil)
        #expect(store.liveNotes.count == NoteStore.many + 100)
        store.reloadFromDisk()
        #expect(store.note(id: known.id)?.text == "edited after the move\n")
        #expect(store.fileURL(id: known.id)?.lastPathComponent == "Renamed outside.md")
        #expect(store.liveNotes.count == NoteStore.many + 100)
    }

    /// A loaded note whose file is renamed during the fill keeps its id,
    /// followed by the file's identity at the next scan.
    @Test func loadedNoteRenamedDuringFillKeepsItsId() throws {
        let b = try Bench(files: NoteStore.many + 100)
        defer { b.done() }
        let store = NoteStore(vault: b.vault)
        let newest = try #require(store.newestNote)
        let from = try #require(store.fileURL(id: newest.id))
        let to = b.url("Newest renamed")
        let done = Box(false)
        store.whileScanning = {
            guard !done.value else { return }
            done.value = true
            try? FileManager.default.moveItem(at: from, to: to)
        }
        _ = store.liveNotes
        // The hook races the background scan under load; if it never fired,
        // rename here and let the reload scan's identity matching follow it
        // (the same code path the fill-free rename takes).
        if !done.value {
            try FileManager.default.moveItem(at: from, to: to)
        }
        store.reloadFromDisk()
        #expect(store.fileURL(id: newest.id)?.lastPathComponent == "Newest renamed.md")
        #expect(store.note(id: newest.id)?.text == newest.text)
    }

    @Test func reloadAtDuringFillKeepsTheNotesId() throws {
        let b = try Bench(files: NoteStore.many + 100)
        defer { b.done() }
        let before = Dictionary(uniqueKeysWithValues: b.store.liveNotes.map { ($0.text, $0.id) })
        let store = NoteStore(vault: b.vault)
        let url = b.url("Note 250")
        let id = try #require(store.reload(at: url))
        #expect(id == before["note 250\n"])
        #expect(store.note(id: id)?.text == "note 250\n")
        #expect(store.liveNotes.count == NoteStore.many + 100)
        #expect(Set(store.liveNotes.map(\.id)) == Set(before.values))
    }

    /// Two stores on one pad (app and contextctl): no words or files may be
    /// lost whichever writes its index last.
    @Test func twoStoresOnOnePadLoseNothing() throws {
        let b = try Bench(files: NoteStore.many + 100)
        defer { b.done() }
        let a = NoteStore(vault: b.vault), other = NoteStore(vault: b.vault)
        let fromOther = other.create(text: "from the other program\n")
        let fromA = a.create(text: "from this program\n")
        _ = a.liveNotes
        _ = other.liveNotes
        let fresh = NoteStore(vault: b.vault)
        let texts = Set(fresh.liveNotes.map(\.text))
        #expect(texts.contains("from the other program\n") && texts.contains("from this program\n"))
        #expect(fresh.liveNotes.count == NoteStore.many + 102)
        #expect(fresh.note(id: fromOther.id)?.text == "from the other program\n", "the other program's id survives")
        #expect(fresh.note(id: fromA.id)?.text == "from this program\n", "this program's id survives")
        // And the way round: the other store, still alive, keeps both ids too.
        _ = other.reloadFromDisk()
        #expect(other.note(id: fromA.id)?.text == "from this program\n")
    }

    @Test func damagedAndOldIndexesStillLoadEveryFile() throws {
        let variants = [
            "not json at all",
            "",
            "{\"notes\":",
            "{\"notes\":{\"Scratch/Note 1.md\":{\"id\":\"bad\"}},\"version\":1}",
            "{\"notes\":[],\"version\":1}",
            "{\"notes\":{\"Scratch/Note 1.md\":{\"id\":\"\(UUID())\",\"createdAt\":\"2026-13-45T99:99:99Z\"}},\"version\":99}",
            "{\"notes\":{\"../outside.md\":{\"id\":\"\(UUID())\"},\"Scratch/Note 1.md\":{\"id\":\"\(UUID())\"}},\"version\":1}",
        ]
        for (i, broken) in variants.enumerated() {
            let b = try Bench(files: 12)
            defer { b.done() }
            try Data(broken.utf8).write(to: b.vault.index)
            let store = NoteStore(vault: b.vault)
            let notes = store.liveNotes
            #expect(notes.count == 12, "variant \(i)")
            #expect(Set(notes.map(\.id)).count == 12, "variant \(i): ids unique")
            #expect(Set(notes.map(\.text)) == Set((0..<12).map { "note \($0)\n" }), "variant \(i)")
        }
    }

    /// Two records with one id (a copied index): the pad must still have
    /// one note per file and no id twice.
    @Test func oneIdForTwoFilesInTheIndex() throws {
        let b = try Bench(files: 6)
        defer { b.done() }
        _ = b.store.liveNotes
        var index = NoteStore.Index()
        let shared = UUID()
        for n in 0..<6 {
            index.notes["Scratch/Note \(n).md"] = .init(id: n < 2 ? shared : UUID())
        }
        try NoteIndexFile.data(index).write(to: b.vault.index)
        let store = NoteStore(vault: b.vault)
        let notes = store.liveNotes
        #expect(notes.count == 6)
        #expect(Set(notes.map(\.id)).count == 6)
        #expect(notes.filter { $0.id == shared }.count == 1)
    }

    /// A hard-linked file under two names: whatever the store makes of it,
    /// words must not vanish and no path may have two notes.
    @Test func oneFileUnderTwoNames() throws {
        let b = try Bench(files: 3)
        defer { b.done() }
        try FileManager.default.linkItem(at: b.url("Note 1"), to: b.url("Alias"))
        let store = NoteStore(vault: b.vault)
        _ = store.liveNotes
        let paths = store.liveNotes.compactMap { store.fileURL(id: $0.id)?.path }
        #expect(Set(paths).count == paths.count, "one note for one path")
        #expect(store.allNotes.map(\.text).joined().contains("note 1\n"))
        print("HARDLINK live paths:", paths.map { URL(fileURLWithPath: $0).lastPathComponent })
    }

    @Test func garbageCollectionWaitsForTheFill() throws {
        let b = try Bench(files: NoteStore.many + 100)
        defer { b.done() }
        _ = b.store.liveNotes
        let past = Date(timeIntervalSince1970: 1_600_000_000)
        var index = try #require(NoteIndexFile.index(Data(contentsOf: b.vault.index)))
        index.notes["Scratch/Note 1.md"]?.expiresAt = past
        let oldTrash = b.vault.trash.appendingPathComponent("Note 2.md")
        try Data("old trash\n".utf8).write(to: oldTrash)
        index.notes[".trash/Note 2.md"] = .init(id: UUID(), trashedAt: past)
        try NoteIndexFile.data(index).write(to: b.vault.index)
        let store = NoteStore(vault: b.vault)
        store.collectGarbage(now: Date())
        let live = store.liveNotes
        #expect(live.count == NoteStore.many + 99, "only the expired note went")
        #expect(!live.contains { $0.text == "note 1\n" })
        #expect(!FileManager.default.fileExists(atPath: b.url("Note 1").path))
        #expect(store.voidNotes.isEmpty, "the month-old trash was collected after the fill")
        #expect(!FileManager.default.fileExists(atPath: oldTrash.path))
    }

    /// The newest notes are expired: `newestNote` may not hand out an
    /// expired (or trash) note, even if that means waiting.
    @Test func newestNoteIsNeverExpired() throws {
        let b = try Bench(files: NoteStore.many + 100)
        defer { b.done() }
        _ = b.store.liveNotes
        var index = try #require(NoteIndexFile.index(Data(contentsOf: b.vault.index)))
        for n in (NoteStore.many + 80)..<(NoteStore.many + 100) {
            index.notes["Scratch/Note \(n).md"]?.expiresAt = Date(timeIntervalSince1970: 1_600_000_000)
        }
        try NoteIndexFile.data(index).write(to: b.vault.index)
        let store = NoteStore(vault: b.vault)
        #expect(store.newestNote?.text == "note \(NoteStore.many + 79)\n")
    }

    /// The fast bulk listing must say what asking file by file says, for
    /// links, directories named .md, hidden files and odd names included.
    @Test func listingMatchesAskingEachFile() throws {
        let b = try Bench(files: 5)
        defer { b.done() }
        try FileManager.default.createSymbolicLink(at: b.url("Link"), withDestinationURL: b.url("Note 1"))
        try FileManager.default.createDirectory(at: b.url("Dir.md"), withIntermediateDirectories: true)
        try b.save("x", b.url("UPPER.MD"))
        try b.save("x", b.url("Line\nBreak"))
        try b.save("x", b.url("Hidden"))
        chflags(b.url("Hidden").path, UInt32(UF_HIDDEN))
        try b.save("x", b.vault.scratch.appendingPathComponent(".draft.md"))
        try b.save("x", b.vault.scratch.appendingPathComponent(".x.1.new.2.context-save"))
        let listing = FolderListing([b.vault.scratch])
        var oracle: [String: FileStamp?] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: b.vault.scratch.path) {
            var hidden = false
            let stamp = FileStamp(path: b.vault.scratch.path + "/" + name, isHidden: &hidden)
            if name.hasPrefix(".") || hidden || name.utf8.count <= 3 || name.suffix(3).lowercased() != ".md" { continue }
            oracle[b.vault.scratch.path + "/" + name] = stamp
        }
        #expect(listing.stamps.keys.sorted() == oracle.keys.sorted())
        for (path, stamp) in oracle { #expect(listing.stamps[path] == stamp, "\(path)") }
        #expect(listing.hasDrafts)
        #expect(listing.stamps[b.url("Link").path] == .some(nil))
        #expect(listing.stamps[b.url("Dir.md").path] == .some(nil))
    }
}
