import AppKit
@testable import ContextApp
import ContextStore
import Foundation
import Testing

/// An undo takes back only what the person typed. Whatever another program
/// wrote stays on the page, and page and file say the same.
@MainActor
@Suite(.serialized) struct UndoFollowTests {
    private func copies(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("(conflict)") }.map { try String(contentsOf: $0, encoding: .utf8) }
    }

    /// Both wrote on the same words: the page keeps the person's and the other
    /// version is a copy. ⌘Z takes the person's words back, the copy stays.
    @Test func undoAfterAClashLeavesTheCopy() throws {
        let desk = try Desk("alpha\n")
        defer { desk.close() }
        let tv = try desk.overlayView(), notes = desk.controller.openNotes
        tv.setSelectedRange(NSRange(location: 5, length: 0))
        desk.type("1", into: tv)
        try desk.saveOutside("alpha outside\n")
        notes.checkFiles()
        #expect(tv.string == "alpha1\n")
        #expect(try copies(desk.vault.scratch) == ["alpha outside\n"])
        tv.undoManager?.undo()
        #expect(tv.string == "alpha\n")
        notes.save()
        #expect(try desk.file() == "alpha\n")
        #expect(try copies(desk.vault.scratch) == ["alpha outside\n"])
    }

    @Test(arguments: ["cafe\u{301} one\n", "\u{FEFF}caf\u{E9}\r\none\r\n"]) func openingANoteWritesNothing(text: String) throws {
        let desk = try Desk("x")
        defer { desk.close() }
        try desk.saveOutside(text)
        desk.controller.openNotes.checkFiles()
        let before = FileIdentity(of: desk.url)
        for tv in [try desk.overlayView(), try desk.libraryView()] {
            #expect(tv.string.contains("one"))
            desk.controller.openNotes.save()
            desk.controller.openNotes.beforeChange()
        }
        #expect(try Data(contentsOf: desk.url) == Data(text.utf8))
        #expect(FileIdentity(of: desk.url) == before, "a save makes a new file")
    }

    /// A document that is a link to somewhere else: the typing stays on the
    /// page, and one copy keeps up with it.
    @Test func aDocumentLinkedFromOutsideIsNotWritten() throws {
        let desk = try Desk("unrelated")
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString).md")
        defer { desk.close(); try? FileManager.default.removeItem(at: outside) }
        try desk.workspace.apply(.createProject(name: "Sample"))
        let docs = desk.workspace.project("Sample").docs
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try Data("alpha".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: docs.appendingPathComponent("Doc.md"), withDestinationURL: outside)
        let tv = try desk.libraryView(.doc(project: "Sample", fileName: "Doc.md"))
        for text in ["alpha1", "alpha12", "alpha123"] {
            desk.type(String(text.last!), into: tv)
            desk.controller.openNotes.save()
            #expect(tv.string == text)
            #expect(try copies(docs) == [text])
        }
        #expect(try String(contentsOf: outside, encoding: .utf8) == "alpha")
        #expect(desk.model.status == OpenNotes.lockedMessage)
    }

    @Test(arguments: 1...4) func undoNeverTakesAnothersWords(seed: UInt64) throws {
        var dice = TextEditTests.Dice(state: seed)
        for round in 0..<8 {
            let desk = try Desk("alpha bravo\ncharlie delta\necho foxtrot\n")
            defer { desk.close() }
            let tv = try desk.overlayView(), notes = desk.controller.openNotes
            var theirs = Set<String>(), log: [String] = [], count = 0
            func fresh(_ first: UInt32) -> String { count += 1; return String(UnicodeScalar(first + UInt32(count))!) }
            /// Runs ⌘Z or ⇧⌘Z. All of theirs that was on the page is still there.
            func step(_ name: String, _ go: () -> Void) throws {
                let before = theirs.filter { tv.string.contains($0) }
                go()
                log.append("\(name) → \(tv.string.debugDescription)")
                let gone = before.filter { !tv.string.contains($0) }
                try #require(gone == [], "seed \(seed) round \(round)\n\(log.joined(separator: "\n"))")
            }
            for _ in 0..<12 {
                switch Int.random(in: 0..<7, using: &dice) {
                case 0...2:
                    if Bool.random(using: &dice) { tv.setSelectedRange(NSRange(location: Int.random(in: 0...(tv.string as NSString).length, using: &dice), length: 0)) }
                    let key = [fresh(0x4E00), " ", "\n", "x"].randomElement(using: &dice)!
                    desk.type(key, into: tv)
                    log.append("type \(key.debugDescription) → \(tv.string.debugDescription)")
                case 3...4:
                    var units = Array(try desk.file().utf16)
                    let at = Int.random(in: 0...units.count, using: &dice), mark = fresh(0x0400)
                    let end = min(units.count, at + [0, 0, 1, 3].randomElement(using: &dice)!)
                    if units[at..<end].contains(where: { (0x0400..<0x0500).contains($0) }) { continue }
                    units.replaceSubrange(at..<end, with: Array([mark, " \(mark) ", "\(mark)\n"].randomElement(using: &dice)!.utf16))
                    theirs.insert(mark)
                    try desk.saveOutside(String(decoding: units, as: UTF16.self))
                    log.append("outside → \(try desk.file().debugDescription)")
                    if Bool.random(using: &dice) { notes.checkFiles(); log.append("look → \(tv.string.debugDescription)") }
                case 5:
                    try step("undo") { tv.undoManager?.undo() }
                default:
                    if Bool.random(using: &dice) { notes.save() } else { try step("redo") { tv.undoManager?.redo() } }
                }
            }
            try step("undo") { tv.undoManager?.undo() }
            let undone = tv.string
            notes.beforeChange()
            let copies = try FileManager.default.contentsOfDirectory(at: desk.vault.scratch, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.contains("(conflict)") }.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
            let file = try desk.file()
            try #require(tv.string == file)
            let gone = theirs.filter { !file.contains($0) && !copies.contains($0) }
            try #require(gone == [], "seed \(seed) round \(round) undone \(undone.debugDescription)\n\(log.joined(separator: "\n"))")
        }
    }
}
