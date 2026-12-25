import AppKit
@testable import ContextApp
import ContextStore
import ContextVault
import Foundation
import Testing

/// A person in two windows, an AI and another program on one note, in random
/// order, against a record of who wrote what. Undo works as it does in the
/// app: no test touches its grouping.
///
/// Three seeds by default; `CONTEXT_SEEDS=10` runs ten.
@MainActor
@Suite(.serialized) struct EverythingAtOnceTests {
    nonisolated static let seeds = Array(1...(ProcessInfo.processInfo.environment["CONTEXT_SEEDS"].flatMap(UInt64.init) ?? 3))

    @Test(arguments: seeds) func nothingAnyoneWroteIsEverLost(seed: UInt64) async throws {
        var dice = TextEditTests.Dice(state: seed)
        func chance(_ one: Int) -> Bool { Int.random(in: 0..<one, using: &dice) == 0 }
        let desk = try Desk("---\nodd :  x\n---\n" + (0..<8).map { "para \($0) alpha bravo\n" }.joined())
        defer { desk.close() }
        let notes = desk.controller.openNotes
        let views = [try desk.overlayView(), try desk.libraryView()]
        let files = FileManager.default

        /// What the person typed or the AI wrote and nobody took back. Each is
        /// a character of its own.
        var written = Set<String>()
        /// What the other program wrote: words, and lines in the header.
        var outside = Set<String>(), keys = Set<String>()
        var isPrivate = false, isLocked = false
        /// The program has emptied the file and is about to write this.
        var writing: String?
        /// Renamed, or saved as a new file, and not looked at since. An atomic
        /// save makes a new file, so both between two looks leave nothing to
        /// know the note by: it counts as deleted, and another test has that.
        var isRenameNews = false, isFileNews = false
        var count = 0, counts: [String: Int] = [:], log: [String] = []

        func file() throws -> String { String(decoding: try Data(contentsOf: desk.url), as: UTF8.self) }
        func markdown() throws -> [URL] {
            try files.contentsOfDirectory(at: desk.vault.scratch, includingPropertiesForKeys: nil).filter { $0.pathExtension == "md" }
        }
        func copies() throws -> Int { try markdown().filter { $0.lastPathComponent.contains("(conflict)") }.count }
        func letter() -> String {
            count += 1
            return String(UnicodeScalar(0x4E00 + count)!)
        }
        func save(_ text: String) throws {
            let isAtomic = chance(2) && !isRenameNews
            try Data(text.utf8).write(to: desk.url, options: isAtomic ? .atomic : [])
            if isAtomic { isFileNews = true }
        }
        /// Runs a ⌘Z or ⇧⌘Z and keeps `written` true to what it did.
        func history(_ tv: ContextTextView, _ go: () -> Void) {
            func shown() -> Set<String> { Set(tv.string.filter { $0 >= "\u{4E00}" }.map(String.init)) }
            notes.followAll(asStep: false)
            let had = shown()
            go()
            let has = shown()
            written.subtract(had.subtracting(has))
            written.formUnion(has.subtracting(had))
        }

        for step in 0..<500 {
            let tv = views.randomElement(using: &dice)!
            var name = ""
            switch Int.random(in: 0..<100, using: &dice) {
            case 0..<5:
                name = "compose"
                let key = letter()
                written.insert(key)
                tv.setMarkedText("ab", selectedRange: NSRange(location: 2, length: 0), replacementRange: tv.selectedRange())
                if !isLocked, writing == nil {
                    let mark = "o\(step)o"
                    outside.insert(mark)
                    try save(try file() + mark + "\n")
                }
                notes.checkFiles()
                tv.insertText(key, replacementRange: NSRange(location: NSNotFound, length: 0))
            case 5..<42:
                name = "type"
                let key = letter()
                written.insert(key)
                // Anywhere, also inside a word, or on from the last key; but
                // below the header, where a letter can break a key.
                if !chance(3) {
                    let text = tv.string as NSString, top = NSMaxRange(text.range(of: "---\n", options: [], range: NSRange(location: 4, length: text.length - 4)))
                    tv.setSelectedRange(NSRange(location: Int.random(in: top...text.length, using: &dice), length: 0))
                }
                desk.type(key, into: tv)
            case 42..<54 where !isLocked && writing == nil:
                name = "outside"
                // A line of its own, or in the place of a sample word.
                let mark = "o\(step)o"
                outside.insert(mark)
                var text = try file()
                if chance(2), let word = text.range(of: "alpha", range: text.range(of: "para \(Int.random(in: 0..<8, using: &dice))").map { $0.upperBound..<text.endIndex }) {
                    text.replaceSubrange(word, with: mark)
                } else {
                    text += mark + "\n"
                }
                if chance(3) {
                    name = "outside, slowly"
                    writing = text
                    try Data().write(to: desk.url)
                } else {
                    try save(text)
                }
                if chance(2) { notes.checkFiles() }
            case 54..<58 where !isLocked && writing == nil:
                name = "header"
                let key = "key\(step): \(step)\n"
                keys.insert(key)
                if step > 350 { isPrivate = true }
                let text = try file(), end = text.contains("\r\n") ? "\r\n" : "\n"
                let added = (key + (step > 350 ? "private: true\n" : "")).replacingOccurrences(of: "\n", with: end)
                let already = MarkdownDocument(parsing: text).value(for: "private") != nil
                try save("---" + end + (already ? key.replacingOccurrences(of: "\n", with: end) : added) + text.drop { $0 != "\n" && $0 != "\r\n" }.dropFirst())
            case 58..<62 where !isLocked && writing == nil:
                name = "endings"
                notes.beforeChange()
                let before = try copies()
                let text = LineEndings.plain(try file())
                try save(chance(2) ? text : text.replacingOccurrences(of: "\n", with: "\r\n"))
                let key = letter()
                written.insert(key)
                desk.type(key, into: tv)
                notes.save()
                #expect(try copies() == before, "seed \(seed) step \(step)")
            case 62..<66 where writing == nil:
                name = "rename"
                if isFileNews { notes.checkFiles() }
                isFileNews = false
                let new = desk.vault.scratch.appendingPathComponent("Name \(step).md")
                try files.moveItem(at: desk.url, to: new)
                desk.url = new
                isRenameNews = chance(2)
                if !isRenameNews { notes.checkFiles() }
            case 66..<69 where writing == nil:
                name = isLocked ? "unlock" : "lock"
                isLocked.toggle()
                try files.setAttributes([.posixPermissions: isLocked ? 0o444 : 0o644], ofItemAtPath: desk.url.path)
            case 69..<77 where !isLocked && !isPrivate && writing == nil:
                name = "AI"
                notes.beforeChange()
                let number = Int.random(in: 0..<8, using: &dice), text = try file()
                if text.components(separatedBy: "para \(number)").count == 2 {
                    let mark = letter()
                    let turn = try desk.suggest(find: "para \(number)", replace: "para \(mark)\(number)")
                    if case .turn(let report) = try desk.workspace.apply(.turn(.keep(turn: turn))), report.conflicts.isEmpty { written.insert(mark) }
                }
                notes.afterChange()
            case 77..<86:
                name = "undo"
                history(tv) { tv.undoManager?.undo() }
            case 86..<92:
                name = "redo"
                history(tv) { tv.undoManager?.redo() }
            default:
                name = "save"
                let before = try Data(contentsOf: desk.url)
                notes.save()
                if isLocked || writing != nil { #expect(try Data(contentsOf: desk.url) == before, "seed \(seed) step \(step)") }
            }
            counts[name, default: 0] += 1
            log.append(name)
            if ["compose", "endings", "AI"].contains(name) { (isRenameNews, isFileNews) = (false, false) }
            if let text = writing, name != "outside, slowly", chance(2) {
                try Data(text.utf8).write(to: desk.url)
                writing = nil
            }
            // Less than a moment, or the file would count as emptied.
            if writing == nil, chance(3) { desk.time.pass(Double.random(in: 0...1.5, using: &dice)) }

            if step % 25 == 24, writing == nil, !isLocked {
                notes.beforeChange()
                desk.time.pass(2)
                let text = LineEndings.plain(try file())
                try #require(views[0].string == text, "seed \(seed) step \(step) \(log.suffix(25))")
                try #require(views[1].string == text, "seed \(seed) step \(step) \(log.suffix(25))")
                let all = try markdown().map { try String(contentsOf: $0, encoding: .utf8) }
                let everything = all.joined(separator: "\n"), plain = everything.filter { $0 < "\u{4E00}" }
                try #require(written.filter { !everything.contains($0) } == [], "seed \(seed) step \(step) \(log.suffix(25))")
                try #require(outside.filter { !plain.contains($0) } == [], "seed \(seed) step \(step) \(log.suffix(25))")
                try #require(keys.filter { !text.contains($0) } == [], "seed \(seed) step \(step) \(log.suffix(25))")
                #expect(!isPrivate || NotePrivacy.isPrivate(text: text))
                #expect(try markdown().count - copies() == 1, "one note")
                await Task.yield() // other tests need the main thread too
            }
        }
        if let writing { try Data(writing.utf8).write(to: desk.url) }
        if isLocked { try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: desk.url.path) }
        notes.beforeChange()
        let text = LineEndings.plain(try file())
        #expect(views.allSatisfy { $0.string == text })
        #expect(LineEndings.plain(desk.controller.note.text) == text)
        #expect(desk.model.text == text)
        #expect(text.contains("odd :  x\n"))
        #expect(written.count > 50 && outside.count > 10)
        #expect(counts.count == 13, "\(counts)")
        // Every step back and forward again, over all of that.
        while views[0].undoManager?.canRedo == true { views[0].undoManager?.redo() }
        let full = views[0].string
        while views[0].undoManager?.canUndo == true { views[0].undoManager?.undo() }
        for key in keys { #expect(views[0].string.contains(key)) }
        while views[0].undoManager?.canRedo == true { views[0].undoManager?.redo() }
        #expect(views[0].string == full)
    }
}
