import Darwin
import Foundation
import Testing
@testable import ContextVault

@Suite struct CompanionTests {
    final class Folders {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-companion-\(UUID().uuidString)", isDirectory: true)
        deinit { try? FileManager.default.removeItem(at: root) }
    }
    let folders = Folders()
    let base: BaseVault
    let docs: URL
    let linked: URL
    let store: CompanionStore
    let hash = String(repeating: "a", count: 64)
    let newer = String(repeating: "b", count: 64)

    init() throws {
        base = BaseVault(root: folders.root.appendingPathComponent("Context"))
        try base.ensure()
        docs = base.projects.appendingPathComponent("Acme/docs", isDirectory: true)
        linked = folders.root.appendingPathComponent("Obsidian", isDirectory: true)
        for dir in [docs, linked] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        store = CompanionStore(base: base, linked: [LinkedVault(kind: .obsidian, name: "Mine", path: linked.path), LinkedVault(kind: .anytype, name: "A", spaceID: "s")])
    }

    func file(_ name: String = "Scope.pdf", in folder: URL? = nil) throws -> URL {
        let url = (folder ?? docs).appendingPathComponent(name)
        try Data("%PDF-1.7".utf8).write(to: url)
        return url
    }
    func files(_ folder: URL) throws -> [String] { try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted() }
    func found(_ file: URL) throws -> Companion? {
        if case .found(let companion) = try store.find(for: file, fileHash: hash) { companion } else { nil }
    }

    // MARK: Round trip

    @Test func marksAndNoteRoundTrip() throws {
        let scope = try file()
        #expect(try store.find(for: scope, fileHash: hash) == .none)
        let first = try #require(try store.save(.leaveOut(["p3#2", "p9#1"], fileHash: hash), for: scope, basedOn: nil))
        #expect(try found(scope) == first)
        #expect(first.url.lastPathComponent == "Scope.pdf.md")
        #expect(try files(docs) == ["Scope.pdf", "Scope.pdf.md"])
        let second = try #require(try store.save(.note("Sam confirmed.\n\n---\nMore\n", fileHash: hash), for: scope, basedOn: first))
        #expect(try found(scope) == second)
        #expect(second.note == "Sam confirmed.\n\n---\nMore\n")
        #expect(second.leaveOut == ["p3#2", "p9#1"])
        #expect(!second.changedSinceMarked(fileHash: hash))
        #expect(try Data(contentsOf: scope) == Data("%PDF-1.7".utf8))
    }

    @Test func nothingToSaveMakesNoFile() throws {
        let scope = try file()
        #expect(try store.save(.leaveOut([], fileHash: hash), for: scope, basedOn: nil) == nil)
        #expect(try store.save(.note(" \n", fileHash: hash), for: scope, basedOn: nil) == nil)
        #expect(try files(docs) == ["Scope.pdf"])
    }

    @Test func unknownFrontMatterAndLineEndingsSurvive() throws {
        let scope = try file()
        let text = "---\r\n# mine\r\nsource: Scope.pdf\r\nstatus: \"open\"\r\nsource_hash: \(hash)\r\nleave_out: [\"p3#2\", 'p9#1']\r\naliases:\r\ntags:\r\n  - x\r\n---\r\nNote [[Link]]\r\n"
        let url = docs.appendingPathComponent("Scope.pdf.md")
        try Data(text.utf8).write(to: url)
        let companion = try #require(try found(scope))
        #expect(companion.leaveOut == ["p3#2", "p9#1"])
        // Saving the same thing does not rewrite the file.
        #expect(try store.save(.leaveOut(["p3#2", "p9#1"], fileHash: hash), for: scope, basedOn: companion) == companion)
        #expect(try Data(contentsOf: url) == Data(text.utf8))
        try store.save(.leaveOut(["p1#1"], fileHash: hash), for: scope, basedOn: companion)
        let expected = text.replacingOccurrences(of: "leave_out: [\"p3#2\", 'p9#1']", with: "leave_out:\r\n  - \"p1#1\"")
        #expect(try Data(contentsOf: url) == Data(expected.utf8))
    }

    @Test func awkwardNamesRoundTrip() throws {
        for name in ["a \"b\" c.pdf", "back\\slash.pdf", "- x: #1.pdf", "'q'.pdf", "é😀.pdf", "no extension", "Plan.md"] {
            let url = try file(name)
            let saved = try store.save(.leaveOut(["t1#1"], fileHash: hash), for: url, basedOn: nil)
            #expect(try found(url) == saved, "\(name)")
        }
        #expect(throws: CompanionError.notAllowed) { try store.location(for: docs.appendingPathComponent("a\nb.pdf")) }
    }

    @Test func aFenceWithNoLineBreakStillTakesANote() throws {
        let scope = try file()
        try "---\nsource: Scope.pdf\nsource_hash: \(hash)\n---".write(to: docs.appendingPathComponent("Scope.pdf.md"), atomically: true, encoding: .utf8)
        try store.save(.note("Hi", fileHash: hash), for: scope, basedOn: found(scope))
        #expect(try found(scope)?.note == "Hi")
    }

    // MARK: Changed file

    @Test func aChangedFileKeepsItsMarks() throws {
        let scope = try file()
        let marked = try #require(try store.save(.leaveOut(["p3#2"], fileHash: hash), for: scope, basedOn: nil))
        #expect(marked.changedSinceMarked(fileHash: newer))
        #expect(throws: CompanionError.changedSinceMarked) {
            try store.save(.leaveOut(["p3#2", "p4#1"], fileHash: newer), for: scope, basedOn: marked)
        }
        #expect(try found(scope) == marked)
        // A note about the new version doesn't pretend the marks were checked.
        let noted = try #require(try store.save(.note("New draft", fileHash: newer), for: scope, basedOn: marked))
        #expect(noted.sourceHash == hash && noted.leaveOut == ["p3#2"])
        let again = try #require(try store.save(.markAgain(["p5#1"], fileHash: newer), for: scope, basedOn: noted))
        #expect(again.sourceHash == newer && again.leaveOut == ["p5#1"] && again.note == "New draft")
    }

    // MARK: Never overwrite

    @Test func aNormalNoteWithTheNameIsLeftAlone() throws {
        let scope = try file()
        let url = docs.appendingPathComponent("Scope.pdf.md")
        for text in ["My notes on the scope", "", "---\nsource: Scope.pdf\ntags: [a]\n---\nMine", "---\n\nsource_hash in prose",
                     "About companions:\n\n```yaml\nleave_out: []\n```\n", "The word leave_out: explained"] {
            try text.write(to: url, atomically: true, encoding: .utf8)
            #expect(!Companion.isCompanion(text))
            #expect(try store.find(for: scope, fileHash: hash) == .nameTaken)
            #expect(throws: CompanionError.nameTaken) { try store.save(.leaveOut(["p1#1"], fileHash: hash), for: scope, basedOn: nil) }
            #expect(try String(contentsOf: url, encoding: .utf8) == text)
        }
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: docs.appendingPathComponent("elsewhere.md"))
        #expect(throws: CompanionError.damaged) { try store.save(.leaveOut(["p1#1"], fileHash: hash), for: scope, basedOn: nil) }
        #expect(try files(docs) == ["Scope.pdf", "Scope.pdf.md"])
    }

    @Test func aBoardWithTheNameIsLeftAlone() throws {
        let board = try file("Plan.excalidraw")
        let note = docs.appendingPathComponent("Plan.excalidraw.md")
        try "---\nexcalidraw-plugin: parsed\n---\n# Drawing".write(to: note, atomically: true, encoding: .utf8)
        #expect(try store.find(for: board, fileHash: hash) == .nameTaken)
    }

    /// Each of these holds marks we could misread. None may count as "no marks".
    @Test func damagedCompanionsAreRefusedNotIgnored() throws {
        let scope = try file()
        let url = docs.appendingPathComponent("Scope.pdf.md")
        let top = "source: Scope.pdf\nsource_hash: \(hash)\n"
        let bad = [
            "---\nsource: Scope.pdf\nleave_out: [\"p1#1\"]\n---\n", "---\nsource: Scope.pdf\nsource_hash: 5f2c\n---\n",
            "---\nsource: Other.pdf\nsource_hash: \(newer)\n---\n", "---\nsource_hash: \(hash)\n---\n",
            "---\n\(top)leave_out: [\n  \"p1#1\"]\n---\n", "---\n\(top)leave_out: [\"p1#1\"] # fees\n---\n",
            "---\n\(top)leave_out:\n  p1#1\n---\n", "---\n\(top)leave_out:\n  - \"p1#1\" # fees\n---\n",
            "---\n\(top)leave_out: []\nleave_out: [\"p1#1\"]\n---\n", "---\n\(top)\"leave_out\": [\"p1#1\"]\n---\n",
            // A list item that is lost while parsing.
            "---\n\(top)leave_out:\n  -p1#1\n---\n", "---\n\(top)leave_out:\n  -\tp1#1\n---\n",
            "---\n\(top)leave_out:\n  - p1#1\n  -p2#1\n---\n", "---\n\(top)leave_out:\np1#1\n---\n",
            "---\n\(top)leave_out: [\"p1#1\", \"\"]\n---\n", "---\n\(top)leave_out: [\"p1#1\"]\n  - p2#1\n---\n",
            "---\n\(top)leave_out: \"\"\n  - p2#1\n---\n", "---\n\(top)leave_out:\n\u{200B}- p2#1\n---\n",
            // Front matter that is not quite front matter.
            "--- \n\(top)leave_out: [\"p1#1\"]\n---\n", "---\n  source: Scope.pdf\n  source_hash: \(hash)\n---\n",
            "---\n\(top)  leave_out: [\"p1#1\"]\n---\n", "\n---\n\(top)leave_out: [\"p1#1\"]\n---\n",
            "\(top)leave_out: [\"p1#1\"]\n---\n", "---\ntitle: x\n---\n---\n\(top)---\n",
            "---\r\(top.replacingOccurrences(of: "\n", with: "\r"))---\r", "---\n\(top)Leave_Out : [\"p1#1\"]\n---\n",
            "---\n{source: Scope.pdf, leave_out: [\"p1#1\"]}\n---\n",
            "---\n\(top)leave_out: [\"p1#1\"]\n", "\u{FEFF}---\n\(top)leave_out: [\"p1#1\"]\n---\n",
        ]
        for text in bad {
            try Data(text.utf8).write(to: url)
            #expect(throws: CompanionError.damaged, "\(text)") { try store.find(for: scope, fileHash: hash) }
            #expect(throws: CompanionError.damaged) { try store.save(.markAgain(["p1#1"], fileHash: hash), for: scope, basedOn: nil) }
            #expect(try Data(contentsOf: url) == Data(text.utf8))
            #expect(Companion.isCompanion(text))
        }
        try Data([0xFF, 0xFE, 0]).write(to: url)
        #expect(throws: CompanionError.damaged) { try store.find(for: scope, fileHash: hash) }
    }

    @Test func aCompanionEditedElsewhereIsAConflict() throws {
        let scope = try file()
        let mine = try #require(try store.save(.leaveOut(["p1#1"], fileHash: hash), for: scope, basedOn: nil))
        #expect(throws: CompanionError.conflict) { try store.save(.leaveOut(["p2#1"], fileHash: hash), for: scope, basedOn: nil) }
        try store.save(.note("From another window", fileHash: hash), for: scope, basedOn: mine)
        #expect(throws: CompanionError.conflict) { try store.save(.note("Mine", fileHash: hash), for: scope, basedOn: mine) }
        #expect(try found(scope)?.note == "From another window")
    }

    // MARK: Renamed files

    func rename(_ file: URL, _ name: String) throws -> URL {
        let new = file.deletingLastPathComponent().appendingPathComponent(name)
        try FileManager.default.moveItem(at: file, to: new)
        return new
    }

    @Test func aRenamedFileAsksBeforeUsingItsMarks() throws {
        for folder in [docs, linked] {
            let old = try file(in: folder)
            var marked = try #require(try store.save(.leaveOut(["p3#2"], fileHash: hash), for: old, basedOn: nil))
            marked = try #require(try store.save(.note("Hello", fileHash: hash), for: old, basedOn: marked))
            let new = try rename(old, "Final \"v2\".pdf")
            #expect(try store.find(for: new, fileHash: hash) == .movedFrom([marked]))
            #expect(throws: CompanionError.needsConfirmation) { try store.save(.note("x", fileHash: hash), for: new, basedOn: nil) }
            #expect(throws: CompanionError.needsConfirmation) { try store.save(.leaveOut(["p1#1"], fileHash: hash), for: new, basedOn: nil) }
            // Other bytes are another file.
            #expect(try store.find(for: new, fileHash: newer) == .none)
            #expect(throws: CompanionError.conflict) { try store.reattach(marked, to: new, fileHash: newer) }

            let back = try store.reattach(marked, to: new, fileHash: hash)
            #expect(try store.find(for: new, fileHash: hash) == .found(back))
            #expect(back.leaveOut == ["p3#2"] && back.note == "Hello")
            #expect(!FileManager.default.fileExists(atPath: marked.url.path))
            // And again, from a name that needs escaping.
            let last = try rename(new, "Last.pdf")
            #expect(try store.find(for: last, fileHash: hash) == .movedFrom([back]))
            try FileManager.default.removeItem(at: last)
            try FileManager.default.removeItem(at: back.url)
        }
    }

    @Test func aCopyIsNotARename() throws {
        for name in ["Scope.pdf", "a \"b\".pdf"] {
            let original = try file(name)
            try store.save(.leaveOut(["p3#2"], fileHash: hash), for: original, basedOn: nil)
            #expect(try store.find(for: file("Copy.pdf"), fileHash: hash) == .none)
        }
    }

    @Test func aFileRenamedWithItsCompanionAsksToo() throws {
        let old = try file()
        let marked = try #require(try store.save(.leaveOut(["p3#2"], fileHash: hash), for: old, basedOn: nil))
        let new = try rename(old, "Final.pdf")
        _ = try rename(marked.url, "Final.pdf.md")
        guard case .movedFrom(let found) = try store.find(for: new, fileHash: hash) else { return #expect(Bool(false)) }
        #expect(throws: CompanionError.needsConfirmation) { try store.save(.markAgain([], fileHash: hash), for: new, basedOn: nil) }
        let back = try store.reattach(try #require(found.first), to: new, fileHash: hash)
        #expect(try store.find(for: new, fileHash: hash) == .found(back))
        #expect(try files(docs) == ["Final.pdf", "Final.pdf.md"])
    }

    @Test func aNoteWithTheNewNameDoesNotHideOldMarks() throws {
        let old = try file()
        let marked = try #require(try store.save(.leaveOut(["p3#2"], fileHash: hash), for: old, basedOn: nil))
        let new = try rename(old, "Final.pdf")
        try "Mine".write(to: docs.appendingPathComponent("Final.pdf.md"), atomically: true, encoding: .utf8)
        #expect(try store.find(for: new, fileHash: hash) == .movedFrom([marked]))
        #expect(throws: CompanionError.nameTaken) { try store.reattach(marked, to: new, fileHash: hash) }
        #expect(try String(contentsOf: docs.appendingPathComponent("Final.pdf.md"), encoding: .utf8) == "Mine")
        #expect(FileManager.default.fileExists(atPath: marked.url.path))
    }

    @Test func thePersonCanSayTheMarksDoNotBelong() throws {
        let old = try file()
        let marked = try #require(try store.save(.leaveOut(["p3#2"], fileHash: hash), for: old, basedOn: nil))
        let new = try rename(old, "Final.pdf")
        let fresh = try #require(try store.save(.markAgain([], fileHash: hash), for: new, basedOn: nil))
        #expect(fresh.leaveOut.isEmpty)
        #expect(try store.find(for: new, fileHash: hash) == .found(fresh))
        #expect(FileManager.default.fileExists(atPath: marked.url.path))
    }

    @Test func aDamagedOldCompanionIsNotSkipped() throws {
        let new = try file("Final.pdf")
        try "---\nsource: Scope.pdf\nsource_hash: \(hash)\nleave_out:\n  -p1#1\n---\n"
            .write(to: docs.appendingPathComponent("Scope.pdf.md"), atomically: true, encoding: .utf8)
        #expect(throws: CompanionError.damaged) { try store.find(for: new, fileHash: hash) }
    }

    /// The hash stands past the 64 KB head the scan reads, inside front
    /// matter that never closes within the head: not skipped as "no marks".
    @Test func aStrayCompanionPastTheScanHeadIsNotSkipped() throws {
        let new = try file("Final.pdf")
        let pad = String(repeating: "x", count: 70_000)
        let stray = docs.appendingPathComponent("Scope.pdf.md")
        try "---\nsource: Scope.pdf\n# \(pad)\nsource_hash: \(hash)\nleave_out: [\"p1#1\"]\n---\n".write(to: stray, atomically: true, encoding: .utf8)
        guard case .movedFrom(let found) = try store.find(for: new, fileHash: hash) else { Issue.record("not found"); return }
        #expect(found.map(\.leaveOut) == [["p1#1"]])
        #expect(CompanionRule(vault: base).verdict(for: new, hash: hash) != .whole)
        #expect(!CompanionRule(vault: base).isKnownPublic(new))
        #expect(CompanionNames().names(in: docs) == ["Scope.pdf.md"])
    }

    /// Many notes begin with a line. One of them must not hide all the others.
    @Test(arguments: ["---\nA thought\n", "---", "---\n" + String(repeating: "word\n", count: 20_000)])
    func aNoteThatBeginsWithALineHidesNothing(_ text: String) throws {
        let scope = try file()
        try text.write(to: docs.appendingPathComponent("Thoughts.md"), atomically: true, encoding: .utf8)
        #expect(try store.find(for: scope, fileHash: hash) == .none)
        #expect(CompanionRule(vault: base).verdict(for: scope, hash: hash) == .whole)
        #expect(CompanionRule(vault: base).isKnownPublic(scope))
        #expect(CompanionNames().names(in: docs) == [])
    }

    @Test func aFolderTooBigToCheckSaysSo() throws {
        let scope = try file()
        for n in 0..<1999 { try Data("Note \(n)".utf8).write(to: docs.appendingPathComponent("Note \(n).md")) }
        let clock = ContinuousClock()
        let start = clock.now
        #expect(try store.find(for: scope, fileHash: hash) == .none)
        print("Looked through 1,999 notes in \(start.duration(to: clock.now))")
        var short = store
        short.scanLimit = 1998
        #expect(try short.find(for: scope, fileHash: hash) == .notFullyChecked)
        #expect(throws: CompanionError.needsConfirmation) { try short.save(.leaveOut(["p1#1"], fileHash: hash), for: scope, basedOn: nil) }
        let answer = try #require(try short.save(.markAgain([], fileHash: hash), for: scope, basedOn: nil))
        #expect(try short.find(for: scope, fileHash: hash) == .found(answer))
    }

    /// A note that can't be read could be a stray companion — a file without
    /// an extension has one with no second dot — so the folder is unsure.
    @Test func anUnreadableNoteMakesItsFolderUnsure() throws {
        let scope = try file()
        let note = docs.appendingPathComponent("Ideas.md"), lost = docs.appendingPathComponent("Old.pdf.md")
        try Data("x".utf8).write(to: note)
        chmod(note.path, 0)
        #expect(try store.find(for: scope, fileHash: hash) == .notFullyChecked)
        try Data("x".utf8).write(to: lost)
        chmod(lost.path, 0)
        #expect(try store.find(for: scope, fileHash: hash) == .notFullyChecked)
    }

    /// With the names given, only those are read, by the same rules.
    @Test func givenNamesAreEnough() throws {
        let old = try file("Old.pdf"), new = docs.appendingPathComponent("New.pdf")
        try store.save(.leaveOut(["p1#1"], fileHash: hash), for: old, basedOn: nil)
        try FileManager.default.moveItem(at: old, to: new)
        var narrow = store
        narrow.companionNames = { _ in ["Old.pdf.md"] }
        #expect(try narrow.find(for: new, fileHash: hash) == store.find(for: new, fileHash: hash))
        narrow.companionNames = { _ in [] }
        #expect(try narrow.find(for: new, fileHash: hash) == .none)
        narrow.companionNames = { _ in nil }
        #expect(try narrow.find(for: new, fileHash: hash) == store.find(for: new, fileHash: hash))
    }

    @Test func badMarksAreRefused() throws {
        let scope = try file()
        for ids in [["a,b"], [""], ["p1#1", "p1#1"], ["a\"b"]] {
            #expect(throws: CompanionError.invalidMark) { try store.save(.leaveOut(ids, fileHash: hash), for: scope, basedOn: nil) }
        }
        #expect(throws: CompanionError.invalidMark) { try store.save(.leaveOut(["p1#1"], fileHash: "5F2C"), for: scope, basedOn: nil) }
    }

    // MARK: Where

    @Test func aLinkedVaultIsNeverWrittenTo() throws {
        let folder = linked.appendingPathComponent("Clients")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scope = try file(in: folder)
        let before = try files(linked)
        let saved = try #require(try store.save(.leaveOut(["p1#1"], fileHash: hash), for: scope, basedOn: nil))
        #expect(try files(linked) == before)
        #expect(store.base.relativePath(of: saved.url)?.hasPrefix("Companions/Clients ") == true)
        #expect(try found(scope) == saved)
        // Same names in another folder do not share marks.
        let other = folders.root.appendingPathComponent("Other/Clients")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        #expect(try store.find(for: file(in: other), fileHash: hash) == .none)
    }

    @Test func theInnermostVaultDecides() throws {
        let inside = docs.appendingPathComponent("Vault")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        let nested = CompanionStore(base: store.base, linkedFolders: [inside])
        #expect(try nested.location(for: file(in: inside)).path.contains("/Companions/"))
        let around = CompanionStore(base: store.base, linkedFolders: [folders.root])
        #expect(try around.location(for: file()).lastPathComponent == "Scope.pdf.md")
        #expect(try !around.location(for: file()).path.contains("/Companions/"))
    }

    @Test func linksAndLetterCaseLeadToTheSamePlace() throws {
        let scope = try file(in: linked)
        let alias = docs.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: linked)
        #expect(try store.location(for: alias.appendingPathComponent("Scope.pdf")) == store.location(for: scope))
        let shouted = folders.root.appendingPathComponent("OBSIDIAN/Scope.pdf")
        if FileManager.default.fileExists(atPath: shouted.path) {
            #expect(try store.location(for: shouted) == store.location(for: scope))
        }
    }

    @Test func companionsFolderThatLeadsAwayIsRefused() throws {
        try FileManager.default.createSymbolicLink(at: store.base.root.appendingPathComponent("Companions"), withDestinationURL: linked)
        let scope = try file(in: linked)
        #expect(throws: CompanionError.notAllowed) { try store.save(.leaveOut(["p1#1"], fileHash: hash), for: scope, basedOn: nil) }
        #expect(try files(linked) == ["Scope.pdf"])
    }

    @Test func hiddenFoldersAreRefused() throws {
        for name in [".obsidian", ".trash"] {
            let url = store.base.root.appendingPathComponent("\(name)/Scope.pdf")
            #expect(throws: CompanionError.notAllowed) { try store.location(for: url) }
        }
    }
}
